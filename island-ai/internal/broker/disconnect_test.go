package broker

import (
	"errors"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

// forgetter stands in for the removal of the CLI's folder.
type forgetter struct {
	calls    atomic.Int32
	fail     atomic.Bool
	running  atomic.Bool // a run had not ended when the folder was to go
	rig      atomic.Pointer[cliRig]
	onForget func()
}

func (f *forgetter) forget() error {
	f.calls.Add(1)
	if rig := f.rig.Load(); rig != nil {
		rig.mu.Lock()
		for _, run := range rig.runs {
			select {
			case <-run.done:
			default:
				f.running.Store(true)
			}
		}
		rig.mu.Unlock()
	}
	if f.onForget != nil {
		f.onForget()
	}
	if f.fail.Load() {
		return errors.New("scripted")
	}
	return nil
}

func newForgetRig(t *testing.T, agent *scriptAgent, state string) (*cliRig, *forgetter) {
	t.Helper()
	f := &forgetter{}
	r := newCLIRig(t, agent, state, func(c *Config) { c.Desktop = &Desktop{Forget: f.forget} })
	f.rig.Store(r)
	return r, f
}

func (r *cliRig) kept(name string) string {
	data, err := os.ReadFile(filepath.Join(r.state, "island-ai", name))
	if errors.Is(err, os.ErrNotExist) {
		return ""
	}
	if err != nil {
		r.t.Fatal(err)
	}
	return "[" + string(data) + "]"
}

func pageText(blocks []chatBlock) string {
	var all []string
	for _, b := range blocks {
		all = append(all, b.Text)
	}
	return strings.Join(all, "\n")
}

func TestDisconnect(t *testing.T) {
	r, f := newForgetRig(t, newScriptAgent(t), "")
	chat := r.answer("câu giữ lại").Chat
	if !r.state_().Desktop {
		t.Fatal("the tab is not told where it is")
	}
	id := r.kept("cli.id")

	got := r.must("logout")
	if got.State != "disconnected" || !got.Desktop || got.Chat != "" || got.Trouble != "" {
		t.Fatalf("%+v", got)
	}
	if f.calls.Load() != 1 || f.running.Load() {
		t.Fatalf("forgotten %d times, with a run alive: %v", f.calls.Load(), f.running.Load())
	}
	if r.kept("cli.id") != "" || r.kept("disconnected") == "" {
		t.Fatalf("cli.id %q, mark %q", r.kept("cli.id"), r.kept("disconnected"))
	}

	// The helper stays, and nothing is read or started.
	if _, blocks, _ := r.read(); len(blocks) != 0 {
		t.Fatalf("%+v", blocks)
	}
	for _, req := range []string{"chat-open:" + chat, "history:{}", r.request("gửi", ""), "chat-new"} {
		if _, name := r.call(req); name == "" {
			t.Fatalf("%.20s is served while disconnected", req)
		}
	}
	r.call("warm")
	r.call("models")
	if r.started() != 1 || r.state_().State != "disconnected" {
		t.Fatalf("%d starts, %q", r.started(), r.state_().State)
	}

	if got = r.must("connect"); got.State != "idle" || r.started() != 1 || r.kept("disconnected") != "" {
		t.Fatalf("%+v after %d starts", got, r.started())
	}
	// The conversation is there, and Gemini no longer knows it.
	got = r.must("chat-open:" + chat)
	if _, blocks, _ := r.read(); got.Access != "ended" || !strings.Contains(pageText(blocks), "câu giữ lại") {
		t.Fatalf("%q %+v", got.Access, blocks)
	}
	r.must("chat-new")
	r.answer("sau khi nối lại")
	if now := r.kept("cli.id"); now == "" || now == id {
		t.Fatalf("cli.id %q, was %q", now, id)
	}
}

func TestDisconnectedSurvivesARestart(t *testing.T) {
	agent, state := newScriptAgent(t), t.TempDir()
	first, _ := newForgetRig(t, agent, state)
	chat := first.answer("trước").Chat
	first.must("logout")
	first.quit()
	<-first.code

	r, f := newForgetRig(t, agent, state)
	got := r.state_()
	if got.State != "disconnected" || r.kept("cli.id") != "" {
		t.Fatalf("%+v, cli.id %q", got, r.kept("cli.id"))
	}
	r.call("warm")
	if _, name := r.call("chat-open:" + chat); name == "" || r.started() != 0 {
		t.Fatalf("%q, %d starts", name, r.started())
	}
	// A removal that was cut short is finished.
	if f.calls.Load() != 1 {
		t.Fatal(f.calls.Load())
	}
	if got = r.must("connect"); got.State != "idle" {
		t.Fatalf("%+v", got)
	}
	r.must("chat-open:" + chat)
}

func TestDisconnectMidAnswer(t *testing.T) {
	agent := newScriptAgent(t)
	r, f := newForgetRig(t, agent, "")
	srv := newNoteServer(t, r.dial)
	r.must("seen:0")
	arrived, release := agent.hang("session/prompt")
	defer release()
	r.send("đang hỏi dở")
	r.arrive(arrived)
	r.until("streaming", func(c chatReply) bool { return c.State == "streaming" })
	chat := r.state_().Chat

	if got := r.must("logout"); got.State != "disconnected" || got.Live != "" {
		t.Fatalf("%+v", got)
	}
	if f.running.Load() {
		t.Fatal("the folder went while the CLI was alive")
	}
	r.must("connect")
	r.must("chat-open:" + chat)
	if _, blocks, _ := r.read(); len(blocks) < 2 || blocks[0].Text != "đang hỏi dở" || blocks[1].Status != "interrupted" {
		t.Fatalf("%+v", blocks)
	}
	// The owner did that: there is nothing to tell.
	select {
	case c := <-srv.calls:
		t.Fatalf("%+v", c)
	case <-time.After(200 * time.Millisecond):
	}
}

func TestDisconnectWhileStarting(t *testing.T) {
	r, f := newForgetRig(t, newScriptAgent(t), "")
	arrived, release := r.hold(atReady)
	_, token := r.send("chưa đi")
	r.arrive(arrived)
	done := r.background("logout")
	// The message was never given to a CLI: it is given up, not sent later.
	r.until("given up", func(c chatReply) bool { return c.State == "disconnected" })
	release()
	if name := <-done; name != "" {
		t.Fatal(name)
	}
	if got := r.state_(); got.Turn.Token != token || got.Turn.State != "refused" || f.running.Load() || r.started() != 1 {
		t.Fatalf("%+v, %d starts", got.Turn, r.started())
	}
}

func TestDisconnectThatCannotRemove(t *testing.T) {
	r, f := newForgetRig(t, newScriptAgent(t), "")
	r.answer("một")
	f.fail.Store(true)
	if got := r.must("logout"); got.State != "disconnected" || got.Trouble != "unfinished" {
		t.Fatalf("%+v", got)
	}
	// No way back while Gemini's folder is still there.
	if got := r.must("connect"); got.State != "disconnected" || got.Trouble != "unfinished" || r.kept("disconnected") == "" {
		t.Fatalf("%+v", got)
	}
	f.fail.Store(false)
	if got := r.must("logout"); got.State != "disconnected" || got.Trouble != "" {
		t.Fatalf("%+v", got)
	}
	if got := r.must("connect"); got.State != "idle" {
		t.Fatalf("%+v", got)
	}
}

// The trial's sign-out ends the broker; the desktop's keeps it.
func TestConnectIsOnlyOfTheDesktop(t *testing.T) {
	r := newCLIRig(t, newScriptAgent(t), "")
	if _, name := r.call("connect"); name != "InvalidAction" {
		t.Fatal(name)
	}
}

// A first writeMark that fails (e.g. disk full) is retried after removing the
// CLI's home frees space, so a restart stays disconnected without logging
// disconnect=unmarked.
func TestDisconnectWritesMarkAfterRemoval(t *testing.T) {
	agent, state := newScriptAgent(t), t.TempDir()
	first, f := newForgetRig(t, agent, state)
	chat := first.answer("trước").Chat

	mark := filepath.Join(state, "island-ai", "disconnected")
	if err := os.Mkdir(mark, 0700); err != nil {
		t.Fatal(err)
	}
	var loggedBefore atomic.Bool
	f.onForget = func() {
		loggedBefore.Store(slices.Contains(first.log(), "disconnect=unmarked"))
		_ = os.Remove(mark)
	}

	got := first.must("logout")
	if got.State != "disconnected" || got.Trouble != "" {
		t.Fatalf("%+v", got)
	}
	if loggedBefore.Load() || slices.Contains(first.log(), "disconnect=unmarked") {
		t.Fatalf("unexpected unmarked log: before=%v log=%v", loggedBefore.Load(), first.log())
	}
	if first.kept("disconnected") == "" {
		t.Fatal("mark was not written after removal")
	}
	first.quit()
	<-first.code

	next, _ := newForgetRig(t, agent, state)
	if st := next.state_(); st.State != "disconnected" {
		t.Fatalf("after restart: %+v", st)
	}
	if _, name := next.call("chat-open:" + chat); name == "" || next.started() != 0 {
		t.Fatalf("history accessible after restart: err=%q starts=%d", name, next.started())
	}
}

// If writing the mark still fails after removing the CLI's home, it logs
// disconnect=unmarked once and the current process stays disconnected.
func TestDisconnectStillUnmarkedStaysDisconnected(t *testing.T) {
	r, f := newForgetRig(t, newScriptAgent(t), "")
	chat := r.answer("một").Chat

	mark := filepath.Join(r.state, "island-ai", "disconnected")
	if err := os.Mkdir(mark, 0700); err != nil {
		t.Fatal(err)
	}
	var loggedBefore atomic.Bool
	f.onForget = func() {
		loggedBefore.Store(slices.Contains(r.log(), "disconnect=unmarked"))
	}

	got := r.must("logout")
	if got.State != "disconnected" || got.Trouble != "" {
		t.Fatalf("%+v", got)
	}
	if loggedBefore.Load() {
		t.Fatalf("logged unmarked before removal: %v", r.log())
	}
	count := 0
	for _, entry := range r.log() {
		if entry == "disconnect=unmarked" {
			count++
		}
	}
	if count != 1 {
		t.Fatalf("unmarked logged %d times: %v", count, r.log())
	}
	if _, name := r.call("chat-open:" + chat); name == "" {
		t.Fatal("history accessible while disconnected")
	}
}
