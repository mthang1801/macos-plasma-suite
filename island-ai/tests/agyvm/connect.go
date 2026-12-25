package main

import (
	"bufio"
	"context"
	"io"
	"net"
	"net/netip"
	"time"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/tunnel"
)

// Test-only CONNECT endpoint. There is no system resolver, public dialer or
// fallback. The pinned address represents a TLS origin on an in-memory pipe.
type fixtureProxy struct {
	resolve func() []netip.Addr
	open    func(netip.AddrPort) net.Conn
}

func (p fixtureProxy) connect(ctx context.Context, c net.Conn) {
	stop := context.AfterFunc(ctx, func() { c.Close() })
	defer stop()
	c.SetDeadline(time.Now().Add(5 * time.Second))
	r := bufio.NewReaderSize(c, 4096)
	if !fixtureHeader(r) {
		io.WriteString(c, "HTTP/1.1 403 Forbidden\r\n\r\n")
		return
	}
	answers := p.resolve()
	pin := netip.MustParseAddrPort("192.0.2.1:443")
	if len(answers) != 1 || answers[0] != pin.Addr() {
		io.WriteString(c, "HTTP/1.1 502 Bad Gateway\r\n\r\n")
		return
	}
	if ctx.Err() != nil {
		return
	}
	up := p.open(pin)
	defer up.Close()
	if _, err := io.WriteString(c, "HTTP/1.1 200 Connection Established\r\n\r\n"); err != nil {
		return
	}
	relay(ctx, c, r, up)
}

// Only the exact HTTP/1.1 request used by the fixture client is in scope.
// Reject extra headers, request bodies, alternate authorities and upgrades.
func fixtureHeader(r *bufio.Reader) bool {
	line := func() string {
		b, err := r.ReadSlice('\n')
		if err != nil {
			return ""
		}
		return string(b)
	}
	if line() != "CONNECT model.test:443 HTTP/1.1\r\n" || line() != "Host: model.test:443\r\n" {
		return false
	}
	next := line()
	if next == "User-Agent: Go-http-client/1.1\r\n" {
		next = line()
	}
	return next == "\r\n"
}

func relay(ctx context.Context, down net.Conn, buffered io.Reader, up net.Conn) {
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	closeBoth := func() { down.Close(); up.Close() }
	stop := context.AfterFunc(ctx, closeBoth)
	defer stop()
	done := make(chan struct{})
	go func() {
		defer close(done)
		io.Copy(up, buffered)
		closeBoth()
	}()
	io.Copy(down, up)
	closeBoth()
	<-done
}

// One worker, two concurrent tunnels. Never queue more sockets in Go.
func serve(parent context.Context, l net.Listener, handle func(context.Context, net.Conn)) error {
	return tunnel.Serve(parent, l, 2, handle)
}
