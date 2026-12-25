// Package trialtunnel is the way out in the trials: the modes of the VM and of
// the serial link, over the policy of internal/tunnel.
package trialtunnel

import (
	"context"
	"io"
	"net"
	"time"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/tunnel"
)

// Test hosts of the sign-in in a browser. The CLI's are tunnel.Allowed.
func browserHost(host string) bool {
	switch host {
	case "accounts.google.com", "www.google.com", "ssl.gstatic.com", "www.gstatic.com", "fonts.gstatic.com", "fonts.googleapis.com", "lh3.googleusercontent.com", "antigravity.google", "oauth2.googleapis.com", "codeassist.google.com":
		return true
	}
	return false
}

// Channel serves one connection. Each one-use virtio port gets an independent
// one. Never open a listener on the desktop. The fixture branch has no resolver
// or upstream. Failures return only a fixed label, never peer names or raw
// errors. log, if not nil, gets one line of fixed words for a connection that
// is let through.
func Channel(ctx context.Context, c net.Conn, mode string, log func(line string)) string {
	r, done, reason := tunnel.Begin(ctx, c)
	defer done()
	if r == nil {
		return reason
	}
	allowed := tunnel.Allowed
	if mode == "browser" {
		allowed = browserHost
	}
	host := tunnel.Request(r)
	if !allowed(host) || mode == "reject" {
		io.WriteString(c, tunnel.Forbidden)
		if mode == "fixture" {
			return ""
		}
		return "policy"
	}
	if mode == "fixture" {
		if _, err := io.WriteString(c, tunnel.Established); err != nil {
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
	times := tunnel.Times{Total: 75 * time.Second}
	// Waiting for the human to type must not consume the TLS connection's
	// lifetime. The trial context bounds the tunnel and each turn has a timer.
	if mode == "interactive" {
		times = tunnel.Times{}
	}
	return tunnel.Join(ctx, c, r, host, times, func() {
		if mode == "browser" && host == "accounts.google.com" && log != nil {
			log("browser=accounts-connected")
		}
	})
}
