package tunnel

import (
	"net"
	"syscall"
	"testing"

	"golang.org/x/sys/unix"
)

// A connection that died while the computer slept is let go of: what is sent on
// it and not answered ends it.
func TestUpstreamGivesUp(t *testing.T) {
	l, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	c, err := dialUp(t.Context(), "tcp4", l.Addr().String())
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	raw, err := c.(syscall.Conn).SyscallConn()
	if err != nil {
		t.Fatal(err)
	}
	var ms int
	if cerr := raw.Control(func(fd uintptr) { ms, err = unix.GetsockoptInt(int(fd), unix.IPPROTO_TCP, unix.TCP_USER_TIMEOUT) }); cerr != nil || err != nil {
		t.Fatal(cerr, err)
	}
	if ms != 30000 {
		t.Fatal("unanswered data is waited for", ms, "ms")
	}
}
