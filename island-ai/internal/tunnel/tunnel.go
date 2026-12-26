// Package tunnel implements the CONNECT policy of the way out. Each channel carries at most
// one CONNECT request. No TCP listener, TLS termination or request logging.
package tunnel

import (
	"bufio"
	"context"
	"io"
	"net"
	"net/netip"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	"golang.org/x/sys/unix"
)

// Allowed reports whether the CLI may reach host. No other is ever connected.
func Allowed(host string) bool {
	switch host {
	case "oauth2.googleapis.com", "accounts.google.com", "daily-cloudcode-pa.googleapis.com", "aicode.googleapis.com",
		"cloudcode-pa.googleapis.com", "businessaicode.googleapis.com", "www.googleapis.com":
		return true
	}
	return false
}

// Request reads the one request a channel takes, a CONNECT to port 443 with no
// header but the ones a client has to send, and returns its host, "" if it is
// anything else. It does not say whether the host is allowed.
func Request(r *bufio.Reader) string {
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

func target(r *bufio.Reader) string {
	if host := Request(r); Allowed(host) {
		return host
	}
	return ""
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

// Replaced by tests, which reach no network.
var (
	lookup          = net.DefaultResolver.LookupNetIP
	dialUp          = (&net.Dialer{Control: giveUp}).DialContext
	idleLimit       = 5 * time.Minute
	policyLogWindow = 10 * time.Minute
	now             = time.Now
)

type policyLogKey struct{}

// policyLog rate-limits repeated policy refusal logs per Serve run so a chatty
// CLI cannot flood the journal while every refusal still returns 403.
type policyLog struct {
	mu         sync.Mutex
	seen       bool
	last       time.Time
	suppressed int
}

func (p *policyLog) record() string {
	p.mu.Lock()
	defer p.mu.Unlock()
	t := now()
	if !p.seen {
		p.seen, p.last = true, t
		return "policy"
	}
	p.suppressed++
	if t.Sub(p.last) < policyLogWindow {
		return ""
	}
	n := p.suppressed
	p.suppressed, p.last = 0, t
	return "policy count=" + strconv.Itoa(n)
}

// giveUp ends an upstream connection on which what was sent stays unanswered for
// 30 s: one that died while the computer slept would else be held for many
// minutes, and the CLI would wait on it.
func giveUp(_, _ string, raw syscall.RawConn) error {
	var err error
	if cerr := raw.Control(func(fd uintptr) {
		err = unix.SetsockoptInt(int(fd), unix.IPPROTO_TCP, unix.TCP_USER_TIMEOUT, 30000)
	}); cerr != nil {
		return cerr
	}
	return err
}

// The answers to the request.
const (
	Established = "HTTP/1.1 200 Connection Established\r\n\r\n"
	Forbidden   = "HTTP/1.1 403 Forbidden\r\n\r\n"
)

// Begin waits for the request on c, which then has 5 seconds to be read. r is
// nil if none came; reason then says why, "" for a channel closed unused. done
// closes c, as the end of ctx does.
func Begin(ctx context.Context, c net.Conn) (r *bufio.Reader, done func(), reason string) {
	stop := context.AfterFunc(ctx, func() { c.Close() })
	done = func() { stop(); c.Close() }
	r = bufio.NewReaderSize(c, 4096)
	if _, err := r.Peek(1); err != nil {
		if err == io.EOF {
			return nil, done, ""
		}
		return nil, done, "serial"
	}
	c.SetDeadline(time.Now().Add(5 * time.Second))
	return r, done, ""
}

// Times bounds a joined connection: Total from its start, Idle without a byte
// in either direction. With both 0 it lasts until the deadline of ctx.
type Times struct{ Total, Idle time.Duration }

// Join connects c, whose request has been read through r, to port 443 of host,
// which the caller has found allowed. joined, if not nil, is called once the
// connection is there. Failures return a fixed label.
func Join(ctx context.Context, c net.Conn, r io.Reader, host string, times Times, joined func()) string {
	dial, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	answers, err := lookup(dial, "ip4", host+".")
	addr := pin(answers)
	if err != nil || !addr.IsValid() {
		return "resolution"
	}
	up, err := dialUp(dial, "tcp4", netip.AddrPortFrom(addr, 443).String())
	if err != nil {
		return "dial"
	}
	defer up.Close()
	if joined != nil {
		joined()
	}
	if _, err = io.WriteString(c, Established); err != nil {
		return "serial"
	}
	var deadline time.Time
	if times.Total > 0 {
		deadline = time.Now().Add(times.Total)
	} else {
		deadline, _ = ctx.Deadline()
	}
	// A byte in either direction moves the end of both.
	moved := func() {
		if times.Idle > 0 {
			end := time.Now().Add(times.Idle)
			c.SetDeadline(end)
			up.SetDeadline(end)
		}
	}
	c.SetDeadline(deadline)
	up.SetDeadline(deadline)
	moved()
	done := make(chan struct{})
	go func() {
		defer close(done)
		io.Copy(up, noted{r, moved})
		up.Close()
	}()
	io.Copy(c, noted{up, moved})
	c.Close()
	<-done
	return ""
}

// noted tells of every read that brought something.
type noted struct {
	r     io.Reader
	moved func()
}

func (n noted) Read(p []byte) (int, error) {
	read, err := n.r.Read(p)
	if read > 0 {
		n.moved()
	}
	return read, err
}

// Channel is the way out of the desktop: one CONNECT to one of the CLI's hosts,
// ended after 5 minutes of silence, also of one before the CONNECT. Failures
// return only a fixed label, never peer names or raw errors. log, if not nil,
// gets one line of fixed words for a connection that is let through.
func Channel(ctx context.Context, c net.Conn, log func(line string)) string {
	_ = c.SetDeadline(time.Now().Add(idleLimit)) // Begin shortens it once a byte is there
	r, done, reason := Begin(ctx, c)
	defer done()
	if r == nil {
		return reason
	}
	host := target(r)
	if host == "" {
		io.WriteString(c, Forbidden)
		if pl, ok := ctx.Value(policyLogKey{}).(*policyLog); ok {
			return pl.record()
		}
		return "policy"
	}
	// host has passed the exact-name allowlist. Never log unparsed input.
	if log != nil {
		log("connect=" + host)
	}
	return Join(ctx, c, r, host, Times{Idle: idleLimit}, nil)
}

// Slots is as many connections as each end of the way out takes at once. The
// CLI keeps several to each of its hosts; each takes two descriptors and under
// 100 KiB of buffers here.
const Slots = 32

// Serve handles the connections of l, at most limit at once, until parent ends.
// One more is not taken until there is a place, and waits in the kernel's queue
// till then. It closes l.
func Serve(parent context.Context, l net.Listener, limit int, handle func(context.Context, net.Conn)) error {
	ctx, cancel := context.WithCancel(context.WithValue(parent, policyLogKey{}, &policyLog{}))
	var active sync.WaitGroup
	stop := context.AfterFunc(ctx, func() { l.Close() })
	defer func() { cancel(); stop(); l.Close(); active.Wait() }()
	slots := make(chan struct{}, limit)
	for {
		// The place first: a connection taken without one could only be closed.
		select {
		case slots <- struct{}{}:
		case <-ctx.Done():
			return nil
		}
		c, err := l.Accept()
		if err != nil {
			if ctx.Err() != nil {
				return nil
			}
			return err
		}
		active.Go(func() {
			defer func() { <-slots }()
			defer c.Close()
			handle(ctx, c)
		})
	}
}
