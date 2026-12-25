package tunnel

import (
	"bufio"
	"context"
	"io"
	"net"
	"net/netip"
	"path/filepath"
	"testing"
	"time"
)

// offline sends every connection to a pipe whose far end the test gets.
func offline(t *testing.T) <-chan net.Conn {
	t.Helper()
	oldLookup, oldDial := lookup, dialUp
	t.Cleanup(func() { lookup, dialUp = oldLookup, oldDial })
	far := make(chan net.Conn, 16)
	lookup = func(context.Context, string, string) ([]netip.Addr, error) {
		return []netip.Addr{netip.MustParseAddr("142.250.1.1")}, nil
	}
	dialUp = func(context.Context, string, string) (net.Conn, error) {
		near, end := net.Pipe()
		far <- end
		return near, nil
	}
	return far
}

// open asks for a tunnel and reports whether it was given one.
func open(t *testing.T, socket string) (net.Conn, bool) {
	t.Helper()
	c, err := net.Dial("unix", socket)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { c.Close() })
	c.SetDeadline(time.Now().Add(3 * time.Second))
	io.WriteString(c, "CONNECT oauth2.googleapis.com:443 HTTP/1.1\r\nHost: oauth2.googleapis.com:443\r\n\r\n")
	r := bufio.NewReader(c)
	status, err := r.ReadString('\n')
	if err != nil || status != "HTTP/1.1 200 Connection Established\r\n" {
		return c, false
	}
	if blank, err := r.ReadString('\n'); err != nil || blank != "\r\n" {
		return c, false
	}
	return c, true
}

// closedWithin reports whether the far side ends c within d.
func closedWithin(c net.Conn, d time.Duration) bool {
	c.SetReadDeadline(time.Now().Add(d))
	_, err := c.Read(make([]byte, 1))
	ne, timedOut := err.(net.Error)
	return err != nil && !(timedOut && ne.Timeout())
}

// A connection on which nothing moves must not keep one of the places for good:
// suspend and a change of network leave such behind.
func TestIdleTunnelFreesSlot(t *testing.T) {
	far := offline(t)
	old := idleLimit
	t.Cleanup(func() { idleLimit = old })
	idleLimit = 400 * time.Millisecond

	socket := filepath.Join(t.TempDir(), "s")
	l, err := net.Listen("unix", socket)
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(t.Context())
	served := make(chan error, 1)
	go func() {
		served <- Serve(ctx, l, 1, func(parent context.Context, c net.Conn) { Channel(parent, c, nil) })
	}()
	defer func() { cancel(); <-served }()

	first, ok := open(t, socket)
	if !ok {
		t.Fatal("no tunnel")
	}
	up := <-far
	defer up.Close()
	// Bytes in one direction only keep it, whichever the direction, for much
	// longer than the limit.
	for i := range 16 {
		from, to := net.Conn(first), up
		if i >= 8 {
			from, to = up, first
		}
		time.Sleep(100 * time.Millisecond)
		from.SetWriteDeadline(time.Now().Add(time.Second))
		to.SetReadDeadline(time.Now().Add(time.Second))
		go from.Write([]byte("x"))
		if _, err := io.ReadFull(to, make([]byte, 1)); err != nil {
			t.Fatal("a busy tunnel was ended", i, err)
		}
	}
	// A second one waits while the only place is taken, and gets it once the
	// silent first is ended.
	second, err := net.Dial("unix", socket)
	if err != nil {
		t.Fatal(err)
	}
	defer second.Close()
	io.WriteString(second, "CONNECT oauth2.googleapis.com:443 HTTP/1.1\r\nHost: oauth2.googleapis.com:443\r\n\r\n")
	select {
	case <-far:
		t.Fatal("a second tunnel beside the only place")
	case <-time.After(150 * time.Millisecond):
	}
	if !closedWithin(first, 2*time.Second) {
		t.Fatal("a silent tunnel is not ended")
	}
	second.SetReadDeadline(time.Now().Add(2 * time.Second))
	if status, err := bufio.NewReader(second).ReadString('\n'); status != "HTTP/1.1 200 Connection Established\r\n" {
		t.Fatal("the place was not freed:", status, err)
	}
	(<-far).Close()
}

// One that never says what it wants must not keep a place either.
func TestSilentConnectionFreesSlot(t *testing.T) {
	offline(t)
	old := idleLimit
	t.Cleanup(func() { idleLimit = old })
	idleLimit = 200 * time.Millisecond
	socket := filepath.Join(t.TempDir(), "s")
	l, err := net.Listen("unix", socket)
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(t.Context())
	served := make(chan error, 1)
	go func() {
		served <- Serve(ctx, l, 1, func(parent context.Context, c net.Conn) { Channel(parent, c, nil) })
	}()
	defer func() { cancel(); <-served }()
	c, err := net.Dial("unix", socket)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	if !closedWithin(c, 2*time.Second) {
		t.Fatal("a silent connection keeps its place")
	}
}

// Serve ends with its context also while every place is taken and one waits.
func TestFullServeEnds(t *testing.T) {
	socket := filepath.Join(t.TempDir(), "s")
	l, err := net.Listen("unix", socket)
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(t.Context())
	taken := make(chan struct{}, 2)
	served := make(chan error, 1)
	go func() {
		served <- Serve(ctx, l, 1, func(parent context.Context, c net.Conn) { taken <- struct{}{}; <-parent.Done() })
	}()
	for range 2 {
		c, err := net.Dial("unix", socket)
		if err != nil {
			t.Fatal(err)
		}
		defer c.Close()
	}
	<-taken
	cancel()
	select {
	case err := <-served:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("Serve does not end")
	}
}
