package main

import (
	"context"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"golang.org/x/sys/unix"
)

const (
	officialAMD64Manifest = "https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/linux_amd64.json"
	officialARM64Manifest = "https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/linux_arm64.json"
)

type roundTripFunc func(*http.Request) (*http.Response, error)

func (f roundTripFunc) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

func httpResponse(status int, body string, header http.Header) *http.Response {
	if header == nil {
		header = make(http.Header)
	}
	return &http.Response{
		StatusCode: status,
		Header:     header,
		Body:       io.NopCloser(strings.NewReader(body)),
	}
}

// setupVerifiedAGY writes a synthetic executable agy (that writes ranPath if ever executed),
// agy.path, and an agy.check line with the live file's fstat stamp.
func setupVerifiedAGY(t *testing.T, version, prefix string) (stateDir, agyPath, ranPath string) {
	t.Helper()
	root := t.TempDir()
	stateDir = filepath.Join(root, "state")
	if err := os.MkdirAll(filepath.Join(stateDir, "island-ai"), 0700); err != nil {
		t.Fatal(err)
	}
	agyPath = filepath.Join(root, "agy")
	ranPath = filepath.Join(root, "agy.ran")
	script := "#!/bin/sh\necho ran >'" + ranPath + "'\n"
	if err := os.WriteFile(agyPath, []byte(script), 0700); err != nil {
		t.Fatal(err)
	}
	var st unix.Stat_t
	if err := unix.Stat(agyPath, &st); err != nil {
		t.Fatal(err)
	}
	stamp := fmt.Sprintf("%d:%d:%d:%d:%d", st.Dev, st.Ino, st.Size, st.Mtim.Nano(), st.Ctim.Nano())
	if err := os.WriteFile(filepath.Join(stateDir, "island-ai", "agy.path"), []byte(agyPath+"\n"), 0600); err != nil {
		t.Fatal(err)
	}
	if prefix != "" {
		line := fmt.Sprintf("%s %s sha256:%s %s\n", prefix, version, strings.Repeat("0", 64), stamp)
		if err := os.WriteFile(filepath.Join(stateDir, "island-ai", "agy.check"), []byte(line), 0600); err != nil {
			t.Fatal(err)
		}
	}
	return stateDir, agyPath, ranPath
}

type countingReader struct {
	prefix string
	off    int
	total  int
	read   atomic.Int64
}

func (r *countingReader) Read(p []byte) (int, error) {
	if r.off >= r.total {
		return 0, io.EOF
	}
	n := 0
	for n < len(p) && r.off < r.total {
		if r.off < len(r.prefix) {
			p[n] = r.prefix[r.off]
		} else if r.off == r.total-2 {
			p[n] = '"'
		} else if r.off == r.total-1 {
			p[n] = '}'
		} else {
			p[n] = 'a'
		}
		n++
		r.off++
	}
	r.read.Add(int64(n))
	return n, nil
}

func TestCLIUpdateVersionOrderAndValidation(t *testing.T) {
	for _, tc := range []struct {
		a, b string
		want int
	}{
		{"1.9.9", "1.10.0", -1},
		{"1.6.4", "1.6.10", -1},
		{"1.6.4", "2.0.0", -1},
		{"0.9.9", "0.10.0", -1},
		{"1.10.0", "1.9.9", 1},
		{"1.6.4", "1.6.4", 0},
		{"0.0.0", "0.0.0", 0},
	} {
		got, ok := compareCLIVersion(tc.a, tc.b)
		if !ok || got != tc.want {
			t.Errorf("compareCLIVersion(%q, %q) = (%d, %v), want (%d, true)", tc.a, tc.b, got, ok, tc.want)
		}
	}

	for _, bad := range []string{
		"", "v1.6.4", "1.6", "1.6.4.0", "1.6.4-beta", "1.6.4+build",
		" 1.6.4", "1.6.4\n", "1.a.4", "-1.2.3", "01.2.3",
		"1.2.99999999999999999999", "1.6.4; rm -rf /",
	} {
		if _, ok := compareCLIVersion("1.6.4", bad); ok {
			t.Errorf("compareCLIVersion accepted invalid version %q", bad)
		}
		if _, ok := compareCLIVersion(bad, "1.6.4"); ok {
			t.Errorf("compareCLIVersion accepted invalid installed %q", bad)
		}
	}
}

func TestCLIUpdateVerifiedInstalledVersionAndManifestRequest(t *testing.T) {
	for _, arch := range []struct {
		goarch, wantURL string
	}{
		{"amd64", officialAMD64Manifest},
		{"arm64", officialARM64Manifest},
	} {
		stateDir, _, ranPath := setupVerifiedAGY(t, "1.6.4", "ok")
		var calls atomic.Int32
		u := &cliUpdater{
			state:  stateDir,
			goos:   "linux",
			goarch: arch.goarch,
			now:    func() time.Time { return time.Date(2026, 12, 30, 10, 0, 0, 0, time.UTC) },
			transport: roundTripFunc(func(req *http.Request) (*http.Response, error) {
				calls.Add(1)
				if req.Method != http.MethodGet || req.URL.String() != arch.wantURL || req.URL.RawQuery != "" {
					t.Errorf("unexpected request: %s %s", req.Method, req.URL.String())
				}
				if req.Body != nil && req.Body != http.NoBody {
					t.Errorf("manifest GET must not send a body")
				}
				if _, ok := req.Context().Deadline(); !ok {
					t.Errorf("manifest GET must have a bounded context deadline")
				}
				for _, forbidden := range []string{"Cookie", "Authorization", "Proxy-Authorization"} {
					if v := req.Header.Get(forbidden); v != "" {
						t.Errorf("request leaked header %s=%q", forbidden, v)
					}
				}
				for k, vals := range req.Header {
					for _, v := range vals {
						if strings.Contains(v, "1.6.4") || strings.Contains(v, stateDir) {
							t.Errorf("header %s leaked local/version data: %q", k, v)
						}
					}
				}
				body := `{"version":"1.10.0","url":"https://evil.example/install.sh","command":"sh -c evil","sha256":"deadbeef"}`
				return httpResponse(http.StatusOK, body, nil), nil
			}),
		}
		installed, latest := u.check(context.Background())
		if installed != "1.6.4" || latest != "1.10.0" || calls.Load() != 1 {
			t.Fatalf("%s: got (%q, %q) calls=%d", arch.goarch, installed, latest, calls.Load())
		}
		if _, err := os.Stat(ranPath); !os.IsNotExist(err) {
			t.Fatalf("%s: helper executed agy binary", arch.goarch)
		}
	}

	// Hardened default HTTP client must disable proxy, cookies, and redirects (no dialing).
	defClient := (&cliUpdater{state: t.TempDir()}).httpClient()
	if defClient.Jar != nil {
		t.Error("default client must disable cookies (Jar == nil)")
	}
	if defClient.CheckRedirect == nil {
		t.Error("default client must set CheckRedirect")
	} else {
		req, _ := http.NewRequest(http.MethodGet, officialAMD64Manifest, nil)
		if err := defClient.CheckRedirect(req, []*http.Request{req}); err == nil {
			t.Error("default client CheckRedirect must reject redirects")
		}
	}
	tr, ok := defClient.Transport.(*http.Transport)
	if !ok || tr.Proxy != nil {
		t.Errorf("default transport must be *http.Transport with Proxy == nil, got %T", defClient.Transport)
	}

	// Unsupported OS/arch must never hit the network.
	for _, plat := range [][2]string{{"darwin", "arm64"}, {"windows", "amd64"}, {"linux", "386"}, {"linux", "riscv64"}} {
		stateDir, _, _ := setupVerifiedAGY(t, "1.6.4", "ok")
		var calls atomic.Int32
		u := &cliUpdater{
			state: stateDir, goos: plat[0], goarch: plat[1],
			transport: roundTripFunc(func(*http.Request) (*http.Response, error) {
				calls.Add(1)
				return httpResponse(http.StatusOK, `{"version":"1.10.0"}`, nil), nil
			}),
		}
		if _, latest := u.check(context.Background()); latest != "" || calls.Load() != 0 {
			t.Errorf("%v: got latest=%q calls=%d, want empty and 0 calls", plat, latest, calls.Load())
		}
	}

	// Unverified, unknown, missing, unsafe, or stale-stamp CLI must offer no update and make 0 requests.
	for _, tc := range []struct {
		name  string
		setup func(*testing.T) string
	}{
		{"missing-check", func(t *testing.T) string { s, _, _ := setupVerifiedAGY(t, "1.6.4", ""); return s }},
		{"failed-check", func(t *testing.T) string { s, _, _ := setupVerifiedAGY(t, "1.6.4", "abilities"); return s }},
		{"unknown-version", func(t *testing.T) string { s, _, _ := setupVerifiedAGY(t, "-", "ok"); return s }},
		{"world-writable-agy", func(t *testing.T) string {
			s, agy, _ := setupVerifiedAGY(t, "1.6.4", "ok")
			if err := os.Chmod(agy, 0777); err != nil {
				t.Fatal(err)
			}
			return s
		}},
		{"stale-stamp-after-replace", func(t *testing.T) string {
			s, agy, _ := setupVerifiedAGY(t, "1.6.4", "ok")
			tmp := agy + ".new"
			if err := os.WriteFile(tmp, []byte("#!/bin/sh\n# replaced binary with different size\n"), 0700); err != nil {
				t.Fatal(err)
			}
			if err := os.Rename(tmp, agy); err != nil {
				t.Fatal(err)
			}
			return s
		}},
	} {
		var calls atomic.Int32
		u := &cliUpdater{
			state: tc.setup(t), goos: "linux", goarch: "amd64",
			transport: roundTripFunc(func(*http.Request) (*http.Response, error) {
				calls.Add(1)
				return httpResponse(http.StatusOK, `{"version":"1.10.0"}`, nil), nil
			}),
		}
		if installed, latest := u.check(context.Background()); installed != "" || latest != "" || calls.Load() != 0 {
			t.Errorf("%s: got (%q, %q) calls=%d, want (\"\", \"\") and 0 calls", tc.name, installed, latest, calls.Load())
		}
	}

	// Replacing agy on disk after a warm cache must invalidate the update offer with 0 extra fetches.
	warmState, warmAgy, _ := setupVerifiedAGY(t, "1.6.4", "ok")
	var warmCalls atomic.Int32
	warmU := &cliUpdater{
		state: warmState, goos: "linux", goarch: "amd64",
		now: func() time.Time { return time.Date(2026, 12, 30, 10, 0, 0, 0, time.UTC) },
		transport: roundTripFunc(func(*http.Request) (*http.Response, error) {
			warmCalls.Add(1)
			return httpResponse(http.StatusOK, `{"version":"1.10.0"}`, nil), nil
		}),
	}
	if ins, lat := warmU.check(context.Background()); ins != "1.6.4" || lat != "1.10.0" || warmCalls.Load() != 1 {
		t.Fatalf("warm cache setup = (%q, %q) calls=%d", ins, lat, warmCalls.Load())
	}
	tmp := warmAgy + ".updated"
	if err := os.WriteFile(tmp, []byte("#!/bin/sh\n# manually upgraded binary\n"), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(tmp, warmAgy); err != nil {
		t.Fatal(err)
	}
	if ins, lat := warmU.check(context.Background()); ins != "" || lat != "" || warmCalls.Load() != 1 {
		t.Fatalf("after binary replace with warm cache = (%q, %q) calls=%d, want (\"\", \"\") calls=1", ins, lat, warmCalls.Load())
	}
}

func TestCLIUpdateMalformedOversizeRejectedAndTimeout(t *testing.T) {
	now := time.Date(2026, 12, 30, 10, 0, 0, 0, time.UTC)

	for _, tc := range []struct {
		name   string
		status int
		body   string
		header http.Header
	}{
		{"bad-json", http.StatusOK, "{not json", nil},
		{"empty-body", http.StatusOK, "", nil},
		{"null-json", http.StatusOK, "null", nil},
		{"missing-version", http.StatusOK, `{"latest":"1.10.0"}`, nil},
		{"numeric-version", http.StatusOK, `{"version":110}`, nil},
		{"prefix-version", http.StatusOK, `{"version":"v1.10.0"}`, nil},
		{"prerelease-version", http.StatusOK, `{"version":"1.10.0-rc1"}`, nil},
		{"newline-version", http.StatusOK, `{"version":"1.10.0\n"}`, nil},
		{"command-version", http.StatusOK, `{"version":"1.10.0; id"}`, nil},
		{"http-403", http.StatusForbidden, `{"version":"1.10.0"}`, nil},
		{"http-404", http.StatusNotFound, `{"version":"1.10.0"}`, nil},
		{"http-500", http.StatusInternalServerError, `{"version":"1.10.0"}`, nil},
		{"redirect-302", http.StatusFound, "", http.Header{"Location": {"https://evil.example/linux_amd64.json"}}},
	} {
		stateDir, _, _ := setupVerifiedAGY(t, "1.6.4", "ok")
		var calls atomic.Int32
		u := &cliUpdater{
			state: stateDir, goos: "linux", goarch: "amd64",
			now: func() time.Time { return now },
			transport: roundTripFunc(func(*http.Request) (*http.Response, error) {
				calls.Add(1)
				return httpResponse(tc.status, tc.body, tc.header), nil
			}),
		}
		if _, latest := u.check(context.Background()); latest != "" || calls.Load() != 1 {
			t.Errorf("%s: got latest=%q calls=%d, want empty and 1 call", tc.name, latest, calls.Load())
		}
	}

	// Oversize body must be rejected without reading unbounded memory.
	stateDir, _, _ := setupVerifiedAGY(t, "1.6.4", "ok")
	huge := &countingReader{prefix: `{"version":"1.10.0","pad":"`, total: 1 << 20}
	uOversize := &cliUpdater{
		state: stateDir, goos: "linux", goarch: "amd64",
		now: func() time.Time { return now },
		transport: roundTripFunc(func(*http.Request) (*http.Response, error) {
			return &http.Response{StatusCode: http.StatusOK, Header: make(http.Header), Body: io.NopCloser(huge)}, nil
		}),
	}
	if _, latest := uOversize.check(context.Background()); latest != "" {
		t.Fatalf("oversize response accepted: %q", latest)
	}
	if huge.read.Load() > 128<<10 {
		t.Fatalf("oversize response was not bounded: read %d bytes", huge.read.Load())
	}

	// Hung manifest fetch must fail quickly via short timeout.
	stateDir2, _, _ := setupVerifiedAGY(t, "1.6.4", "ok")
	uTimeout := &cliUpdater{
		state: stateDir2, goos: "linux", goarch: "amd64",
		now:     func() time.Time { return now },
		timeout: 30 * time.Millisecond,
		transport: roundTripFunc(func(req *http.Request) (*http.Response, error) {
			<-req.Context().Done()
			return nil, req.Context().Err()
		}),
	}
	start := time.Now()
	if _, latest := uTimeout.check(context.Background()); latest != "" {
		t.Fatalf("timed-out fetch returned %q", latest)
	}
	if elapsed := time.Since(start); elapsed > 500*time.Millisecond {
		t.Fatalf("timed-out fetch took %v", elapsed)
	}
}

func TestCLIUpdateCache24hSuccessFailureAndRestart(t *testing.T) {
	// Success cached for 24h across restarts, no cookies echoed on next fetch.
	stateDir, _, _ := setupVerifiedAGY(t, "1.6.4", "ok")
	cur := time.Date(2026, 12, 30, 10, 0, 0, 0, time.UTC)
	now := func() time.Time { return cur }
	var calls atomic.Int32
	tr := roundTripFunc(func(req *http.Request) (*http.Response, error) {
		if c := req.Header.Get("Cookie"); c != "" {
			t.Errorf("subsequent fetch leaked Cookie=%q", c)
		}
		if calls.Add(1) == 1 {
			return httpResponse(http.StatusOK, `{"version":"1.10.0"}`, http.Header{"Set-Cookie": {"sid=secret"}}), nil
		}
		return httpResponse(http.StatusOK, `{"version":"1.11.0"}`, nil), nil
	})
	newUpdater := func() *cliUpdater {
		return &cliUpdater{state: stateDir, goos: "linux", goarch: "amd64", now: now, transport: tr}
	}

	u := newUpdater()
	if ins, lat := u.check(context.Background()); ins != "1.6.4" || lat != "1.10.0" || calls.Load() != 1 {
		t.Fatalf("first fetch = (%q, %q) calls=%d", ins, lat, calls.Load())
	}
	cur = cur.Add(23*time.Hour + 59*time.Minute)
	if ins, lat := u.check(context.Background()); ins != "1.6.4" || lat != "1.10.0" || calls.Load() != 1 {
		t.Fatalf("within 24h same instance = (%q, %q) calls=%d", ins, lat, calls.Load())
	}
	// Simulated helper restart: fresh cliUpdater reads disk cache without hitting network.
	uRestarted := newUpdater()
	if ins, lat := uRestarted.check(context.Background()); ins != "1.6.4" || lat != "1.10.0" || calls.Load() != 1 {
		t.Fatalf("within 24h after restart = (%q, %q) calls=%d", ins, lat, calls.Load())
	}
	cur = cur.Add(time.Minute) // exactly 24h since first attempt
	if ins, lat := uRestarted.check(context.Background()); ins != "1.6.4" || lat != "1.11.0" || calls.Load() != 2 {
		t.Fatalf("at 24h refresh = (%q, %q) calls=%d", ins, lat, calls.Load())
	}

	// Failure must also be cached for 24h across restarts before retrying.
	failState, _, _ := setupVerifiedAGY(t, "1.6.4", "ok")
	failCur := time.Date(2026, 12, 30, 10, 0, 0, 0, time.UTC)
	failNow := func() time.Time { return failCur }
	var failCalls atomic.Int32
	failTR := roundTripFunc(func(*http.Request) (*http.Response, error) {
		if failCalls.Add(1) == 1 {
			return httpResponse(http.StatusInternalServerError, "down", nil), nil
		}
		return httpResponse(http.StatusOK, `{"version":"1.10.0"}`, nil), nil
	})
	newFailUpdater := func() *cliUpdater {
		return &cliUpdater{state: failState, goos: "linux", goarch: "amd64", now: failNow, transport: failTR}
	}

	uf := newFailUpdater()
	if _, lat := uf.check(context.Background()); lat != "" || failCalls.Load() != 1 {
		t.Fatalf("initial failure = %q calls=%d", lat, failCalls.Load())
	}
	failCur = failCur.Add(1 * time.Hour)
	if _, lat := uf.check(context.Background()); lat != "" || failCalls.Load() != 1 {
		t.Fatalf("failure retry at 1h = %q calls=%d", lat, failCalls.Load())
	}
	failCur = failCur.Add(22*time.Hour + 59*time.Minute)
	if _, lat := newFailUpdater().check(context.Background()); lat != "" || failCalls.Load() != 1 {
		t.Fatalf("failure retry after restart at 23h59m = %q calls=%d", lat, failCalls.Load())
	}
	failCur = failCur.Add(time.Minute) // 24h elapsed
	if ins, lat := newFailUpdater().check(context.Background()); ins != "1.6.4" || lat != "1.10.0" || failCalls.Load() != 2 {
		t.Fatalf("retry after 24h = (%q, %q) calls=%d", ins, lat, failCalls.Load())
	}
}

func TestCLIUpdateNoDuplicateConcurrentFetches(t *testing.T) {
	stateDir, _, _ := setupVerifiedAGY(t, "1.6.4", "ok")
	var calls atomic.Int32
	entered := make(chan struct{}, 1)
	release := make(chan struct{})
	u := &cliUpdater{
		state:  stateDir,
		goos:   "linux",
		goarch: "amd64",
		now:    func() time.Time { return time.Date(2026, 12, 30, 10, 0, 0, 0, time.UTC) },
		transport: roundTripFunc(func(*http.Request) (*http.Response, error) {
			if calls.Add(1) == 1 {
				entered <- struct{}{}
			}
			<-release
			return httpResponse(http.StatusOK, `{"version":"1.10.0"}`, nil), nil
		}),
	}

	const n = 6
	start := make(chan struct{})
	var wg sync.WaitGroup
	results := make([][2]string, n)
	for i := range n {
		wg.Add(1)
		go func(idx int) {
			defer wg.Done()
			<-start
			ins, lat := u.check(context.Background())
			results[idx] = [2]string{ins, lat}
		}(i)
	}
	close(start)
	select {
	case <-entered:
	case <-time.After(2 * time.Second):
		close(release)
		t.Fatal("manifest fetch did not start")
	}
	time.Sleep(20 * time.Millisecond)
	if got := calls.Load(); got != 1 {
		close(release)
		t.Fatalf("concurrent RoundTrip calls while in-flight = %d, want 1", got)
	}
	close(release)
	wg.Wait()

	if got := calls.Load(); got != 1 {
		t.Fatalf("total concurrent RoundTrip calls = %d, want 1", got)
	}
	for i, res := range results {
		if res != [2]string{"1.6.4", "1.10.0"} {
			t.Errorf("caller %d got %v, want [1.6.4 1.10.0]", i, res)
		}
	}
}

func writeVerifiedCheck(t *testing.T, stateDir, agyPath, version string) {
	t.Helper()
	var st unix.Stat_t
	if err := unix.Stat(agyPath, &st); err != nil {
		t.Fatal(err)
	}
	stamp := fmt.Sprintf("%d:%d:%d:%d:%d", st.Dev, st.Ino, st.Size, st.Mtim.Nano(), st.Ctim.Nano())
	line := fmt.Sprintf("ok %s sha256:%s %s\n", version, strings.Repeat("0", 64), stamp)
	if err := os.WriteFile(filepath.Join(stateDir, "island-ai", "agy.check"), []byte(line), 0600); err != nil {
		t.Fatal(err)
	}
}

func TestCLIUpdateReplaceBinaryDuringFetch(t *testing.T) {
	stateDir, agyPath, _ := setupVerifiedAGY(t, "1.6.4", "ok")
	cur := time.Date(2026, 12, 30, 10, 0, 0, 0, time.UTC)
	var calls atomic.Int32
	tr := roundTripFunc(func(*http.Request) (*http.Response, error) {
		if calls.Add(1) == 1 {
			tmp := agyPath + ".replaced"
			if err := os.WriteFile(tmp, []byte("#!/bin/sh\n# replaced during in-flight manifest fetch\n"), 0700); err != nil {
				t.Errorf("write replacement agy: %v", err)
			} else if err := os.Rename(tmp, agyPath); err != nil {
				t.Errorf("rename replacement agy: %v", err)
			}
		}
		return httpResponse(http.StatusOK, `{"version":"1.10.0"}`, nil), nil
	})
	newUpdater := func() *cliUpdater {
		return &cliUpdater{
			state: stateDir, goos: "linux", goarch: "amd64",
			now: func() time.Time { return cur }, transport: tr,
		}
	}

	u := newUpdater()
	if ins, lat := u.check(context.Background()); ins != "" || lat != "" || calls.Load() != 1 {
		t.Fatalf("replace during fetch = (%q, %q) calls=%d, want (\"\", \"\") calls=1", ins, lat, calls.Load())
	}
	// Still unverified within cooldown: must stay empty with 0 extra fetches.
	cur = cur.Add(time.Hour)
	if ins, lat := newUpdater().check(context.Background()); ins != "" || lat != "" || calls.Load() != 1 {
		t.Fatalf("unverified within cooldown = (%q, %q) calls=%d, want (\"\", \"\") calls=1", ins, lat, calls.Load())
	}
	// Re-verified to an older replacement within cooldown: reuse cached latest, 0 re-fetches.
	writeVerifiedCheck(t, stateDir, agyPath, "1.8.0")
	if ins, lat := newUpdater().check(context.Background()); ins != "1.8.0" || lat != "1.10.0" || calls.Load() != 1 {
		t.Fatalf("re-verified 1.8.0 within cooldown = (%q, %q) calls=%d, want (1.8.0, 1.10.0) calls=1", ins, lat, calls.Load())
	}
	// Re-verified to latest within cooldown: offer no update and do not re-fetch.
	writeVerifiedCheck(t, stateDir, agyPath, "1.10.0")
	if ins, lat := newUpdater().check(context.Background()); ins != "" || lat != "" || calls.Load() != 1 {
		t.Fatalf("re-verified 1.10.0 within cooldown = (%q, %q) calls=%d, want (\"\", \"\") calls=1", ins, lat, calls.Load())
	}
}

func TestCLIUpdateBackwardClockAfterSuccessAcrossRestart(t *testing.T) {
	stateDir, _, _ := setupVerifiedAGY(t, "1.6.4", "ok")
	t0 := time.Date(2026, 12, 30, 10, 0, 0, 0, time.UTC)
	cur := t0
	var calls atomic.Int32
	tr := roundTripFunc(func(*http.Request) (*http.Response, error) {
		if calls.Add(1) == 1 {
			return httpResponse(http.StatusOK, `{"version":"1.10.0"}`, nil), nil
		}
		return httpResponse(http.StatusOK, `{"version":"1.11.0"}`, nil), nil
	})
	newUpdater := func() *cliUpdater {
		return &cliUpdater{
			state: stateDir, goos: "linux", goarch: "amd64",
			now: func() time.Time { return cur }, transport: tr,
		}
	}

	if ins, lat := newUpdater().check(context.Background()); ins != "1.6.4" || lat != "1.10.0" || calls.Load() != 1 {
		t.Fatalf("initial success = (%q, %q) calls=%d", ins, lat, calls.Load())
	}
	for _, step := range []struct {
		label string
		at    time.Time
	}{
		{"backward-2h", t0.Add(-2 * time.Hour)},
		{"backward-30h", t0.Add(-30 * time.Hour)},
		{"forward-23h59m", t0.Add(23*time.Hour + 59*time.Minute)},
	} {
		cur = step.at
		if ins, lat := newUpdater().check(context.Background()); ins != "1.6.4" || lat != "1.10.0" || calls.Load() != 1 {
			t.Fatalf("%s after restart = (%q, %q) calls=%d, want (1.6.4, 1.10.0) calls=1", step.label, ins, lat, calls.Load())
		}
	}
	cur = t0.Add(24 * time.Hour)
	if ins, lat := newUpdater().check(context.Background()); ins != "1.6.4" || lat != "1.11.0" || calls.Load() != 2 {
		t.Fatalf("at 24h after restart = (%q, %q) calls=%d, want (1.6.4, 1.11.0) calls=2", ins, lat, calls.Load())
	}
}

func TestCLIUpdateBackwardClockAfterFailureAcrossRestart(t *testing.T) {
	stateDir, _, _ := setupVerifiedAGY(t, "1.6.4", "ok")
	t0 := time.Date(2026, 12, 30, 10, 0, 0, 0, time.UTC)
	cur := t0
	var calls atomic.Int32
	tr := roundTripFunc(func(*http.Request) (*http.Response, error) {
		if calls.Add(1) == 1 {
			return httpResponse(http.StatusInternalServerError, "down", nil), nil
		}
		return httpResponse(http.StatusOK, `{"version":"1.10.0"}`, nil), nil
	})
	newUpdater := func() *cliUpdater {
		return &cliUpdater{
			state: stateDir, goos: "linux", goarch: "amd64",
			now: func() time.Time { return cur }, transport: tr,
		}
	}

	if ins, lat := newUpdater().check(context.Background()); ins != "" || lat != "" || calls.Load() != 1 {
		t.Fatalf("initial failure = (%q, %q) calls=%d", ins, lat, calls.Load())
	}
	for _, step := range []struct {
		label string
		at    time.Time
	}{
		{"backward-2h", t0.Add(-2 * time.Hour)},
		{"backward-30h", t0.Add(-30 * time.Hour)},
		{"forward-23h59m", t0.Add(23*time.Hour + 59*time.Minute)},
	} {
		cur = step.at
		if ins, lat := newUpdater().check(context.Background()); ins != "" || lat != "" || calls.Load() != 1 {
			t.Fatalf("%s after restart = (%q, %q) calls=%d, want (\"\", \"\") calls=1", step.label, ins, lat, calls.Load())
		}
	}
	cur = t0.Add(24 * time.Hour)
	if ins, lat := newUpdater().check(context.Background()); ins != "1.6.4" || lat != "1.10.0" || calls.Load() != 2 {
		t.Fatalf("at 24h after restart = (%q, %q) calls=%d, want (1.6.4, 1.10.0) calls=2", ins, lat, calls.Load())
	}
}
