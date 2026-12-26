package broker

import (
	"slices"
	"sync/atomic"
	"testing"
	"time"

	"github.com/godbus/dbus/v5"
)

type noteCall struct {
	app                 string
	replaces, id        uint32
	icon, summary, body string
	actions             []string
	hints               map[string]dbus.Variant
	expire              int32
}

// noteServer stands in for the desktop's notification server.
type noteServer struct {
	t      *testing.T
	conn   *dbus.Conn
	calls  chan noteCall
	closed chan uint32
	last   uint32       // only Notify writes it, one call at a time
	slow   atomic.Int64 // how long Notify takes to answer
}

func (n *noteServer) Notify(app string, replaces uint32, icon, summary, body string,
	actions []string, hints map[string]dbus.Variant, expire int32) (uint32, *dbus.Error) {
	id := replaces
	if id == 0 {
		n.last++
		id = n.last
	}
	n.calls <- noteCall{app, replaces, id, icon, summary, body, actions, hints, expire}
	time.Sleep(time.Duration(n.slow.Load()))
	return id, nil
}

func (n *noteServer) CloseNotification(id uint32) *dbus.Error {
	n.closed <- id
	return nil
}

func newNoteServer(t *testing.T, dial func() *dbus.Conn) *noteServer {
	t.Helper()
	n := &noteServer{t: t, conn: dial(), calls: make(chan noteCall, 16), closed: make(chan uint32, 16)}
	if err := n.conn.Export(n, "/org/freedesktop/Notifications", "org.freedesktop.Notifications"); err != nil {
		t.Fatal(err)
	}
	if _, err := n.conn.RequestName("org.freedesktop.Notifications", dbus.NameFlagDoNotQueue); err != nil {
		t.Fatal(err)
	}
	return n
}

func (n *noteServer) none(why string) {
	n.t.Helper()
	select {
	case c := <-n.calls:
		n.t.Fatalf("%s: %+v", why, c)
	case <-time.After(200 * time.Millisecond):
	}
}

func (n *noteServer) got() noteCall {
	n.t.Helper()
	select {
	case c := <-n.calls:
		return c
	case <-time.After(3 * time.Second):
		n.t.Fatal("no notification")
		return noteCall{}
	}
}

func (n *noteServer) gone() uint32 {
	n.t.Helper()
	select {
	case id := <-n.closed:
		return id
	case <-time.After(3 * time.Second):
		n.t.Fatal("the notification stayed")
		return 0
	}
}

// openRequests listens for what the helper asks the Island to open.
func openRequests(t *testing.T, dial func() *dbus.Conn) <-chan *dbus.Signal {
	t.Helper()
	c := dial()
	all, ch := make(chan *dbus.Signal, 16), make(chan *dbus.Signal, 16)
	c.Signal(all)
	if err := c.AddMatchSignal(dbus.WithMatchInterface(trialName), dbus.WithMatchMember("OpenRequested")); err != nil {
		t.Fatal(err)
	}
	go func() {
		for s := range all { // closed with the connection
			if s.Name == trialName+".OpenRequested" {
				ch <- s
			}
		}
	}()
	return ch
}

func onDesktop(c *Config) { c.Desktop = &Desktop{} }

func TestNotifiesOnlyWhenUnseen(t *testing.T) {
	agent := newScriptAgent(t)
	r := newCLIRig(t, agent, "", onDesktop)
	srv := newNoteServer(t, r.dial)

	r.must("seen:1")
	r.answer("đang xem")
	r.must("seen:0")
	r.answer("đã rời đi")
	// Sends go out in order: a first one for the watched answer would come first.
	first := srv.got()
	want := []string{"default", "Mở", "open", "Mở"}
	if first.summary != "Gemini đã trả lời xong" || first.body != "" || first.replaces != 0 || first.app != "Island AI" ||
		!slices.Equal(first.actions, want) || first.expire != -1 {
		t.Fatalf("%+v", first)
	}
	if first.hints["desktop-entry"].Value() != "Island AI" || first.hints["urgency"].Value() != byte(1) || len(first.hints) != 2 {
		t.Fatalf("%v", first.hints)
	}

	r.answer("vẫn vắng")
	if second := srv.got(); second.replaces != first.id {
		t.Fatalf("a second notification beside the first: %+v", second)
	}
	r.must("seen:1")
	if id := srv.gone(); id != first.id {
		t.Fatal(id)
	}

	// A tab that stops polling has been left, whatever it said last.
	arrived, release := agent.hang("session/prompt")
	r.send("rồi đi pha trà")
	r.arrive(arrived)
	r.advance(11 * time.Second)
	release()
	if c := srv.got(); c.summary != "Gemini đã trả lời xong" || c.replaces != 0 {
		t.Fatalf("%+v", c)
	}
	r.until("sent", func(c chatReply) bool { return c.State == "ready" && c.Live == "" })
	r.must("seen:1")
	srv.gone()

	// A locked screen is not seen, though the tab is on it.
	r.tr.handleScreenLock(true)
	r.answer("màn hình khóa")
	srv.got()
	r.tr.handleScreenLock(false)
	r.must("seen:1")
	srv.gone()
}

func TestNotifiesAFailureAndNotAStop(t *testing.T) {
	agent := newScriptAgent(t)
	r := newCLIRig(t, agent, "", onDesktop)
	srv := newNoteServer(t, r.dial)
	r.must("seen:1")
	r.answer("mở đầu")
	r.must("seen:0")

	// The owner stopped it, though the CLI had finished before it heard.
	arrived, release := agent.hang("session/prompt")
	r.send("thôi")
	r.arrive(arrived)
	r.until("streaming", func(c chatReply) bool { return c.State == "streaming" })
	stopping, deliver := r.hold("cancel")
	done := r.background("cancel")
	r.arrive(stopping)
	release()
	r.until("answered", func(c chatReply) bool { return c.State == "ready" && c.Live == "" })
	deliver()
	<-done

	// The CLI died in the middle of one.
	arrived, release = agent.hang("session/prompt")
	defer release()
	r.send("dài")
	r.arrive(arrived)
	r.until("streaming", func(c chatReply) bool { return c.State == "streaming" })
	r.lastRun().die()
	if c := srv.got(); c.summary != "Câu trả lời bị ngắt" || c.body != "" || c.replaces != 0 {
		t.Fatalf("%+v", c)
	}

	// A message that no CLI could be started for was never sent.
	r.waitRun(runOff)
	r.fails = []error{&Refused{Word: "home", Notice: "x"}}
	r.send("tiếp")
	wantActions := []string{"default", "Mở", "open", "Mở"}
	if c := srv.got(); c.summary != "Tin nhắn chưa được gửi" || c.body != "" || c.replaces == 0 ||
		c.app != "Island AI" || !slices.Equal(c.actions, wantActions) || c.expire != -1 {
		t.Fatalf("%+v", c)
	}
}

// A message the owner cancelled before it was sent gives no notification.
func TestCancelledBeforeSentDoesNotNotify(t *testing.T) {
	r := newCLIRig(t, newScriptAgent(t), "", onDesktop)
	srv := newNoteServer(t, r.dial)
	r.must("seen:0")

	arrived, release := r.hold(atStart)
	defer release()
	_, token := r.send("thôi sớm")
	r.arrive(arrived)
	got := r.must("cancel")
	if got.Turn.Token != token || got.Turn.State != "refused" || got.Turn.Reason != reasonCancelled || got.State != "idle" {
		t.Fatalf("after cancel: %q %+v", got.State, got.Turn)
	}
	release()
	srv.none("cancelled before it was sent")
	// A later answer is still the first notification (replaces 0), so no
	// notification for the cancel was queued behind it either.
	r.answer("câu sau")
	if c := srv.got(); c.summary != answeredText || c.replaces != 0 {
		t.Fatalf("%+v", c)
	}
}

func TestOnlyTheServersActionOpens(t *testing.T) {
	r := newCLIRig(t, newScriptAgent(t), "", onDesktop)
	srv := newNoteServer(t, r.dial)
	opened := openRequests(t, r.dial)
	r.must("seen:0")
	r.answer("một")
	note := srv.got()
	r.answer("hai") // the first call has returned once the second arrives
	srv.got()

	emit := func(c *dbus.Conn, id uint32, key string) {
		t.Helper()
		if err := c.Emit("/org/freedesktop/Notifications", "org.freedesktop.Notifications.ActionInvoked", id, key); err != nil {
			t.Fatal(err)
		}
	}
	quiet := func(why string) {
		t.Helper()
		select {
		case s := <-opened:
			t.Fatal(why, s.Body)
		case <-time.After(200 * time.Millisecond):
		}
	}
	emit(r.dial(), note.id, "open")
	quiet("another program's word was taken")
	emit(srv.conn, note.id+7, "open")
	quiet("another program's notification")
	emit(srv.conn, note.id, "nonsense")
	quiet("an action that was not offered")
	for _, key := range []string{"open", "default"} {
		emit(srv.conn, note.id, key)
		select {
		case s := <-opened:
			if s.Path != "/Chat" {
				t.Fatal(s.Path)
			}
		case <-time.After(3 * time.Second):
			t.Fatal("nothing asks for the Island after " + key)
		}
	}
}

// A desktop without a notification server loses the notification and nothing else.
func TestNoNotificationServer(t *testing.T) {
	r := newCLIRig(t, newScriptAgent(t), "", onDesktop)
	r.must("seen:0")
	r.answer("một")
	for deadline := time.Now().Add(3 * time.Second); !slices.Contains(r.log(), "notify=failed"); time.Sleep(time.Millisecond) {
		if time.Now().After(deadline) {
			t.Fatal(r.log())
		}
	}
	r.answer("hai")
}

// endedUnasked has a message answered while the tab says nothing more.
func endedUnasked(r *cliRig, agent *scriptAgent) {
	r.t.Helper()
	arrived, release := agent.hang("session/prompt")
	r.send("hỏi")
	r.arrive(arrived)
	r.must("seen:1") // the last word before the answer ends
	release()
	for deadline := time.Now().Add(5 * time.Second); ; time.Sleep(time.Millisecond) {
		r.tr.mu.Lock()
		over := r.tr.live == nil && r.tr.view.State == "ready"
		r.tr.mu.Unlock()
		if over {
			return
		}
		if time.Now().After(deadline) {
			r.t.Fatal("no answer")
		}
	}
}

// Plasma may die with the tab on screen: its last word still counts for a while.
func TestATabThatIsGoneIsNotified(t *testing.T) {
	agent := newScriptAgent(t)
	r := newCLIRig(t, agent, "", onDesktop)
	srv := newNoteServer(t, r.dial)
	endedUnasked(r, agent)
	srv.none("while the tab counts as seen")
	r.advance(seenFor + time.Second)
	if c := srv.got(); c.summary != "Gemini đã trả lời xong" {
		t.Fatalf("%+v", c)
	}
	r.advance(time.Hour)
	srv.none("twice for one answer")
}

// Any sign that the owner had the answer in front of them ends that.
func TestATabThatIsThereIsNotNotified(t *testing.T) {
	for name, word := range map[string]string{"asks for the page": "poll:0:0", "is left": "seen:0"} {
		t.Run(name, func(t *testing.T) {
			agent := newScriptAgent(t)
			r := newCLIRig(t, agent, "", onDesktop)
			srv := newNoteServer(t, r.dial)
			endedUnasked(r, agent)
			r.must(word)
			r.advance(seenFor + time.Second)
			srv.none("the owner has seen it")
		})
	}
}

// Plasma restarting has no notification server for a moment.
func TestNotifiesAgainWhenTheServerComesBack(t *testing.T) {
	for name, look := range map[string]bool{"unseen": false, "seen meanwhile": true} {
		t.Run(name, func(t *testing.T) {
			r := newCLIRig(t, newScriptAgent(t), "", onDesktop)
			r.must("seen:0")
			r.answer("một")
			for deadline := time.Now().Add(3 * time.Second); !slices.Contains(r.log(), "notify=failed"); time.Sleep(time.Millisecond) {
				if time.Now().After(deadline) {
					t.Fatal(r.log())
				}
			}
			srv := newNoteServer(t, r.dial)
			if look {
				r.must("seen:1")
				r.must("seen:0")
				r.advance(seenFor + time.Second)
				srv.none("the owner has seen it")
				return
			}
			// A tab that says it is hidden has seen nothing.
			r.must("poll:0:0")
			r.advance(seenFor + time.Second)
			if c := srv.got(); c.summary != "Gemini đã trả lời xong" {
				t.Fatalf("%+v", c)
			}
			r.advance(time.Hour)
			srv.none("twice for one answer")
		})
	}
}

// A server that is slow to answer still gets its notification taken away.
func TestASlowServersNotificationIsKept(t *testing.T) {
	r := newCLIRig(t, newScriptAgent(t), "", onDesktop)
	srv := newNoteServer(t, r.dial)
	const slow = 600 * time.Millisecond
	srv.slow.Store(int64(slow))
	r.tr.mu.Lock()
	r.tr.desk.note.limit = 200 * time.Millisecond
	r.tr.mu.Unlock()
	r.must("seen:0")
	r.answer("một")
	note := srv.got()
	time.Sleep(slow + 200*time.Millisecond)
	r.must("seen:1")
	if id := srv.gone(); id != note.id {
		t.Fatal(id)
	}
}

// Nothing waits for the signal to leave.
func TestOpeningHoldsNoLock(t *testing.T) {
	r := newCLIRig(t, newScriptAgent(t), "", onDesktop)
	srv := newNoteServer(t, r.dial)
	r.must("seen:0")
	r.answer("một")
	note := srv.got()
	r.answer("hai") // the first call has returned once the second arrives
	srv.got()
	arrived, release := r.hold("open")
	defer release()
	if err := srv.conn.Emit("/org/freedesktop/Notifications", "org.freedesktop.Notifications.ActionInvoked", note.id, "open"); err != nil {
		t.Fatal(err)
	}
	r.arrive(arrived)
	done := make(chan struct{})
	go func() { r.tr.Dispatch(":1.1", "poll:0:0"); close(done) }()
	select {
	case <-done:
	case <-time.After(3 * time.Second):
		t.Fatal("the broker is held while the signal is sent")
	}
}

// The trial in the VM has no tab to report and nothing to notify.
func TestTheTrialDoesNotNotify(t *testing.T) {
	r := newCLIRig(t, newScriptAgent(t), "")
	srv := newNoteServer(t, r.dial)
	if _, name := r.call("seen:0"); name != "InvalidAction" {
		t.Fatal(name)
	}
	r.answer("một")
	select {
	case c := <-srv.calls:
		t.Fatalf("%+v", c)
	case <-time.After(200 * time.Millisecond):
	}
}
