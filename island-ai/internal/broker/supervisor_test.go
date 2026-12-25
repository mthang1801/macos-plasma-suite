package broker

import (
	"context"
	"errors"
	"fmt"
	"math/rand/v2"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/godbus/dbus/v5"
	"golang.org/x/sys/unix"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/history"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/voice"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/worker"
)

// Where a run of the fake CLI can be held.
const (
	atStart  = "start"  // Start has not returned
	atReady  = "ready"  // started, it has said nothing
	atEnding = "ending" // told to end, Wait has not returned
)

type cliGate struct {
	arrived, release chan struct{}
	open             func()
}

type cliRun struct {
	ctx           context.Context
	model, effort string
	die           context.CancelFunc // the CLI ends by itself
	deaf          func()             // nothing can be written to it any more
	stall         func()             // it stops reading, and a write waits
	hangUp        func()             // the broker reads the end of its line
	dying         func() bool        // its end has come or been asked for
	done          chan struct{}
}

type fakeTimer struct {
	at      time.Time
	f       func()
	stopped bool
}

type readerFunc func([]byte) (int, error)

func (f readerFunc) Read(p []byte) (int, error) { return f(p) }

// cliRig is a broker that starts its CLI on need: the D-Bus side is called
// directly, each Start runs the worker against the scripted agent, and the
// clock is the test's.
type cliRig struct {
	chatUI
	agent  *scriptAgent
	state  string // the state folder
	quit   context.CancelFunc
	code   chan int
	mu     sync.Mutex
	now    time.Time
	timers []*fakeTimer
	runs   []*cliRun
	holds  map[string][]cliGate
	fails  []error  // what the next calls of Start return
	says   []string // lines the next run prints in place of serving, then it ends
	logged []string
	tough  bool              // the next runs go on when told to end
	mute   bool              // they never say anything
	dial   func() *dbus.Conn // joins the broker's bus
}

func newCLIRig(t *testing.T, agent *scriptAgent, stateDir string, change ...func(*Config)) *cliRig {
	t.Helper()
	return newCLIRigOnBus(t, privateBus(t), agent, stateDir, change...)
}

func newCLIRigOnBus(t *testing.T, dial func() *dbus.Conn, agent *scriptAgent, stateDir string, change ...func(*Config)) *cliRig {
	t.Helper()
	if stateDir == "" {
		stateDir = t.TempDir()
	}
	r := &cliRig{agent: agent, state: stateDir, code: make(chan int, 1),
		now: time.Date(2026, 12, 25, 9, 0, 0, 0, time.Local), holds: map[string][]cliGate{}}
	c := Config{BusName: trialName, StateDir: stateDir, RuntimeDir: t.TempDir(), ReleaseAfter: ReleaseAfter,
		Now: r.clock, Owner: func(dbus.Sender) bool { return true },
		Log: func(line string) {
			r.mu.Lock()
			defer r.mu.Unlock()
			r.logged = append(r.logged, line)
		},
		Start: r.start}
	for _, f := range change {
		f(&c)
	}
	r.dial = dial
	b := New(r.dial(), c)
	opening := make(chan struct{})
	b.turnStep = func(at string) {
		if at == "history" {
			close(opening)
		}
		r.gate(at) // the broker's own steps can be held, too
	}
	if b.sup != nil {
		b.sup.after = r.after
		b.sup.linger = 0 // no test reads the reply over the bus
	}
	b.microphoneCmd = func(context.Context, []string) string { return "mic" }
	r.chatUI = chatUI{t: t, tr: b, dir: filepath.Join(stateDir, "island-ai", "history")}
	ctx, quit := context.WithCancel(context.Background())
	r.quit = quit
	served := make(chan struct{})
	go func() { r.code <- b.Serve(ctx); close(served) }()
	t.Cleanup(func() {
		r.releaseAll()
		quit()
		select {
		case <-served:
		case <-time.After(5 * time.Second):
			t.Error("the broker does not end")
		}
	})
	// Requests made from here on wait for the history.
	select {
	case <-opening:
	case <-time.After(5 * time.Second):
		t.Fatal("the broker does not start")
	}
	return r
}

func (r *cliRig) clock() time.Time {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.now
}

func (r *cliRig) after(d time.Duration, f func()) func() {
	r.mu.Lock()
	defer r.mu.Unlock()
	timer := &fakeTimer{at: r.now.Add(d), f: f}
	r.timers = append(r.timers, timer)
	return func() {
		r.mu.Lock()
		defer r.mu.Unlock()
		timer.stopped = true
	}
}

// advance moves the clock and fires what has come due, in order.
func (r *cliRig) advance(d time.Duration) {
	r.mu.Lock()
	end := r.now.Add(d)
	for {
		var next *fakeTimer
		for _, timer := range r.timers {
			if !timer.stopped && !timer.at.After(end) && (next == nil || timer.at.Before(next.at)) {
				next = timer
			}
		}
		if next == nil {
			break
		}
		next.stopped = true
		if next.at.After(r.now) {
			r.now = next.at
		}
		r.mu.Unlock()
		next.f()
		r.mu.Lock()
	}
	r.now = end
	r.mu.Unlock()
}

// hold stops the next run at a point.
func (r *cliRig) hold(point string) (arrived <-chan struct{}, release func()) {
	g := cliGate{arrived: make(chan struct{}), release: make(chan struct{})}
	g.open = sync.OnceFunc(func() { close(g.release) })
	r.mu.Lock()
	defer r.mu.Unlock()
	r.holds[point] = append(r.holds[point], g)
	return g.arrived, g.open
}

func (r *cliRig) releaseAll() {
	r.mu.Lock()
	defer r.mu.Unlock()
	for point, gates := range r.holds {
		for _, g := range gates {
			g.open()
		}
		delete(r.holds, point)
	}
}

func (r *cliRig) gate(point string) {
	r.mu.Lock()
	gates := r.holds[point]
	if len(gates) == 0 {
		r.mu.Unlock()
		return
	}
	g := gates[0]
	r.holds[point] = gates[1:]
	// releaseAll has to reach a gate that is waited at, too.
	r.holds["waiting"] = append(r.holds["waiting"], g)
	r.mu.Unlock()
	close(g.arrived)
	<-g.release
}

func (r *cliRig) arrive(arrived <-chan struct{}) {
	r.t.Helper()
	select {
	case <-arrived:
	case <-time.After(5 * time.Second):
		r.t.Fatal("nothing arrived")
	}
}

func (r *cliRig) start(work context.Context, model, effort string) (*Run, error) {
	ctx, die := context.WithCancel(work)
	run := &cliRun{ctx: work, model: model, effort: effort, die: die, done: make(chan struct{})}
	run.dying = func() bool { return ctx.Err() != nil }
	r.mu.Lock()
	r.runs = append(r.runs, run)
	var fail error
	if len(r.fails) > 0 {
		fail, r.fails = r.fails[0], r.fails[1:]
	}
	var says string
	if len(r.says) > 0 {
		says, r.says = r.says[0], r.says[1:]
	}
	r.mu.Unlock()
	r.gate(atStart)
	if fail != nil {
		die()
		close(run.done)
		return nil, fail
	}
	pair, err := unix.Socketpair(unix.AF_UNIX, unix.SOCK_STREAM|unix.SOCK_CLOEXEC|unix.SOCK_NONBLOCK, 0)
	if err != nil {
		die()
		return nil, err
	}
	pipe, child := os.NewFile(uintptr(pair[0]), "ui"), os.NewFile(uintptr(pair[1]), "worker")
	// Through the file, never by its number: once the worker has closed it,
	// the number is the next run's line.
	shut := func(how int) {
		if raw, err := child.SyscallConn(); err == nil {
			_ = raw.Control(func(fd uintptr) { _ = unix.Shutdown(int(fd), how) })
		}
	}
	var deaf atomic.Bool
	run.deaf = func() {
		deaf.Store(true)
		shut(unix.SHUT_RD)
	}
	var stalled atomic.Bool
	run.stall = func() { stalled.Store(true) }
	run.hangUp = func() { shut(unix.SHUT_WR) }
	r.mu.Lock()
	tough, mute := r.tough, r.mute
	r.mu.Unlock()
	// A worker that was made deaf lives on until it is ended.
	in := readerFunc(func(p []byte) (int, error) {
		if stalled.Load() {
			r.gate("stalled")
		}
		n, err := child.Read(p)
		if err != nil && deaf.Load() {
			<-ctx.Done()
		}
		return n, err
	})
	// Ending the run ends the line to it, as ending its process does.
	if !tough {
		context.AfterFunc(ctx, func() { shut(unix.SHUT_RDWR) })
	}
	go func() {
		defer close(run.done)
		defer child.Close()
		defer die()
		r.gate(atReady)
		if mute {
			<-ctx.Done()
			return
		}
		if says != "" {
			_, _ = fmt.Fprintln(child, says)
			return
		}
		state := &modelState{Model: model, Effort: effort}
		_ = worker.Dialog(ctx, in, child, worker.Budget{}, state, func(ctx context.Context, send func(prompter) error) error {
			c := r.agent.connect()
			defer c.Close()
			return worker.Connect(ctx, c, child, state, send)
		})
	}()
	return &Run{Pipe: pipe, Wait: func() error {
		<-run.done
		r.gate(atEnding)
		return nil
	}}, nil
}

func (r *cliRig) started() int {
	r.mu.Lock()
	defer r.mu.Unlock()
	return len(r.runs)
}

func (r *cliRig) lastRun() *cliRun {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.runs[len(r.runs)-1]
}

func (r *cliRig) log() []string {
	r.mu.Lock()
	defer r.mu.Unlock()
	return slices.Clone(r.logged)
}

// runState is what the supervisor is doing.
func (r *cliRig) runState() runState {
	r.tr.mu.Lock()
	defer r.tr.mu.Unlock()
	return r.tr.sup.state
}

func (r *cliRig) waitRun(want runState) {
	r.t.Helper()
	for deadline := time.Now().Add(5 * time.Second); r.runState() != want; time.Sleep(time.Millisecond) {
		if time.Now().After(deadline) {
			r.t.Fatalf("the run is %v, not %v: %v", r.runState(), want, r.log())
		}
	}
}

func (r *cliRig) send(text string) (chatReply, string) {
	r.t.Helper()
	now := r.state_()
	var ids []string
	for _, item := range now.Items {
		ids = append(ids, item.ID)
	}
	req, token := r.turnRequest(text, now.Chat, ids)
	return r.must(req), token
}

func (r *cliRig) state_() chatReply { return r.chatUI.state() }

// sent waits for the turn of a token to be taken and answered.
func (r *cliRig) sent(token string) chatReply {
	defer func() {
		if r.t.Failed() {
			r.t.Log(r.log(), r.started())
		}
	}()
	r.t.Helper()
	return r.until("answered "+token, func(c chatReply) bool {
		return c.Turn.Token == token && c.Turn.State == "sent" && c.State == "ready" && c.Live == ""
	})
}

func (r *cliRig) answer(text string) chatReply {
	r.t.Helper()
	_, token := r.send(text)
	return r.sent(token)
}

// allPrompts is every message the CLI got, over all sessions.
func (a *scriptAgent) allPrompts() (all []string) {
	for _, req := range a.requests() {
		if req.Method == "session/prompt" {
			all = append(all, req.Value)
		}
	}
	return all
}

func (r *cliRig) request(text, chat string) string {
	req, _ := r.turnRequest(text, chat, nil)
	return req
}

func (r *cliRig) attach(dir, name, body string) {
	r.t.Helper()
	path := filepath.Join(dir, name)
	if err := os.WriteFile(path, []byte(body), 0600); err != nil {
		r.t.Fatal(err)
	}
	r.must(fmt.Sprintf(`attach:[%q]`, fileURL(path)))
	r.until("staged", func(c chatReply) bool { return len(c.Items) == 1 })
}

func (r *cliRig) exportState() string {
	if e := r.exported("poll:0:0").Export; e != nil {
		return e.State
	}
	return ""
}

// release lets the CLI go by leaving it unused.
func (r *cliRig) release() {
	r.t.Helper()
	r.waitRun(runOn)
	r.advance(ReleaseAfter + time.Minute)
	r.waitRun(runOff)
}

func TestNothingStartsWithTheHelper(t *testing.T) {
	r := newCLIRig(t, newScriptAgent(t), "")
	got := r.state_()
	if got.State != "idle" || r.started() != 0 {
		t.Fatalf("%q after %d starts", got.State, r.started())
	}
}

func TestReadingStartsNothing(t *testing.T) {
	agent, state := newScriptAgent(t), t.TempDir()
	first := newCLIRig(t, agent, state)
	chat := first.answer("cuộc cũ").Chat
	first.quit()
	<-first.code

	r := newCLIRig(t, agent, state)
	r.must("chat-open:" + chat)
	r.read()
	r.exported("history:{}")
	r.must("chat-rename:" + fmt.Sprintf(`{"ID":%q,"Title":"tên mới"}`, chat))
	r.must("chat-new")
	r.must("chat-open:" + chat)
	r.exported(mdReq(filepath.Join(t.TempDir(), "a.md"), chat))
	r.until("exported", func(chatReply) bool { return r.exportState() == "done" })
	r.must("chat-delete:" + fmt.Sprintf(`{"IDs":[%q],"Run":%q}`, chat, r.state_().Run))
	if n := r.started(); n != 0 || r.state_().State != "idle" {
		t.Fatalf("%d starts, %q", n, r.state_().State)
	}
}

func TestSendStartsTheCLIAndIsSentOnce(t *testing.T) {
	r := newCLIRig(t, newScriptAgent(t), "")
	arrived, release := r.hold(atStart)
	reply, token := r.send("câu đầu")
	r.arrive(arrived)
	if reply.State != "connecting" || reply.Turn.State != "opening" || reply.Turn.Token != token {
		t.Fatalf("waiting reply %+v", reply)
	}
	if _, name := r.call(r.request("nữa", reply.Chat)); name != "InvalidTurn" {
		t.Fatalf("a second message while one waits: %q", name)
	}
	release()
	got := r.sent(token)
	if p := r.agent.allPrompts(); !slices.Equal(p, []string{"câu đầu"}) || r.started() != 1 {
		t.Fatalf("%q, %d starts", p, r.started())
	}
	if got.Access != "open" || got.Used != 1 {
		t.Fatalf("%+v", got)
	}
}

func TestConversationOpensAfterRestart(t *testing.T) {
	agent, state := newScriptAgent(t), t.TempDir()
	first := newCLIRig(t, agent, state)
	chat := first.answer("một").Chat
	first.quit()
	if code := <-first.code; code != 0 {
		t.Fatal("first helper ended with", code)
	}
	prompted := ""
	for _, req := range agent.requests() {
		if req.Method == "session/prompt" {
			prompted = req.Session
		}
	}

	r := newCLIRig(t, agent, state)
	if got := r.must("chat-open:" + chat); got.Access != "open" {
		t.Fatalf("access %q", got.Access)
	}
	r.answer("hai")
	if p := agent.prompts(prompted); !slices.Equal(p, []string{"một", "hai"}) {
		t.Fatalf("session %s got %q of %v", prompted, p, agent.requests())
	}
	if n := agent.count("session/resume", prompted); n != 1 {
		t.Fatalf("opened %d times", n)
	}
}

func TestReleaseAfterTheLastUse(t *testing.T) {
	r := newCLIRig(t, newScriptAgent(t), "")
	r.answer("một")
	r.waitRun(runOn)
	work := r.lastRun().ctx
	r.advance(ReleaseAfter - time.Minute)
	if work.Err() != nil {
		t.Fatal("let go too early")
	}
	r.answer("hai") // a use
	r.advance(ReleaseAfter - time.Minute)
	if work.Err() != nil {
		t.Fatal("the last use did not count")
	}
	r.advance(2 * time.Minute)
	r.waitRun(runOff)
	got := r.state_()
	if work.Err() == nil || got.State != "idle" || got.Access != "open" || got.Used != 2 {
		t.Fatalf("%v %+v", work.Err(), got)
	}
	if log := r.log(); !slices.Contains(log, "released") || slices.ContainsFunc(log, func(l string) bool { return strings.HasPrefix(l, "failed=") }) {
		t.Fatal(log)
	}
}

func TestReleaseWaitsForTurn(t *testing.T) {
	a := newScriptAgent(t)
	r := newCLIRig(t, a, "")
	arrived, release := a.hang("session/prompt")
	_, token := r.send("lâu")
	r.arrive(arrived)
	r.advance(2 * ReleaseAfter)
	if r.lastRun().ctx.Err() != nil || r.runState() != runOn {
		t.Fatal("let go during a turn")
	}
	release()
	r.sent(token)
	r.release()
}

func TestSendDuringReleaseIsSentOnce(t *testing.T) {
	a := newScriptAgent(t)
	r := newCLIRig(t, a, "")
	chat := r.answer("một").Chat
	arrived, release := r.hold(atEnding)
	r.advance(ReleaseAfter + time.Minute)
	r.arrive(arrived)
	reply, token := r.send("hai")
	if reply.Turn.State != "opening" || reply.State != "connecting" || r.started() != 1 {
		t.Fatalf("%+v, %d starts", reply, r.started())
	}
	release()
	got := r.sent(token)
	if p := a.allPrompts(); !slices.Equal(p, []string{"một", "hai"}) || r.started() != 2 || got.Chat != chat {
		t.Fatalf("%q, %d starts, %+v", p, r.started(), got)
	}
}

func TestReleaseKeepsPageAndDrafts(t *testing.T) {
	r := newCLIRig(t, newScriptAgent(t), "")
	chat := r.answer("một").Chat
	before, blocks, _ := r.read()
	r.release()
	after, again, _ := r.read()
	if after.Chat != chat || after.View != before.View || after.Rev != before.Rev || after.Access != "open" ||
		after.Model != before.Model || len(after.Models) == 0 || !slices.Equal(blocks, again) {
		t.Fatalf("before %+v %v\nafter %+v %v", before, blocks, after, again)
	}
	// An attachment holds the CLI: it is part of the next message.
	r.answer("hai")
	r.waitRun(runOn)
	r.must("share-accept")
	r.attach(t.TempDir(), "a.png", string(testPNG(t, 4, 4)))
	r.until("staged", func(c chatReply) bool { return len(c.Items) == 1 })
	r.advance(2 * ReleaseAfter)
	if r.runState() != runOn {
		t.Fatal("let go with an attachment waiting")
	}
	got := r.answer("ba")
	if len(got.Items) != 0 {
		t.Fatalf("%+v", got.Items)
	}
	r.release()
}

func TestCLIIDIsMadeOnce(t *testing.T) {
	agent, state := newScriptAgent(t), t.TempDir()
	path := filepath.Join(state, "island-ai", "cli.id")
	read := func() (string, os.FileMode) {
		t.Helper()
		raw, err := os.ReadFile(path)
		info, serr := os.Lstat(path)
		if err != nil || serr != nil {
			t.Fatal(err, serr)
		}
		return string(raw), info.Mode()
	}
	run := func() (chat, access string) {
		t.Helper()
		r := newCLIRig(t, agent, state)
		chat = r.answer("x").Chat
		r.quit()
		<-r.code
		return chat, ""
	}
	chat, _ := run()
	id, mode := read()
	if mode != 0600 || len(id) < 20 {
		t.Fatalf("%q %v", id, mode)
	}
	// The conversation of this run names the CLI's home by that ID.
	open := func() string {
		t.Helper()
		r := newCLIRig(t, agent, state)
		defer func() { r.quit(); <-r.code }()
		return r.must("chat-open:" + chat).Access
	}
	if got := open(); got != "open" {
		t.Fatal(got)
	}
	if again, _ := read(); again != id {
		t.Fatal("made twice")
	}
	// A damaged or removed ID is another home: what the old one had is gone.
	for _, damage := range []func() error{
		func() error { return os.WriteFile(path, []byte("../../etc\n"), 0600) },
		func() error { return os.WriteFile(path, nil, 0600) },
		func() error { return os.Remove(path) },
		func() error {
			if err := os.Remove(path); err != nil {
				return err
			}
			return os.Symlink("/dev/null", path)
		},
	} {
		if err := damage(); err != nil {
			t.Fatal(err)
		}
		if got := open(); got != "ended" {
			t.Fatal(got)
		}
		fresh, mode := read()
		if fresh == id || mode != 0600 || len(fresh) < 20 {
			t.Fatalf("%q %v", fresh, mode)
		}
		id = fresh
	}
}

// ---- A stop, a sign-out, a download, a clip and a file at every point of a run ----

// racePoint brings a run to a point and holds it there, with "hai" sent and not
// yet with the CLI if send is set. Without it only a CLI is asked for.
func racePoint(r *cliRig, point string, send bool) (token string, release func()) {
	r.t.Helper()
	r.answer("một")
	if point == atEnding || point == "recorded" {
		r.waitRun(runOn)
	} else {
		r.release()
	}
	arrived, release := r.hold(point)
	switch point {
	case atEnding:
		r.advance(ReleaseAfter + time.Minute)
		r.arrive(arrived)
		if send {
			_, token = r.send("hai")
		} else {
			r.must("warm")
		}
	case "recorded": // the run is ready and the message is on disk
		_, token = r.send("hai")
		r.arrive(arrived)
	default:
		if send {
			_, token = r.send("hai")
		} else {
			r.must("warm")
		}
		r.arrive(arrived)
	}
	return token, release
}

var racePoints = []string{atStart, atReady, "recorded", atEnding}

// background sends a request that may have to wait for the run to move on.
func (r *cliRig) background(req string) (done chan string) {
	done = make(chan string, 1)
	go func() {
		_, name, err := r.callErr(req)
		if err != nil {
			name = err.Error()
		}
		done <- name
	}()
	return done
}

func (r *cliRig) prompted(want ...string) {
	r.t.Helper()
	if got := r.agent.allPrompts(); !slices.Equal(got, want) {
		r.t.Fatalf("the CLI got %q, want %q: %v", got, want, r.log())
	}
}

func TestSecondSendAtEveryPoint(t *testing.T) {
	for _, point := range racePoints {
		t.Run(point, func(t *testing.T) {
			r := newCLIRig(t, newScriptAgent(t), "")
			token, release := racePoint(r, point, true)
			if _, name := r.call(r.request("ba", r.state_().Chat)); name != "InvalidTurn" {
				t.Fatalf("second send: %q", name)
			}
			release()
			r.sent(token)
			r.prompted("một", "hai")
			if r.started() > 2 {
				t.Fatal(r.started(), "starts")
			}
		})
	}
}

func TestStopAtEveryPoint(t *testing.T) {
	for _, point := range racePoints {
		t.Run(point, func(t *testing.T) {
			r := newCLIRig(t, newScriptAgent(t), "")
			token, release := racePoint(r, point, true)
			// While no CLI has any part of it, it is given up at once.
			if got := r.must("cancel"); point != "recorded" &&
				(got.Turn.State != "refused" || got.Turn.Reason != "cancelled" || got.State == "connecting") {
				t.Fatalf("after cancel: %q %+v", got.State, got.Turn)
			}
			release()
			got := r.until("stopped", func(c chatReply) bool {
				return c.Turn.Token == token && c.Turn.State == "refused" && (c.State == "ready" || c.State == "idle")
			})
			if got.Turn.Reason != "cancelled" {
				t.Fatalf("%+v", got.Turn)
			}
			r.prompted("một")
			r.answer("ba")
			r.prompted("một", "ba")
		})
	}
}

func TestSignOutAtEveryPoint(t *testing.T) {
	for _, point := range racePoints {
		t.Run(point, func(t *testing.T) {
			r := newCLIRig(t, newScriptAgent(t), "")
			_, release := racePoint(r, point, true)
			done := r.background("logout")
			if point != "recorded" { // there the history is busy with the question
				if name := within(t, "signed out", done); name != "" {
					t.Fatal(name)
				}
			} else {
				eventuallyVoice(t, func() bool {
					r.tr.mu.Lock()
					defer r.tr.mu.Unlock()
					return r.tr.signedOut
				})
			}
			release()
			select {
			case code := <-r.code:
				if code != 0 {
					t.Fatal("ended with", code)
				}
				r.code <- code
			case <-time.After(5 * time.Second):
				t.Fatal("the broker does not end")
			}
			r.prompted("một")
			for _, run := range r.runs {
				if run.ctx.Err() == nil {
					t.Fatal("a run is left")
				}
				<-run.done
			}
		})
	}
}

func TestDownloadAtEveryPoint(t *testing.T) {
	for _, point := range racePoints {
		t.Run(point, func(t *testing.T) {
			r := newCLIRig(t, newScriptAgent(t), "")
			token, release := racePoint(r, point, true)
			path := filepath.Join(t.TempDir(), "a.md")
			done := r.background(mdReq(path, r.chats()[0].ID))
			if point != "recorded" {
				if name := within(t, "asked", done); name != "" {
					t.Fatal(name)
				}
			}
			release()
			r.sent(token)
			r.until("exported", func(chatReply) bool { return r.exportState() == "done" })
			r.prompted("một", "hai")
			if raw, err := os.ReadFile(path); err != nil || !strings.Contains(string(raw), "một") {
				t.Fatal(err)
			}
		})
	}
}

func TestAttachmentAtEveryPoint(t *testing.T) {
	for _, point := range racePoints {
		t.Run(point, func(t *testing.T) {
			r := newCLIRig(t, newScriptAgent(t), "")
			r.must("share-accept")
			token, release := racePoint(r, point, point == "recorded")
			path := filepath.Join(t.TempDir(), "a.png")
			if err := os.WriteFile(path, testPNG(t, 4, 4), 0600); err != nil {
				t.Fatal(err)
			}
			attach := fmt.Sprintf(`attach:[%q]`, fileURL(path))
			if point == "recorded" { // as with one worker: not while a message waits
				if _, name := r.call(attach); name != "InvalidAction" {
					t.Fatal(name)
				}
				release()
				r.sent(token)
				r.prompted("một", "hai")
				return
			}
			r.must(attach)
			r.until("staged", func(c chatReply) bool { return len(c.Items) == 1 })
			release()
			r.waitRun(runOn)
			r.advance(2 * ReleaseAfter)
			if r.runState() != runOn {
				t.Fatal("let go with a file waiting")
			}
			if got := r.answer("hai"); len(got.Items) != 0 {
				t.Fatalf("%+v", got.Items)
			}
			r.prompted("một", "hai")
			r.release()
		})
	}
}

func TestClipAtEveryPoint(t *testing.T) {
	for _, point := range racePoints {
		t.Run(point, func(t *testing.T) {
			a := newScriptAgent(t)
			a.audio = true
			r := newCLIRig(t, a, "")
			r.tr.recorder = voice.New(fakeVoice(t, halfSecond+voiceHold), fakeVoice(t, voiceHold))
			r.must("share-accept")
			token, release := racePoint(r, point, point == "recorded")
			if point == "recorded" {
				if _, name := r.call("rec-start"); name != "InvalidAction" {
					t.Fatal(name)
				}
				release()
				r.sent(token)
				r.prompted("một", "hai")
				return
			}
			// The last run said that clips are taken, which outlives it.
			if got := r.must("rec-start"); got.Recording == nil {
				t.Fatalf("%+v", got)
			}
			release()
			r.waitRun(runOn)
			r.advance(2 * ReleaseAfter)
			if r.runState() != runOn {
				t.Fatal("let go while recording")
			}
			eventuallyVoice(t, func() bool { return r.tr.recorder.Status().Seconds >= 0.5 })
			r.must("rec-stop")
			r.until("clip", func(c chatReply) bool { return len(c.Items) == 1 })
			if got := r.answer("hai"); len(got.Items) != 0 {
				t.Fatalf("%+v", got.Items)
			}
			r.prompted("một", "hai")
			r.release()
		})
	}
}

// ---- Runs that fail ----

func TestRunDiesMidAnswer(t *testing.T) {
	a := newScriptAgent(t)
	r := newCLIRig(t, a, "")
	arrived, release := a.hang("session/prompt")
	defer release()
	_, token := r.send("một")
	r.arrive(arrived)
	before := r.until("streaming", func(c chatReply) bool { return c.State == "streaming" })
	r.lastRun().die()
	r.waitRun(runOff)
	got := r.until("settled", func(c chatReply) bool { return c.State == "idle" && c.Live == "" })
	_, blocks, _ := r.read()
	if got.Chat != before.Chat || got.View != before.View || got.Access != "open" || got.Turn.Token != token {
		t.Fatalf("%+v", got)
	}
	n := len(blocks)
	if n < 2 || blocks[n-1].Text != lostNotice || blocks[0].Text != "một" {
		t.Fatalf("%+v", blocks)
	}
	if r.started() != 1 {
		t.Fatal("started again without being asked")
	}
	_, messages, err := r.tr.hist.Read(got.Chat)
	if err != nil || len(messages) != 2 || messages[1].Status != "interrupted" {
		t.Fatalf("%+v %v", messages, err)
	}
	r.answer("hai")
	if r.started() != 2 || a.count("session/resume", "") != 1 {
		t.Fatal(r.started(), a.requests())
	}
}

func TestRunDiesWhileItOpensTheConversation(t *testing.T) {
	a := newScriptAgent(t)
	r := newCLIRig(t, a, "")
	r.answer("một")
	r.release()
	arrived, release := a.hang("session/resume")
	defer release()
	_, token := r.send("hai")
	r.arrive(arrived)
	r.lastRun().die()
	got := r.until("refused", func(c chatReply) bool { return c.Turn.Token == token && c.Turn.State == "refused" })
	if got.Turn.Reason != "start" || got.State != "idle" || got.Access != "open" {
		t.Fatalf("%+v", got)
	}
	r.answer("hai")
	r.prompted("một", "hai")
}

func TestFailedStartKeepsTheConversation(t *testing.T) {
	r := newCLIRig(t, newScriptAgent(t), "")
	r.answer("một")
	r.release()
	r.fails = []error{errors.New("no agy")}
	_, token := r.send("hai")
	got := r.until("refused", func(c chatReply) bool { return c.Turn.Token == token && c.Turn.State == "refused" })
	r.waitRun(runOff)
	if got.Turn.Reason != "start" || got.State != "idle" || got.Access != "open" || r.started() != 2 {
		t.Fatalf("%+v, %d starts", got, r.started())
	}
	r.answer("hai")
	r.prompted("một", "hai")
}

func TestThreeDeathsInAMinuteStopStarts(t *testing.T) {
	r := newCLIRig(t, newScriptAgent(t), "")
	for range 3 {
		r.answer("x")
		r.advance(20 * time.Second)
		r.lastRun().die()
		r.waitRun(runOff)
	}
	got := r.until("stopped", func(c chatReply) bool { return c.State == "stopped" })
	if _, name := r.call(r.request("y", got.Chat)); name != "InvalidTurn" {
		t.Fatal(name)
	}
	r.call("warm")
	r.call("models")
	if r.started() != 3 || !slices.Contains(r.log(), "stopped") {
		t.Fatal(r.started(), r.log())
	}
	if got = r.must("retry"); got.State != "idle" {
		t.Fatalf("%+v", got)
	}
	r.answer("y")
	// The count starts over.
	r.lastRun().die()
	r.waitRun(runOff)
	if got = r.state_(); got.State != "idle" {
		t.Fatalf("%+v", got)
	}
}

func TestDeathsFurtherApartDoNotStop(t *testing.T) {
	r := newCLIRig(t, newScriptAgent(t), "")
	for range 4 {
		r.answer("x")
		r.lastRun().die()
		r.waitRun(runOff)
		r.advance(31 * time.Second)
	}
	if got := r.state_(); got.State != "idle" {
		t.Fatalf("%+v", got)
	}
}

func TestStartsThatFailStopToo(t *testing.T) {
	r := newCLIRig(t, newScriptAgent(t), "")
	r.fails = []error{errors.New("1"), errors.New("2"), errors.New("3")}
	for i := range 3 {
		_, token := r.send("x")
		r.until("refused", func(c chatReply) bool { return c.Turn.Token == token && c.Turn.State == "refused" })
		r.waitRun(runOff)
		if got := r.state_(); (got.State == "stopped") != (i == 2) {
			t.Fatalf("after %d: %+v", i+1, got)
		}
	}
}

func TestQuotaAndSignInAreNoDeaths(t *testing.T) {
	for _, reason := range []string{"quota", "sign-in"} {
		t.Run(reason, func(t *testing.T) {
			r := newCLIRig(t, newScriptAgent(t), "")
			line := "ISLAND_ACP session_failure=" + reason
			r.says = []string{line, line, line, line}
			for range 4 {
				_, token := r.send("x")
				r.until("refused", func(c chatReply) bool { return c.Turn.Token == token && c.Turn.State == "refused" })
				r.waitRun(runOff)
			}
			got := r.until("notice", func(c chatReply) bool { return c.State == "idle" })
			_, blocks, _ := r.read()
			if r.started() != 4 || len(blocks) == 0 || blocks[len(blocks)-1].Text != map[string]string{"quota": quotaNotice, "sign-in": signInNotice}[reason] {
				t.Fatalf("%+v %d %+v", got, r.started(), blocks)
			}
		})
	}
}

func TestTypingAfterAFailureStartsNothing(t *testing.T) {
	r := newCLIRig(t, newScriptAgent(t), "")
	r.fails = []error{errors.New("1")}
	r.must("warm")
	r.waitRun(runOff)
	r.must("warm") // a start would show at once
	if got := r.runState(); got != runOff || r.started() != 1 {
		t.Fatal(got, r.started())
	}
	r.answer("x") // sending does start one, and after that typing does again
	r.release()
	r.must("warm")
	r.waitRun(runOn)
	if r.started() != 3 {
		t.Fatal(r.started(), "starts")
	}
}

// ---- Typing and models ----

func TestTypingStartsTheCLI(t *testing.T) {
	r := newCLIRig(t, newScriptAgent(t), "")
	arrived, release := r.hold(atStart)
	got := r.must("warm")
	r.arrive(arrived)
	if got.State != "idle" || !got.Starting || !got.Lazy || !got.Unlimited {
		t.Fatalf("%+v", got)
	}
	r.must("warm")
	release()
	got = r.until("ready", func(c chatReply) bool { return c.State == "ready" })
	if got.Starting || r.started() != 1 || len(got.Models) == 0 || got.Used != 0 {
		t.Fatalf("%+v", got)
	}
	// Typing is a use.
	r.advance(ReleaseAfter - time.Minute)
	r.must("warm")
	r.advance(2 * time.Minute)
	if r.runState() != runOn {
		t.Fatal("let go just after typing")
	}
	r.release()
}

func TestModelSurvivesRuns(t *testing.T) {
	a := newScriptAgent(t)
	r := newCLIRig(t, a, "")
	r.answer("một")
	r.must("model:gemini-4-neon")
	r.until("chosen", func(c chatReply) bool { return c.State == "ready" && c.Model == "gemini-4-neon" })
	r.release()
	got := r.state_()
	if got.Model != "gemini-4-neon" || len(got.Models) == 0 {
		t.Fatalf("%+v", got)
	}
	r.answer("hai")
	if run := r.lastRun(); r.started() != 2 || run.model != "gemini-4-neon" {
		t.Fatalf("%d starts with %q", r.started(), run.model)
	}
	last := agentRequest{}
	for _, req := range a.requests() {
		if req.Method == "session/prompt" {
			last = req
		}
	}
	if m := a.model(last.Session); !strings.HasPrefix(m, "gemini-4-neon") {
		t.Fatal(m)
	}
}

func TestModelChosenWhileTheCLIIsGone(t *testing.T) {
	a := newScriptAgent(t)
	r := newCLIRig(t, a, "")
	r.answer("một")
	r.release()
	got := r.must("model:gemini-4-carbon")
	if got.State != "connecting" {
		t.Fatalf("%+v", got)
	}
	r.until("chosen", func(c chatReply) bool { return c.State == "ready" && c.Model == "gemini-4-carbon" })
	r.answer("hai")
	for _, req := range a.requests() {
		if req.Method == "session/prompt" && !strings.HasPrefix(a.model(req.Session), "gemini-4-carbon") {
			t.Fatal(a.model(req.Session), a.requests())
		}
	}
	r.prompted("một", "hai")
}

func TestForgottenSessionSaysSo(t *testing.T) {
	a := newScriptAgent(t)
	r := newCLIRig(t, a, "")
	r.answer("một")
	r.release()
	a.forget()
	_, token := r.send("hai")
	got := r.until("refused", func(c chatReply) bool { return c.Turn.Token == token && c.Turn.State == "refused" })
	if got.Turn.Reason != "open" || got.Access != "failed" || got.State != "ready" {
		t.Fatalf("%+v", got)
	}
	r.prompted("một")
}

func TestScreenLockIsWatchedOnce(t *testing.T) {
	r := newCLIRig(t, newScriptAgent(t), "")
	before := runtime.NumGoroutine()
	for range 20 {
		r.tr.WatchScreenLock()
	}
	if now := runtime.NumGoroutine(); now > before+4 {
		t.Fatal(now-before, "goroutines more")
	}
}

func TestRunDiesBeforeThePromptIsWritten(t *testing.T) {
	r := newCLIRig(t, newScriptAgent(t), "")
	token, release := racePoint(r, "recorded", true)
	r.lastRun().die()
	r.waitRun(runOff)
	release()
	got := r.until("refused", func(c chatReply) bool { return c.Turn.Token == token && c.Turn.State == "refused" })
	if got.Turn.Reason != "start" && got.Turn.Reason != "worker" || got.State != "idle" || r.started() != 1 {
		t.Fatalf("%+v, %d starts", got, r.started())
	}
	// Nothing was tried on a line that was known to be gone.
	if _, blocks, _ := r.read(); slices.ContainsFunc(blocks, func(b chatBlock) bool { return b.Text == unsentNotice }) {
		t.Fatalf("%+v", blocks)
	}
	r.answer("hai")
	r.prompted("một", "hai")
}

func TestRunDiesWhileThePromptGoesOut(t *testing.T) {
	a := newScriptAgent(t)
	r := newCLIRig(t, a, "")
	r.answer("một")
	arrived, release := r.hold("wrote")
	answered, never := a.hang("session/prompt")
	defer never()
	_, token := r.send("hai")
	r.arrive(arrived)
	r.arrive(answered)
	r.lastRun().die()
	r.waitRun(runOff)
	release()
	got := r.until("settled", func(c chatReply) bool { return c.State == "idle" && c.Live == "" && c.Turn.Token == token })
	_, blocks, _ := r.read()
	if got.Turn.State != "sent" || got.Used != 2 || r.started() != 1 ||
		blocks[len(blocks)-1].Text != lostNotice || blocks[len(blocks)-2].Status != "interrupted" || blocks[len(blocks)-3].Text != "hai" {
		t.Fatalf("%+v %+v", got, blocks)
	}
}

func TestSendThatCannotBeWritten(t *testing.T) {
	r := newCLIRig(t, newScriptAgent(t), "")
	token, release := racePoint(r, "recorded", true)
	r.lastRun().deaf()
	release()
	got := r.until("refused", func(c chatReply) bool {
		return c.Turn.Token == token && c.Turn.State == "refused" && c.State == "idle"
	})
	r.waitRun(runOff)
	_, blocks, _ := r.read()
	if got.Turn.Reason != "worker" || got.Access != "open" || blocks[len(blocks)-1].Text != unsentNotice {
		t.Fatalf("%+v %+v", got, blocks)
	}
	r.answer("hai")
	r.prompted("một", "hai")
}

func TestNothingReachesALaterRun(t *testing.T) {
	r := newCLIRig(t, newScriptAgent(t), "")
	r.answer("một")
	r.release()
	r.answer("hai")
	if r.tr.sendWorkerMsg(1, workerMsg{Kind: "send", Text: "muộn"}) == nil {
		t.Fatal("a message of the first run was written to the second")
	}
}

func TestDownloadHoldsTheCLI(t *testing.T) {
	r := newCLIRig(t, newScriptAgent(t), "")
	chat := r.answer("một").Chat
	r.waitRun(runOn)
	arrived, release := r.hold("export-written")
	r.exported(mdReq(filepath.Join(t.TempDir(), "a.md"), chat))
	r.arrive(arrived)
	r.advance(2 * ReleaseAfter)
	if r.runState() != runOn {
		t.Fatal("let go during a download")
	}
	release()
	r.until("exported", func(chatReply) bool { return r.exportState() == "done" })
	r.release()
}

// noSave is a history that takes questions and no answers.
type noSave struct{ histStore }

func (noSave) EndTurn(string, history.Message) (int, error) { return 0, errors.New("disk") }

// The helper lives until the owner logs out, so what it holds in memory for a
// disk that does not take it has to end somewhere.
func TestUnsavedAnswersAreLimited(t *testing.T) {
	r := newCLIRig(t, newScriptAgent(t), "")
	r.answer("trước")
	r.tr.mu.Lock()
	r.tr.hist = noSave{r.tr.hist}
	r.tr.mu.Unlock()
	var chats []string
	ask := func() []chatBlock {
		t.Helper()
		r.must("chat-new")
		chats = append(chats, r.answer("câu hỏi").Chat)
		_, blocks, _ := r.read()
		return blocks
	}
	said := func(blocks []chatBlock) bool {
		return slices.ContainsFunc(blocks, func(b chatBlock) bool { return b.Text == keptDroppedNotice })
	}
	for range keptLimit {
		if said(ask()) {
			t.Fatal("dropped too early", len(chats))
		}
	}
	if !said(ask()) || !said(ask()) {
		t.Fatal("dropped without a word")
	}
	r.tr.mu.Lock()
	defer r.tr.mu.Unlock()
	total := 0
	for _, list := range r.tr.kept {
		total += len(list)
	}
	if total != keptLimit || r.tr.kept[chats[0]] != nil || r.tr.kept[chats[1]] != nil || r.tr.kept[chats[2]] == nil {
		t.Fatal(total, len(r.tr.kept))
	}
}

// ---- A CLI that runs on with a session it can no longer use ----

func TestBrokenSessionEndsTheRun(t *testing.T) {
	a := newScriptAgent(t)
	r := newCLIRig(t, a, "")
	r.answer("một")
	for i := range 3 {
		a.fail("session/prompt", -32002)
		_, token := r.send("hỏng")
		got := r.until("interrupted", func(c chatReply) bool { return c.Turn.Token == token && c.State == "idle" && c.Live == "" })
		r.waitRun(runOff)
		_, blocks, _ := r.read()
		if got.Turn.State != "sent" || blocks[len(blocks)-1].Text != lostNotice || r.started() != i+1 {
			t.Fatalf("%+v, %d starts, %+v", got, r.started(), blocks)
		}
	}
	r.answer("hai") // it is not a death: nothing is stopped
}

func TestSessionThatBreaksWhileItOpens(t *testing.T) {
	for _, c := range []struct {
		name         string
		code         int
		reason, said string
	}{
		{"protocol", -32603, "worker", "Phiên Gemini đã dừng. Gửi lại để tiếp tục."},
		{"sign-in", 401, "open", signInNotice},
	} {
		t.Run(c.name, func(t *testing.T) {
			a := newScriptAgent(t)
			r := newCLIRig(t, a, "")
			r.answer("một")
			r.release()
			a.fail("session/resume", c.code)
			_, token := r.send("hai")
			got := r.until("refused", func(v chatReply) bool { return v.Turn.Token == token && v.Turn.State == "refused" })
			r.waitRun(runOff)
			got = r.state_()
			_, blocks, _ := r.read()
			if got.Turn.Reason != c.reason || got.State != "idle" || got.Access != "open" || blocks[len(blocks)-1].Text != c.said {
				t.Fatalf("%+v %+v", got, blocks)
			}
			if c.name == "sign-in" { // typing does not try an account that is signed out
				r.must("warm")
				if r.runState() != runOff {
					t.Fatal("started by typing")
				}
			}
			r.answer("hai")
			r.prompted("một", "hai")
		})
	}
}

// Many runs in one helper leave nothing behind.
func TestHundredRunsLeaveNothing(t *testing.T) {
	a := newScriptAgent(t)
	r := newCLIRig(t, a, "")
	heap := func() int {
		r.chatUI.mu.Lock()
		r.replies = nil // every reply is kept by the test's side
		r.chatUI.mu.Unlock()
		var m runtime.MemStats
		runtime.GC()
		runtime.ReadMemStats(&m)
		return int(m.HeapAlloc / 1024)
	}
	r.answer("x")
	r.release()
	goroutines, before := runtime.NumGoroutine(), heap()
	var cold time.Duration
	for range 100 {
		arrived, answer := a.hang("session/prompt")
		from := time.Now()
		_, token := r.send("x")
		r.arrive(arrived)
		cold += time.Since(from)
		answer()
		r.sent(token)
		r.release()
	}
	for deadline := time.Now().Add(2 * time.Second); runtime.NumGoroutine() > goroutines+3; time.Sleep(time.Millisecond) {
		if time.Now().After(deadline) {
			t.Fatalf("%d goroutines, %d after the first run", runtime.NumGoroutine(), goroutines)
		}
	}
	// The history, the page and the fake's own sessions and log grow.
	t.Logf("send to prompt, cold: %v; goroutines %d→%d; heap %d→%d KiB",
		cold/100, goroutines, runtime.NumGoroutine(), before, heap())
	if r.started() != 101 {
		t.Fatal(r.started())
	}
}

// The remembered model may be gone by the time another run starts.
func TestARunThatAsksForAModel(t *testing.T) {
	for _, chosen := range []bool{false, true} {
		t.Run(fmt.Sprint("chosen=", chosen), func(t *testing.T) {
			a := newScriptAgent(t)
			r := newCLIRig(t, a, "")
			r.answer("một")
			r.must("model:gemini-4-neon")
			r.until("chosen", func(c chatReply) bool { return c.State == "ready" && c.Model == "gemini-4-neon" })
			r.release()
			a.setModels("gemini-4-carbon-low", "gemini-4-hydrogen-medium")
			if chosen { // while the CLI is gone, from the list of the last one
				r.must("model:gemini-4-carbon")
				r.until("chosen", func(c chatReply) bool { return c.State == "ready" && c.Model == "gemini-4-carbon" })
			} else {
				_, token := r.send("hai")
				got := r.until("asked", func(c chatReply) bool { return c.State == "choose" })
				if got.Turn.Token != token || got.Turn.State != "refused" || got.Turn.Reason != "start" {
					t.Fatalf("%+v", got.Turn)
				}
				r.must("model:gemini-4-carbon")
				r.until("chosen", func(c chatReply) bool { return c.State == "ready" && c.Model == "gemini-4-carbon" })
			}
			r.answer("hai")
			r.prompted("một", "hai")
			if r.started() != 2 {
				t.Fatal(r.started(), "starts")
			}
		})
	}
}

// ---- Found in review ----

// A clean stop of the helper is not the end of the conversation: the next helper
// opens it.
func TestAStoppingHelperLeavesTheConversationOpen(t *testing.T) {
	a := newScriptAgent(t)
	r := newCLIRig(t, a, "")
	arrived, release := a.hang("session/prompt")
	defer release()
	r.send("lâu")
	r.arrive(arrived)
	ending, let := r.hold(atEnding)
	r.quit()
	r.arrive(ending)
	eventuallyVoice(t, func() bool {
		r.tr.mu.Lock()
		defer r.tr.mu.Unlock()
		return r.tr.workerGone && r.tr.live == nil
	})
	if got := r.state_(); got.Access != "open" {
		t.Fatalf("access %q while the helper stops", got.Access)
	}
	let()
}

// The half hour counts from the end of a use, not from its start.
func TestTheTimeCountsFromTheEnd(t *testing.T) {
	const long = ReleaseAfter - time.Minute
	uses := map[string]func(*cliRig){
		"answer": func(r *cliRig) {
			arrived, release := r.agent.hang("session/prompt")
			_, token := r.send("lâu")
			r.arrive(arrived)
			r.advance(long)
			release()
			r.sent(token)
		},
		"recording": func(r *cliRig) {
			if got := r.must("rec-start"); got.Recording == nil {
				t.Fatalf("%+v", got)
			}
			r.advance(long)
			r.must("rec-cancel")
		},
		"attachment": func(r *cliRig) {
			r.attach(t.TempDir(), "a.png", string(testPNG(t, 4, 4)))
			r.advance(long)
			r.must("detach:" + r.state_().Items[0].ID)
		},
		"download": func(r *cliRig) {
			arrived, release := r.hold("export-written")
			r.exported(mdReq(filepath.Join(t.TempDir(), "a.md"), r.state_().Chat))
			r.arrive(arrived)
			r.advance(long)
			release()
			r.until("exported", func(chatReply) bool { return r.exportState() == "done" })
		},
	}
	for name, use := range uses {
		t.Run(name, func(t *testing.T) {
			a := newScriptAgent(t)
			a.audio = true
			r := newCLIRig(t, a, "")
			r.tr.recorder = voice.New(fakeVoice(t, halfSecond+voiceHold), fakeVoice(t, voiceHold))
			r.answer("một")
			r.waitRun(runOn)
			r.must("share-accept")
			use(r)
			r.advance(long)
			if r.runState() != runOn || r.lastRun().ctx.Err() != nil {
				t.Fatal("let go within half an hour of the end: ", r.log())
			}
			r.advance(3 * time.Minute)
			r.waitRun(runOff)
		})
	}
}

// What goes wrong with an earlier run is not the fault of the one that is on.
func TestAnOldWriteErrorSparesTheNewRun(t *testing.T) {
	r := newCLIRig(t, newScriptAgent(t), "")
	chat := r.answer("một").Chat
	r.release()
	r.answer("hai")
	// The message of the first run was taken, and only then its write failed.
	old := &liveTurn{chat: chat, run: 1, writing: true}
	r.tr.mu.Lock()
	r.tr.live, r.tr.view.State = old, "streaming"
	r.tr.mu.Unlock()
	r.tr.unsentTurn(old, 1)
	if got := r.runState(); got != runOn || r.started() != 2 {
		t.Fatal(got, r.started(), r.log())
	}
}

func TestALateCancelSparesTheNewRun(t *testing.T) {
	a := newScriptAgent(t)
	r := newCLIRig(t, a, "")
	arrived, release := a.hang("session/prompt")
	defer release()
	_, first := r.send("một")
	r.arrive(arrived)
	r.until("streaming", func(c chatReply) bool { return c.State == "streaming" })
	held, let := r.hold("cancel")
	done := r.background("cancel")
	r.arrive(held)
	r.lastRun().die()
	r.waitRun(runOff)
	r.until("over", func(c chatReply) bool { return c.Turn.Token == first && c.Live == "" })
	arrived2, release2 := a.hang("session/prompt")
	_, token := r.send("hai")
	r.arrive(arrived2)
	r.until("streaming", func(c chatReply) bool { return c.State == "streaming" })
	let()
	if name := within(t, "cancelled", done); name != "" {
		t.Fatal(name)
	}
	time.Sleep(50 * time.Millisecond) // a cancel would be read by now
	release2()
	r.sent(token)
	_, blocks, _ := r.read()
	for _, b := range blocks {
		if b.Text == "[Đã dừng.]" {
			t.Fatalf("the new answer was stopped: %+v", blocks)
		}
	}
}

// A session a lost run held says nothing about the run that comes after it.
func TestALostRunLeavesNoSessionHeld(t *testing.T) {
	a := newScriptAgent(t)
	r := newCLIRig(t, a, "")
	r.answer("một")
	session := ""
	for _, req := range a.requests() {
		if req.Method == "session/prompt" {
			session = req.Session
		}
	}
	r.release()
	// As an "opened" that arrives while its run is being given up leaves it.
	r.tr.mu.Lock()
	r.tr.held = session
	r.tr.mu.Unlock()
	r.must("warm")
	r.waitRun(runOn)
	r.answer("hai")
	if p := a.prompts(session); !slices.Equal(p, []string{"một", "hai"}) {
		t.Fatalf("session %s got %q: %v", session, p, a.requests())
	}
}

func (r *cliRig) impatient() {
	r.tr.mu.Lock()
	defer r.tr.mu.Unlock()
	r.tr.sup.grace = 20 * time.Millisecond
}

func TestAStartThatHangsIsGivenUp(t *testing.T) {
	r := newCLIRig(t, newScriptAgent(t), "")
	r.impatient()
	arrived, release := r.hold(atStart) // which pays no heed to its ctx
	_, token := r.send("x")
	r.arrive(arrived)
	r.advance(startLimit - time.Second)
	if got := r.state_(); got.Turn.State != "opening" {
		t.Fatalf("given up too early: %+v", got.Turn)
	}
	r.advance(2 * time.Second)
	got := r.until("refused", func(c chatReply) bool { return c.Turn.Token == token && c.Turn.State == "refused" })
	r.waitRun(runOff)
	if got.Turn.Reason != "start" || !slices.Contains(r.log(), "start-stuck") {
		t.Fatalf("%+v %v", got.Turn, r.log())
	}
	r.answer("y")
	r.prompted("y")
	release() // what it then hands over is closed and waited for
	select {
	case <-r.runs[0].done:
	case <-time.After(5 * time.Second):
		t.Fatal("the late run is left")
	}
}

func TestStopDuringAStartThatHangs(t *testing.T) {
	r := newCLIRig(t, newScriptAgent(t), "")
	r.impatient()
	arrived, release := r.hold(atStart)
	defer release()
	r.send("x")
	r.arrive(arrived)
	got := r.must("cancel")
	if got.Turn.State != "refused" || got.Turn.Reason != "cancelled" || got.State != "idle" {
		t.Fatalf("%q %+v", got.State, got.Turn)
	}
	r.advance(startLimit)
	r.waitRun(runOff)
}

func TestTheHelperEndsWhileAStartHangs(t *testing.T) {
	r := newCLIRig(t, newScriptAgent(t), "")
	r.impatient()
	arrived, release := r.hold(atStart)
	defer release()
	r.must("warm")
	r.arrive(arrived)
	r.quit()
	select {
	case code := <-r.code:
		r.code <- code
		if code != 0 || !slices.Contains(r.log(), "start-stuck") {
			t.Fatal(code, r.log())
		}
	case <-time.After(2 * time.Second):
		t.Fatal("the helper does not end")
	}
}

func TestARunThatNeverGetsReadyIsGivenUp(t *testing.T) {
	r := newCLIRig(t, newScriptAgent(t), "")
	r.mute = true
	_, token := r.send("x")
	eventuallyVoice(t, func() bool { return r.started() == 1 })
	r.advance(startLimit)
	got := r.until("refused", func(c chatReply) bool { return c.Turn.Token == token && c.Turn.State == "refused" })
	r.waitRun(runOff)
	if got.Turn.Reason != "start" {
		t.Fatalf("%+v", got.Turn)
	}
}

func TestAWorkerThatStopsReadingCanBeLetGo(t *testing.T) {
	r := newCLIRig(t, newScriptAgent(t), "")
	r.tough = true
	r.answer("một")
	r.waitRun(runOn)
	r.must("share-accept")
	r.attach(t.TempDir(), "a.txt", strings.Repeat("a", 200_000))
	r.tr.pipeMu.Lock()
	raw, err := r.tr.pipe.SyscallConn()
	if err == nil {
		err = raw.Control(func(fd uintptr) { err = unix.SetsockoptInt(int(fd), unix.SOL_SOCKET, unix.SO_SNDBUF, 4096) })
	}
	r.tr.pipeMu.Unlock()
	if err != nil {
		t.Fatal(err)
	}
	_, release := r.hold("stalled")
	defer release()
	run := r.lastRun()
	run.stall()
	_, token := r.send("hai")
	eventuallyVoice(t, func() bool {
		r.tr.mu.Lock()
		defer r.tr.mu.Unlock()
		return r.tr.live != nil // the write is under way
	})
	time.Sleep(20 * time.Millisecond) // and waits for a reader
	run.hangUp()
	r.until("given up", func(c chatReply) bool { return c.Turn.Token == token && c.Turn.State == "refused" })
}

func TestASendWithoutATokenGoesToTheRun(t *testing.T) {
	a := newScriptAgent(t)
	r := newCLIRig(t, a, "")
	r.answer("một")
	r.waitRun(runOn)
	r.must("send:hai")
	eventuallyVoice(t, func() bool { return slices.Equal(a.allPrompts(), []string{"một", "hai"}) })
}

// The first message of a conversation that was recorded and never written leaves
// it open: nothing was ever said in it.
func TestAStoppedFirstMessageCanBeSentAgain(t *testing.T) {
	for _, how := range []string{"stop", "death"} {
		t.Run(how, func(t *testing.T) {
			agent, state := newScriptAgent(t), t.TempDir()
			r := newCLIRig(t, agent, state)
			arrived, release := r.hold("recorded")
			_, token := r.send("đầu")
			r.arrive(arrived)
			if how == "stop" {
				r.must("cancel")
			} else {
				r.lastRun().die()
				r.waitRun(runOff)
			}
			release()
			got := r.until("given up", func(c chatReply) bool { return c.Turn.Token == token && c.Turn.State == "refused" })
			if got.Access != "open" || got.Chat == "" {
				t.Fatalf("%+v", got)
			}
			chat := got.Chat
			if got = r.answer("đầu"); got.Chat != chat {
				t.Fatalf("%+v", got)
			}
			r.prompted("đầu")
		})
	}
}

// ---- What the account refuses ----

func TestTheResidentTextsSayWhatToDo(t *testing.T) {
	for _, c := range []struct{ reason, notice string }{
		{"quota", "Tài khoản Google đã hết lượt. Thử lại sau."},
		{"sign-in", "agy chưa đăng nhập."},
		{"access", "Phiên Gemini đã dừng."},
	} {
		t.Run(c.reason, func(t *testing.T) {
			r := newCLIRig(t, newScriptAgent(t), "")
			r.says = []string{"ISLAND_ACP session_failure=" + c.reason}
			_, token := r.send("x")
			r.until("refused", func(got chatReply) bool { return got.Turn.Token == token && got.Turn.State == "refused" })
			r.waitRun(runOff)
			r.until("notice", func(got chatReply) bool { return got.State == "idle" })
			if _, blocks, _ := r.read(); len(blocks) == 0 || blocks[len(blocks)-1].Text != c.notice {
				t.Fatalf("%+v", blocks)
			}
		})
	}
}

func TestOpeningThatTheAccountRefuses(t *testing.T) {
	for _, c := range []struct {
		name   string
		code   int
		notice string
	}{
		{"quota", 429, "Tài khoản Google đã hết lượt. Thử lại sau."},
		{"sign-in", 401, "agy chưa đăng nhập."},
	} {
		t.Run(c.name, func(t *testing.T) {
			a := newScriptAgent(t)
			r := newCLIRig(t, a, "")
			chat := r.answer("một").Chat
			r.must("chat-new")
			r.answer("khác")
			r.must("chat-open:" + chat)
			a.fail("session/resume", c.code)
			_, token := r.send("hai")
			r.until("refused", func(got chatReply) bool { return got.Turn.Token == token && got.Turn.State == "refused" })
			got, blocks, _ := r.read()
			if len(blocks) == 0 || blocks[len(blocks)-1].Text != c.notice {
				t.Fatalf("%+v", blocks)
			}
			// The strip of "open" offers a new conversation: not for a quota.
			if c.name == "quota" && (got.Access != "open" || got.Turn.Reason != "start") {
				t.Fatal("the conversation cannot be tried again later: ", got.Access, got.Turn.Reason)
			}
		})
	}
}

// The page of a conversation that cannot go on keeps saying so.
func TestASessionThatBreaksBesideAnEndedConversation(t *testing.T) {
	a, state := newScriptAgent(t), t.TempDir()
	first := newCLIRig(t, a, state)
	chat := first.answer("cũ").Chat
	first.quit()
	<-first.code
	if err := os.Remove(filepath.Join(state, "island-ai", "cli.id")); err != nil { // another home
		t.Fatal(err)
	}
	r := newCLIRig(t, a, state)
	r.answer("mới") // the run is on: what breaks now is a session, not the start
	r.must("chat-new")
	a.fail("session/new", -32603)
	arrived, release := a.hang("session/new")
	_, token := r.send("khác")
	r.arrive(arrived)
	if got := r.must("chat-open:" + chat); got.Access != "ended" {
		t.Fatalf("access %q", got.Access)
	}
	release()
	r.until("refused", func(c chatReply) bool { return c.Turn.Token == token && c.Turn.State == "refused" })
	r.waitRun(runOff)
	if _, blocks, _ := r.read(); blocks[len(blocks)-1].Text != sessionInterruptedNotice {
		t.Fatalf("%+v", blocks)
	}
}

// ---- Voice before the first start ----

func voiceRig(t *testing.T, audio bool) *cliRig {
	a := newScriptAgent(t)
	a.audio = audio
	r := newCLIRig(t, a, "")
	r.tr.recorder = voice.New(fakeVoice(t, halfSecond+voiceHold), fakeVoice(t, voiceHold))
	r.must("share-accept")
	return r
}

func (r *cliRig) record() {
	r.t.Helper()
	eventuallyVoice(r.t, func() bool { return r.tr.recorder.Status().Seconds >= 0.5 })
	r.must("rec-stop")
	r.until("clip", func(c chatReply) bool { return len(c.Items) == 1 })
}

func (r *cliRig) canRecord() bool {
	r.tr.mu.Lock()
	defer r.tr.mu.Unlock()
	return r.tr.view.CanRecord
}

func TestVoiceBeforeTheFirstStart(t *testing.T) {
	r := voiceRig(t, true)
	if r.started() != 0 {
		t.Fatal("started")
	}
	r.must("rec-check")
	if !r.canRecord() {
		t.Fatal("no recording before the first start")
	}
	if got := r.must("rec-start"); got.Recording == nil {
		t.Fatalf("%+v", got)
	}
	r.waitRun(runOn)
	r.record()
	r.answer("nghe")
}

func TestAClipForARunThatTakesNone(t *testing.T) {
	for _, when := range []string{"before the run is ready", "while the message waits"} {
		t.Run(when, func(t *testing.T) {
			r := voiceRig(t, false)
			r.must("rec-check")
			arrived, release := r.hold(atReady)
			r.must("rec-start")
			r.arrive(arrived)
			r.record()
			var token string
			if when == "before the run is ready" {
				release()
				r.waitRun(runOn)
				if r.canRecord() {
					t.Fatal("still offered")
				}
				got := r.state_()
				if got.VoiceNotice != "audio" || len(got.Items) != 1 {
					t.Fatalf("%+v", got)
				}
				_, token = r.send("nghe")
			} else {
				_, token = r.send("nghe")
				release()
			}
			got := r.until("refused", func(c chatReply) bool { return c.Turn.Token == token && c.Turn.State == "refused" })
			if got.Turn.Reason != "audio" || len(got.Items) != 1 {
				t.Fatalf("%+v", got)
			}
			if r.runState() != runOn || len(r.agent.allPrompts()) != 0 {
				t.Fatal(r.runState(), r.agent.allPrompts(), r.log())
			}
			r.must("detach:" + got.Items[0].ID)
			r.answer("chữ")
		})
	}
}

// The first run of a helper may ask for a model before it is ready: what it
// takes is known by then all the same.
func TestARunThatAsksForAModelTakesNoClip(t *testing.T) {
	a, state := newScriptAgent(t), t.TempDir()
	first := newCLIRig(t, a, state)
	first.answer("một")
	first.must("model:gemini-4-neon")
	first.until("chosen", func(c chatReply) bool { return c.State == "ready" && c.Model == "gemini-4-neon" })
	first.quit()
	<-first.code

	a.setModels("gemini-4-carbon-low", "gemini-4-hydrogen-medium") // and it takes no clips
	r := newCLIRig(t, a, state)
	r.tr.recorder = voice.New(fakeVoice(t, halfSecond+voiceHold), fakeVoice(t, voiceHold))
	r.must("share-accept")
	r.must("rec-check")
	if !r.canRecord() {
		t.Fatal("no recording before the first start")
	}
	arrived, release := r.hold(atReady)
	r.must("rec-start")
	r.arrive(arrived)
	r.record()
	release()
	got := r.until("asked", func(c chatReply) bool { return c.State == "choose" })
	if r.canRecord() || got.VoiceNotice != "audio" {
		t.Errorf("recording is offered: %v, %q", r.canRecord(), got.VoiceNotice)
	}
	r.must("model:gemini-4-carbon")
	r.until("chosen", func(c chatReply) bool { return c.State == "ready" && c.Model == "gemini-4-carbon" })
	_, token := r.send("nghe")
	got = r.until("taken or not", func(c chatReply) bool { return c.Turn.Token == token && c.Turn.State != "opening" })
	if got.Turn.State != "refused" || got.Turn.Reason != "audio" || r.runState() != runOn {
		t.Fatalf("%+v, run %v: %v", got.Turn, r.runState(), r.log())
	}
}

// A turn without a session, whose note fails too, forgets no spent one.
func TestNoSessionSpendsNothing(t *testing.T) {
	b := &Broker{}
	b.spendSession("s-1")
	b.spendSession("")
	if b.spent != "s-1" {
		t.Fatalf("spent %q", b.spent)
	}
}

// ---- Everything at once ----

// Sends, stops, deaths, hung and failed starts, releases and the end of the
// helper in a random order. A message is prompted at most once, one that was
// refused never, and the conversation takes the next one afterwards.
func TestRandomStorm(t *testing.T) {
	first := uint64(time.Now().UnixNano())
	if v, err := strconv.ParseUint(os.Getenv("ISLAND_STORM_SEED"), 10, 64); err == nil {
		first = v
	}
	for i := range uint64(6) {
		seed := first + i
		t.Run(fmt.Sprint(i), func(t *testing.T) {
			t.Parallel()
			t.Logf("seed %d (all six: ISLAND_STORM_SEED=%d)", seed, first)
			storm(t, rand.New(rand.NewPCG(seed, seed)))
		})
	}
}

func storm(t *testing.T, random *rand.Rand) {
	a := newScriptAgent(t)
	r := newCLIRig(t, a, "")
	r.impatient()
	var (
		done           []string // what was done, for a failure
		token, text    string
		sent, refused  = map[string]bool{}, map[string]string{}
		messages, size = 0, 200
	)
	defer func() {
		if t.Failed() {
			t.Log(done, r.log())
		}
	}()
	// settle notes what became of the last message.
	settle := func() (waiting bool) {
		turn := r.state_().Turn
		if token == "" || turn.Token != token {
			return false
		}
		switch turn.State {
		case "opening":
			return true
		case "sent":
			sent[text] = true
		case "refused":
			refused[text] = turn.Reason
		}
		return false
	}
	send := func() {
		if settle() {
			return
		}
		messages++
		next := fmt.Sprintf("tin %d", messages)
		req, tok := r.turnRequest(next, r.state_().Chat, nil)
		switch _, name := r.call(req); name {
		case "":
			token, text = tok, next
		case "InvalidTurn": // an answer is still coming, or the run is not to be had
		default:
			t.Fatal(name)
		}
	}
	die := func() {
		if r.started() > 0 {
			r.lastRun().die()
		}
	}
	hold := func(point string) { r.hold(point) }
	next := func(list *[]string, v string) {
		r.mu.Lock()
		defer r.mu.Unlock()
		*list = append(*list, v)
	}
	quiet := func() bool {
		// A run that was told to die, and that the broker has not yet seen end,
		// is not at rest: a message now would be written to it and refused.
		dying := r.started() > 0 && r.lastRun().dying()
		r.tr.mu.Lock()
		defer r.tr.mu.Unlock()
		s := r.tr.sup.state
		return (s == runOff || s == runOn && !dying) && r.tr.pending == nil && r.tr.live == nil && r.tr.opening == nil
	}
	// calm lets go of everything that is held and waits for the broker to rest.
	calm := func() {
		r.mu.Lock()
		r.fails, r.says = nil, nil
		r.mu.Unlock()
		r.releaseAll()
		for deadline := time.Now().Add(5 * time.Second); !quiet(); time.Sleep(time.Millisecond) {
			if time.Now().After(deadline) {
				t.Fatalf("stuck: %+v run %v", r.state_(), r.runState())
			}
			r.releaseAll()
			r.advance(startLimit)
		}
		settle()
		r.call("retry")
	}
	// A run that dies in mid-answer: its message has been prompted, and no other
	// run may prompt it again.
	dieAnswering := func() {
		calm()
		r.advance(ReleaseAfter + time.Minute)
		a.mu.Lock()
		delete(a.holds, "session/prompt") // of an earlier turn, which did not come to it
		a.mu.Unlock()
		arrived, release := a.hang("session/prompt")
		defer release()
		send()
		select {
		case <-arrived:
		case <-time.After(100 * time.Millisecond):
			return // the conversation takes nothing
		}
		for deadline := time.Now().Add(100 * time.Millisecond); time.Now().Before(deadline); time.Sleep(time.Millisecond) {
			if r.state_().State == "streaming" {
				die()
				return
			}
		}
	}
	ops := []struct {
		name string
		n    int // how often, against the others
		do   func()
	}{
		{"send", 40, send},
		{"cancel", 6, func() { r.call("cancel") }},
		{"die", 5, die},
		{"die-answering", 8, dieAnswering},
		{"release", 6, func() { r.advance(ReleaseAfter + time.Minute) }},
		{"overdue", 3, func() { r.advance(startLimit) }},
		{"later", 10, func() { r.advance(deathWindow) }},
		{"warm", 6, func() { r.call("warm") }},
		{"retry", 4, func() { r.call("retry") }},
		{"hold-start", 2, func() { hold(atStart) }},
		{"hold-ready", 2, func() { hold(atReady) }},
		{"hold-ending", 2, func() { hold(atEnding) }},
		{"hold-recorded", 2, func() { hold("recorded") }},
		{"let", 20, r.releaseAll},
		{"fail-start", 2, func() {
			r.mu.Lock()
			defer r.mu.Unlock()
			r.fails = append(r.fails, errors.New("no"))
		}},
		{"quota", 2, func() { next(&r.says, "ISLAND_ACP session_failure=quota") }},
		{"read", 4, func() { r.read() }},
		{"pause", 30, func() { time.Sleep(2 * time.Millisecond) }},
	}
	total := 0
	for _, op := range ops {
		total += op.n
	}
	for range size {
		k := random.IntN(total)
		for _, op := range ops {
			if k -= op.n; k < 0 {
				done = append(done, op.name)
				op.do()
				break
			}
		}
		settle()
	}
	// Each message is prompted once at most, and a refused one never.
	seen := map[string]bool{}
	check := func() {
		clear(seen)
		for _, p := range a.allPrompts() {
			if seen[p] {
				t.Fatalf("prompted twice: %q", p)
			}
			seen[p] = true
			if why, ok := refused[p]; ok {
				t.Fatalf("refused (%s) and prompted: %q", why, p)
			}
		}
	}
	// The helper ends, sometimes in the middle of what is going on.
	end := func() {
		r.quit()
		time.Sleep(time.Millisecond)
		r.releaseAll()
		select {
		case code := <-r.code:
			r.code <- code
			if code != 0 {
				t.Fatal("ended with", code)
			}
		case <-time.After(5 * time.Second):
			t.Fatal("the helper does not end")
		}
	}
	if random.IntN(2) == 0 {
		done = append(done, "end")
		end()
		check()
		t.Logf("%d messages, ended in the middle, %d runs", messages, r.started())
		return
	}
	// Or the dust settles, and the conversation takes one more.
	calm()
	r.answer("sau cùng")
	sent["sau cùng"] = true
	check()
	end()
	why := map[string]int{}
	for _, reason := range refused {
		why[reason]++
	}
	t.Logf("%d messages, %d sent, %d refused %v, %d prompted, %d runs", messages, len(sent), len(refused), why, len(seen), r.started())
}
