//go:build guestcycle

package main

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/godbus/dbus/v5"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/history"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/voice"
)

func TestGuestPanel(t *testing.T) {
	if os.Getuid() != 1000 {
		t.Fatal("not guest")
	}
	c, err := dbus.ConnectSessionBus()
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	if dir := os.Getenv("ISLAND_QA_HISTORY_DIR"); dir != "" {
		// A signal ends it cleanly, so that the store is closed.
		signalled, stop := signal.NotifyContext(t.Context(), syscall.SIGTERM)
		defer stop()
		ctx, cancel := context.WithTimeout(signalled, time.Minute)
		defer cancel()
		b := newTrial(trialView{State: "login"}, c, nil, cancel, t.TempDir(), t.TempDir())
		if err := guestHistoryBroker(ctx, c, b, dir); err != nil {
			t.Fatal(err)
		}
		return
	}
	r, w, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	defer r.Close()
	defer w.Close()
	attach := os.Getenv("ISLAND_QA_ATTACH") == "1"
	limit := 29 * time.Second
	if attach {
		limit = 60 * time.Second
	}
	ctx, cancel := context.WithTimeout(t.Context(), limit)
	defer cancel()
	b := &trial{view: trialView{State: "login"}, bus: c, pipe: w, cancel: cancel}
	if attach {
		// Real staging, no real microphone.
		b = newTrial(trialView{State: "login"}, c, w, cancel, t.TempDir(), "")
		b.lockSubscribed = true
		b.microphoneCmd = func(context.Context, []string) string { return "none" }
		b.recorder = voice.New([]string{"/run/island/fake-record"}, nil)
	}
	if err = c.Export(b, "/Chat", trialName); err != nil {
		t.Fatal(err)
	}
	if _, err = c.RequestName(trialName, dbus.NameFlagDoNotQueue); err != nil {
		t.Fatal(err)
	}
	if !b.event(trialEvent{"ready", "fixture"}) {
		t.Fatal("not ready")
	}
	d := json.NewDecoder(r)
	for i := 0; i < 3; i++ {
		var msg workerMsg
		if err = d.Decode(&msg); err != nil || msg.Kind != "send" || msg.Text != "Kiểm tra 43" {
			t.Fatal("bad smoke request")
		}
		if i == 0 {
			b.event(trialEvent{"delta", "Một phần"})
			b.event(trialEvent{"interrupted", "protocol"})
			var action workerMsg
			if err = d.Decode(&action); err != nil || action.Kind != "reset" {
				t.Fatal("bad recovery")
			}
			b.event(trialEvent{"ready", "fixture"})
		} else {
			for _, s := range []string{"Đã ", "nhận 43", "\n\n## Đo thử\n", "- **Kiểm tra**\n", "```go\n", "fmt.Println(1)\n", "```\n"} {
				if !b.event(trialEvent{"delta", s}) {
					t.Fatal("bad stream")
				}
				time.Sleep(58 * time.Millisecond)
			}
			if i == 2 {
				for range 100 {
					b.event(trialEvent{"delta", "This bounded synthetic text tests UI streaming. 0123456789. "})
					time.Sleep(49 * time.Millisecond)
				}
			}
			if i == 2 && attach {
				b.mu.Lock()
				// A fixture model may not record, so only after the last "ready".
				b.hasCatalog, b.catalogDirty, b.hasAudioCap = true, true, true
				b.view.Models = []acp.Choice{{Value: "gemini-a", Name: "Gemini A", Current: true}, {Value: "gemini-b", Name: "Gemini B"}}
				b.view.Efforts = []acp.Choice{{Value: "low", Name: "Low", Current: true}, {Value: "high", Name: "High"}}
				b.mu.Unlock()
			}
			b.event(trialEvent{"done", ""})
		}
	}
	<-ctx.Done()
}

// What a --history run of cycles/ has stored before its baseline.
const qaChats = 200

// qaAnswer is about 10 KiB of Markdown with a list and a code block.
func qaAnswer(chat, turn int) string {
	var b strings.Builder
	fmt.Fprintf(&b, "## Cuộc %03d, câu trả lời %d\n\n", chat, turn)
	for part := 1; b.Len() < 10<<10; part++ {
		fmt.Fprintf(&b, "Đoạn %d của cuộc %03d. Đây là một đoạn viết sẵn để đo bộ nhớ khi mở lại lịch sử, có **chữ đậm** và `mã ngắn`.\n\n", part, chat)
		if part%8 == 1 {
			fmt.Fprintf(&b, "- Ý thứ nhất của đoạn %d\n- Ý thứ hai, dài hơn một chút để phải xuống dòng khi khung hẹp\n- Ý thứ ba\n\n", part)
			fmt.Fprintf(&b, "```go\nfunc doan%d() {\n\tprintln(\"cuộc %d\")\n}\n```\n\n", part, chat)
		}
	}
	return b.String()
}

// seedQAHistory fills an empty folder through the store. A full one is left as
// it is.
func seedQAHistory(dir string, now time.Time) (err error) {
	at := now
	store, err := history.Open(dir, func() time.Time { return at })
	if err != nil {
		return err
	}
	defer func() { err = errors.Join(err, store.Close()) }()
	page, err := store.List(history.Query{Limit: 1})
	switch {
	case err != nil || page.Total == qaChats:
		return err
	case page.Total != 0:
		return fmt.Errorf("%d conversations in %s, want none or %d", page.Total, dir, qaChats)
	}
	for i := 1; i <= qaChats; i++ {
		// Spread over two months, so that the list has its date groups.
		at = now.Add(-time.Duration(qaChats-i+1) * 7 * time.Hour)
		chat := ""
		for turn := 1; turn <= 4; turn++ {
			chat, _, err = store.BeginTurn(chat, "gemini-4-neon-low", "low",
				fmt.Sprintf("Cuộc thử %03d, câu hỏi %d", i, turn), nil)
			if err != nil {
				return err
			}
			if _, err = store.EndTurn(chat, history.Message{Status: "done", Text: qaAnswer(i, turn), Millis: 1200}); err != nil {
				return err
			}
		}
	}
	return nil
}

// guestHistoryBroker is the broker of one cycle: the real history, and a worker
// that only says which session it has. It serves until ctx ends.
func guestHistoryBroker(ctx context.Context, bus *dbus.Conn, b *trial, dir string) (err error) {
	r, w, err := os.Pipe()
	if err != nil {
		return err
	}
	b.pipe = w
	asked := make(chan struct{})
	go func() {
		defer close(asked)
		for d := json.NewDecoder(r); ; {
			var msg workerMsg
			if d.Decode(&msg) != nil {
				return
			}
			if msg.Kind == "open" {
				b.event(trialEvent{"opened", "fixture"})
			}
		}
	}()
	defer func() {
		w.Close()
		<-asked
		r.Close()
	}()
	code := b.hold(ctx, bus, dir, func() int {
		b.mu.Lock()
		store := b.hist
		b.mu.Unlock()
		if store == nil {
			err = errors.New("history unavailable")
			return 1
		}
		page, listErr := store.List(history.Query{Limit: 1})
		if listErr != nil || page.Total != qaChats {
			err = fmt.Errorf("history holds %d conversations, want %d: %v", page.Total, qaChats, listErr)
			return 1
		}
		if !b.event(trialEvent{"ready", "fixture"}) {
			err = errors.New("not ready")
			return 1
		}
		<-ctx.Done()
		return 0
	})
	if err == nil && code != 0 {
		err = fmt.Errorf("broker ended with %d", code)
	}
	return err
}

// TestSeedGuestHistory fills the folder of a --history run once.
func TestSeedGuestHistory(t *testing.T) {
	dir := os.Getenv("ISLAND_QA_HISTORY_DIR")
	if dir == "" {
		t.Skip("for cycles/guest-history")
	}
	if err := seedQAHistory(dir, time.Now()); err != nil {
		t.Fatal(err)
	}
	fmt.Println("ISLAND_QA seeded")
}

// allChats reads the whole list, page by page as the tab does.
func allChats(t *testing.T, store *history.Store) []history.Meta {
	t.Helper()
	var rows []history.Meta
	for cursor := ""; ; {
		page, err := store.List(history.Query{Cursor: cursor})
		if err != nil {
			t.Fatal(err)
		}
		rows = append(rows, page.Rows...)
		if cursor = page.Next; cursor == "" {
			if page.Total != len(rows) {
				t.Fatalf("total %d, %d rows", page.Total, len(rows))
			}
			return rows
		}
	}
}

// storedFiles is every conversation file with its size and time of change.
func storedFiles(t *testing.T, dir string) string {
	t.Helper()
	var b strings.Builder
	err := filepath.WalkDir(dir, func(path string, d fs.DirEntry, err error) error {
		if err != nil || d.IsDir() || !strings.HasSuffix(path, ".jsonl") {
			return err
		}
		info, err := d.Info()
		if err != nil {
			return err
		}
		fmt.Fprintln(&b, path, info.Size(), info.ModTime().UnixNano())
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
	return b.String()
}

func TestGuestHistorySeed(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "history")
	began := time.Now()
	if err := seedQAHistory(dir, began); err != nil {
		t.Fatal(err)
	}
	t.Logf("filled in %v", time.Since(began))
	store, err := history.Open(dir, time.Now)
	if err != nil {
		t.Fatal(err)
	}
	rows := allChats(t, store)
	if len(rows) != qaChats {
		t.Fatalf("%d conversations, want %d", len(rows), qaChats)
	}
	ids, titles := map[string]bool{}, map[string]bool{}
	for _, row := range rows {
		ids[row.ID], titles[row.Title] = true, true
		_, messages, err := store.Read(row.ID)
		if err != nil {
			t.Fatal(err)
		}
		answers, size := 0, 0
		var all strings.Builder
		for _, m := range messages {
			size += len(m.Text)
			if m.Role != "user" {
				answers++
				all.WriteString(m.Text)
				if m.Status != "done" {
					t.Fatalf("%s: answer %q", row.Title, m.Status)
				}
			}
		}
		if answers < 3 || size < 36<<10 || size > 44<<10 ||
			!strings.Contains(all.String(), "\n- ") || !strings.Contains(all.String(), "\n```go\n") {
			t.Fatalf("%s: %d answers, %d bytes", row.Title, answers, size)
		}
	}
	if len(ids) != qaChats || len(titles) != qaChats {
		t.Fatalf("%d ids, %d titles", len(ids), len(titles))
	}
	if err := store.Close(); err != nil {
		t.Fatal(err)
	}
	// A second call finds it filled and writes nothing.
	before := storedFiles(t, dir)
	if err := seedQAHistory(dir, time.Now()); err != nil {
		t.Fatal(err)
	}
	if after := storedFiles(t, dir); after != before || strings.Count(after, "\n") != qaChats {
		t.Fatalf("filled again: %d files", strings.Count(after, "\n"))
	}
}

// The broker of each cycle is a new one on the same folder. Needs a bus of its
// own: ISLAND_QA_BUS=1 dbus-run-session -- go test ...
func TestGuestHistoryBrokerRestart(t *testing.T) {
	if os.Getenv("ISLAND_QA_BUS") != "1" {
		t.Skip("needs a private session bus")
	}
	dir := filepath.Join(t.TempDir(), "history")
	if err := seedQAHistory(dir, time.Now()); err != nil {
		t.Fatal(err)
	}
	before := storedFiles(t, dir)
	connect := func() *dbus.Conn {
		c, err := dbus.ConnectSessionBus()
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { c.Close() })
		return c
	}
	client := connect()
	opened := ""
	for cycle := 1; cycle <= 3; cycle++ {
		bus := connect()
		ctx, cancel := context.WithCancel(t.Context())
		b := newTrial(trialView{State: "login"}, bus, nil, cancel, t.TempDir(), t.TempDir())
		b.ownerCheck = func(dbus.Sender) bool { return true }
		done := make(chan error, 1)
		began := time.Now()
		go func() { done <- guestHistoryBroker(ctx, bus, b, dir) }()
		call := func(request string) string {
			t.Helper()
			deadline := time.Now().Add(5 * time.Second)
			for {
				var reply string
				err := client.Object(trialName, "/Chat").Call(trialName+".Dispatch", 0, request).Store(&reply)
				if err == nil && !strings.Contains(reply, `"State":"login"`) {
					return reply
				}
				select {
				case e := <-done:
					t.Fatalf("cycle %d: broker ended: %v", cycle, e)
				default:
				}
				if time.Now().After(deadline) {
					t.Fatalf("cycle %d: %s: %v %s", cycle, request, err, reply)
				}
				time.Sleep(10 * time.Millisecond)
			}
		}
		if reply := call("poll:0:0"); !strings.Contains(reply, `"State":"ready"`) {
			t.Fatalf("cycle %d: %s", cycle, reply)
		}
		// cycles/guest-cycles waits 3 s for a new broker.
		t.Logf("cycle %d: ready after %v", cycle, time.Since(began))
		var list struct {
			Total int
			Rows  []struct{ ID string }
		}
		if err := json.Unmarshal([]byte(call(`history:{"Search":"","Archived":false,"Cursor":""}`)), &list); err != nil {
			t.Fatal(err)
		}
		if list.Total != qaChats || len(list.Rows) == 0 {
			t.Fatalf("cycle %d: total %d, %d rows", cycle, list.Total, len(list.Rows))
		}
		if cycle == 1 {
			opened = list.Rows[0].ID
		}
		if reply := call("chat-open:" + opened); !strings.Contains(reply, `"Chat":"`+opened+`"`) {
			t.Fatalf("cycle %d: %s", cycle, reply)
		}
		cancel()
		select {
		case err := <-done:
			if err != nil {
				t.Fatalf("cycle %d: %v", cycle, err)
			}
		case <-time.After(5 * time.Second):
			t.Fatalf("cycle %d: broker does not end", cycle)
		}
		if _, err := bus.ReleaseName(trialName); err != nil {
			t.Fatal(err)
		}
	}
	if after := storedFiles(t, dir); after != before {
		t.Fatal("a broker wrote to the conversations")
	}
}

// TestGuestHistoryCycles is a --history run with no VM, started by
// cycles/history_test.sh: the driver and the tab in qmltestrunner, and a new
// broker for every cycle, as the guest script starts it.
func TestGuestHistoryCycles(t *testing.T) {
	tab, runner := os.Getenv("ISLAND_REHEARSE_TAB"), os.Getenv("ISLAND_QMLTESTRUNNER")
	cycles, _ := strconv.Atoi(os.Getenv("CYCLES"))
	if tab == "" || runner == "" || cycles < 1 {
		t.Skip("for cycles/history_test.sh")
	}
	dir := filepath.Join(t.TempDir(), "history")
	if err := seedQAHistory(dir, time.Now()); err != nil {
		t.Fatal(err)
	}
	before := storedFiles(t, dir)
	// Ends the broker and says which conversation it showed, with how many blocks.
	var stop func() (string, int)
	start := func() {
		bus, err := dbus.ConnectSessionBus()
		if err != nil {
			t.Fatal(err)
		}
		ctx, cancel := context.WithCancel(t.Context())
		b := newTrial(trialView{State: "login"}, bus, nil, cancel, t.TempDir(), t.TempDir())
		b.ownerCheck = func(dbus.Sender) bool { return true }
		done := make(chan error, 1)
		go func() { done <- guestHistoryBroker(ctx, bus, b, dir) }()
		stop = func() (string, int) {
			b.mu.Lock()
			shown, blocks := b.chat, len(b.panel.blocks)
			b.mu.Unlock()
			cancel()
			if err := <-done; err != nil {
				t.Error(err)
			}
			bus.Close()
			return shown, blocks
		}
	}
	output, write := io.Pipe()
	shell := exec.Command(runner, "-input", tab)
	shell.Stdout, shell.Stderr = write, write
	if err := shell.Start(); err != nil {
		t.Fatal(err)
	}
	ended := make(chan struct{})
	go func() {
		_ = shell.Wait()
		write.Close()
		close(ended)
	}()
	defer func() {
		_ = shell.Process.Kill()
		output.Close()
		<-ended
	}()

	mark := regexp.MustCompile(`QA_PANEL mark (\d+) (base|released)`)
	shown := map[string]bool{}
	history := regexp.MustCompile(`QA_HISTORY \d+ rows=\d+ blocks=(\d+) `)
	listed, finished, began := 0, false, time.Now()
	scanner := bufio.NewScanner(output)
	for !finished && scanner.Scan() {
		line := scanner.Text()
		if strings.Contains(line, "QA_") || strings.Contains(line, "Error") || strings.Contains(line, "FAIL") {
			fmt.Printf("tab: %6.1fs %s\n", time.Since(began).Seconds(), line)
		}
		if m := history.FindStringSubmatch(line); m != nil {
			listed, _ = strconv.Atoi(m[1])
		}
		if m := mark.FindStringSubmatch(line); m != nil {
			c, _ := strconv.Atoi(m[1])
			if stop != nil {
				chat, blocks := stop()
				shown[chat] = true
				stop = nil
				// The page held the whole conversation.
				if listed != blocks {
					t.Errorf("cycle %d: %d blocks on the page, the broker has %d", c, listed, blocks)
				}
			}
			if c < cycles {
				start()
			}
		}
		finished = strings.Contains(line, "QA_PANEL done")
	}
	if stop != nil {
		stop()
	}
	if !finished {
		t.Fatal("the run did not finish")
	}
	// A different one each cycle, and none written to.
	delete(shown, "")
	if len(shown) != cycles {
		t.Errorf("%d conversations shown in %d cycles", len(shown), cycles)
	}
	if after := storedFiles(t, dir); after != before {
		t.Error("the run wrote to the conversations")
	}
}
