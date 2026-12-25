package trialtunnel

import (
	"fmt"
	"io"
	"net"
	"testing"
	"time"
)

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
		if browserHost(tc.host) != tc.ok {
			t.Errorf("bad browser scope for %s", tc.host)
		}
	}
}
