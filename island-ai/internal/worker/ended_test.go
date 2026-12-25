package worker

// A CLI that ends while the worker waits, as one does that the kernel kills for
// its memory.

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
)

// Not a test: a CLI that answers, and ends as ISLAND_TEST_ENDING says.
func TestHelperEndingCLI(t *testing.T) {
	how := os.Getenv("ISLAND_TEST_ENDING")
	if how == "" {
		return
	}
	note := func(name, text string) {
		path := filepath.Join(os.Getenv("ISLAND_TEST_DIR"), name)
		_ = os.WriteFile(path+".new", []byte(text), 0600)
		_ = os.Rename(path+".new", path)
	}
	note("pid", strconv.Itoa(os.Getpid()))
	sessions, prompts := 0, 0
	for lines := bufio.NewScanner(os.Stdin); lines.Scan(); {
		var f struct {
			ID     int
			Method string
		}
		if json.Unmarshal(lines.Bytes(), &f) != nil {
			os.Exit(1)
		}
		var result string
		switch f.Method {
		case "initialize":
			result = `{"protocolVersion":1,"authMethods":[{"id":"oauth-personal"}],"agentCapabilities":{"promptCapabilities":{"embeddedContext":true}}}`
		case "session/new":
			if sessions++; how == "at-open" && sessions == 2 {
				os.Exit(1)
			}
			result = `{"sessionId":"chat","configOptions":[{"id":"m","category":"model","type":"select","currentValue":"gemini-4-hydrogen-medium","options":[{"value":"gemini-4-hydrogen-medium"}]}]}`
		case "session/prompt":
			if prompts++; how == "mid-answer" && prompts == 2 {
				os.Exit(1)
			}
			result = `{"stopReason":"end_turn"}`
		default:
			os.Exit(1)
		}
		fmt.Printf(`{"jsonrpc":"2.0","id":%d,"result":%s}`+"\n", f.ID, result)
		// It ends with a part of the next message read.
		if how == "reads-some" && f.Method == "session/prompt" {
			_, _ = io.ReadFull(os.Stdin, make([]byte, 8<<10))
			os.Exit(1)
		}
		// It takes nothing more, but it has not ended yet.
		if how == "shuts-its-input" && f.Method == "session/prompt" {
			_ = os.Stdin.Close()
			note("shut", "")
			time.Sleep(time.Hour)
		}
	}
	os.Exit(0)
}

// endingWorker is a Session with a CLI of TestHelperEndingCLI.
type endingWorker struct {
	t      *testing.T
	dir    string
	send   *io.PipeWriter
	events chan Event
	done   chan error
}

func startEnding(t *testing.T, how string) *endingWorker {
	t.Helper()
	w := &endingWorker{t: t, dir: t.TempDir(), events: make(chan Event, 64), done: make(chan error, 1)}
	t.Setenv("ISLAND_TEST_ENDING", how)
	t.Setenv("ISLAND_TEST_DIR", w.dir)
	ctx, cancel := context.WithTimeout(t.Context(), 30*time.Second)
	in, send := io.Pipe()
	out, events := io.Pipe()
	w.send = send
	go func() {
		err := Session(ctx, in, events, []string{os.Args[0], "-test.run=^TestHelperEndingCLI$"}, ModelState{}, Budget{}, nil)
		events.Close()
		w.done <- err
	}()
	go func() {
		defer close(w.events)
		for dec := json.NewDecoder(out); ; {
			var e Event
			if dec.Decode(&e) != nil {
				return
			}
			w.events <- e
		}
	}()
	t.Cleanup(func() {
		cancel()
		_ = send.Close()
		for range w.events {
		}
	})
	w.expect("catalog", "ready")
	return w
}

func (w *endingWorker) expect(kinds ...string) {
	w.t.Helper()
	for _, want := range kinds {
		select {
		case e, ok := <-w.events:
			if !ok || e.Kind != want {
				w.t.Fatalf("event %q %q (open: %t), want %q", e.Kind, e.Value, ok, want)
			}
		case <-time.After(5 * time.Second):
			w.t.Fatalf("no %q", want)
		}
	}
}

// tell writes a message, which the worker has to take.
func (w *endingWorker) tell(m Message) {
	w.t.Helper()
	written := make(chan error, 1)
	go func() { written <- json.NewEncoder(w.send).Encode(m) }()
	select {
	case err := <-written:
		if err != nil {
			w.t.Fatalf("%s: %v", m.Kind, err)
		}
	case <-time.After(5 * time.Second):
		w.t.Fatal("not taken:", m.Kind)
	}
}

func (w *endingWorker) note(name string) string {
	w.t.Helper()
	for deadline := time.Now().Add(5 * time.Second); ; time.Sleep(time.Millisecond) {
		if data, err := os.ReadFile(filepath.Join(w.dir, name)); err == nil {
			return string(data)
		}
		if time.Now().After(deadline) {
			w.t.Fatal("no", name)
		}
	}
}

// over closes the line, which ends the run, and returns why it ended. The CLI
// has been waited for by then.
func (w *endingWorker) over() error {
	w.t.Helper()
	pid, _ := strconv.Atoi(w.note("pid"))
	_ = w.send.Close()
	select {
	case err := <-w.done:
		if pid <= 0 || syscall.Kill(pid, 0) != syscall.ESRCH {
			w.t.Fatal("the CLI is left:", pid)
		}
		return err
	case <-time.After(5 * time.Second):
		w.t.Fatal("the run does not end")
		return nil
	}
}

// The CLI is killed between two turns: the worker says so with nothing sent to
// it, takes what still comes and ends when the line does.
func TestACLIThatEndsBetweenTurnsIsSaidAtOnce(t *testing.T) {
	w := startEnding(t, "when-told")
	w.tell(Message{Kind: "send", Text: "một"})
	w.expect("empty")
	pid, err := strconv.Atoi(w.note("pid"))
	if err != nil {
		t.Fatal(err)
	}
	if err := syscall.Kill(pid, syscall.SIGKILL); err != nil {
		t.Fatal(err)
	}
	w.expect("cli-gone")
	// The broker may not have read that yet.
	for _, m := range []Message{{Kind: "send", Text: "hai"}, {Kind: "cancel"}} {
		w.tell(m)
	}
	select {
	case err := <-w.done:
		t.Fatal("ended before its line did:", err)
	case <-time.After(50 * time.Millisecond):
	}
	if err := w.over(); err == nil || Failure(err) != "transport" {
		t.Fatal(err)
	}
	if e, ok := <-w.events; ok {
		t.Fatal("said after that:", e)
	}
}

// A message that cannot be written to the CLI was not given to it, whether or
// not its end has been seen.
func TestAMessageThatCannotBeWrittenWasNotGiven(t *testing.T) {
	w := startEnding(t, "shuts-its-input")
	w.tell(Message{Kind: "send", Text: "một"})
	w.expect("empty")
	w.note("shut")
	w.tell(Message{Kind: "send", Text: "hai"})
	w.expect("cli-gone")
	if err := w.over(); err == nil || Failure(err) != "transport" {
		t.Fatal(err)
	}
}

// And one of which the CLI had read only a part when it ended.
func TestAMessageReadOnlyInPartWasNotGiven(t *testing.T) {
	w := startEnding(t, "reads-some")
	w.tell(Message{Kind: "send", Text: "một"})
	w.expect("empty")
	file := acp.Attachment{Kind: "text", Name: "dai.txt", MIME: "text/plain", Data: []byte(strings.Repeat("a", 512<<10))}
	w.tell(Message{Kind: "send", Text: "hai", Items: []acp.Attachment{file}})
	w.expect("cli-gone")
	if err := w.over(); err == nil || Failure(err) != "transport" {
		t.Fatal(err)
	}
}

// So is one for which the CLI ends while its session is opened.
func TestACLIThatEndsWhileASessionOpens(t *testing.T) {
	w := startEnding(t, "at-open")
	w.tell(Message{Kind: "send", Text: "một"})
	w.expect("empty")
	w.tell(Message{Kind: "open"})
	w.expect("cli-gone")
	if err := w.over(); err == nil || Failure(err) != "transport" {
		t.Fatal(err)
	}
}

// One that the CLI may have got is not said to be unsent: it is interrupted, as
// before.
func TestACLIThatEndsWithTheMessageInterruptsIt(t *testing.T) {
	w := startEnding(t, "mid-answer")
	w.tell(Message{Kind: "send", Text: "một"})
	w.expect("empty")
	w.tell(Message{Kind: "send", Text: "hai"})
	w.expect("interrupted")
	_ = w.send.Close()
	if e, ok := <-w.events; ok {
		t.Fatal("said after that:", e)
	}
}

type promptCounter struct{ prompts int }

func (p *promptCounter) Prompt(context.Context, acp.Turn) error { p.prompts++; return nil }

// A message that is there when the CLI has ended is not given to it.
func TestAMessageIsNotGivenToACLIThatHasEnded(t *testing.T) {
	for range 50 { // both are ready: neither is chosen by chance
		ended := make(chan struct{})
		close(ended)
		in, send := io.Pipe()
		input := newWorkerInput(in)
		go func() {
			_ = json.NewEncoder(send).Encode(Message{Kind: "send", Text: "muộn"})
			_ = send.Close()
		}()
		for len(input.queue) == 0 {
			time.Sleep(time.Millisecond)
		}
		client, events := &promptCounter{}, &strings.Builder{}
		err := readTurnsWithState(t.Context(), input, json.NewEncoder(events), client, &Budget{}, &ModelState{ended: ended})
		if client.prompts != 0 || events.String() != `{"Kind":"cli-gone","Value":""}`+"\n" || err == nil {
			t.Fatal(client.prompts, events.String(), err)
		}
	}
}
