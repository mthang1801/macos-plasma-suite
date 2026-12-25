package broker

import (
	"context"
	"errors"
	"slices"
	"sync/atomic"
	"testing"
	"time"

	"github.com/godbus/dbus/v5"
)

const signedOutLine = "ISLAND_ACP session_failure=sign-in"

// secrets stands in for the password store: it answers the one question the
// helper may ask of it.
type secrets struct {
	locked atomic.Bool
	asked  atomic.Int32
	other  atomic.Int32
}

func (s *secrets) Get(iface, name string) (dbus.Variant, *dbus.Error) {
	if iface != "org.freedesktop.Secret.Collection" || name != "Locked" {
		s.other.Add(1)
		return dbus.Variant{}, dbus.MakeFailedError(errors.New("not that"))
	}
	s.asked.Add(1)
	return dbus.MakeVariant(s.locked.Load()), nil
}

func newSecrets(t *testing.T, dial func() *dbus.Conn) *secrets {
	t.Helper()
	s, c := &secrets{}, dial()
	if err := c.Export(s, "/org/freedesktop/secrets/aliases/default", "org.freedesktop.DBus.Properties"); err != nil {
		t.Fatal(err)
	}
	if _, err := c.RequestName("org.freedesktop.secrets", dbus.NameFlagDoNotQueue); err != nil {
		t.Fatal(err)
	}
	return s
}

// signer stands in for the window where the owner signs in.
type signer struct {
	calls atomic.Int32
	open  chan struct{}
	ends  chan error // closes the window
}

func newSignIn() *signer {
	return &signer{open: make(chan struct{}, 4), ends: make(chan error)}
}

func (s *signer) run(ctx context.Context) error {
	s.calls.Add(1)
	s.open <- struct{}{}
	select {
	case err := <-s.ends:
		return err
	case <-ctx.Done():
		return ctx.Err()
	}
}

func signRig(t *testing.T, s *signer) *cliRig {
	t.Helper()
	return newCLIRig(t, newScriptAgent(t), "", func(c *Config) { c.Desktop = &Desktop{SignIn: s.run} })
}

func (r *cliRig) turnedDown(token string) chatReply {
	r.t.Helper()
	r.until("refused "+token, func(c chatReply) bool { return c.Turn.Token == token && c.Turn.State == "refused" })
	r.waitRun(runOff)
	return r.state_()
}

func TestSignedOutIsAStateOfItsOwn(t *testing.T) {
	r := signRig(t, newSignIn())
	r.says = []string{signedOutLine}
	_, token := r.send("xin")
	got := r.turnedDown(token)
	if got.State != "idle" || got.Trouble != "sign-in" || got.Says != signInNotice {
		t.Fatalf("%+v", got)
	}
	// The tab says it; the conversation does not as well.
	if _, blocks, _ := r.read(); len(blocks) != 0 {
		t.Fatalf("%+v", blocks)
	}
	r.call("warm")
	if r.started() != 1 {
		t.Fatal("typing asked the CLI again")
	}
}

func TestSignInWindow(t *testing.T) {
	s := newSignIn()
	r := signRig(t, s)
	r.says = []string{signedOutLine}
	_, token := r.send("xin")
	r.turnedDown(token)

	if got := r.must("signin"); got.Trouble != "signing-in" {
		t.Fatalf("%+v", got)
	}
	<-s.open
	r.must("signin") // one window at a time
	r.call("warm")
	if s.calls.Load() != 1 || r.started() != 1 {
		t.Fatalf("%d windows, %d starts", s.calls.Load(), r.started())
	}
	// Closed: the helper tries again, once, by itself.
	s.ends <- nil
	got := r.until("ready", func(c chatReply) bool { return c.State == "ready" })
	if got.Trouble != "" || got.Says != "" || r.started() != 2 {
		t.Fatalf("%+v, %d starts", got, r.started())
	}
}

func TestSignInThatDidNotSignIn(t *testing.T) {
	s := newSignIn()
	r := signRig(t, s)
	r.says = []string{signedOutLine, signedOutLine}
	_, token := r.send("xin")
	r.turnedDown(token)
	r.must("signin")
	<-s.open
	s.ends <- nil
	r.until("asked again", func(c chatReply) bool { return c.Trouble == "sign-in" && r.started() == 2 })
	r.waitRun(runOff)
	time.Sleep(50 * time.Millisecond)
	if r.started() != 2 || s.calls.Load() != 1 {
		t.Fatalf("%d starts, %d windows: it loops", r.started(), s.calls.Load())
	}
}

func TestSignInWindowThatDoesNotOpen(t *testing.T) {
	s := newSignIn()
	r := signRig(t, s)
	r.says = []string{signedOutLine}
	_, token := r.send("xin")
	r.turnedDown(token)
	r.must("signin")
	<-s.open
	s.ends <- errors.New("no konsole")
	got := r.until("failed", func(c chatReply) bool { return c.Trouble == "sign-in" })
	if got.Says != noWindowNotice || r.started() != 1 {
		t.Fatalf("%+v, %d starts", got, r.started())
	}
	// Signed in by hand in a terminal: "Thử lại" asks again.
	r.waitRun(runOff)
	r.says = nil
	r.must("retry")
	r.until("opened", func(c chatReply) bool { return c.Trouble == "" && c.State == "ready" })
	if r.started() != 2 {
		t.Fatal(r.started(), "starts")
	}
}

// The window stays open while the owner goes on: a run that is on has no
// trouble, however the window ends.
func TestSignInWindowLeftOpen(t *testing.T) {
	s := newSignIn()
	r := signRig(t, s)
	r.says = []string{signedOutLine}
	_, token := r.send("xin")
	r.turnedDown(token)
	r.must("signin")
	<-s.open
	r.says = nil // signed in, in the window
	r.must("retry")
	got := r.until("ready", func(c chatReply) bool { return c.State == "ready" })
	if got.Trouble != "" || got.Says != "" {
		t.Fatalf("on: %q %q", got.Trouble, got.Says)
	}
	s.ends <- errors.New("closed with an error")
	time.Sleep(50 * time.Millisecond)
	if got := r.state_(); got.State != "ready" || got.Trouble != "" {
		t.Fatalf("after the window: %s %q %q", got.State, got.Trouble, got.Says)
	}
	// Nor once the run is let go.
	r.release()
	if got := r.state_(); got.State != "idle" || got.Trouble != "" {
		t.Fatalf("released: %s %q", got.State, got.Trouble)
	}
}

// The same with the window still open when the run is let go.
func TestAnOpenSignInWindowIsNoTroubleOnceARunWasOn(t *testing.T) {
	s := newSignIn()
	r := signRig(t, s)
	r.says = []string{signedOutLine}
	_, token := r.send("xin")
	r.turnedDown(token)
	r.must("signin")
	<-s.open
	r.says = nil
	r.must("retry")
	r.until("ready", func(c chatReply) bool { return c.State == "ready" })
	r.release()
	if got := r.state_(); got.State != "idle" || got.Trouble != "" {
		t.Fatalf("released: %s %q", got.State, got.Trouble)
	}
}

// Nor does a window that ends while the next run is still starting.
func TestSignInWindowClosedWhileStarting(t *testing.T) {
	s := newSignIn()
	r := signRig(t, s)
	r.says = []string{signedOutLine}
	_, token := r.send("xin")
	r.turnedDown(token)
	r.must("signin")
	<-s.open
	r.says = nil
	arrived, release := r.hold(atReady)
	r.must("retry")
	r.arrive(arrived)
	s.ends <- errors.New("closed with an error")
	time.Sleep(50 * time.Millisecond)
	if got := r.state_(); got.Trouble != "" {
		t.Fatalf("starting: %q %q", got.Trouble, got.Says)
	}
	release()
	r.until("ready", func(c chatReply) bool { return c.State == "ready" && c.Trouble == "" })
}

// A run that is wanted while the one before it ends has no trouble of that one.
func TestTheNextRunHasNoTroubleOfTheEndedOne(t *testing.T) {
	r := signRig(t, newSignIn())
	r.says = []string{signedOutLine}
	ending, end := r.hold(atEnding)
	r.must("warm") // the owner types
	r.arrive(ending)
	starting, open := r.hold(atReady)
	r.must("warm") // and types on
	end()
	r.arrive(starting)
	if got := r.state_(); got.Trouble != "" || got.Says != "" || !got.Starting || r.started() != 2 {
		t.Fatalf("%q %q, starting %v, %d starts", got.Trouble, got.Says, got.Starting, r.started())
	}
	// Nor does the conversation get a notice of what a page or strip would say.
	if _, blocks, _ := r.read(); len(blocks) != 0 {
		t.Fatalf("%+v", blocks)
	}
	open()
	r.until("ready", func(c chatReply) bool { return c.State == "ready" && c.Trouble == "" })
}

// A CLI that would not be started is not opened in a window either, and the tab
// says why.
func TestSignInWithACLIThatWouldNotStart(t *testing.T) {
	s := newSignIn()
	r := signRig(t, s)
	r.says = []string{signedOutLine}
	_, token := r.send("xin")
	r.turnedDown(token)
	r.must("signin")
	<-s.open
	s.ends <- &Refused{Word: "check", Notice: "agy 9.9.9 chưa dùng được với Island.", Lock: true, Version: "9.9.9"}
	got := r.until("named", func(c chatReply) bool { return c.Trouble != "signing-in" })
	if got.Trouble != "check" || got.Version != "9.9.9" || r.started() != 1 {
		t.Fatalf("%+v, %d starts", got, r.started())
	}
}

func TestSignedOutWhileOpening(t *testing.T) {
	agent := newScriptAgent(t)
	r := newCLIRig(t, agent, "", func(c *Config) { c.Desktop = &Desktop{} })
	r.answer("một")
	r.must("chat-new")
	agent.fail("session/new", -32000)
	_, token := r.send("xin")
	r.until("refused", func(c chatReply) bool { return c.Turn.Token == token && c.Turn.State == "refused" })
	r.waitRun(runOff)
	got := r.state_()
	if got.Trouble != "sign-in" || got.State != "idle" || !slices.Contains(r.log(), "open-failed=sign-in") {
		t.Fatalf("%q %q %v", got.Trouble, got.State, r.log())
	}
	if _, blocks, _ := r.read(); len(blocks) != 0 {
		t.Fatalf("%+v", blocks)
	}
}

func TestRefusedStartsAreNamed(t *testing.T) {
	for _, c := range []struct {
		refused Refused
		state   string
	}{
		{Refused{Word: "check", Notice: "agy 9.9.9 chưa dùng được với Island.", Lock: true, Version: "9.9.9"}, "stopped"},
		{Refused{Word: "agy-missing", Notice: "thiếu", Lock: true}, "stopped"},
		{Refused{Word: "home", Notice: "nhà", Lock: true}, "stopped"},
		{Refused{Word: "ca", Notice: "chứng chỉ", Lock: true}, "stopped"},
		{Refused{Word: "timeout", Notice: "bận"}, "idle"},
		{Refused{Word: "memory", Notice: "bộ nhớ"}, "idle"},
	} {
		t.Run(c.refused.Word, func(t *testing.T) {
			r := newCLIRig(t, newScriptAgent(t), "", func(c *Config) { c.Desktop = &Desktop{} })
			first := r.answer("trước")
			r.release()
			refused := c.refused
			r.fails = []error{&refused}
			_, token := r.send("xin")
			got := r.turnedDown(token)
			if got.State != c.state || got.Trouble != refused.Word || got.Says != refused.Notice || got.Version != refused.Version ||
				got.Chat != first.Chat {
				t.Fatalf("%+v", got)
			}
			if _, blocks, _ := r.read(); len(blocks) != 2 {
				t.Fatalf("%+v", blocks)
			}
			// "Thử lại" starts one, and the trouble is over once it is ready.
			r.must("retry")
			got = r.until("ready", func(c chatReply) bool { return c.State == "ready" })
			if got.Trouble != "" || got.Says != "" || got.Version != "" || r.started() != 3 {
				t.Fatalf("%+v, %d starts", got, r.started())
			}
		})
	}
}

func TestLockedWalletWhileStarting(t *testing.T) {
	r := newCLIRig(t, newScriptAgent(t), "", func(c *Config) { c.Desktop = &Desktop{} })
	wallet := newSecrets(t, r.dial)
	wallet.locked.Store(true)
	arrived, release := r.hold(atReady)
	_, token := r.send("xin")
	r.arrive(arrived)
	r.until("waiting for the wallet", func(c chatReply) bool { return c.State == "connecting" && c.Trouble == "wallet" })
	wallet.locked.Store(false)
	release()
	if got := r.sent(token); got.Trouble != "" || wallet.other.Load() != 0 {
		t.Fatalf("%+v, %d other questions", got, wallet.other.Load())
	}
}

// The store's service may come only after the start has begun, as at the first
// use after a login, and the owner types the password while the CLI waits.
func TestWalletThatComesAndOpensWhileStarting(t *testing.T) {
	r := newCLIRig(t, newScriptAgent(t), "", func(c *Config) { c.Desktop = &Desktop{} })
	arrived, release := r.hold(atReady)
	_, token := r.send("xin")
	r.arrive(arrived)
	time.Sleep(100 * time.Millisecond) // the first question has no one to answer it
	wallet := newSecrets(t, r.dial)
	wallet.locked.Store(true)
	r.until("waiting for the wallet", func(c chatReply) bool { return c.State == "connecting" && c.Trouble == "wallet" })
	wallet.locked.Store(false)
	r.until("opened", func(c chatReply) bool { return c.State == "connecting" && c.Trouble == "" })
	release()
	r.sent(token)
	// No one asks once the run has started.
	time.Sleep(1200 * time.Millisecond)
	asked := wallet.asked.Load()
	time.Sleep(1200 * time.Millisecond)
	if now := wallet.asked.Load(); now != asked || wallet.other.Load() != 0 {
		t.Fatalf("%d then %d questions, %d others", asked, now, wallet.other.Load())
	}
}

// What a locked wallet ends is neither a sign-out nor a death.
func TestLockedWalletAfterAFailure(t *testing.T) {
	r := newCLIRig(t, newScriptAgent(t), "", func(c *Config) { c.Desktop = &Desktop{} })
	wallet := newSecrets(t, r.dial)
	wallet.locked.Store(true)
	r.says = []string{signedOutLine}
	r.fails = []error{}
	_, token := r.send("xin")
	if got := r.turnedDown(token); got.Trouble != "wallet" || got.Says != "" {
		t.Fatalf("%+v", got)
	}
	for _, fail := range []error{errors.New("a"), errors.New("b"), &Refused{Word: "timeout", Notice: "bận"}, errors.New("c")} {
		r.fails = []error{fail}
		_, token = r.send("xin")
		if got := r.turnedDown(token); got.State != "idle" || got.Trouble != "wallet" {
			t.Fatalf("%+v", got)
		}
	}
	wallet.locked.Store(false)
	r.says = []string{signedOutLine}
	_, token = r.send("xin")
	if got := r.turnedDown(token); got.Trouble != "sign-in" {
		t.Fatalf("%+v", got)
	}
}

// The trial's VM has its own window and no wallet of the owner's.
func TestTheTrialAsksNothingOfTheWallet(t *testing.T) {
	r := newCLIRig(t, newScriptAgent(t), "")
	wallet := newSecrets(t, r.dial)
	wallet.locked.Store(true)
	r.says = []string{signedOutLine}
	_, token := r.send("xin")
	got := r.turnedDown(token)
	if got.Trouble != "" || got.Says != "" || wallet.asked.Load() != 0 {
		t.Fatalf("%+v, asked %d", got, wallet.asked.Load())
	}
	if _, blocks, _ := r.read(); len(blocks) == 0 || blocks[len(blocks)-1].Text != signInNotice {
		t.Fatalf("%+v", blocks)
	}
	if _, name := r.call("signin"); name != "InvalidAction" {
		t.Fatal(name)
	}
}

// How to sign in differs: the trial's VM says it, the tab has no words for it.
func TestTheLoginHintComesFromTheCaller(t *testing.T) {
	dial := privateBus(t)
	b := New(dial(), Config{BusName: trialName, StateDir: t.TempDir(), RuntimeDir: t.TempDir(), Limit: 5,
		LoginHint: "lời của máy thử", Owner: func(dbus.Sender) bool { return true },
		Start: func(ctx context.Context, _, _ string) (*Run, error) {
			<-ctx.Done()
			return nil, ctx.Err()
		}})
	opening := make(chan struct{})
	b.turnStep = func(at string) {
		if at == "history" {
			close(opening)
		}
	}
	ctx, quit := context.WithCancel(context.Background())
	served := make(chan struct{})
	go func() { b.Serve(ctx); close(served) }()
	defer func() { quit(); <-served }()
	<-opening // requests made from here on wait for the history
	ui := chatUI{t: t, tr: b}
	got := ui.state()
	if got.State != "login" || got.Hint != "lời của máy thử" {
		t.Fatalf("%q %q", got.State, got.Hint)
	}
}
