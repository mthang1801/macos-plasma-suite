package broker

import (
	"context"
	"errors"
	"time"

	"github.com/godbus/dbus/v5"
)

// What keeps the desktop's helper from working is a word of the reply, and the
// tab has a page or a strip for it, so the conversation gets no notice of it.
// The words are "sign-in", "signing-in", "wallet", "unfinished" and those of
// Refused.

const noWindowNotice = "Không mở được cửa sổ đăng nhập. Hãy chạy lệnh agy login trong terminal."

type trouble struct {
	word, says, version string
}

// troubleViewLocked is the trouble as the tab hears it.
func (t *Broker) troubleViewLocked() trouble {
	d := t.desk
	switch {
	case d.off && d.unfinished:
		return trouble{word: "unfinished"}
	case d.off, t.sup.state == runOn: // a run that is on has none
		return trouble{}
	// An open window is what is being done about the sign-in, not a trouble
	// after a run has got past it.
	case d.signing && d.trouble.word == "sign-in":
		return trouble{word: "signing-in"}
	// The helper keeps it as a sign-out, so that "signin" is still taken. Says
	// beside "wallet" tells the tab to offer that too.
	case d.trouble.says == noStoreLine:
		return trouble{word: "wallet", says: noStoreLine}
	}
	return d.trouble
}

// troubledLocked names the trouble of a run that did not start or go on. It
// reports whether the tab has words for it.
func (t *Broker) troubledLocked(failure string, refused *Refused) bool {
	if t.desk == nil {
		return false
	}
	var now trouble
	switch {
	case failure == "wallet":
		now = trouble{word: "wallet"}
	case refused != nil:
		now = trouble{refused.Word, refused.Notice, refused.Version}
	case failure == "sign-in":
		now = trouble{word: "sign-in", says: signInNotice}
	default:
		return false
	}
	if !t.desk.off {
		t.desk.trouble = now
	}
	return true
}

// noStoreLine says of a CLI's sign-out that no password store is running, so it
// may be signed in all the same.
const noStoreLine = "KWallet đang khóa hoặc chưa chạy."

// walletEvery is how often the store is asked while a run starts.
const walletEvery = time.Second

// Ask only the daemon until a store owns the name. A failed probe proves neither state.
func (t *Broker) walletState(within context.Context) (locked, missing bool) {
	ctx, cancel := context.WithTimeout(within, 2*time.Second)
	defer cancel()
	const name = "org.freedesktop.secrets"
	var owned bool
	err := t.bus.BusObject().CallWithContext(ctx, "org.freedesktop.DBus.NameHasOwner", 0, name).Store(&owned)
	if err != nil || !owned {
		return false, err == nil
	}
	// The owner can go away between the two calls.
	var v dbus.Variant
	err = t.bus.Object(name, "/org/freedesktop/secrets/aliases/default").CallWithContext(ctx,
		"org.freedesktop.DBus.Properties.Get", dbus.FlagNoAutoStart, "org.freedesktop.Secret.Collection", "Locked").Store(&v)
	locked, _ = v.Value().(bool)
	return err == nil && locked, false
}

// watchWallet says of run n, for as long as it starts, whether the store waits
// for the owner's password. The store may come only after the start has begun.
func (t *Broker) watchWallet(ctx context.Context, n int) {
	defer t.sup.done.Done()
	tick := time.NewTicker(walletEvery)
	defer tick.Stop()
	for {
		locked, _ := t.walletState(ctx)
		t.mu.Lock()
		starting := t.sup.run == n && t.sup.state == runStarting && !t.desk.off
		switch {
		case !starting:
		case locked:
			t.desk.trouble = trouble{word: "wallet"}
		case t.desk.trouble.word == "wallet":
			t.desk.trouble = trouble{}
		}
		t.mu.Unlock()
		if !starting {
			return
		}
		select {
		case <-ctx.Done():
			return
		case <-tick.C:
		}
	}
}

// blameWallet names a locked store as the reason where a run ended for one that
// a locked store gives too, and a store that is not running where the CLI says
// it is signed out.
func (t *Broker) blameWallet(failure string, refused *Refused) (string, *Refused) {
	switch {
	case t.desk == nil, t.sup.over.Err() != nil:
	case refused != nil && refused.Word != "timeout":
	case refused == nil && failure != "sign-in" && failure != "transport" && failure != "timeout":
	default:
		t.mu.Lock()
		released := t.sup.released
		// Where a session could not be opened, the tab was told then, and the
		// run ends for another reason.
		signedOut := refused == nil && (failure == "sign-in" || t.desk.trouble.word == "sign-in")
		t.mu.Unlock()
		if released {
			break
		}
		locked, missing := t.walletState(context.Background())
		switch {
		case locked:
			return "wallet", nil
		case signedOut && missing:
			t.mu.Lock()
			if !t.desk.off {
				t.desk.trouble = trouble{word: "sign-in", says: noStoreLine}
			}
			t.mu.Unlock()
			if failure == "sign-in" { // or the words for a sign-out replace these
				refused = &Refused{Word: "sign-in", Notice: noStoreLine}
			}
		}
	}
	return failure, refused
}

// signInLocked opens the window where the owner signs in, one at a time, and tries
// once more when it is closed. mu is held.
func (t *Broker) signInLocked() {
	d, s := t.desk, t.sup
	if d.signing {
		return
	}
	d.signing = true
	d.trouble = trouble{word: "sign-in", says: signInNotice}
	go func() {
		err := d.SignIn(s.over)
		t.mu.Lock()
		defer t.mu.Unlock()
		d.signing = false
		if s.over.Err() != nil || d.off {
			return
		}
		// A run that is on, or about to be, speaks for itself.
		if err != nil && (s.state == runStarting || s.state == runOn) {
			t.log("signin=failed")
			return
		}
		var refused *Refused
		if errors.As(err, &refused) {
			d.trouble = trouble{refused.Word, refused.Notice, refused.Version}
			return
		}
		if err != nil {
			t.log("signin=failed")
			d.trouble = trouble{word: "sign-in", says: noWindowNotice}
			return
		}
		d.trouble = trouble{}
		s.cold = false
		t.wantLocked()
	}()
}
