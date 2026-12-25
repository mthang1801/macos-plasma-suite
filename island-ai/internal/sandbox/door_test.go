package sandbox

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/godbus/dbus/v5"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/sandboxtest"
)

type answers struct{}

func (answers) Hello() (string, *dbus.Error) { return "here", nil }

var four = []string{"org.freedesktop.secrets", "org.kde.kwalletd6", "org.freedesktop.Notifications", "org.kde.plasmashell"}

func door(t *testing.T) (bus, socket string) {
	t.Helper()
	sandboxtest.Require(t)
	bus = sandboxtest.Bus(t)
	dir, err := os.MkdirTemp("", "door")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.RemoveAll(dir) })
	return bus, filepath.Join(dir, "bus")
}

// Of the programs on the bus the sandbox reaches the password store only.
func TestDoorLetsOnlySecretsThrough(t *testing.T) {
	bus, socket := door(t)
	owners := map[string]string{}
	for _, name := range four {
		c := sandboxtest.Own(t, bus, name)
		owners[name] = c.Names()[0]
		if err := c.Export(answers{}, storePath, "x.Test"); err != nil {
			t.Fatal(err)
		}
	}
	stop, err := Door(t.Context(), bus, socket, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer stop()
	through := sandboxtest.Own(t, "unix:path="+socket, "")
	for _, name := range four {
		var said string
		ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
		err := through.Object(name, storePath).CallWithContext(ctx, "x.Test.Hello", 0).Store(&said)
		cancel()
		if name == "org.freedesktop.secrets" {
			if err != nil || said != "here" {
				t.Error("the store does not answer:", err)
			}
		} else if err == nil {
			t.Error(name, "answers")
		}
	}
	var names []string
	if err := through.BusObject().Call("org.freedesktop.DBus.ListNames", 0).Store(&names); err != nil {
		t.Fatal(err)
	}
	if !slices.Contains(names, "org.freedesktop.secrets") {
		t.Error("not listed:", names)
	}
	// The store is also seen under the name its connection has; no other is, and
	// none of the others answers under it either.
	for _, name := range four[1:] {
		ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
		if through.Object(owners[name], storePath).CallWithContext(ctx, "x.Test.Hello", 0).Err == nil {
			t.Error(name, "answers as", owners[name])
		}
		cancel()
	}
	for _, name := range names {
		if name != "org.freedesktop.secrets" && name != owners["org.freedesktop.secrets"] && name != "org.freedesktop.DBus" && name != through.Names()[0] {
			t.Error("seen:", name)
		}
	}
	if r, err := through.RequestName("x.Taken", 0); err == nil && r == dbus.RequestNameReplyPrimaryOwner {
		t.Error("a name was taken through the door")
	}
}

const storePath = "/org/freedesktop/secrets"

type property struct{}

func (property) Get(string, string) (dbus.Variant, *dbus.Error) { return dbus.MakeVariant("here"), nil }

// The desktop's password store is one program with other doors on the same
// connection: its wallet interface, the portal's secrets and the application
// itself, which can be told to quit. Only what is the store's answers.
func TestDoorOpensTheStoreOnly(t *testing.T) {
	bus, socket := door(t)
	program := sandboxtest.Own(t, bus, "org.freedesktop.secrets")
	store := []dbus.ObjectPath{storePath, storePath + "/collection/kdewallet", storePath + "/prompt/p1", storePath + "/session/s1"}
	others := []dbus.ObjectPath{"/", "/org/freedesktop", "/org/freedesktop/secretsX", "/modules/kwalletd6", "/org/kde/kwalletd6",
		"/org/freedesktop/portal/desktop", "/MainApplication"}
	for _, path := range append(slices.Clone(store), others...) {
		if err := errors.Join(program.Export(answers{}, path, "x.Test"), program.Export(property{}, path, "org.freedesktop.DBus.Properties")); err != nil {
			t.Fatal(err)
		}
	}
	stop, err := Door(t.Context(), bus, socket, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer stop()
	through := sandboxtest.Own(t, "unix:path="+socket, "")
	call := func(to string, path dbus.ObjectPath, method string, args ...any) error {
		ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
		defer cancel()
		return through.Object(to, path).CallWithContext(ctx, method, 0, args...).Err
	}
	// Before the store was ever asked and after: one call may not open the rest.
	for _, when := range []string{"at first", "after the store answered"} {
		for _, to := range []string{"org.freedesktop.secrets", program.Names()[0]} {
			for _, path := range others {
				if call(to, path, "x.Test.Hello") == nil {
					t.Error(when, to, path, "answers")
				}
				if call(to, path, "org.freedesktop.DBus.Properties.Get", "x.Test", "p") == nil {
					t.Error(when, to, path, "gives a property")
				}
			}
		}
		for _, path := range store {
			if err := call("org.freedesktop.secrets", path, "x.Test.Hello"); err != nil {
				t.Error("the store does not answer at", path, err)
			}
			if err := call("org.freedesktop.secrets", path, "org.freedesktop.DBus.Properties.Get", "x.Test", "p"); err != nil {
				t.Error("no property at", path, err)
			}
		}
	}
	// Signals: a prompt that is done must be heard of; nothing else.
	if err := through.AddMatchSignal(dbus.WithMatchInterface("x.Test")); err != nil {
		t.Fatal(err)
	}
	heard := make(chan *dbus.Signal, 16)
	through.Signal(heard)
	for _, path := range append(slices.Clone(others), store...) {
		if err := program.Emit(path, "x.Test.Done"); err != nil {
			t.Fatal(err)
		}
	}
	var got []dbus.ObjectPath
	for len(got) < len(store) {
		select {
		case s := <-heard:
			got = append(got, s.Path)
		case <-time.After(2 * time.Second):
			t.Fatal("signals heard:", got)
		}
	}
	if !slices.Equal(got, store) {
		t.Error("signals heard:", got)
	}
}

// stop ends the proxy and waits for it: nothing is left, and no word of an end
// that was asked for.
func TestDoorStopAndLoss(t *testing.T) {
	bus, socket := door(t)
	gone := make(chan struct{}, 4)
	lost := func() { gone <- struct{}{} }
	stop, err := Door(t.Context(), bus, socket, lost)
	if err != nil {
		t.Fatal(err)
	}
	found := sandboxtest.Running(socket)
	if len(found) != 1 {
		t.Fatal("proxies:", len(found))
	}
	stop()
	stop()
	if _, err := os.Stat("/proc/" + itoa(found[0]) + "/status"); err == nil {
		t.Fatal("not reaped")
	}
	if _, err := os.Lstat(socket); !os.IsNotExist(err) {
		t.Fatal("the socket stays:", err)
	}
	select {
	case <-gone:
		t.Fatal("told of a loss after stop")
	case <-time.After(100 * time.Millisecond):
	}

	// The end of the context is an end asked for, too.
	ctx, cancel := context.WithCancel(t.Context())
	stop, err = Door(ctx, bus, socket, lost)
	if err != nil {
		t.Fatal(err)
	}
	cancel()
	sandboxtest.Gone(t, socket)
	stop()
	select {
	case <-gone:
		t.Fatal("told of a loss after the context ended")
	case <-time.After(100 * time.Millisecond):
	}

	// A proxy that ends by itself is told of, once.
	stop, err = Door(t.Context(), bus, socket, lost)
	if err != nil {
		t.Fatal(err)
	}
	defer stop()
	for _, pid := range sandboxtest.Running(socket) {
		kill(pid)
	}
	select {
	case <-gone:
	case <-time.After(3 * time.Second):
		t.Fatal("the loss is not told of")
	}

	// A bus that is not there makes no door and leaves no process.
	bad := filepath.Join(filepath.Dir(socket), "bad")
	if _, err := Door(t.Context(), "unix:path="+bad+"-nothing", bad, nil); err == nil {
		t.Fatal("a door to nowhere")
	}
	sandboxtest.Gone(t, bad)
	for _, address := range []string{"", "--help", strings.Repeat("x", 3)} {
		if _, err := Door(t.Context(), address, bad, nil); err == nil {
			t.Error("a door to", address)
		}
	}
}
