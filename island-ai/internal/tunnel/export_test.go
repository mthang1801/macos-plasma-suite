package tunnel

import (
	"context"
	"net"
	"net/netip"
)

// Offline makes every allowed host resolve and dial gives the connection to it,
// for the tests that put the worker's relay in front.
func Offline(dial func(context.Context) (net.Conn, error)) (restore func()) {
	oldLookup, oldDial := lookup, dialUp
	lookup = func(context.Context, string, string) ([]netip.Addr, error) {
		return []netip.Addr{netip.MustParseAddr("142.250.1.1")}, nil
	}
	dialUp = func(ctx context.Context, _, _ string) (net.Conn, error) { return dial(ctx) }
	return func() { lookup, dialUp = oldLookup, oldDial }
}
