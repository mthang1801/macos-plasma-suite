// Package tunnel implements the CONNECT policy of the way out. Each channel carries at most
// one CONNECT request. No TCP listener, TLS termination or request logging.
package tunnel

import (
	"bufio"
	"context"
	"io"
	"net"
	"net/netip"
	"strings"
	"sync"
	"time"
)

func target(r *bufio.Reader, browser bool) string {
	line := func() string {
		b, err := r.ReadSlice('\n')
		if err != nil {
			return ""
		}
		return string(b)
	}
	req := line()
	host, ok := strings.CutPrefix(req, "CONNECT ")
	if !ok {
		return ""
	}
	host, ok = strings.CutSuffix(host, ":443 HTTP/1.1\r\n")
	if !ok {
		return ""
	}
	if browser {
		switch host {
		case "accounts.google.com", "www.google.com", "ssl.gstatic.com", "www.gstatic.com", "fonts.gstatic.com", "fonts.googleapis.com", "lh3.googleusercontent.com", "antigravity.google", "oauth2.googleapis.com", "codeassist.google.com":
		default:
			return ""
		}
	} else {
		switch host {
		case "oauth2.googleapis.com", "accounts.google.com", "daily-cloudcode-pa.googleapis.com", "aicode.googleapis.com",
			"cloudcode-pa.googleapis.com", "businessaicode.googleapis.com", "www.googleapis.com":
		default:
			return ""
		}
	}
	if line() != "Host: "+host+":443\r\n" {
		return ""
	}
	next := line()
	if next == "User-Agent: Go-http-client/1.1\r\n" {
		next = line()
	}
	if next != "\r\n" {
		return ""
	}
	return host
}

// Resolve IPv4 only. Reject the whole response on a non-public address.
// Dial the approved numeric result, never re-resolve while connecting.
func pin(ips []netip.Addr) netip.Addr {
	if len(ips) == 0 {
		return netip.Addr{}
	}
	for _, ip := range ips {
		if !ip.Is4() || !ip.IsGlobalUnicast() || ip.IsPrivate() {
			return netip.Addr{}
		}
		for _, block := range []string{"0.0.0.0/8", "100.64.0.0/10", "192.0.0.0/24", "192.0.2.0/24", "192.88.99.0/24", "198.18.0.0/15", "198.51.100.0/24", "203.0.113.0/24", "240.0.0.0/4"} {
			if netip.MustParsePrefix(block).Contains(ip) {
				return netip.Addr{}
			}
		}
	}
	return ips[0]
}

// Each one-use virtio port gets an independent connection. Never open a
// listener on the desktop. The fixture branch has no resolver or upstream.
// Failures return only a fixed label, never peer names or raw errors. log, if
// not nil, gets one line of fixed words for a connection that is let through.
func Channel(ctx context.Context, c net.Conn, mode string, log func(line string)) string {
	defer c.Close()
	stop := context.AfterFunc(ctx, func() { c.Close() })
	defer stop()
	r := bufio.NewReaderSize(c, 4096)
	if _, err := r.Peek(1); err != nil {
		if err == io.EOF {
			return ""
		}
		return "serial"
	}
	c.SetDeadline(time.Now().Add(5 * time.Second))
	host := target(r, mode == "browser")
	if host == "" || mode == "reject" {
		io.WriteString(c, "HTTP/1.1 403 Forbidden\r\n\r\n")
		if mode == "fixture" {
			return ""
		}
		return "policy"
	}
	const ok = "HTTP/1.1 200 Connection Established\r\n\r\n"
	if mode == "fixture" {
		if _, err := io.WriteString(c, ok); err != nil {
			return "fixture"
		}
		var ping [4]byte
		if _, err := io.ReadFull(r, ping[:]); err != nil || string(ping[:]) != "ping" {
			return "fixture"
		}
		_, err := io.WriteString(c, "pong")
		if err != nil {
			return "fixture"
		}
		return ""
	}
	if mode != "browser" && mode != "tls" && mode != "login" && mode != "prompt" && mode != "interactive" {
		return "mode"
	}
	if mode == "tls" && host != "oauth2.googleapis.com" {
		return "policy"
	}
	// host has passed the exact-name allowlist. Never log unparsed input.
	if mode != "browser" && log != nil {
		log("connect=" + host)
	}
	dial, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	answers, err := net.DefaultResolver.LookupNetIP(dial, "ip4", host+".")
	addr := pin(answers)
	if err != nil || !addr.IsValid() {
		return "resolution"
	}
	up, err := new(net.Dialer).DialContext(dial, "tcp4", netip.AddrPortFrom(addr, 443).String())
	if err != nil {
		return "dial"
	}
	defer up.Close()
	if mode == "browser" && host == "accounts.google.com" && log != nil {
		log("browser=accounts-connected")
	}
	if _, err = io.WriteString(c, ok); err != nil {
		return "serial"
	}
	deadline := time.Now().Add(75 * time.Second)
	// Waiting for the human to type must not consume the TLS connection's
	// lifetime. The trial context bounds the tunnel and each turn has a timer.
	if mode == "interactive" {
		deadline, _ = ctx.Deadline()
	}
	c.SetDeadline(deadline)
	up.SetDeadline(deadline)
	done := make(chan struct{})
	go func() {
		defer close(done)
		io.Copy(up, r)
		up.Close()
	}()
	io.Copy(c, up)
	c.Close()
	<-done
	return ""
}

// Serve handles the connections of l, at most limit at once, until parent ends.
// It closes l.
func Serve(parent context.Context, l net.Listener, limit int, handle func(context.Context, net.Conn)) error {
	ctx, cancel := context.WithCancel(parent)
	var active sync.WaitGroup
	stop := context.AfterFunc(ctx, func() { l.Close() })
	defer func() { cancel(); stop(); l.Close(); active.Wait() }()
	slots := make(chan struct{}, limit)
	for {
		c, err := l.Accept()
		if err != nil {
			if ctx.Err() != nil {
				return nil
			}
			return err
		}
		select {
		case slots <- struct{}{}:
			active.Go(func() {
				defer func() { <-slots }()
				defer c.Close()
				handle(ctx, c)
			})
		default:
			c.Close()
		}
	}
}
