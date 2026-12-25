package main

import (
	"bufio"
	"context"
	"encoding/json"
	"io"
	"os"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/godbus/dbus/v5"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/broker"
	"golang.org/x/sys/unix"
)

// newDemoRig is the broker with the demo worker on its socket.
func newDemoRig(t *testing.T, forget bool) *demoUI {
	t.Helper()
	pair, err := unix.Socketpair(unix.AF_UNIX, unix.SOCK_STREAM|unix.SOCK_CLOEXEC|unix.SOCK_NONBLOCK, 0)
	if err != nil {
		t.Fatal(err)
	}
	pipe, child := os.NewFile(uintptr(pair[0]), "ui"), os.NewFile(uintptr(pair[1]), "worker")
	started, served := make(chan struct{}), make(chan struct{})
	b := broker.New(privateBus(t)(), broker.Config{
		BusName:    trialName,
		StateDir:   t.TempDir(),
		RuntimeDir: t.TempDir(),
		Limit:      trialLimit,
		Owner:      func(dbus.Sender) bool { return true },
		Start: func(work context.Context, _, _ string) (*broker.Run, error) {
			ended := make(chan error, 1)
			go func() {
				err := demoWorker(work, child, child, 0, newDemoAgent(time.Millisecond, forget))
				_ = unix.Shutdown(pair[1], unix.SHUT_RDWR)
				ended <- err
			}()
			context.AfterFunc(work, func() { _ = unix.Shutdown(pair[0], unix.SHUT_RDWR) })
			close(started)
			return &broker.Run{Pipe: pipe, Wait: func() error { return <-ended }}, nil
		},
	})
	ctx, quit := context.WithCancel(context.Background())
	go func() {
		defer close(served)
		b.Serve(ctx)
	}()
	t.Cleanup(func() {
		quit()
		<-served
		_ = pipe.Close()
		_ = child.Close()
	})
	// The history is open once the worker is asked for.
	select {
	case <-started:
	case <-served:
		t.Fatal("the broker ended")
	case <-time.After(5 * time.Second):
		t.Fatal("no worker was asked for")
	}
	u := &demoUI{t: t, b: b}
	u.until("signed in", func(c demoReply) bool { return c.State == "ready" })
	return u
}

// lastAnswer is the stored Markdown of the newest answer of a conversation.
func lastAnswer(u *demoUI, chat string) string {
	u.t.Helper()
	// Opened again, the page is the stored conversation with its numbers.
	u.must("chat-new")
	page := u.must("chat-open:" + chat)
	var blocks []demoBlock
	for page = u.state(); ; page = u.must("poll:" + page.Next) {
		blocks = append(blocks, page.Blocks...)
		if !page.More {
			break
		}
	}
	if len(blocks) == 0 || blocks[len(blocks)-1].Role != "assistant" {
		u.t.Fatalf("no answer in %+v", blocks)
	}
	return u.answer(chat, blocks[len(blocks)-1].Message)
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
	u.until("neon", func(r demoReply) bool { return r.State == "ready" && r.Model == "gemini-4-neon" })
	u.must("effort:high")
	u.until("high", func(r demoReply) bool { return r.State == "ready" })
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
