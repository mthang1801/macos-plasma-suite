package tunnel_test

import (
	"bufio"
	"context"
	"crypto/tls"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"path/filepath"
	"sync"
	"testing"
	"time"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/tunnel"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/worker"
)

// The CLI's connections go through both ends: the relay in its sandbox and the
// helper's proxy. This is as many as each takes at once.
const places = 32

// chain is both ends as they are on the desktop, in front of upstream. It
// returns the address the CLI would use as its proxy.
func chain(t *testing.T, upstream string) string {
	t.Helper()
	t.Cleanup(tunnel.Offline(func(ctx context.Context) (net.Conn, error) {
		return new(net.Dialer).DialContext(ctx, "tcp4", upstream)
	}))
	socket := filepath.Join(t.TempDir(), "s")
	l, err := net.Listen("unix", socket)
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	served := make(chan error, 1)
	go func() {
		served <- tunnel.Serve(ctx, l, tunnel.Slots, func(parent context.Context, c net.Conn) { tunnel.Channel(parent, c, nil) })
	}()
	address, wait, err := worker.Relay(ctx, socket, 0)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { cancel(); wait(); <-served })
	return address
}

// A client that keeps its connections, as the CLI's does, to three hosts and
// then asks eight things at once.
func TestKeptAndConcurrentConnections(t *testing.T) {
	server := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		time.Sleep(100 * time.Millisecond)
		io.WriteString(w, "ok")
	}))
	t.Cleanup(server.Close)
	proxy, err := url.Parse("http://" + chain(t, server.Listener.Addr().String()))
	if err != nil {
		t.Fatal(err)
	}
	transport := &http.Transport{Proxy: http.ProxyURL(proxy), TLSClientConfig: &tls.Config{InsecureSkipVerify: true}}
	t.Cleanup(transport.CloseIdleConnections)
	client := &http.Client{Transport: transport, Timeout: 10 * time.Second}
	get := func(host string) error {
		res, err := client.Get("https://" + host + "/")
		if err != nil {
			return err
		}
		defer res.Body.Close()
		_, err = io.ReadAll(res.Body)
		return err
	}
	const www, daily, aicode = "www.googleapis.com", "daily-cloudcode-pa.googleapis.com", "aicode.googleapis.com"
	for _, host := range []string{www, daily, aicode} {
		if err := get(host); err != nil {
			t.Fatal("kept alive:", host, err)
		}
	}
	var wg sync.WaitGroup
	for _, host := range []string{www, daily, daily, daily, daily, daily, aicode, aicode} {
		wg.Go(func() {
			if err := get(host); err != nil {
				t.Error("at once:", host, err)
			}
		})
	}
	wg.Wait()
}

// A connection over the limit waits for a place; it is not closed on.
func TestSurplusWaits(t *testing.T) {
	echo, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { echo.Close() })
	go func() {
		for {
			c, err := echo.Accept()
			if err != nil {
				return
			}
			go func() { defer c.Close(); io.Copy(c, c) }()
		}
	}()
	address := chain(t, echo.Addr().String())
	ask := func() (net.Conn, *bufio.Reader) {
		c, err := net.Dial("tcp4", address)
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { c.Close() })
		io.WriteString(c, "CONNECT oauth2.googleapis.com:443 HTTP/1.1\r\nHost: oauth2.googleapis.com:443\r\n\r\n")
		return c, bufio.NewReader(c)
	}
	given := func(c net.Conn, r *bufio.Reader, within time.Duration) (string, error) {
		c.SetReadDeadline(time.Now().Add(within))
		return r.ReadString('\n')
	}
	var held []net.Conn
	for n := range places {
		c, r := ask()
		if line, err := given(c, r, 5*time.Second); err != nil || line != "HTTP/1.1 200 Connection Established\r\n" {
			t.Fatal("connection", n+1, line, err)
		}
		held = append(held, c)
	}
	c, r := ask()
	line, err := given(c, r, 300*time.Millisecond)
	if ne, ok := err.(net.Error); !ok || !ne.Timeout() {
		t.Fatalf("the surplus does not wait: %q %v", line, err)
	}
	held[0].Close()
	if line, err := given(c, r, 5*time.Second); err != nil || line != "HTTP/1.1 200 Connection Established\r\n" {
		t.Fatal("the surplus does not get the free place:", line, err)
	}
}
