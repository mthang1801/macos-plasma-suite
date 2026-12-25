package main

import (
	"bufio"
	"context"
	"encoding/json"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/godbus/dbus/v5"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
	"golang.org/x/sys/unix"
)

// newDemoRig is the broker with the demo worker on its socket.
func newDemoRig(t *testing.T, forget bool) *chatUI {
	t.Helper()
	pair, err := unix.Socketpair(unix.AF_UNIX, unix.SOCK_STREAM|unix.SOCK_CLOEXEC|unix.SOCK_NONBLOCK, 0)
	if err != nil {
		t.Fatal(err)
	}
	pipe, child := os.NewFile(uintptr(pair[0]), "ui"), os.NewFile(uintptr(pair[1]), "worker")
	broker, quit := context.WithCancel(context.Background())
	ctx, cancel := context.WithCancel(broker)
	tr := newTrial(trialView{State: "login"}, nil, pipe, cancel, t.TempDir(), filepath.Join(t.TempDir(), "island-ai"))
	tr.ownerCheck = func(dbus.Sender) bool { return true }
	tr.quit = quit
	dir := filepath.Join(t.TempDir(), "history")
	tr.openHistory(dir, time.Now)
	worker, served := make(chan struct{}), make(chan struct{})
	var werr error
	go func() {
		defer close(worker)
		werr = demoWorker(ctx, child, child, 0, newDemoAgent(time.Millisecond, forget))
		_ = unix.Shutdown(pair[1], unix.SHUT_RDWR)
	}()
	go func() {
		defer close(served)
		tr.serveWorker(broker, ctx, cancel, pipe, func() error { <-worker; return werr })
	}()
	t.Cleanup(func() {
		quit()
		_ = unix.Shutdown(pair[0], unix.SHUT_RDWR)
		<-worker
		<-served
		tr.closeHistory()
		tr.cleanupStaging()
		_ = pipe.Close()
		_ = child.Close()
	})
	u := &chatUI{t: t, tr: tr, dir: dir}
	u.until("signed in", func(c chatReply) bool { return c.State == "ready" })
	return u
}

// lastAnswer is the stored Markdown of the newest answer of a conversation.
func lastAnswer(u *chatUI, chat string) string {
	u.t.Helper()
	_, messages := u.stored(chat)
	if len(messages) == 0 || messages[len(messages)-1].Role != "assistant" {
		u.t.Fatalf("no answer in %+v", messages)
	}
	return messages[len(messages)-1].Text
}

func wantAll(t *testing.T, text string, parts ...string) {
	t.Helper()
	for _, part := range parts {
		if !strings.Contains(text, part) {
			t.Errorf("answer lacks %q:\n%s", part, text)
		}
	}
}

func TestDemoAnswersTwoConversations(t *testing.T) {
	u := newDemoRig(t, false)
	first := u.answered("Câu hỏi thử số một").Chat
	wantAll(t, lastAnswer(u, first), "## Trả lời thử", "Bạn vừa hỏi: «Câu hỏi thử số một»",
		"Mình nhớ 0 câu trước", "Mở lại phiên: không.", "\n- ", "```go\n")
	if strings.Contains(lastAnswer(u, first), demoEnd) {
		t.Error("a short question got the long answer")
	}
	u.must("chat-new")
	second := u.answered("Cho mình một câu trả lời dài").Chat
	if second == first {
		t.Fatal("one conversation")
	}
	long := lastAnswer(u, second)
	wantAll(t, long, "Bạn vừa hỏi: «Cho mình một câu trả lời dài»", "Mình nhớ 0 câu trước", demoEnd)
	if len(long) < 4000 || len(long) > trialOutput {
		t.Errorf("long answer of %d bytes", len(long))
	}
}

func TestDemoContinuesAnOldConversationThroughOpen(t *testing.T) {
	for _, forget := range []bool{false, true} {
		u := newDemoRig(t, forget)
		first := u.answered("Câu hỏi thử số một").Chat
		u.must("chat-new")
		u.answered("Câu hỏi thử số hai")
		u.must("chat-open:" + first)
		u.answered("Bạn còn nhớ gì không")
		memory := "Mình nhớ 1 câu trước trong cuộc này. Câu đầu tiên: «Câu hỏi thử số một»"
		if forget {
			memory = "Mình nhớ 0 câu trước"
		}
		wantAll(t, lastAnswer(u, first), memory, "Mở lại phiên: có.", "Bạn vừa hỏi: «Bạn còn nhớ gì không»")
	}
}

func TestDemoOffersModelsAndEfforts(t *testing.T) {
	u := newDemoRig(t, false)
	now := u.state()
	var models, efforts []string
	for _, c := range now.Models {
		models = append(models, c.Value)
	}
	if want := []string{"gemini-4-hydrogen", "gemini-4-neon", "gemini-4-carbon"}; !slices.Equal(models, want) || now.Model != "gemini-4-hydrogen" {
		t.Fatalf("models %v, model %q", models, now.Model)
	}
	u.must("model:gemini-4-neon")
	u.until("neon", func(r chatReply) bool { return r.State == "ready" && r.Model == "gemini-4-neon" })
	u.must("effort:high")
	u.until("high", func(r chatReply) bool { return r.State == "ready" })
	var view struct{ Efforts []acp.Choice }
	if err := json.Unmarshal([]byte(u.replies[len(u.replies)-1]), &view); err != nil {
		t.Fatal(err)
	}
	for _, c := range view.Efforts {
		efforts = append(efforts, c.Value)
		if c.Current != (c.Value == "high") {
			t.Errorf("effort %+v", c)
		}
	}
	if !slices.Equal(efforts, []string{"low", "medium", "high"}) {
		t.Fatalf("efforts %v", efforts)
	}
}

// The worker's own words: the answer arrives in pieces and can be stopped.
func TestDemoStreamsAndStops(t *testing.T) {
	inR, inW := io.Pipe()
	outR, outW := io.Pipe()
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan error, 1)
	go func() {
		done <- demoWorker(ctx, inR, outW, 0, newDemoAgent(5*time.Millisecond, false))
		_ = outW.Close()
	}()
	events := make(chan trialEvent, 512)
	go func() {
		defer close(events)
		lines := bufio.NewScanner(outR)
		for lines.Scan() {
			var e trialEvent
			if json.Unmarshal(lines.Bytes(), &e) == nil {
				events <- e
			}
		}
	}()
	defer func() {
		cancel()
		_ = inW.Close()
		_ = outR.Close()
	}()
	count := func(until string) (deltas int) {
		for {
			select {
			case e, ok := <-events:
				if !ok {
					t.Fatalf("worker ended before %q: %v", until, <-done)
				}
				if e.Kind == "delta" {
					deltas++
				}
				if e.Kind == until {
					return deltas
				}
			case <-time.After(5 * time.Second):
				t.Fatalf("no %q", until)
			}
		}
	}
	post := func(m workerMsg) {
		if err := json.NewEncoder(inW).Encode(m); err != nil {
			t.Fatal(err)
		}
	}
	count("ready")
	post(workerMsg{Kind: "send", Text: "một câu"})
	if n := count("done"); n < 8 {
		t.Errorf("%d pieces", n)
	}
	post(workerMsg{Kind: "send", Text: "trả lời dài"})
	count("delta")
	post(workerMsg{Kind: "cancel"})
	count("cancelled")
	post(workerMsg{Kind: "open", Value: "nobody"})
	if count("open-failed"); t.Failed() {
		return
	}
}
