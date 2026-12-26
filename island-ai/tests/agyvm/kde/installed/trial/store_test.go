package main

import (
	"context"
	"net"
	"net/netip"
	"testing"
	"time"

	"github.com/godbus/dbus/v5"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/sandboxtest"
)

func TestSignInItemInTheStandInStore(t *testing.T) {
	t.Setenv("ISLAND_TRIAL_SANDBOX", "1") // a bus of the test's own
	address := sandboxtest.Bus(t)
	t.Setenv("DBUS_SESSION_BUS_ADDRESS", address)
	if _, err := newStore(sandboxtest.Own(t, address, "")); err != nil {
		t.Fatal(err)
	}
	client := sandboxtest.Own(t, address, "")
	found := func() int {
		var unlocked, locked []dbus.ObjectPath
		err := client.Object(storeName, storePath).Call("org.freedesktop.Secret.Service.SearchItems", 0, map[string]string{"app": itemApp}).Store(&unlocked, &locked)
		if err != nil {
			t.Fatal(err)
		}
		return len(unlocked)
	}
	check := func(what, want string) {
		t.Helper()
		said, err := wallet(what)
		if err != nil || said != want {
			t.Fatal(what, said, err)
		}
	}
	check("status", "unlocked")
	if found() != 0 {
		t.Fatal("an item from the start")
	}
	check("store", "")
	check("store", "") // replaces
	if found() != 1 {
		t.Fatal(found())
	}
	check("clear", "")
	if found() != 0 {
		t.Fatal("still there")
	}
}

func TestStandInNotificationServerOpensTheLastOne(t *testing.T) {
	address := sandboxtest.Bus(t)
	if _, err := newNotifier(sandboxtest.Own(t, address, "")); err != nil {
		t.Fatal(err)
	}
	app := sandboxtest.Own(t, address, "")
	signals := make(chan *dbus.Signal, 4)
	app.Signal(signals)
	if err := app.AddMatchSignal(dbus.WithMatchMember("ActionInvoked")); err != nil {
		t.Fatal(err)
	}
	server := app.Object(noteName, notePath)
	if server.Call(noteName+".Open", 0).Err == nil {
		t.Fatal("opened with nothing there")
	}
	var id uint32
	for range 2 {
		err := server.Call(noteName+".Notify", 0, "Island AI", uint32(0), "", "xong", "", []string{}, map[string]dbus.Variant{}, int32(-1)).Store(&id)
		if err != nil {
			t.Fatal(err)
		}
	}
	if err := server.Call(noteName+".Open", 0).Err; err != nil {
		t.Fatal(err)
	}
	for deadline := time.After(5 * time.Second); ; {
		select {
		case s := <-signals: // the bus's own "NameAcquired" comes first
			if s.Name != noteName+".ActionInvoked" {
				continue
			}
			if s.Body[0] != id || id != 2 || s.Body[1] != "default" {
				t.Fatal(id, s.Body)
			}
			return
		case <-deadline:
			t.Fatal("no signal")
		}
	}
}

// The product's proxy takes a plain IPv4 address only, which is what DNS gives
// and /etc/hosts does not: the stand-in host has to come from a name server.
func TestStandInNameServerGivesAPlainAddress(t *testing.T) {
	c, err := net.ListenPacket("udp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	go nameServer(c, netip.MustParseAddr("93.184.216.34"))
	r := &net.Resolver{PreferGo: true, Dial: func(ctx context.Context, _, _ string) (net.Conn, error) {
		return (&net.Dialer{}).DialContext(ctx, "udp4", c.LocalAddr().String())
	}}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	ips, err := r.LookupNetIP(ctx, "ip4", "cloudcode-pa.googleapis.com.")
	if err != nil || len(ips) != 1 || !ips[0].Is4() || ips[0].String() != "93.184.216.34" {
		t.Fatal(ips, err)
	}
	if ips, err := r.LookupNetIP(ctx, "ip6", "cloudcode-pa.googleapis.com."); err == nil {
		t.Fatal("an IPv6 address:", ips)
	}
}
