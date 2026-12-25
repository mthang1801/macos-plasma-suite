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

// walletEvery is how often the store is asked while a run starts.
const walletEvery = time.Second

// walletLocked asks the password store whether its default collection is
// locked. It is the only question the helper may ask of the store: it reads no
// secret, opens no prompt and does not start a store that is not there.
func (t *Broker) walletLocked(within context.Context) bool {
	ctx, cancel := context.WithTimeout(within, 2*time.Second)
	defer cancel()
	var v dbus.Variant
	err := t.bus.Object("org.freedesktop.secrets", "/org/freedesktop/secrets/aliases/default").CallWithContext(ctx,
		"org.freedesktop.DBus.Properties.Get", dbus.FlagNoAutoStart, "org.freedesktop.Secret.Collection", "Locked").Store(&v)
	locked, _ := v.Value().(bool)
	return err == nil && locked
}

// watchWallet says of run n, for as long as it starts, whether the store waits
// for the owner's password. The store may come only after the start has begun.
func (t *Broker) watchWallet(ctx context.Context, n int) {
	defer t.sup.done.Done()
	tick := time.NewTicker(walletEvery)
	defer tick.Stop()
	for {
		locked := t.walletLocked(ctx)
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
// a locked store gives too.
func (t *Broker) blameWallet(failure string, refused *Refused) (string, *Refused) {
	switch {
	case t.desk == nil, t.sup.over.Err() != nil:
	case refused != nil && refused.Word != "timeout":
	case refused == nil && failure != "sign-in" && failure != "transport" && failure != "timeout":
	default:
		t.mu.Lock()
		released := t.sup.released
		t.mu.Unlock()
		if !released && t.walletLocked(context.Background()) {
			return "wallet", nil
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
