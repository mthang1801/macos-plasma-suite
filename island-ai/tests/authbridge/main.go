// Test-only host end of the P0.5H serial link. Each channel carries at most
// one CONNECT request. No TCP listener, TLS termination or request logging.
package main

import (
	"bufio"
	"context"
	"fmt"
	"io"
	"net"
	"net/netip"
	"os"
	"strconv"
	"strings"
	"sync"
	"syscall"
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
// Failures return only a fixed label, never peer names or raw errors.
func channel(ctx context.Context, c net.Conn, mode string) string {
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
	if mode != "browser" && mode != "tls" && mode != "login" && mode != "prompt" {
		return "mode"
	}
	if mode == "tls" && host != "oauth2.googleapis.com" {
		return "policy"
	}
	// host has passed the exact-name allowlist. Never log unparsed input.
	if mode != "browser" {
		fmt.Println("ISLAND_ACP connect=" + host)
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
	if mode == "browser" && host == "accounts.google.com" {
		fmt.Println("ISLAND_ACP browser=accounts-connected")
	}
	if _, err = io.WriteString(c, ok); err != nil {
		return "serial"
	}
	deadline := time.Now().Add(75 * time.Second)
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

// QEMU listens inside the launcher's 0700 scratch directory. Authenticate
// the peer before processing any bytes from its serial port.
func peer(c *net.UnixConn, pid int) bool {
	raw, err := c.SyscallConn()
	if err != nil {
		return false
	}
	valid := false
	err = raw.Control(func(fd uintptr) {
		id, err := syscall.GetsockoptUcred(int(fd), syscall.SOL_SOCKET, syscall.SO_PEERCRED)
		valid = err == nil && int(id.Pid) == pid && int(id.Uid) == os.Getuid()
	})
	return err == nil && valid
}

func run(pid int, mode string) bool {
	if mode != "kde" && mode != "fixture" && mode != "reject" && mode != "tls" && mode != "login" && mode != "prompt" {
		return false
	}
	limit := 11 * time.Minute
	if mode == "kde" {
		limit = 16 * time.Minute
	}
	ctx, cancel := context.WithTimeout(context.Background(), limit)
	defer cancel()
	ready, stop := context.WithTimeout(ctx, 20*time.Second)
	defer stop()
	var group sync.WaitGroup
	var first sync.Once
	ports := 12
	if mode == "kde" {
		ports = 60
	}
	for i := 1; i <= ports; i++ {
		path := fmt.Sprintf("lane%d", i)
		var c *net.UnixConn
		for {
			conn, err := net.DialUnix("unix", nil, &net.UnixAddr{Name: path, Net: "unix"})
			if err == nil {
				c = conn
				break
			}
			if ready.Err() != nil {
				return false
			}
			time.Sleep(25 * time.Millisecond)
		}
		if !peer(c, pid) {
			c.Close()
			return false
		}
		group.Go(func() {
			kind := mode
			if mode == "kde" {
				if i > 12 {
					if failure := channel(ctx, c, "browser"); failure != "" && i == 13 {
						fmt.Println("ISLAND_ACP browser_probe=" + failure)
					}
					return
				}
				kind = "prompt"
			}
			if failure := channel(ctx, c, kind); failure != "" {
				first.Do(func() {
					fmt.Println("ISLAND_ACP bridge_failure=" + failure)
					cancel()
				})
			}
		})
	}
	group.Wait()
	return ctx.Err() == nil
}

func main() {
	if len(os.Args) != 3 || os.Getuid() == 0 {
		os.Exit(2)
	}
	pid, err := strconv.Atoi(os.Args[1])
	if err != nil || pid <= 1 || !run(pid, os.Args[2]) {
		os.Exit(1)
	}
}
