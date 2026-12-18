package main

import (
	"context"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/godbus/dbus/v5"
)

func TestWindowChallenge(t *testing.T) {
	for _, reason := range []string{"wrong process", "wrong connection", "forged", "moved", "expired", "new login", "new epoch", "cancelled", "replay"} {
		t.Run(reason, func(t *testing.T) {
			ctx, stop := context.WithCancel(t.Context())
			defer stop()
			alive := true
			now := time.Now()
			scope := login{"a", 1}
			w := newReview(ctx, scope, func(peer dbus.Sender) bool { return alive && peer != ":1.3" })
			w.clock = func() time.Time { return now }
			if token := w.issue(":1.3"); token != "" {
				t.Fatal("wrong process received challenge")
			}
			token := w.issue(":1.1")
			if token == "" || w.issue(":1.1") != "" {
				t.Fatal("expected exactly one challenge")
			}
			peer := dbus.Sender(":1.1")
			switch reason {
			case "wrong process":
				peer = ":1.3"
			case "wrong connection":
				peer = ":1.2"
			case "forged":
				token += "X"
			case "moved":
				alive = false
			case "expired":
				now = now.Add(5 * time.Second)
			case "new login":
				scope.profile = "b"
			case "new epoch":
				scope.epoch++
			case "cancelled":
				stop()
			case "replay":
				if !w.consume(peer, token, scope) {
					t.Fatal("valid proof refused")
				}
			}
			if w.consume(peer, token, scope) {
				t.Fatal("invalid proof accepted")
			}
		})
	}
}

func TestSimultaneousProofs(t *testing.T) {
	scope := login{"a", 1}
	w := newReview(t.Context(), scope, func(dbus.Sender) bool { return true })
	token := w.issue(":1.1")
	var accepted atomic.Int32
	var wg sync.WaitGroup
	for range 16 {
		wg.Go(func() {
			if w.consume(":1.1", token, scope) {
				accepted.Add(1)
			}
		})
	}
	wg.Wait()
	if accepted.Load() != 1 {
		t.Fatal("expected one winner")
	}
}

func TestMissingRuntime(t *testing.T) {
	if err := checkRuntime(t.TempDir() + "/missing"); err == nil {
		t.Fatal("missing runtime passed preflight")
	}
}
