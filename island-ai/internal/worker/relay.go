package worker

import (
	"context"
	"io"
	"net"
	"time"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/tunnel"
)

// Relay gives a sandbox without a network a proxy address: each connection to
// it is passed to the Unix socket, tunnel.Slots at a time, until ctx ends. A
// connection lasts for limit, or as long as ctx if limit is 0. wait returns once
// the relay has stopped.
func Relay(ctx context.Context, socket string, limit time.Duration) (addr string, wait func(), err error) {
	l, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return "", nil, err
	}
	done := make(chan error, 1)
	go func() {
		done <- tunnel.Serve(ctx, l, tunnel.Slots, func(parent context.Context, c net.Conn) {
			up, err := new(net.Dialer).DialContext(parent, "unix", socket)
			if err != nil {
				return
			}
			defer up.Close()
			if limit > 0 {
				c.SetDeadline(time.Now().Add(limit))
			} else {
				deadline, _ := parent.Deadline()
				c.SetDeadline(deadline)
				up.SetDeadline(deadline)
			}
			closed := make(chan struct{})
			go func() { defer close(closed); io.Copy(up, c); up.Close() }()
			io.Copy(c, up)
			c.Close()
			<-closed
		})
	}()
	return l.Addr().String(), func() { <-done }, nil
}
