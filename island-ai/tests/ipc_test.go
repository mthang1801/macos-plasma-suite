package tests

import (
	"os"
	"strings"
	"testing"
	"time"

	"github.com/godbus/dbus/v5"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/ipc"
)

func connect(t *testing.T) *dbus.Conn {
	t.Helper()
	if os.Getenv("HOME") != "/home/test" || os.Getenv("DBUS_SESSION_BUS_ADDRESS") == "" {
		t.Fatal("use test-offline.sh")
	}
	c, err := dbus.Connect(os.Getenv("DBUS_SESSION_BUS_ADDRESS"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		if err := c.Close(); err != nil {
			t.Error(err)
		}
	})
	return c
}

const iface = "com.macosglass.IslandAI1"
const path = "/com/macosglass/IslandAI1"

func TestSessionBoundToPeerAndProfile(t *testing.T) {
	server, ui, other := connect(t), connect(t), connect(t)
	_, err := ipc.Export(server, ui.Names()[0])
	if err != nil {
		t.Fatal(err)
	}
	obj := ui.Object(iface, path)
	var session string
	var caps map[string]dbus.Variant
	if err := obj.Call(iface+".Open", 0, uint32(1), "request").Store(&session, &caps); err != nil || session == "" {
		t.Fatalf("open: %v", err)
	}
	var current string
	if err := obj.Call(iface+".SignIn", 0, session, "profile-A").Store(&current); err != nil || current == session {
		t.Fatalf("sign in: %v", err)
	}
	if other.Object(iface, path).Call(iface+".Logout", 0, current).Err == nil {
		t.Fatal("stolen session accepted")
	}
	var next string
	if err := obj.Call(iface+".SwitchProfile", 0, current, "profile-B").Store(&next); err != nil || next == current {
		t.Fatalf("switch: %v", err)
	}
	if obj.Call(iface+".Logout", 0, current).Err == nil {
		t.Fatal("old session accepted")
	}
	var locked bool
	if err := obj.Call(iface+".Logout", 0, next).Store(&locked); err != nil || !locked {
		t.Fatalf("logout: %v", err)
	}
	if obj.Call(iface+".SignIn", 0, next, "profile-A").Err == nil {
		t.Fatal("session survived logout")
	}
}

func TestLocalResultOnlyReachesCurrentClient(t *testing.T) {
	server, ui, other := connect(t), connect(t), connect(t)
	session, err := ipc.Export(server, ui.Names()[0])
	if err != nil {
		t.Fatal(err)
	}
	watch := func(c *dbus.Conn) chan *dbus.Signal {
		ch := make(chan *dbus.Signal, 4)
		c.Signal(ch)
		if err := c.AddMatchSignal(dbus.WithMatchInterface(iface)); err != nil {
			t.Fatal(err)
		}
		return ch
	}
	recipient, observer := watch(ui), watch(other)
	obj := ui.Object(iface, path)
	var handle string
	var caps map[string]dbus.Variant
	if err := obj.Call(iface+".Open", 0, uint32(1), "request").Store(&handle, &caps); err != nil {
		t.Fatal(err)
	}
	if err := obj.Call(iface+".SignIn", 0, handle, "profile-A").Store(&handle); err != nil {
		t.Fatal(err)
	}
	if err := session.LocalResult(handle, "task", 1, "fixture-only"); err != nil {
		t.Fatal(err)
	}
	if err := server.Emit(path, iface+".Barrier"); err != nil {
		t.Fatal(err)
	}
	receive := func(ch chan *dbus.Signal) *dbus.Signal {
		select {
		case sig := <-ch:
			return sig
		case <-time.After(2 * time.Second):
			t.Fatal("missing D-Bus signal")
			return nil
		}
	}
	sig := receive(recipient)
	if sig.Name != iface+".TaskEvent" || len(sig.Body) != 4 || sig.Body[0] != "task" || sig.Body[1] != uint32(1) || sig.Body[2] != "local_result" {
		t.Fatalf("unexpected event %v", sig)
	}
	fields := sig.Body[3].(map[string]dbus.Variant)
	if fields["local_only"].Value() != true || fields["text"].Value() != "fixture-only" {
		t.Fatal("invalid local result")
	}
	if got := receive(observer); got.Name != iface+".Barrier" {
		t.Fatal("event leaked to second subscriber")
	}
	if err := obj.Call(iface+".Logout", 0, handle).Err; err != nil {
		t.Fatal(err)
	}
	if err := session.LocalResult(handle, "task", 2, "late"); err == nil {
		t.Fatal("late event accepted")
	}
}

func TestRepeatedLoginInvalidatesPendingResults(t *testing.T) {
	server, ui := connect(t), connect(t)
	s, err := ipc.Export(server, ui.Names()[0])
	if err != nil {
		t.Fatal(err)
	}
	obj := ui.Object(iface, path)
	if obj.Call(iface+".Open", 0, uint32(2), "unknown").Err == nil {
		t.Fatal("unsupported protocol")
	}
	var handle string
	var caps map[string]dbus.Variant
	if err := obj.Call(iface+".Open", 0, uint32(1), "open").Store(&handle, &caps); err != nil {
		t.Fatal(err)
	}
	if err := obj.Call(iface+".SignIn", 0, handle, "profile-A").Store(&handle); err != nil {
		t.Fatal(err)
	}
	old := handle
	if err := s.LocalResult(old, "read", 1, strings.Repeat("x", 32<<10)); err == nil {
		t.Fatal("oversized signal")
	}
	done := make(chan error, 1)
	go func() { done <- s.LocalResult(old, "read", 2, "racing event") }()
	if err := obj.Call(iface+".SignIn", 0, old, "profile-A").Store(&handle); err != nil {
		t.Fatal(err)
	}
	<-done // Either ordering of the first send and the profile change is valid.
	if old == handle || s.LocalResult(old, "read", 3, "late event") == nil {
		t.Fatal("reused login generation")
	}
	if err := s.LocalResult(handle, "read", 1, "new event"); err != nil {
		t.Fatal(err)
	}
}
