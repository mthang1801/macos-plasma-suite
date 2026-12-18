package main

import (
	"bufio"
	"context"
	"errors"
	"io"
	"net"
	"net/netip"
	"strings"
	"testing"
	"time"
)

const request = "CONNECT model.test:443 HTTP/1.1\r\nHost: model.test:443\r\n\r\n"

func exchange(t *testing.T, ctx context.Context, p fixtureProxy, wire string) (net.Conn, *bufio.Reader) {
	t.Helper()
	client, server := net.Pipe()
	done := make(chan struct{})
	go func() { defer close(done); defer server.Close(); p.connect(ctx, server) }()
	t.Cleanup(func() {
		client.Close()
		select {
		case <-done:
		case <-time.After(time.Second):
			t.Error("proxy did not stop")
		}
	})
	client.SetDeadline(time.Now().Add(2 * time.Second))
	if _, err := io.WriteString(client, wire); err != nil {
		t.Fatal(err)
	}
	return client, bufio.NewReader(client)
}

func TestTunnelKeepsBufferedBytesAndStopsOnCancel(t *testing.T) {
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	up, peer := net.Pipe()
	defer peer.Close()
	got := make(chan netip.AddrPort, 1)
	p := fixtureProxy{resolve: func() []netip.Addr { return []netip.Addr{netip.MustParseAddr("192.0.2.1")} }, open: func(a netip.AddrPort) net.Conn { got <- a; return up }}
	_, r := exchange(t, ctx, p, request+"opaque")
	if status, _ := r.ReadString('\n'); !strings.HasPrefix(status, "HTTP/1.1 200 ") {
		t.Fatal(status)
	}
	if end, _ := r.ReadString('\n'); end != "\r\n" {
		t.Fatal("unexpected headers")
	}
	if a := <-got; a.String() != "192.0.2.1:443" {
		t.Fatal("unverified target")
	}
	peer.SetDeadline(time.Now().Add(time.Second))
	buf := make([]byte, 6)
	if _, err := io.ReadFull(peer, buf); err != nil || string(buf) != "opaque" {
		t.Fatal("buffered payload lost")
	}
	if _, err := peer.Write([]byte("return")); err != nil {
		t.Fatal(err)
	}
	if _, err := io.ReadFull(r, buf); err != nil || string(buf) != "return" {
		t.Fatal("reverse stream lost")
	}
	cancel()
	if _, err := r.ReadByte(); err != io.EOF {
		t.Fatalf("downstream still active: %v", err)
	}
	if _, err := peer.Read(buf); err != io.EOF {
		t.Fatalf("upstream still active: %v", err)
	}
}

func TestDeniedRequestsNeverResolveOrConnect(t *testing.T) {
	for _, wire := range []string{
		strings.Replace(request, "CONNECT", "GET", 1),
		strings.ReplaceAll(request, "443", "80"),
		strings.ReplaceAll(request, "model.test", "model.test.evil"),
		strings.ReplaceAll(request, "model.test", "127.0.0.1"),
		strings.ReplaceAll(request, "model.test", "[::1]"),
		strings.ReplaceAll(request, "model.test", "user@model.test"),
		strings.Replace(request, "Host: model.test", "Host: other.test", 1),
		request[:len(request)-2] + "Host: model.test:443\r\n\r\n",
		request[:len(request)-2] + "Content-Length: 1\r\n\r\n",
		strings.Repeat("x", 4096),
	} {
		// No callbacks are installed. A resolution or dial would fail the test.
		_, r := exchange(t, t.Context(), fixtureProxy{}, wire)
		if status, _ := r.ReadString('\n'); !strings.HasPrefix(status, "HTTP/1.1 403 ") {
			t.Fatalf("expected refusal, got %q", status)
		}
	}
}

func TestAddressChangesNeverConnect(t *testing.T) {
	for _, addr := range []string{"", "192.0.2.2", "127.0.0.1", "10.0.0.1", "169.254.169.254", "::1", "::ffff:192.0.2.1", "fe80::1", "fd00::1", "2001:db8::2", "192.0.2.1 127.0.0.1"} {
		var addresses []netip.Addr
		for _, s := range strings.Fields(addr) {
			addresses = append(addresses, netip.MustParseAddr(s))
		}
		_, r := exchange(t, t.Context(), fixtureProxy{resolve: func() []netip.Addr { return addresses }}, request)
		if status, _ := r.ReadString('\n'); !strings.HasPrefix(status, "HTTP/1.1 502 ") {
			t.Fatalf("%q: %q", addr, status)
		}
	}
}

func TestStopInterruptsIncompleteHeader(t *testing.T) {
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	_, r := exchange(t, ctx, fixtureProxy{}, "CONNECT ")
	cancel()
	if _, err := r.ReadByte(); err != io.EOF {
		t.Fatalf("stalled read after Stop: %v", err)
	}
}

func TestSaturationAndShutdown(t *testing.T) {
	// Stay on a private filesystem socket even when run outside bubblewrap.
	path := t.TempDir() + "/proxy"
	l, err := net.Listen("unix", path)
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	done := make(chan error, 1)
	entered := make(chan struct{}, 2)
	go func() {
		done <- serve(ctx, l, func(ctx context.Context, c net.Conn) {
			entered <- struct{}{}
			<-ctx.Done()
		})
	}()
	for range 2 {
		c, err := net.Dial("unix", path)
		if err != nil {
			t.Fatal(err)
		}
		defer c.Close()
		select {
		case <-entered:
		case <-time.After(time.Second):
			t.Fatal("connection not accepted")
		}
	}
	third, err := net.Dial("unix", path)
	if err != nil {
		t.Fatal(err)
	}
	defer third.Close()
	third.SetDeadline(time.Now().Add(time.Second))
	if _, err = third.Read(make([]byte, 1)); err != io.EOF {
		t.Fatal("excess connection remained open")
	}
	cancel()
	select {
	case err := <-done:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(time.Second):
		t.Fatal("shutdown stalled")
	}
	if c, err := net.Dial("unix", path); err == nil {
		c.Close()
		t.Fatal("listener left behind")
	}
}

func TestListenerFailureDropsActiveTunnel(t *testing.T) {
	path := t.TempDir() + "/proxy"
	l, err := net.Listen("unix", path)
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	up, peer := net.Pipe()
	defer peer.Close()
	p := fixtureProxy{resolve: func() []netip.Addr { return []netip.Addr{netip.MustParseAddr("192.0.2.1")} }, open: func(netip.AddrPort) net.Conn { return up }}
	done := make(chan error, 1)
	go func() { done <- serve(t.Context(), l, p.connect) }()
	c, err := net.Dial("unix", path)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	c.SetDeadline(time.Now().Add(time.Second))
	peer.SetDeadline(time.Now().Add(time.Second))
	if _, err = io.WriteString(c, request); err != nil {
		t.Fatal(err)
	}
	r := bufio.NewReader(c)
	if status, _ := r.ReadString('\n'); !strings.HasPrefix(status, "HTTP/1.1 200 ") {
		t.Fatal(status)
	}
	if end, _ := r.ReadString('\n'); end != "\r\n" {
		t.Fatal("unexpected headers")
	}
	l.Close()
	if _, err = r.ReadByte(); err != io.EOF {
		t.Fatalf("downstream remained open: %v", err)
	}
	if _, err = peer.Read(make([]byte, 1)); err != io.EOF {
		t.Fatalf("upstream remained open: %v", err)
	}
	select {
	case err := <-done:
		if !errors.Is(err, net.ErrClosed) {
			t.Fatal(err)
		}
	case <-time.After(time.Second):
		t.Fatal("listener failure left active tunnels")
	}
}
