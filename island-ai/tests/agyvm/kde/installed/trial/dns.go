package main

import (
	"net"
	"net/netip"
)

// nameServer answers every question for an IPv4 address with addr, and every
// other question with none. No name leads out of the guest.
func nameServer(c net.PacketConn, addr netip.Addr) {
	b := make([]byte, 1500)
	for {
		n, from, err := c.ReadFrom(b)
		if err != nil {
			return
		}
		q := b[:n]
		end := 12 // the question: labels up to an empty one, type and class
		for end < len(q) && q[end] != 0 {
			end += int(q[end]) + 1
		}
		end += 5
		if len(q) < 12 || end > len(q) || q[4] != 0 || q[5] != 1 {
			continue
		}
		reply := append([]byte{}, q[:end]...)
		reply[2], reply[3] = 0x81, 0x80
		clear(reply[6:12])
		if q[end-4] == 0 && q[end-3] == 1 { // type A
			reply[7] = 1
			ip := addr.As4()
			reply = append(reply, 0xc0, 12, 0, 1, 0, 1, 0, 0, 0, 60, 0, 4)
			reply = append(reply, ip[:]...)
		}
		_, _ = c.WriteTo(reply, from)
	}
}
