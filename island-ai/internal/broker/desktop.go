package broker

import (
	"context"
	"encoding/json"
	"strings"
	"sync"
	"time"

	"github.com/godbus/dbus/v5"
)

// Desktop is what only the helper on the owner's desktop does.
type Desktop struct {
	Forget func() error                // removes the folder of the CLI
	SignIn func(context.Context) error // opens a window to sign in, returns once it is closed
	// Clean removes the CLI's copies, while no CLI runs, and says which are gone
	// for good. It returns soon after ctx ends.
	Clean func(ctx context.Context, copies []Copy) (gone []bool)
	// CheckUpdate returns the verified installed CLI version and latest available version.
	// It returns soon after ctx ends.
	CheckUpdate func(ctx context.Context) (installed, latest string)
}

// A tab that has not been heard from for this long is not seen.
const seenFor = 10 * time.Second

// desk is the broker's part of the desktop; under mu.
type desk struct {
	Desktop
	seen  bool      // the tab is on show, as it last said
	heard time.Time // when it last said so or asked for the page
	note  noteState
	// For a notification that waits: the answers that ended, and the words of
	// the tab that show the owner had the conversation in front of them.
	ended, looked int

	switching  sync.Mutex  // one disconnect or connect at a time
	off        bool        // disconnected; under mu
	unfinished bool        // the CLI's folder is still there
	trouble    trouble     // of the last start; under mu
	signing    bool        // the sign-in window is open; under mu
	clean      cleaning    // the copies of deleted conversations (clean.go)
	update     updateState // CLI update check state; under mu

	compact compactState // CompactBusyChanged emitter state; under mu
}

// dispatchDesktop takes "seen:" and notes that a tab is there.
func (t *Broker) dispatchDesktop(request string) (handled bool, reply string, derr *dbus.Error) {
	if strings.HasPrefix(request, "poll:") {
		t.mu.Lock()
		t.desk.heard = t.clock()
		t.mu.Unlock()
		return false, "", nil
	}
	if request == "quick-list" {
		reply, derr = t.listQuickActions()
		return true, reply, derr
	}
	if strings.HasPrefix(request, "quick-list:") {
		return true, "", busError("InvalidAction")
	}
	if strings.HasPrefix(request, "quick-save:") {
		reply, derr = t.saveQuickActions(strings.TrimPrefix(request, "quick-save:"))
		return true, reply, derr
	}
	if strings.HasPrefix(request, "style-get:") {
		reply, derr = t.getReplyStyle(strings.TrimPrefix(request, "style-get:"))
		return true, reply, derr
	}
	if strings.HasPrefix(request, "style-set:") {
		reply, derr = t.setReplyStyle(strings.TrimPrefix(request, "style-set:"))
		return true, reply, derr
	}
	switch request {
	case "seen:0", "seen:1":
	case "signin":
		t.mu.Lock()
		defer t.mu.Unlock()
		d := t.desk
		if d.SignIn == nil || d.off || d.trouble.word != "sign-in" && !d.signing {
			return true, "", busError("InvalidAction")
		}
		t.signInLocked()
		data, _ := json.Marshal(t.copyView())
		return true, string(data), nil
	case "clean-close":
		t.closeUnclean()
		t.mu.Lock()
		defer t.mu.Unlock()
		data, _ := json.Marshal(t.copyView())
		return true, string(data), nil
	case "logout":
		reply, derr = t.disconnect()
		return true, reply, derr
	case "connect":
		reply, derr = t.connect()
		return true, reply, derr
	case "stop": // the trial's word for its end; the desktop's helper stays
		return true, "", busError("InvalidAction")
	default:
		return false, "", nil
	}
	t.mu.Lock()
	d := t.desk
	was := d.seen
	seen := request == "seen:1"
	d.seen, d.heard = seen, t.clock()
	// Leaving the tab counts too: they were on it until now.
	if (was || d.seen) && !t.screenLocked {
		d.looked++
	}
	if d.seen && !t.screenLocked {
		t.closeNoteLocked()
	}
	var (
		updateFn     func(context.Context) (string, string)
		updateCtx    context.Context
		updateCancel context.CancelFunc
		updateDone   chan struct{}
	)
	if seen {
		updateFn, updateCtx, updateCancel, updateDone = t.beginUpdateCheckLocked()
	}
	data, _ := json.Marshal(t.copyView())
	t.mu.Unlock()
	if updateFn != nil {
		go t.runUpdateCheck(updateFn, updateCtx, updateCancel, updateDone)
	}
	return true, string(data), nil
}

// pagedLocked notes that a page went to the tab: after the reply was built, so
// the one that carries an answer comes after its end.
func (t *Broker) pagedLocked() {
	if t.desk != nil && t.desk.seen && !t.screenLocked {
		t.desk.looked++
	}
}

// seenLocked reports whether the owner has the conversation in front of them.
func (t *Broker) seenLocked() bool {
	return t.desk.seen && !t.screenLocked && t.clock().Sub(t.desk.heard) <= seenFor
}
