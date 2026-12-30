package broker

import (
	"cmp"
	"context"
	"time"

	"github.com/godbus/dbus/v5"
)

const (
	notifyIface = "org.freedesktop.Notifications"
	notifyPath  = dbus.ObjectPath("/org/freedesktop/Notifications")

	// Fixed words: a notification carries nothing of a conversation.
	answeredText        = "Gemini đã trả lời xong"
	genericAnsweredText = "Đã có câu trả lời"
	cutText             = "Câu trả lời bị ngắt"
	unsentText          = "Tin nhắn chưa được gửi"
	openText            = "Mở"
	noteApp             = "Island AI"
	noteIcon            = "tools-wizard-symbolic"
	// The signal the Island hears when the owner asks for the conversation.
	openSignal = "OpenRequested"

	noteLimit = 5 * time.Second // of one job's calls
	// A server that takes longer than that has still put the notification up:
	// its ID is waited for, or nothing could take it away.
	notifyLimit = 30 * time.Second
)

// noteState is the one notification of the helper; under mu.
type noteState struct {
	owner     string // the unique name of the server that was asked
	id        uint32 // 0: none is up
	listening bool
	last      chan struct{} // closed when the latest job is done
	limit     time.Duration // instead of noteLimit; set by tests
}

// noteJobLocked runs f after the jobs before it, without any lock: a server that
// does not answer holds nothing but the next notification.
func (t *Broker) noteJobLocked(f func(context.Context)) {
	n := &t.desk.note
	before, done := n.last, make(chan struct{})
	n.last = done
	limit := cmp.Or(n.limit, noteLimit)
	go func() {
		defer close(done)
		if before != nil {
			<-before
		}
		ctx, cancel := context.WithTimeout(context.Background(), limit)
		defer cancel()
		f(ctx)
	}()
}

// answeredNotice avoids attributing Claude answers to Gemini while keeping
// notifications fixed and free of conversation or model details.
func answeredNotice(model string) string {
	if isClaudeModel(model) {
		return genericAnsweredText
	}
	return answeredText
}

// notifyLocked tells an owner who is not looking that an answer has ended. A
// tab that counts as seen only by its last word may be gone, with the Island
// that held it: that one is looked at again once the word is too old.
func (t *Broker) notifyLocked(text string) {
	if t.desk == nil {
		return
	}
	t.desk.ended++
	if t.seenLocked() {
		t.laterLocked(text, true)
		return
	}
	t.postLocked(text, true)
}

// laterLocked looks again after seenFor. Nothing comes of it if the owner has
// seen the conversation meanwhile, or another answer has ended.
func (t *Broker) laterLocked(text string, again bool) {
	ended, looked := t.desk.ended, t.desk.looked
	t.sup.after(seenFor+time.Second, func() {
		t.mu.Lock()
		defer t.mu.Unlock()
		if t.desk.ended == ended && t.desk.looked == looked {
			t.postLocked(text, again)
		}
	})
}

// postLocked puts the notification up. again: if there is no notification
// server just now, as while Plasma restarts, try once more later.
func (t *Broker) postLocked(text string, again bool) {
	if t.desk.off || t.signedOut || t.closing || t.voiceCtx.Err() != nil || t.seenLocked() {
		return
	}
	ended, looked := t.desk.ended, t.desk.looked
	t.listenLocked()
	t.noteJobLocked(func(ctx context.Context) {
		var owner string
		err := t.bus.BusObject().CallWithContext(ctx, "org.freedesktop.DBus.GetNameOwner", 0, notifyIface).Store(&owner)
		t.mu.Lock()
		n := &t.desk.note
		var replaces uint32
		if err == nil && n.owner == owner {
			replaces = n.id
		}
		// The owner may have come back meanwhile.
		stale := t.seenLocked()
		if err != nil && again && t.desk.ended == ended && t.desk.looked == looked {
			t.laterLocked(text, false)
		}
		t.mu.Unlock()
		if stale {
			return
		}
		var id uint32
		if err == nil {
			sent, cancel := context.WithTimeout(context.Background(), notifyLimit)
			defer cancel()
			err = t.bus.Object(owner, notifyPath).CallWithContext(sent, notifyIface+".Notify", dbus.FlagNoAutoStart,
				noteApp, replaces, noteIcon, text, "", []string{"default", openText, "open", openText},
				map[string]dbus.Variant{"desktop-entry": dbus.MakeVariant(noteApp), "urgency": dbus.MakeVariant(byte(1))},
				int32(-1)).Store(&id)
		}
		if err != nil {
			t.log("notify=failed")
			return
		}
		t.mu.Lock()
		defer t.mu.Unlock()
		n.owner, n.id = owner, id
		if t.seenLocked() {
			t.closeNoteLocked()
		}
	})
}

// closeNoteLocked takes the notification away.
func (t *Broker) closeNoteLocked() {
	t.noteJobLocked(func(ctx context.Context) {
		t.mu.Lock()
		owner, id := t.desk.note.owner, t.desk.note.id
		t.desk.note.id = 0
		t.mu.Unlock()
		if id != 0 {
			_ = t.bus.Object(owner, notifyPath).CallWithContext(ctx, notifyIface+".CloseNotification", dbus.FlagNoAutoStart, id).Err
		}
	})
}

// listenLocked hears the server's signals, from the first notification on.
func (t *Broker) listenLocked() {
	n := &t.desk.note
	if n.listening {
		return
	}
	n.listening = true
	ch := make(chan *dbus.Signal, 16)
	t.bus.Signal(ch)
	t.noteJobLocked(func(ctx context.Context) {
		for _, member := range []string{"ActionInvoked", "NotificationClosed"} {
			if t.bus.AddMatchSignalContext(ctx, dbus.WithMatchInterface(notifyIface), dbus.WithMatchMember(member)) != nil {
				t.log("notify=deaf")
			}
		}
	})
	go func() {
		defer t.bus.RemoveSignal(ch)
		for {
			select {
			case <-t.voiceCtx.Done():
				return
			case s, ok := <-ch:
				if !ok {
					return
				}
				t.noteSignal(s)
			}
		}
	}()
}

// noteSignal takes a word only from the server that was asked, about the
// notification that is up: any program on the bus can send a signal of this name.
func (t *Broker) noteSignal(s *dbus.Signal) {
	if s == nil || s.Path != notifyPath || len(s.Body) != 2 {
		return
	}
	id, ok := s.Body[0].(uint32)
	if ok && t.openAsked(s, id) {
		t.step("open")
		if err := t.bus.Emit("/Chat", t.name+"."+openSignal); err != nil {
			t.log("notify=open-failed")
		}
	}
}

// openAsked takes the signal and reports whether it asks for the conversation.
func (t *Broker) openAsked(s *dbus.Signal, id uint32) bool {
	t.mu.Lock()
	defer t.mu.Unlock()
	n := &t.desk.note
	if id == 0 || s.Sender != n.owner || id != n.id {
		return false
	}
	switch s.Name {
	case notifyIface + ".NotificationClosed":
		n.id = 0
	case notifyIface + ".ActionInvoked":
		key, _ := s.Body[1].(string)
		return key == "open" || key == "default"
	}
	return false
}
