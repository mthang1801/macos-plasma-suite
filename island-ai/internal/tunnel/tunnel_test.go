package tunnel

import (
	"bufio"
	"fmt"
	"io"
	"net"
	"net/netip"
	"strings"
	"testing"
	"time"
)

func TestConnectPolicy(t *testing.T) {
	for _, host := range []string{"oauth2.googleapis.com:443", "accounts.google.com:443", "daily-cloudcode-pa.googleapis.com:443", "aicode.googleapis.com:443", "cloudcode-pa.googleapis.com:443", "businessaicode.googleapis.com:443", "www.googleapis.com:443"} {
		for _, agent := range []string{"", "User-Agent: Go-http-client/1.1\r\n"} {
			header := "CONNECT " + host + " HTTP/1.1\r\nHost: " + host + "\r\n" + agent
			for _, extra := range []string{"", "Host: " + host + "\r\n", "Authorization: marker\r\n", "Transfer-Encoding: chunked\r\n"} {
				r := bufio.NewReader(strings.NewReader(header + extra + "\r\n"))
				if got := target(r, false); (got == strings.TrimSuffix(host, ":443")) != (extra == "") {
					t.Fatal("unexpected decision", host)
				}
			}
		}
	}
	for _, host := range []string{"localhost:443", "10.1.2.3:443", "oauth2.googleapis.com:80", "accounts.google.com.attacker.test:443", "oauth2.googleapis.com@other.test:443", "storage.googleapis.com:443", "[::1]:443"} {
		if target(bufio.NewReader(strings.NewReader("CONNECT "+host+" HTTP/1.1\r\nHost: "+host+"\r\n\r\n")), false) != "" {
			t.Fatal("unexpected destination")
		}
	}
}

func TestNoLocalOrMixedDNS(t *testing.T) {
	good := netip.MustParseAddr("142.250.1.1")
	if pin([]netip.Addr{good}) != good || pin(nil).IsValid() {
		t.Fatal("public address policy")
	}
	for _, raw := range []string{"0.1.2.3", "127.0.0.1", "10.0.0.1", "100.64.0.1", "172.16.0.1", "192.168.1.1", "169.254.169.254", "192.0.2.1", "198.18.0.1", "203.0.113.1", "::1", "fc00::1", "::ffff:10.0.0.1", "224.0.0.1", "240.0.0.1"} {
		if pin([]netip.Addr{good, netip.MustParseAddr(raw)}).IsValid() {
			t.Fatal("accepted mixed answer", raw)
		}
	}
}

func TestOfflineChannelDoesNotDial(t *testing.T) {
	for _, tc := range []struct{ host, want string }{
		{"oauth2.googleapis.com", "HTTP/1.1 200 Connection Established\r\n\r\npong"},
		{"example.invalid", "HTTP/1.1 403 Forbidden\r\n\r\n"},
	} {
		a, b := net.Pipe()
		done := make(chan string, 1)
		go func() { done <- Channel(t.Context(), a, "fixture", nil) }()
		b.SetDeadline(time.Now().Add(time.Second))
		fmt.Fprintf(b, "CONNECT %s:443 HTTP/1.1\r\nHost: %s:443\r\n\r\nping", tc.host, tc.host)
		data, err := io.ReadAll(b)
		b.Close()
		if err != nil || string(data) != tc.want || <-done != "" {
			t.Fatal("bridge control failed")
		}
	}
}

func TestBrowserScope(t *testing.T) {
	for _, tc := range []struct {
		host string
		ok   bool
	}{{"accounts.google.com", true}, {"www.gstatic.com", true}, {"accounts.google.com.invalid", false}, {"daily-cloudcode-pa.googleapis.com", false}, {"localhost", false}} {
		r := bufio.NewReader(strings.NewReader("CONNECT " + tc.host + ":443 HTTP/1.1\r\nHost: " + tc.host + ":443\r\n\r\n"))
		if (target(r, true) != "") != tc.ok {
			t.Errorf("bad browser scope for %s", tc.host)
		}
	}
}
