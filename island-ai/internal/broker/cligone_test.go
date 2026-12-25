package broker

// A CLI that ends while its worker waits: the run ends, and what that worker
// had not given it goes to the next one, once.

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"testing"
	"testing/synctest"
	"time"

	"golang.org/x/sys/unix"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/history"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/worker"
)

// Not a test: a CLI that answers and notes what it was asked, until it is killed.
func TestHelperKilledCLI(t *testing.T) {
	dir := os.Getenv("ISLAND_TEST_KILLED_DIR")
	if dir == "" {
		return
	}
	_ = os.WriteFile(filepath.Join(dir, "pid.new"), []byte(strconv.Itoa(os.Getpid())), 0600)
	_ = os.Rename(filepath.Join(dir, "pid.new"), filepath.Join(dir, "pid"))
	for lines := bufio.NewScanner(os.Stdin); lines.Scan(); {
		var f struct {
			ID     int
			Method string
			Params struct {
				SessionID string
				Prompt    []struct{ Text string }
			}
		}
		if json.Unmarshal(lines.Bytes(), &f) != nil {
			os.Exit(1)
		}
		options := `"configOptions":[{"id":"m","category":"model","type":"select","currentValue":"gemini-4-hydrogen","options":[{"value":"gemini-4-hydrogen","name":"Gemini"}]},{"id":"thought_level","category":"thought_level","type":"select","currentValue":"medium","options":[{"value":"medium","name":"Medium"}]}]`
		var result string
		switch f.Method {
		case "initialize":
			result = `{"protocolVersion":1,"agentCapabilities":{"loadSession":true},"authMethods":[{"id":"oauth-personal"}]}`
		case "session/new":
			result = fmt.Sprintf(`{"sessionId":"s-%d",%s}`, os.Getpid(), options)
		case "session/load", "session/resume":
			result = fmt.Sprintf(`{"sessionId":%q,%s}`, f.Params.SessionID, options)
		case "session/prompt":
			asked, err := os.OpenFile(filepath.Join(dir, "prompts"), os.O_WRONLY|os.O_APPEND|os.O_CREATE, 0600)
			if err != nil {
				os.Exit(1)
			}
			fmt.Fprintln(asked, f.Params.Prompt[0].Text)
			asked.Close()
			time.Sleep(2 * time.Millisecond) // a kill can land with the prompt taken
			fmt.Printf(`{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":%q,"update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"đáp"}}}}`+"\n", f.Params.SessionID)
			result = `{"stopReason":"end_turn"}`
		default:
			os.Exit(1)
		}
		fmt.Printf(`{"jsonrpc":"2.0","id":%d,"result":%s}`+"\n", f.ID, result)
	}
	os.Exit(0)
}

// The real worker and a CLI process that is killed between two turns: the run
// ends by itself, the owner is told nothing and the next message is answered.
// newKilledRig is a broker whose runs are the real worker with the CLI of
// TestHelperKilledCLI, which notes its PID and its prompts in dir.
func newKilledRig(t *testing.T, dir string) (r *cliRig, started func() int) {
	t.Helper()
	t.Setenv("ISLAND_TEST_KILLED_DIR", dir)
	var mu sync.Mutex
	starts := 0
	r = newCLIRig(t, newScriptAgent(t), "", func(c *Config) {
		c.Start = func(ctx context.Context, _, _ string) (*Run, error) {
			mu.Lock()
			starts++
			mu.Unlock()
			pipe, child, err := linePair()
			if err != nil {
				return nil, err
			}
			done := make(chan struct{})
			context.AfterFunc(ctx, func() { shutLine(child) })
			go func() {
				defer close(done)
				defer child.Close()
				err := worker.Session(ctx, child, child, []string{os.Args[0], "-test.run=^TestHelperKilledCLI$"},
					worker.ModelState{}, worker.Budget{}, nil)
				if err != nil {
					fmt.Fprintln(child, "ISLAND_ACP session_failure="+worker.Failure(err))
				}
			}()
			return &Run{Pipe: pipe, Wait: func() error { <-done; return nil }}, nil
		}
	})
	return r, func() int {
		mu.Lock()
		defer mu.Unlock()
		return starts
	}
}

func TestAKilledIdleCLIIsNoticedAtOnce(t *testing.T) {
	dir := t.TempDir()
	r, started := newKilledRig(t, dir)
	chat := r.answer("một").Chat
	data, err := os.ReadFile(filepath.Join(dir, "pid"))
	if err != nil {
		t.Fatal(err)
	}
	pid, err := strconv.Atoi(string(data))
	if err != nil || pid <= 1 {
		t.Fatal(pid, err)
	}
	if err := syscall.Kill(pid, syscall.SIGKILL); err != nil {
		t.Fatal(err)
	}
	r.waitRun(runOff)
	if syscall.Kill(pid, 0) != syscall.ESRCH {
		t.Fatal("the CLI is left as a zombie")
	}
	if got := r.state_(); got.State != "idle" || got.Chat != chat {
		t.Fatalf("%+v", got)
	}
	r.noticeless("một", "đáp")
	r.answer("hai")
	r.noticeless("một", "đáp", "hai", "đáp")
	asked, err := os.ReadFile(filepath.Join(dir, "prompts"))
	if err != nil || string(asked) != "một\nhai\n" || started() != 2 {
		t.Fatalf("%q, %d starts, %v", asked, started(), err)
	}
}

// noticeless checks that the page holds these texts and nothing else.
func (r *cliRig) noticeless(texts ...string) {
	r.t.Helper()
	_, blocks, _ := r.read()
	var got []string
	for _, b := range blocks {
		got = append(got, b.Text)
	}
	if !slices.Equal(got, texts) {
		r.t.Fatalf("the page is %q, not %q", got, texts)
	}
}

func linePair() (pipe, child *os.File, err error) {
	pair, err := unix.Socketpair(unix.AF_UNIX, unix.SOCK_STREAM|unix.SOCK_CLOEXEC|unix.SOCK_NONBLOCK, 0)
	if err != nil {
		return nil, nil, err
	}
	return os.NewFile(uintptr(pair[0]), "ui"), os.NewFile(uintptr(pair[1]), "worker"), nil
}

func shutLine(f *os.File) {
	if raw, err := f.SyscallConn(); err == nil {
		_ = raw.Control(func(fd uintptr) { _ = unix.Shutdown(int(fd), unix.SHUT_RDWR) })
	}
}

// handRun is a worker the test speaks for. got is closed when the broker ends
// its line.
type handRun struct {
	t    *testing.T
	line *os.File
	got  chan workerMsg
	held atomic.Pointer[chan struct{}]
	slow atomic.Pointer[chan struct{}]
}

// linger makes the worker's process stay until the returned function is called:
// the run is not over before that.
func (r *handRun) linger() (exit func()) {
	left := make(chan struct{})
	r.slow.Store(&left)
	exit = sync.OnceFunc(func() { close(left) })
	r.t.Cleanup(exit)
	return exit
}

// stall makes the worker read no more until the returned function is called, or
// the run is ended. What is read already comes through.
func (r *handRun) stall() (goOn func()) {
	held := make(chan struct{})
	r.held.Store(&held)
	return sync.OnceFunc(func() { close(held) })
}

type handRig struct {
	*cliRig
	runs  chan *handRun
	mu2   sync.Mutex
	count int
	fail  map[int]error // what a start returns, by its number
}

func newHandRig(t *testing.T, change ...func(*Config)) *handRig {
	t.Helper()
	h := &handRig{runs: make(chan *handRun, 8), fail: map[int]error{}}
	h.cliRig = newCLIRig(t, newScriptAgent(t), "", append(change, func(c *Config) {
		c.Start = func(ctx context.Context, _, _ string) (*Run, error) {
			h.mu2.Lock()
			h.count++
			fail := h.fail[h.count]
			h.mu2.Unlock()
			if fail != nil {
				return nil, fail
			}
			pipe, child, err := linePair()
			if err != nil {
				return nil, err
			}
			// A long message does not fit: its write waits for the worker.
			if raw, err := pipe.SyscallConn(); err == nil {
				_ = raw.Control(func(fd uintptr) { _ = unix.SetsockoptInt(int(fd), unix.SOL_SOCKET, unix.SO_SNDBUF, 4096) })
			}
			run := &handRun{t: t, line: child, got: make(chan workerMsg, 16)}
			context.AfterFunc(ctx, func() { shutLine(child) })
			in := readerFunc(func(p []byte) (int, error) {
				if held := run.held.Load(); held != nil {
					select {
					case <-*held:
					case <-ctx.Done():
					}
				}
				return child.Read(p)
			})
			go func() {
				defer close(run.got)
				for dec := json.NewDecoder(in); ; {
					var m workerMsg
					if dec.Decode(&m) != nil {
						return
					}
					run.got <- m
				}
			}()
			h.runs <- run
			return &Run{Pipe: pipe, Wait: func() error {
				if left := run.slow.Load(); left != nil {
					<-*left
				}
				return child.Close()
			}}, nil
		}
	})...)
	return h
}

func (h *handRig) starts() int {
	h.mu2.Lock()
	defer h.mu2.Unlock()
	return h.count
}

// run is the next worker that was started.
func (h *handRig) run() *handRun {
	h.t.Helper()
	select {
	case r := <-h.runs:
		return r
	case <-time.After(5 * time.Second):
		h.t.Fatal("nothing was started: ", h.log())
		return nil
	}
}

func (r *handRun) say(kind, value string) {
	r.t.Helper()
	if err := json.NewEncoder(r.line).Encode(worker.Event{Kind: kind, Value: value}); err != nil {
		r.t.Fatal(kind, err)
	}
}

func (r *handRun) catalog() {
	r.t.Helper()
	catalog, err := worker.EncodeCatalog([]acp.Choice{{Value: "gemini-4-hydrogen", Name: "Gemini", Current: true}}, nil)
	if err != nil {
		r.t.Fatal(err)
	}
	r.say("catalog", catalog)
}

func (r *handRun) boot() {
	r.t.Helper()
	r.catalog()
	r.say("ready", "gemini-4-hydrogen")
}

// want is the next message of the broker.
func (r *handRun) want(kind, value string) workerMsg {
	r.t.Helper()
	select {
	case m, ok := <-r.got:
		have := m.Value
		if m.Kind == "send" {
			have = m.Text
		}
		if !ok || m.Kind != kind || have != value {
			r.t.Fatalf("got %q %q (open: %t), want %q %q", m.Kind, have, ok, kind, value)
		}
		return m
	case <-time.After(5 * time.Second):
		r.t.Fatalf("no %q %q", kind, value)
		return workerMsg{}
	}
}

func (r *handRun) opens(asked, session string) {
	r.t.Helper()
	r.want("open", asked)
	r.say("opened", session)
}

func (r *handRun) answers(text string) workerMsg {
	r.t.Helper()
	m := r.want("send", text)
	r.say("delta", "đáp "+text)
	r.say("done", "")
	return m
}

// ends says that the CLI ended, after which the broker ends the line.
func (r *handRun) ends() {
	r.t.Helper()
	r.say("cli-gone", "")
	r.over()
}

// over waits for the end of the line: nothing more may come on it.
func (r *handRun) over() {
	r.t.Helper()
	select {
	case m, ok := <-r.got:
		if ok {
			r.t.Fatalf("more came: %q %q", m.Kind, m.Text+m.Value)
		}
	case <-time.After(5 * time.Second):
		r.t.Fatal("the line stays open")
	}
}

func (r *handRun) quiet() {
	r.t.Helper()
	select {
	case m, ok := <-r.got:
		r.t.Fatalf("more came: %q %q (open: %t)", m.Kind, m.Text+m.Value, ok)
	case <-time.After(30 * time.Millisecond):
	}
}

// begun is a rig whose first run has answered "một" in the session s1.
func begun(t *testing.T) (*handRig, *handRun, string) {
	t.Helper()
	h := newHandRig(t)
	_, token := h.send("một")
	one := h.run()
	one.boot()
	one.opens("", "s1")
	one.answers("một")
	return h, one, h.sent(token).Chat
}

// stored is the conversation as it is on disk, as "text/status".
func (h *handRig) stored(chat string) (all []string) {
	h.t.Helper()
	_, messages, err := h.tr.hist.Read(chat)
	if err != nil {
		h.t.Fatal(err)
	}
	for _, m := range messages {
		all = append(all, m.Text+"/"+m.Status)
	}
	return all
}

// cutOff waits for the answer to "hai" to end as interrupted, unsent for good.
func (h *handRig) cutOff(chat, state, status string) {
	h.t.Helper()
	h.until("ended", func(c chatReply) bool { return c.State == state && c.Live == "" })
	if got := h.stored(chat); len(got) != 4 || got[2] != "hai/" || got[3] != "/"+status {
		h.t.Fatalf("%q", got)
	}
}

func (h *handRig) says(text string) bool {
	h.t.Helper()
	_, blocks, _ := h.read()
	return slices.ContainsFunc(blocks, func(b chatBlock) bool { return b.Text == text })
}

func TestAnIdleRunWhoseCLIEndedSaysNothing(t *testing.T) {
	h, one, chat := begun(t)
	one.ends()
	h.waitRun(runOff)
	if got := h.state_(); got.State != "idle" || got.Chat != chat || h.starts() != 1 {
		t.Fatalf("%+v, %d starts", got, h.starts())
	}
	h.noticeless("một", "đáp một")
	_, token := h.send("hai")
	two := h.run()
	two.boot()
	two.opens("s1", "s1")
	two.answers("hai")
	h.sent(token)
	h.noticeless("một", "đáp một", "hai", "đáp hai")
}

// The message was written to the worker, which had not given it to the CLI.
func TestAMessageTheCLINeverGotGoesToTheNextRunOnce(t *testing.T) {
	h, one, chat := begun(t)
	_, token := h.send("hai")
	one.want("send", "hai")
	one.ends()
	two := h.run()
	if got := h.state_(); got.State != "streaming" || got.Live != chat || got.Turn.State != "sent" || got.Used != 2 {
		t.Fatalf("while it waits: %+v", got)
	}
	two.boot()
	two.opens("s1", "s1")
	two.answers("hai")
	got := h.sent(token)
	two.quiet()
	if got.Used != 2 || h.starts() != 2 || !slices.Contains(h.log(), "session-failed=transport") {
		t.Fatalf("%+v, %d starts, %v", got, h.starts(), h.log())
	}
	h.noticeless("một", "đáp một", "hai", "đáp hai")
	if got := h.stored(chat); !slices.Equal(got, []string{"một/", "đáp một/done", "hai/", "đáp hai/done"}) {
		t.Fatalf("%q", got)
	}
}

// Its attachments go with it.
func TestTheNextRunGetsTheAttachmentsToo(t *testing.T) {
	h, one, _ := begun(t)
	h.attach(t.TempDir(), "a.txt", "nội dung")
	h.must("share-accept")
	body, err := json.Marshal(map[string]any{"Text": "hai", "Items": []string{h.state_().Items[0].ID},
		"Confirm": true, "Token": "with-file", "Chat": h.state_().Chat})
	if err != nil {
		t.Fatal(err)
	}
	h.must("turn:" + string(body))
	first := one.want("send", "hai")
	one.ends()
	two := h.run()
	two.boot()
	two.opens("s1", "s1")
	second := two.answers("hai")
	h.sent("with-file")
	if len(first.Items) != 1 || !reflect.DeepEqual(first.Items, second.Items) {
		t.Fatalf("%+v then %+v", first.Items, second.Items)
	}
}

// A session that never had a turn is not there to go on with.
func TestAFirstMessageTheCLINeverGotGetsANewSession(t *testing.T) {
	h := newHandRig(t)
	_, token := h.send("một")
	one := h.run()
	one.boot()
	one.opens("", "s1")
	one.want("send", "một")
	one.ends()
	two := h.run()
	two.boot()
	two.opens("", "s2")
	two.answers("một")
	chat := h.sent(token).Chat
	if got := h.stored(chat); !slices.Equal(got, []string{"một/", "đáp một/done"}) {
		t.Fatalf("%q", got)
	}
	// The conversation has the new one: the next message needs no "open".
	_, token = h.send("ba")
	two.answers("ba")
	h.sent(token)
}

func TestAnOpenTheCLINeverAnsweredIsAskedAgain(t *testing.T) {
	h := newHandRig(t)
	_, token := h.send("một")
	one := h.run()
	one.boot()
	one.want("open", "")
	one.ends()
	two := h.run()
	two.boot()
	two.opens("", "s2")
	two.answers("một")
	got := h.sent(token)
	if h.starts() != 2 || got.Used != 1 {
		t.Fatalf("%+v, %d starts", got, h.starts())
	}
	h.noticeless("một", "đáp một")
}

// The CLI ends before the broker has written the message.
func TestAMessageNotYetWrittenIsSentByTheNextRunOnce(t *testing.T) {
	for _, point := range []string{"opened", "recorded"} {
		t.Run(point, func(t *testing.T) {
			h, one, chat := begun(t)
			arrived, release := h.hold(point)
			_, token := h.send("hai")
			h.arrive(arrived)
			one.ends()
			release()
			two := h.run()
			two.boot()
			two.opens("s1", "s1")
			two.answers("hai")
			h.sent(token)
			two.quiet()
			h.noticeless("một", "đáp một", "hai", "đáp hai")
			if got := h.stored(chat); !slices.Equal(got, []string{"một/", "đáp một/done", "hai/", "đáp hai/done"}) {
				t.Fatalf("%q", got)
			}
		})
	}
}

// "cancel" holds for a message that waits, and for one that was cancelled
// before the CLI's end was read.
func TestAStoppedMessageIsNotSentAgain(t *testing.T) {
	t.Run("while it waits", func(t *testing.T) {
		h, one, chat := begun(t)
		h.send("hai")
		one.want("send", "hai")
		one.ends()
		two := h.run()
		h.must("cancel")
		h.cutOff(chat, "idle", "stopped")
		two.boot()
		two.quiet()
		_, token := h.send("ba")
		two.opens("s1", "s1")
		two.answers("ba")
		h.sent(token)
	})
	t.Run("before the end is read", func(t *testing.T) {
		h, one, chat := begun(t)
		h.send("hai")
		one.want("send", "hai")
		h.must("cancel")
		one.want("cancel", "")
		one.ends()
		h.cutOff(chat, "idle", "stopped")
		h.waitRun(runOff)
		if h.starts() != 1 {
			t.Fatal(h.starts(), "starts")
		}
	})
	t.Run("while its session is asked for", func(t *testing.T) {
		h := newHandRig(t)
		_, token := h.send("một")
		one := h.run()
		one.boot()
		one.want("open", "")
		h.must("cancel")
		one.ends()
		got := h.until("refused", func(c chatReply) bool { return c.Turn.Token == token && c.Turn.State == "refused" })
		h.waitRun(runOff)
		if got.Turn.Reason != "cancelled" || h.starts() != 1 {
			t.Fatalf("%+v, %d starts", got, h.starts())
		}
	})
}

// The three deaths that stop further starts end a waiting message too.
func TestThreeIdleEndsStopTheStarts(t *testing.T) {
	h, one, chat := begun(t)
	h.send("hai")
	one.want("send", "hai")
	one.ends()
	two := h.run()
	two.boot()
	two.opens("s1", "s1")
	two.want("send", "hai")
	two.ends()
	h.cutOff(chat, "idle", "interrupted")
	h.send("ba")
	three := h.run()
	three.boot()
	three.opens("s1", "s1")
	three.want("send", "ba")
	three.ends()
	h.until("stopped", func(c chatReply) bool { return c.State == "stopped" && c.Live == "" })
	if got := h.stored(chat); len(got) != 6 || got[5] != "/interrupted" || h.starts() != 3 || !slices.Contains(h.log(), "stopped") {
		t.Fatalf("%q, %d starts, %v", got, h.starts(), h.log())
	}
}

// A new session may have another catalogue, which does not stop the turn.
func TestANewCatalogueWhileAMessageWaits(t *testing.T) {
	h, one, _ := begun(t)
	_, token := h.send("hai")
	one.want("send", "hai")
	one.ends()
	two := h.run()
	two.boot()
	two.want("open", "s1")
	two.catalog()
	two.say("opened", "s1")
	two.answers("hai")
	h.sent(token)
	h.noticeless("một", "đáp một", "hai", "đáp hai")
}

// "cancel" while the next run opens the session: it is ended by the answer.
func TestStoppedWhileTheNextRunOpensTheSession(t *testing.T) {
	h, one, chat := begun(t)
	h.send("hai")
	one.want("send", "hai")
	one.ends()
	two := h.run()
	two.boot()
	two.want("open", "s1")
	h.must("cancel")
	two.say("opened", "s1")
	h.cutOff(chat, "ready", "stopped")
	two.quiet()
	_, token := h.send("ba")
	two.answers("ba")
	h.sent(token)
}

// Where the next run cannot take it, the message is shown as interrupted.
func TestAWaitingMessageTheNextRunCannotTake(t *testing.T) {
	cases := map[string]struct {
		state string
		next  func(h *handRig)
	}{
		"it does not start": {"idle", func(*handRig) {}},
		"the session is gone": {"ready", func(h *handRig) {
			two := h.run()
			two.boot()
			two.want("open", "s1")
			two.say("open-failed", "gone")
		}},
		"the sign-in is gone": {"idle", func(h *handRig) {
			two := h.run()
			two.boot()
			two.want("open", "s1")
			two.say("open-failed", "sign-in")
		}},
		"the connection breaks": {"idle", func(h *handRig) {
			two := h.run()
			two.boot()
			two.want("open", "s1")
			two.say("interrupted", "eof")
		}},
		"the session has no usable model": {"choose", func(h *handRig) {
			two := h.run()
			two.boot()
			two.want("open", "s1")
			two.catalog()
			two.say("choose", "failed")
			two.say("opened", "s1")
			h.waitRun(runOn)
			h.until("ended", func(c chatReply) bool { return c.Live == "" })
			two.quiet()
		}},
		"a model has to be chosen": {"choose", func(h *handRig) {
			two := h.run()
			two.catalog()
			two.say("choose", "missing")
			two.quiet()
		}},
	}
	for name, c := range cases {
		t.Run(name, func(t *testing.T) {
			h, one, chat := begun(t)
			if name == "it does not start" {
				h.mu2.Lock()
				h.fail[2] = errors.New("no agy")
				h.mu2.Unlock()
			}
			h.send("hai")
			one.want("send", "hai")
			one.ends()
			c.next(h)
			h.cutOff(chat, c.state, "interrupted")
			if h.starts() != 2 || !h.says(lostNotice) {
				t.Fatal(h.starts(), h.log())
			}
		})
	}
}

// What was to write for a run the turn has left writes nothing, though a later
// run has the turn by then.
func TestALateWriterOfADeadRunWritesNothing(t *testing.T) {
	h, one, _ := begun(t)
	_, token := h.send("hai")
	one.want("send", "hai")
	one.ends()
	two := h.run()
	two.boot()
	two.opens("s1", "s1")
	two.want("send", "hai")
	h.tr.mu.Lock()
	lt := h.tr.live
	h.tr.mu.Unlock()
	h.tr.sendAgain(&openStep{live: lt, run: 1}) // the writer of the first run, come late
	two.quiet()
	two.say("delta", "đáp hai")
	two.say("done", "")
	h.sent(token)
}

// The next run dies while its writer waits for the history: nothing is written,
// and the turn has had its one move.
func TestARunThatDiesBeforeItsWriterHasTheHistory(t *testing.T) {
	h, one, chat := begun(t)
	h.send("hai")
	one.want("send", "hai")
	one.ends()
	two := h.run()
	two.boot()
	two.want("open", "s1")
	h.tr.histMu.Lock() // which the writer needs first
	two.say("opened", "s1")
	time.Sleep(20 * time.Millisecond)
	two.say("cli-gone", "")
	time.Sleep(20 * time.Millisecond)
	h.tr.histMu.Unlock()
	two.over()
	h.cutOff(chat, "idle", "interrupted")
	if h.starts() != 2 {
		t.Fatal(h.starts(), h.log())
	}
}

// long attaches a file that makes the next message longer than the line takes at
// once, and returns how to send it.
func (h *handRig) long() (send func() (token string)) {
	h.t.Helper()
	h.attach(h.t.TempDir(), "dai.txt", strings.Repeat("a", 64<<10))
	h.must("share-accept")
	now := h.state_()
	body, err := json.Marshal(map[string]any{"Text": "hai", "Items": []string{now.Items[0].ID},
		"Confirm": true, "Token": "long", "Chat": now.Chat})
	if err != nil {
		h.t.Fatal(err)
	}
	return func() string {
		h.must("turn:" + string(body))
		return "long"
	}
}

// writing waits until the live turn is being written.
func (h *handRig) writing() {
	h.t.Helper()
	for deadline := time.Now().Add(5 * time.Second); ; time.Sleep(time.Millisecond) {
		h.tr.mu.Lock()
		writing := h.tr.live != nil && h.tr.live.writing
		h.tr.mu.Unlock()
		if writing {
			return
		}
		if time.Now().After(deadline) {
			h.t.Fatal("nothing is being written")
		}
	}
}

// Half of a long message was written when the CLI ended. The write that then
// fails is of the dead run and leaves the next one alone.
func TestALateWriteFailureOfADeadRunSparesTheNextOne(t *testing.T) {
	h, one, _ := begun(t)
	send := h.long()
	arrived, release := h.hold("unsent")
	one.stall()
	token := send()
	h.writing()
	one.say("cli-gone", "")
	h.arrive(arrived)
	two := h.run()
	two.boot()
	two.opens("s1", "s1")
	got := two.want("send", "hai")
	release()
	time.Sleep(20 * time.Millisecond)
	two.say("delta", "đáp hai")
	two.say("done", "")
	h.sent(token)
	two.quiet()
	if len(got.Items) != 1 || len(got.Items[0].Data) != 64<<10 || h.starts() != 2 || h.says(unsentNotice) {
		t.Fatal(len(got.Items), h.starts(), h.log())
	}
}

// The CLI's end is read just as the turn is recorded, before the view has it:
// the write that fails leaves the turn waiting for the next run.
func TestAWriteFailureOfATurnParkedUnpublished(t *testing.T) {
	h, one, chat := begun(t)
	send := h.long()
	recorded, record := h.hold("recorded")
	gone, park := h.hold("gone")
	one.stall()
	token := send()
	h.arrive(recorded)
	one.say("cli-gone", "")
	h.arrive(gone)
	record()
	h.writing()
	park()
	two := h.run()
	two.boot()
	two.opens("s1", "s1")
	two.answers("hai")
	h.sent(token)
	two.quiet()
	if got := h.stored(chat); len(got) != 4 || got[3] != "đáp hai/done" || h.starts() != 2 || h.says(unsentNotice) {
		t.Fatalf("%q, %d starts, %v", got, h.starts(), h.log())
	}
}

// The writer of a dead run returns while the next one is being written to: the
// turn is still being written.
func TestALateWriterLeavesTheNewWriteAlone(t *testing.T) {
	h, one, _ := begun(t)
	send := h.long()
	arrived, release := h.hold("wrote")
	token := send()
	h.arrive(arrived)
	one.want("send", "hai")
	one.ends()
	two := h.run()
	two.boot()
	two.want("open", "s1")
	goOn := two.stall()
	two.say("opened", "s1")
	h.writing()
	release()
	time.Sleep(20 * time.Millisecond)
	h.tr.mu.Lock()
	writing := h.tr.live.writing
	h.tr.mu.Unlock()
	if !writing {
		t.Fatal("the old writer says the new write is over")
	}
	goOn()
	two.answers("hai")
	h.sent(token)
}

// A request for a session that was to go to a run which has died does not go to
// the next one as well.
func TestALateRequestForASessionIsNotSentTwice(t *testing.T) {
	h, one, _ := begun(t)
	h.must("chat-new")
	arrived, release := h.hold("ask")
	req, token := h.turnRequest("hai", "", nil)
	replied := h.background(req)
	h.arrive(arrived)
	one.ends()
	two := h.run()
	two.boot()
	two.want("open", "")
	release()
	<-replied
	two.quiet()
	two.say("opened", "s2")
	two.answers("hai")
	h.sent(token)
}

// A message goes to another run once. Each run here takes so long to die that
// "three deaths in a minute" never stops the starts.
func TestAWaitingMessageMovesOnce(t *testing.T) {
	slow := func(h *handRig, r *handRun) {
		h.t.Helper()
		h.advance(31 * time.Second)
		r.ends()
	}
	// The turn is on disk: it ends as interrupted.
	for _, at := range []string{"after the write", "while the session opens"} {
		t.Run(at, func(t *testing.T) {
			h, one, chat := begun(t)
			h.send("hai")
			one.want("send", "hai")
			slow(h, one)
			two := h.run()
			two.boot()
			if at == "after the write" {
				two.opens("s1", "s1")
				two.want("send", "hai")
			} else {
				two.want("open", "s1")
			}
			slow(h, two)
			h.waitRun(runOff)
			h.cutOff(chat, "idle", "interrupted")
			if h.starts() != 2 || !h.says(lostNotice) {
				t.Fatal(h.starts(), h.log())
			}
		})
	}
	// It was never recorded: it is refused and stays in the composer.
	t.Run("the first message of a conversation", func(t *testing.T) {
		h := newHandRig(t)
		_, token := h.send("một")
		one := h.run()
		one.boot()
		one.want("open", "")
		slow(h, one)
		two := h.run()
		two.boot()
		two.want("open", "")
		slow(h, two)
		got := h.until("refused", func(c chatReply) bool { return c.Turn.Token == token && c.Turn.State == "refused" })
		h.waitRun(runOff)
		if got.Turn.Reason != "worker" || got.State != "idle" || h.starts() != 2 || !h.says(resendNotice) {
			t.Fatalf("%+v, %d starts", got, h.starts())
		}
	})
	// Its one move was for the session: the message is not moved again.
	t.Run("asked for, then written", func(t *testing.T) {
		h := newHandRig(t)
		h.send("một")
		one := h.run()
		one.boot()
		one.want("open", "")
		slow(h, one)
		two := h.run()
		two.boot()
		two.opens("", "s2")
		two.want("send", "một")
		slow(h, two)
		h.waitRun(runOff)
		h.until("ended", func(c chatReply) bool { return c.State == "idle" && c.Live == "" })
		if h.starts() != 2 || !h.says(lostNotice) {
			t.Fatal(h.starts(), h.log())
		}
	})
	// So does a choice of model that waits for its session.
	t.Run("a model change", func(t *testing.T) {
		h, one, _ := begun(t)
		slow(h, one)
		h.waitRun(runOff)
		h.must("model:gemini-4-hydrogen")
		for range 2 {
			next := h.run()
			next.boot()
			next.want("open", "s1")
			slow(h, next)
		}
		h.waitRun(runOff)
		if got := h.state_(); got.State != "idle" || h.starts() != 3 || !h.says(modelLostNotice) {
			t.Fatalf("%+v, %d starts", got, h.starts())
		}
	})
}

// A session made for a message that no CLI ever got has had no turn, and the CLI
// may not know it later: the conversation must not be bound to it.
func TestASessionThatNeverHadATurnIsNotKept(t *testing.T) {
	// first opens a new conversation whose message is written and not got.
	first := func(t *testing.T) (*handRig, *handRun) {
		h := newHandRig(t)
		h.send("một")
		one := h.run()
		one.boot()
		one.opens("", "s1")
		one.want("send", "một")
		return h, one
	}
	// next sends once more and wants a new session asked for.
	next := func(h *handRig, r *handRun) {
		h.t.Helper()
		_, token := h.send("hai")
		if r == nil {
			r = h.run()
			r.boot()
		}
		r.opens("", "s9")
		r.answers("hai")
		h.sent(token)
	}
	t.Run("the next run dies too", func(t *testing.T) {
		h, one := first(t)
		one.ends()
		two := h.run()
		two.boot()
		two.opens("", "s2")
		two.want("send", "một")
		two.ends()
		h.waitRun(runOff)
		h.until("over", func(c chatReply) bool { return c.State == "idle" && c.Live == "" })
		next(h, nil)
	})
	t.Run("stopped while it waits", func(t *testing.T) {
		h, one := first(t)
		one.ends()
		two := h.run()
		h.must("cancel")
		h.until("over", func(c chatReply) bool { return c.Live == "" })
		two.boot()
		next(h, two)
	})
	t.Run("the next run does not start", func(t *testing.T) {
		h, one := first(t)
		h.mu2.Lock()
		h.fail[2] = errors.New("no unit")
		h.mu2.Unlock()
		one.ends()
		h.until("over", func(c chatReply) bool { return c.Live == "" })
		h.waitRun(runOff)
		next(h, nil)
	})
	t.Run("the write fails", func(t *testing.T) {
		h := newHandRig(t)
		send := h.long()
		send()
		one := h.run()
		one.boot()
		one.want("open", "")
		one.stall()
		one.say("opened", "s1")
		h.writing()
		one.line.Close()
		h.until("refused", func(c chatReply) bool { return c.Turn.State == "refused" })
		h.waitRun(runOff)
		next(h, nil)
	})
}

func onADesktop(c *Config) { c.Desktop = &Desktop{Forget: func() error { return nil }} }

// Disconnected while a message waits for the next run: it ends, nothing is left
// that would refuse the next message, and no run gets it.
func TestDisconnectedWhileAMessageWaits(t *testing.T) {
	for _, at := range []string{"as it parks", "while the next run starts", "while the session opens"} {
		t.Run(at, func(t *testing.T) {
			h := newHandRig(t, onADesktop)
			h.send("một")
			one := h.run()
			one.boot()
			one.opens("", "s1")
			one.answers("một")
			chat := h.until("begun", func(c chatReply) bool { return c.State == "ready" && c.Chat != "" }).Chat
			var two *handRun
			if at == "as it parks" {
				recorded, record := h.hold("recorded")
				parked, fetch := h.hold("parked")
				req, _ := h.turnRequest("hai", chat, nil)
				replied := h.background(req)
				h.arrive(recorded)
				one.say("cli-gone", "")
				h.waitRun(runOff)
				record()
				h.arrive(parked)
				h.must("logout")
				fetch()
				<-replied
			} else {
				h.send("hai")
				one.want("send", "hai")
				one.ends()
				two = h.run()
				if at == "while the session opens" {
					two.boot()
					two.want("open", "s1")
				}
				h.must("logout")
				two.over()
			}
			h.waitRun(runOff)
			h.until("off", func(c chatReply) bool { return c.State == stateOff && c.Live == "" })
			if got := h.stored(chat); len(got) != 4 || got[3] != "/interrupted" { // as any running answer
				t.Fatalf("%q", got)
			}
			h.must("connect")
			h.must("chat-new")
			h.send("ba")
			next := h.run()
			next.boot()
			next.opens("", "s3")
			next.answers("ba")
			h.until("answered", func(c chatReply) bool { return c.State == "ready" && c.Turn.State != "opening" && c.Live == "" })
		})
	}
}

// "Stop" that comes just before the second write keeps it from being written.
func TestStoppedJustBeforeTheSecondWrite(t *testing.T) {
	h, one, chat := begun(t)
	h.send("hai")
	one.want("send", "hai")
	one.ends()
	two := h.run()
	two.boot()
	two.want("open", "s1")
	h.tr.histMu.Lock() // which the writer needs first
	two.say("opened", "s1")
	time.Sleep(20 * time.Millisecond)
	h.must("cancel")
	h.tr.histMu.Unlock()
	two.quiet()
	h.cutOff(chat, "ready", "stopped")
}

// While a message waits for the next run its conversation is a live one: it is
// not deleted, and a sign-out ends it.
func TestAWaitingMessageIsStillLive(t *testing.T) {
	// waiting leaves "hai" waiting while the next run starts.
	waiting := func(t *testing.T) (*handRig, *handRun, string) {
		h, one, chat := begun(t)
		h.send("hai")
		one.want("send", "hai")
		one.ends()
		return h, h.run(), chat
	}
	t.Run("delete", func(t *testing.T) {
		h, two, chat := waiting(t)
		_, name, err := h.callErr(fmt.Sprintf(`chat-delete:{"IDs":[%q],"Run":%q}`, chat, h.state_().Run))
		if err == nil && name == "" {
			t.Fatal("a waiting message's conversation was deleted")
		}
		two.boot()
		two.opens("s1", "s1")
		two.answers("hai")
	})
	// after ends the helper's life and reads the conversation as the next one
	// finds it.
	after := func(t *testing.T, h *handRig, two *handRun, chat string, end func()) {
		end()
		two.over()
		select {
		case code := <-h.code:
			h.code <- code
		case <-time.After(5 * time.Second):
			t.Fatal("the helper does not end")
		}
		again := newCLIRig(t, newScriptAgent(t), h.cliRig.state)
		again.state_()
		_, messages, err := again.tr.hist.Read(chat)
		if err != nil || len(messages) != 4 || messages[3].Status != "interrupted" || h.starts() != 2 {
			t.Fatal(messages, err, h.starts())
		}
	}
	t.Run("sign-out", func(t *testing.T) {
		h, two, _ := waiting(t)
		got := h.must("logout")
		two.over()
		select {
		case code := <-h.code:
			h.code <- code
		case <-time.After(5 * time.Second):
			t.Fatal("the helper does not end")
		}
		h.tr.mu.Lock()
		live := h.tr.live
		h.tr.mu.Unlock()
		// The profile is locked now, so the disk cannot be read back.
		if got.State != "closed" || live != nil || h.says(signOutUnfinishedNotice) || h.starts() != 2 {
			t.Fatalf("%+v, %d starts", got, h.starts())
		}
	})
	t.Run("the helper ends", func(t *testing.T) {
		h, two, chat := waiting(t)
		after(t, h, two, chat, h.quit)
	})
}

// The next run may open before whoever recorded the turn has put it on the page:
// it is shown then, and answered, not cut off.
func TestTheNextRunWritesATurnNotYetOnThePage(t *testing.T) {
	// finish lets the next run answer and then the late one go on.
	finish := func(h *handRig, chat, token, shown string, release func()) {
		h.t.Helper()
		two := h.run()
		two.boot()
		two.opens("s1", "s1")
		two.answers("hai")
		release()
		h.sent(token)
		two.quiet()
		if got := h.stored(chat); len(got) != 4 || got[3] != "đáp hai/done" || h.starts() != 2 || h.says(unsentNotice) {
			h.t.Fatalf("%q, %d starts, %v", got, h.starts(), h.log())
		}
		h.noticeless("một", "đáp một", shown, "đáp hai")
	}
	// Its first write failed, and that writer is late.
	t.Run("parked as it is written", func(t *testing.T) {
		h, one, chat := begun(t)
		send := h.long()
		recorded, record := h.hold("recorded")
		gone, park := h.hold("gone")
		unsent, release := h.hold("unsent")
		one.stall()
		token := send()
		h.arrive(recorded)
		one.say("cli-gone", "")
		h.arrive(gone)
		record()
		h.writing()
		park()
		h.arrive(unsent)
		finish(h, chat, token, "hai\n📎 dai.txt", release)
	})
	// The CLI ended while the turn was recorded.
	t.Run("parked as it is recorded", func(t *testing.T) {
		h, one, chat := begun(t)
		recorded, record := h.hold("recorded")
		parked, release := h.hold("parked")
		req, token := h.turnRequest("hai", chat, nil)
		replied := h.background(req)
		h.arrive(recorded)
		exit := one.linger()
		one.say("cli-gone", "")
		one.over()
		record()
		h.arrive(parked)
		exit() // reaped only now: the next run starts before the turn is shown
		finish(h, chat, token, "hai", release)
		<-replied
	})
}

// The next run fails to start before whoever recorded the turn, or wrote it in
// vain, has put it on the page: the question is shown all the same.
func TestATurnCutBeforeItIsOnThePageIsShown(t *testing.T) {
	// check wants the question on the page, sent and cut off.
	check := func(h *handRig, chat, shown string) {
		h.t.Helper()
		h.waitRun(runOff)
		if got := h.stored(chat); len(got) != 4 || got[2] != "hai/" || got[3] != "/interrupted" {
			h.t.Fatalf("%q", got)
		}
		got := h.state_()
		if got.Turn.State != turnSent || len(got.Items) != 0 || got.State != "idle" || got.Live != "" || h.starts() != 2 || !h.says(shown) || !h.says(lostNotice) {
			h.t.Fatalf("%+v, %d starts, %v", got, h.starts(), h.log())
		}
	}
	noStart := func(h *handRig) {
		h.mu2.Lock()
		h.fail[2] = errors.New("no agy")
		h.mu2.Unlock()
	}
	// over waits for the end of the turn without a reply, which would hide
	// that the page was never told.
	over := func(h *handRig) {
		h.t.Helper()
		for deadline := time.Now().Add(5 * time.Second); ; time.Sleep(time.Millisecond) {
			h.tr.mu.Lock()
			live := h.tr.live != nil
			h.tr.mu.Unlock()
			if !live && h.starts() == 2 {
				return
			}
			if time.Now().After(deadline) {
				h.t.Fatal("the turn does not end: ", h.log())
			}
		}
	}
	t.Run("its write failed", func(t *testing.T) {
		h, one, chat := begun(t)
		noStart(h)
		send := h.long()
		recorded, record := h.hold("recorded")
		gone, park := h.hold("gone")
		unsent, release := h.hold("unsent")
		one.stall()
		send()
		h.arrive(recorded)
		one.say("cli-gone", "")
		h.arrive(gone)
		record()
		h.writing()
		park()
		h.arrive(unsent)
		over(h)
		check(h, chat, "hai\n📎 dai.txt")
		release()
	})
	t.Run("it is being recorded", func(t *testing.T) {
		h, one, chat := begun(t)
		noStart(h)
		recorded, record := h.hold("recorded")
		parked, release := h.hold("parked")
		req, _ := h.turnRequest("hai", chat, nil)
		replied := h.background(req)
		h.arrive(recorded)
		exit := one.linger()
		one.say("cli-gone", "")
		one.over()
		record()
		h.arrive(parked)
		exit()
		over(h)
		release()
		<-replied
		check(h, chat, "hai")
	})
}

// "Stop" while the message waits: it is shown as stopped, however the wait ends.
func TestAStoppedWaitingMessageStaysStopped(t *testing.T) {
	check := func(h *handRig, chat string) {
		h.t.Helper()
		h.cutOff(chat, "idle", "stopped")
		h.waitRun(runOff)
		if !h.says("[Đã dừng.]") || h.says(lostNotice) || h.says(resendNotice) {
			h.t.Fatal(h.log())
		}
	}
	// asked leaves "hai" waiting for the session the next run was asked for.
	asked := func(t *testing.T) (*handRig, *handRun, string) {
		h, one, chat := begun(t)
		h.send("hai")
		one.want("send", "hai")
		one.ends()
		two := h.run()
		two.boot()
		two.want("open", "s1")
		h.must("cancel")
		return h, two, chat
	}
	t.Run("the worker dies", func(t *testing.T) {
		h, two, chat := asked(t)
		two.line.Close()
		check(h, chat)
	})
	t.Run("the connection breaks", func(t *testing.T) {
		h, two, chat := asked(t)
		two.say("interrupted", "eof")
		check(h, chat)
	})
	for _, failStart := range []bool{true, false} {
		t.Run(fmt.Sprintf("start failure=%t", failStart), func(t *testing.T) {
			h, one, chat := begun(t)
			h.send("hai")
			one.want("send", "hai")
			exit := one.linger()
			one.ends()
			if failStart {
				h.mu2.Lock()
				h.fail[2] = errors.New("no agy")
				h.mu2.Unlock()
			} else {
				exit()
				two := h.run()
				exit = func() { two.line.Close() }
			}
			arrived, release := h.hold("stop-waiting")
			replied := h.background("cancel")
			h.arrive(arrived)
			exit()
			h.waitRun(runOff)
			h.until("over", func(c chatReply) bool { return c.Live == "" })
			release()
			<-replied
			check(h, chat)
			if h.starts() != 2 {
				t.Fatal(h.starts())
			}
		})
	}
}

// A new session whose only message no CLI got, and which the disk does not let
// go of, stays with its conversation: the worker does not give it out as new.
func TestASessionThatCannotBeDroppedIsSpent(t *testing.T) {
	h := newHandRig(t)
	h.send("một")
	one := h.run()
	one.boot()
	one.opens("", "s1")
	one.want("send", "một")
	one.ends()
	two := h.run()
	two.boot()
	two.want("open", "")
	saving, resume := make(chan struct{}), make(chan struct{})
	release := sync.OnceFunc(func() { close(resume) })
	defer release()
	h.tr.histMu.Lock()
	h.tr.mu.Lock()
	h.tr.hist = &sessionStore{histStore: h.tr.hist, set: func(_ string, v history.Session, write func() error) error {
		if v.ACP == "" {
			return errors.New("disk")
		}
		close(saving)
		<-resume
		return write()
	}}
	h.tr.mu.Unlock()
	h.tr.histMu.Unlock()
	two.say("opened", "s2")
	h.arrive(saving)
	h.must("cancel")
	release()
	h.until("over", func(c chatReply) bool { return c.Live == "" })
	two.quiet()
	h.must("chat-new")
	h.send("hai")
	if m := two.want("open", ""); m.Spent != "s2" {
		t.Fatalf("spent %q", m.Spent)
	}
}

// EOF after the prompt is a death even though the message cannot move.
func TestThreeDeathsDuringAnswersStopStarts(t *testing.T) {
	b := New(nil, Config{ReleaseAfter: ReleaseAfter})
	for n := 1; n <= 3; n++ {
		b.sup.run, b.sup.state, b.sup.ready = n, runOn, true
		b.cancel = func() {}
		b.view.State = "streaming"
		b.live = &liveTurn{run: n, started: time.Now(), send: worker.Message{Kind: "send", Text: "hỏi"}}
		if !b.event(worker.Event{Kind: "interrupted", Value: "eof"}) || b.opening != nil || b.live != nil {
			t.Fatal("a possibly delivered prompt was kept")
		}
		b.settle("transport", nil)
		if b.sup.stopped != (n == 3) {
			t.Fatalf("after %d ends: %s, %d deaths", n, b.view.State, len(b.sup.deaths))
		}
	}
}

// Defensive guard: the worker cannot report cli-gone after a delta of this turn.
func TestGoneAfterADeltaCannotMoveTheTurn(t *testing.T) {
	b := New(nil, Config{ReleaseAfter: ReleaseAfter})
	b.sup.run, b.sup.state, b.sup.ready = 1, runOn, true
	b.cancel = func() {}
	b.view.State = "streaming"
	b.live = &liveTurn{run: 1, started: time.Now(), send: worker.Message{Kind: "send", Text: "hỏi"}}
	if !b.event(worker.Event{Kind: "delta", Value: "đáp"}) {
		t.Fatal("delta")
	}
	b.event(worker.Event{Kind: "cli-gone"})
	if b.opening != nil {
		t.Fatal("a turn with an answer was parked for another run")
	}
	b.settle("transport", nil)
	if b.live != nil || b.view.State != "idle" || b.panel.blocks[len(b.panel.blocks)-1].Text != lostNotice {
		t.Fatal(b.view.State, b.panel.blocks)
	}
}

// A failed rollback must leave the page naming the same session as the disk.
func TestStoppedRetryKeepsTheSessionOnDisk(t *testing.T) {
	b := New(nil, Config{ReleaseAfter: ReleaseAfter, StateDir: t.TempDir()})
	b.openHistory(t.TempDir(), time.Now)
	defer b.closeHistory()
	chat, id, err := b.hist.BeginTurn("", "gemini-4-hydrogen", "", "hỏi", nil)
	if err != nil {
		t.Fatal(err)
	}
	b.chat, b.session = chat, history.Session{Worker: b.worker, ACP: "s1"}
	if err := b.hist.SetSession(chat, b.session); err != nil {
		t.Fatal(err)
	}
	b.sup.run, b.sup.state, b.sup.ready = 2, runOn, true
	b.view.State = "streaming"
	b.live = &liveTurn{chat: chat, msg: id, started: time.Now(), moved: true, send: worker.Message{Kind: "send", Text: "hỏi"}}
	o := &openStep{live: b.live, chat: chat, run: 2}
	b.opening = o
	b.hist = &sessionStore{histStore: b.hist, set: func(_ string, v history.Session, write func() error) error {
		if v.ACP == "" {
			return errors.New("disk")
		}
		if v.ACP != "s2" || b.live.run != 0 || b.opening != o {
			t.Fatal("premature send")
		}
		b.handleCancel()
		return write()
	}}
	b.openedLocked("s2")
	b.sendAgain(o)
	s, err := b.hist.Session(chat)
	if err != nil || s.ACP != "s2" || b.session != s || b.spent != "s2" || b.live != nil || b.opening != nil {
		t.Fatalf("page %q, disk %q, spent %q: %v", b.session.ACP, s.ACP, b.spent, err)
	}
	_, messages, err := b.hist.Read(chat)
	if err != nil || len(messages) != 2 || messages[1].Status != "stopped" {
		t.Fatal(messages, err)
	}
}

// The CLI answers setup, then reads the prompt and cancel without replying.
func ignoredStop(t *testing.T) worker.Event {
	t.Helper()
	const setup = `{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1}}
{"jsonrpc":"2.0","id":2,"result":{"sessionId":"s","configOptions":[{"id":"m","category":"model","type":"select","currentValue":"gemini-4-hydrogen-medium","options":[{"value":"gemini-4-hydrogen-medium"}]}]}}
`
	commands, send := io.Pipe()
	defer send.Close()
	fromCLI, cli := io.Pipe()
	defer cli.Close()
	var events bytes.Buffer
	var state worker.ModelState
	go worker.Dialog(t.Context(), commands, &events, worker.Budget{}, &state, func(ctx context.Context, take func(worker.Prompter) error) error {
		toCLI, requests := io.Pipe()
		go io.Copy(io.Discard, toCLI)
		c := acp.New(fromCLI, requests)
		defer c.Close()
		return worker.Connect(ctx, c, io.Discard, &state, take)
	})
	if _, err := io.WriteString(cli, setup); err != nil {
		t.Fatal(err)
	}
	enc := json.NewEncoder(send)
	for _, m := range []worker.Message{{Kind: "send", Text: "hỏi"}, {Kind: "cancel"}} {
		if err := enc.Encode(m); err != nil {
			t.Fatal(err)
		}
		synctest.Wait()
	}
	time.Sleep(6 * time.Second)
	synctest.Wait()
	var e worker.Event
	if err := json.Unmarshal(events.Bytes(), &e); err != nil || e.Kind != "interrupted" {
		t.Fatal(events.String(), err)
	}
	return e
}

func TestThreeIgnoredStopsDoNotLockTheTab(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		b := New(nil, Config{ReleaseAfter: ReleaseAfter})
		for n := 1; n <= 3; n++ {
			b.sup.run, b.sup.state, b.sup.ready = n, runOn, true
			b.cancel = func() {}
			b.view.State = "streaming"
			b.live = &liveTurn{run: n, started: time.Now(), stopped: true}
			if !b.event(ignoredStop(t)) {
				t.Fatal("interruption rejected")
			}
			b.settle("transport", nil)
		}
		if b.sup.stopped || len(b.sup.deaths) != 0 || b.view.State != "idle" {
			t.Fatalf("after three Stops: %s, %d deaths", b.view.State, len(b.sup.deaths))
		}
	})
}

func TestEOFWhileOpeningCountsOnce(t *testing.T) {
	b := New(nil, Config{ReleaseAfter: ReleaseAfter})
	b.sup.run, b.sup.state, b.sup.ready = 1, runOn, true
	b.cancel = func() {}
	b.view.State = "connecting"
	b.pending = &pendingTurn{run: 1, token: "one"}
	b.opening = &openStep{run: 1, turn: b.pending}
	if !b.event(worker.Event{Kind: "interrupted", Value: "eof"}) {
		t.Fatal("interruption rejected")
	}
	b.settle("transport", nil)
	if len(b.sup.deaths) != 1 || b.opening != nil || b.pending != nil {
		t.Fatalf("after opening: %d deaths, turn %v", len(b.sup.deaths), b.turn)
	}
}

// Disconnect takes the wait away while the new session is being saved.
// Settle owns the interrupted answer.
func TestDisconnectDuringRetrySetSession(t *testing.T) {
	b := New(nil, Config{ReleaseAfter: ReleaseAfter, StateDir: t.TempDir(), Desktop: &Desktop{}})
	b.openHistory(t.TempDir(), time.Now)
	defer b.closeHistory()
	chat, id, err := b.hist.BeginTurn("", "gemini-4-hydrogen", "", "hỏi", nil)
	if err != nil {
		t.Fatal(err)
	}
	pipe, err := os.CreateTemp(t.TempDir(), "worker")
	if err != nil {
		t.Fatal(err)
	}
	defer pipe.Close()
	b.pipe, b.pipeRun = pipe, 2
	b.sup.run, b.sup.state, b.sup.ready = 2, runOn, true
	b.chat, b.view.State = chat, "streaming"
	lt := &liveTurn{chat: chat, msg: id, started: time.Now(), moved: true, send: worker.Message{Kind: "send", Text: "hỏi"}}
	o := &openStep{live: lt, chat: chat, run: 2}
	b.live, b.opening = lt, o
	b.openedLocked("s2")
	ending, disconnected := make(chan struct{}), make(chan struct{})
	b.cancel = func() { close(ending) }
	b.sup.done.Add(1)
	b.hist = &sessionStore{histStore: b.hist, set: func(_ string, v history.Session, write func() error) error {
		if v.ACP == "s2" {
			go func() {
				defer close(disconnected)
				if _, err := b.disconnect(); err != nil {
					t.Error(err)
				}
			}()
			<-ending
		}
		return write()
	}}
	b.sendAgain(o)
	b.settle("transport", nil)
	b.sup.done.Done()
	<-disconnected
	if stat, err := pipe.Stat(); err != nil || stat.Size() != 0 || lt.run != 0 {
		t.Fatalf("retry after disconnect: %v, %v, run %d", stat, err, lt.run)
	}
	_, messages, err := b.hist.Read(chat)
	if err != nil || len(messages) != 2 || messages[1].Status != "interrupted" || b.live != nil || b.opening != nil {
		t.Fatal(messages, err)
	}
}
