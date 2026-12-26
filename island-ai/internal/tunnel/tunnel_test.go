package tunnel

import (
	"bufio"
	"context"
	"fmt"
	"io"
	"net"
	"net/netip"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

func TestConnectPolicy(t *testing.T) {
	for _, host := range []string{"oauth2.googleapis.com:443", "accounts.google.com:443", "daily-cloudcode-pa.googleapis.com:443", "aicode.googleapis.com:443", "cloudcode-pa.googleapis.com:443", "businessaicode.googleapis.com:443", "www.googleapis.com:443"} {
		for _, agent := range []string{"", "User-Agent: Go-http-client/1.1\r\n"} {
			header := "CONNECT " + host + " HTTP/1.1\r\nHost: " + host + "\r\n" + agent
			for _, extra := range []string{"", "Host: " + host + "\r\n", "Authorization: marker\r\n", "Transfer-Encoding: chunked\r\n"} {
				r := bufio.NewReader(strings.NewReader(header + extra + "\r\n"))
				if got := target(r); (got == strings.TrimSuffix(host, ":443")) != (extra == "") {
					t.Fatal("unexpected decision", host)
				}
			}
		}
	}
	for _, host := range []string{"localhost:443", "10.1.2.3:443", "oauth2.googleapis.com:80", "accounts.google.com.attacker.test:443", "oauth2.googleapis.com@other.test:443", "storage.googleapis.com:443", "[::1]:443"} {
		if target(bufio.NewReader(strings.NewReader("CONNECT "+host+" HTTP/1.1\r\nHost: "+host+"\r\n\r\n"))) != "" {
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

// Refused hosts get the answer and no connection.
func TestChannelRefusesBeforeAnyDial(t *testing.T) {
	far := offline(t)
	a, b := net.Pipe()
	done := make(chan string, 1)
	go func() { done <- Channel(t.Context(), a, func(string) { t.Error("logged") }) }()
	b.SetDeadline(time.Now().Add(time.Second))
	fmt.Fprint(b, "CONNECT example.invalid:443 HTTP/1.1\r\nHost: example.invalid:443\r\n\r\n")
	data, err := io.ReadAll(b)
	b.Close()
	if err != nil || string(data) != Forbidden || <-done != "policy" || len(far) != 0 {
		t.Fatal("refusal", err, string(data), len(far))
	}
}

// Repeated policy refusals within a CLI run are all rejected with 403, while
// logging once per run and then at most once per 10 minutes with the count of
// refusals since and never a host name.
func TestPolicyRefusalLogRateLimitedPerRun(t *testing.T) {
	far := offline(t)
	var clockMu sync.Mutex
	cur := time.Date(2026, 12, 26, 3, 0, 0, 0, time.UTC)
	advance := func(d time.Duration) {
		clockMu.Lock()
		cur = cur.Add(d)
		clockMu.Unlock()
	}
	oldNow := now
	t.Cleanup(func() { now = oldNow })
	now = func() time.Time {
		clockMu.Lock()
		defer clockMu.Unlock()
		return cur
	}

	run := func(host string) (ask func(), lines func() []string, stop func()) {
		t.Helper()
		socket := filepath.Join(t.TempDir(), "proxy")
		l, err := net.Listen("unix", socket)
		if err != nil {
			t.Fatal(err)
		}
		ctx, cancel := context.WithCancel(t.Context())
		var mu sync.Mutex
		var logged []string
		served := make(chan error, 1)
		go func() {
			served <- Serve(ctx, l, Slots, func(parent context.Context, c net.Conn) {
				if reason := Channel(parent, c, func(line string) {
					mu.Lock()
					logged = append(logged, line)
					mu.Unlock()
				}); reason != "" {
					mu.Lock()
					logged = append(logged, "tunnel="+reason)
					mu.Unlock()
				}
			})
		}()
		ask = func() {
			t.Helper()
			c, err := net.Dial("unix", socket)
			if err != nil {
				t.Fatal(err)
			}
			c.SetDeadline(time.Now().Add(2 * time.Second))
			fmt.Fprintf(c, "CONNECT %s:443 HTTP/1.1\r\nHost: %s:443\r\n\r\n", host, host)
			data, err := io.ReadAll(c)
			c.Close()
			if err != nil || string(data) != Forbidden {
				t.Fatalf("refusal %s: err=%v data=%q", host, err, string(data))
			}
		}
		lines = func() []string {
			mu.Lock()
			defer mu.Unlock()
			return append([]string(nil), logged...)
		}
		var stopOnce sync.Once
		stop = func() {
			stopOnce.Do(func() {
				cancel()
				<-served
			})
		}
		return ask, lines, stop
	}

	const host = "telemetry.secret.invalid"
	ask, lines, stop := run(host)
	defer stop()

	// First refusal logs once; 9 more within 10 minutes are still refused without logging.
	ask()
	for range 9 {
		advance(5 * time.Second)
		ask()
	}
	advance(9*time.Minute + 14*time.Second) // 9m59s total since first refusal
	ask()
	if got := lines(); len(got) != 1 || got[0] != "tunnel=policy" {
		t.Fatalf("within 10m: got %v, want [tunnel=policy]", got)
	}

	// At 10m00s, the next refusal logs one summary line with the count since the last log (10 + 1 = 11).
	advance(1 * time.Second)
	ask()
	got := lines()
	if len(got) != 2 || got[1] != "tunnel=policy count=11" {
		t.Fatalf("at 10m: got %v, want second line tunnel=policy count=11", got)
	}

	// More refusals within the next 10m stay quiet; after 10m, logs only the count since the previous log (4).
	for range 3 {
		advance(1 * time.Minute)
		ask()
	}
	if got := lines(); len(got) != 2 {
		t.Fatalf("during second window: got %v", got)
	}
	advance(7 * time.Minute)
	ask()
	got = lines()
	if len(got) != 3 || got[2] != "tunnel=policy count=4" {
		t.Fatalf("at 20m: got %v, want third line tunnel=policy count=4", got)
	}
	for _, line := range got {
		if strings.Contains(line, host) {
			t.Fatalf("log leaked host: %q", line)
		}
	}
	if len(far) != 0 {
		t.Fatalf("refused host dialed upstream: %d", len(far))
	}
	stop()

	// A new run of the CLI gets its own fresh initial log line.
	ask2, lines2, stop2 := run(host)
	defer stop2()
	ask2()
	ask2()
	if got := lines2(); len(got) != 1 || got[0] != "tunnel=policy" {
		t.Fatalf("new run: got %v, want [tunnel=policy]", got)
	}
}
