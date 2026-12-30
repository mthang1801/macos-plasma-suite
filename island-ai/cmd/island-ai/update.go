package main

import (
	"bytes"
	"context"
	"crypto/tls"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"time"

	"golang.org/x/sys/unix"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/broker"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/sandbox"
)

const (
	cliManifestAMD64    = "https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/linux_amd64.json"
	cliManifestARM64    = "https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/linux_arm64.json"
	cliUpdateInterval   = 24 * time.Hour
	cliUpdateTimeout    = 5 * time.Second
	cliManifestMaxBytes = 64 << 10
	cliCacheMaxBytes    = 1024
	cliUpdateCacheFile  = "cli.update"
)

type cliUpdateFlight struct {
	done      chan struct{}
	installed string
	latest    string
}

type cliUpdater struct {
	state     string
	goos      string
	goarch    string
	now       func() time.Time
	transport http.RoundTripper
	timeout   time.Duration
	log       func(string)
	passed    func() string

	mu     sync.Mutex
	flight *cliUpdateFlight
}

type cliUpdateCache struct {
	Attempted int64  `json:"attempted"`
	Latest    string `json:"latest,omitempty"`
}

var compareCLIVersion = broker.CompareCLIVersion

func offerCLIUpdate(installed, latest string) (string, string) {
	if cmp, ok := compareCLIVersion(installed, latest); ok && cmp < 0 {
		return installed, latest
	}
	return "", ""
}

func cliManifestURL(goos, goarch string) string {
	if goos != "linux" {
		return ""
	}
	switch goarch {
	case "amd64":
		return cliManifestAMD64
	case "arm64":
		return cliManifestARM64
	default:
		return ""
	}
}

func isSHA256Field(s string) bool {
	hexPart, ok := strings.CutPrefix(s, "sha256:")
	if !ok || len(hexPart) != 64 {
		return false
	}
	for i := range len(hexPart) {
		c := hexPart[i]
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) {
			return false
		}
	}
	return true
}

func (u *cliUpdater) nowTime() time.Time {
	if u.now != nil {
		return u.now()
	}
	return time.Now()
}

func (u *cliUpdater) logLine(line string) {
	if u.log != nil {
		u.log(line)
	}
}

func (u *cliUpdater) stateFile(name string) string {
	return filepath.Join(u.state, "island-ai", name)
}

func (u *cliUpdater) httpClient() *http.Client {
	timeout := u.timeout
	if timeout <= 0 {
		timeout = cliUpdateTimeout
	}
	tr := u.transport
	if tr == nil {
		tr = &http.Transport{
			Proxy:               nil, // never inherit environment proxies
			DisableKeepAlives:   true,
			TLSHandshakeTimeout: timeout,
			TLSClientConfig:     &tls.Config{MinVersion: tls.VersionTLS12},
		}
	}
	return &http.Client{
		Transport: tr,
		Jar:       nil, // never store or send cookies
		Timeout:   timeout,
		CheckRedirect: func(*http.Request, []*http.Request) error {
			return errors.New("redirects disabled")
		},
	}
}

func (u *cliUpdater) verifiedInstalled() string {
	passed := u.passed
	if passed == nil {
		passed = (&helper{state: u.state}).passed
	}
	id := passed()
	if id == "" {
		return ""
	}
	fields := strings.Fields(id)
	if len(fields) != 3 || !isSHA256Field(fields[1]) || fields[2] == "" {
		return ""
	}
	installed := sandbox.Version(id)
	if !broker.ValidCLIVersion(installed) {
		return ""
	}
	rawPath, err := os.ReadFile(u.stateFile("agy.path"))
	if err != nil {
		return ""
	}
	agyPath := strings.TrimSpace(string(rawPath))
	agy, err := sandbox.OpenAgy(agyPath)
	if err != nil {
		return ""
	}
	defer agy.Close()
	var st unix.Stat_t
	if err := unix.Fstat(int(agy.Fd()), &st); err != nil {
		return ""
	}
	liveStamp := fmt.Sprintf("%d:%d:%d:%d:%d", st.Dev, st.Ino, st.Size, st.Mtim.Nano(), st.Ctim.Nano())
	if liveStamp != fields[2] || sandbox.Replaced(agy, agyPath) {
		return ""
	}
	return installed
}

func (u *cliUpdater) readCache() (cliUpdateCache, bool) {
	var c cliUpdateCache
	f, err := os.OpenFile(u.stateFile(cliUpdateCacheFile), os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0)
	if err != nil {
		return c, false
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil || !info.Mode().IsRegular() {
		return c, false
	}
	body, err := io.ReadAll(io.LimitReader(f, cliCacheMaxBytes+1))
	if err != nil || len(body) > cliCacheMaxBytes {
		return c, false
	}
	if err := json.Unmarshal(body, &c); err != nil || c.Attempted <= 0 {
		return cliUpdateCache{}, false
	}
	return c, true
}

func (u *cliUpdater) writeCache(c cliUpdateCache) error {
	data, err := json.Marshal(c)
	if err != nil {
		return err
	}
	data = append(data, '\n')
	path := u.stateFile(cliUpdateCacheFile)
	f, err := os.CreateTemp(filepath.Dir(path), cliUpdateCacheFile+"-*")
	if err != nil {
		return err
	}
	tmp := f.Name()
	if err = f.Chmod(0600); err == nil {
		_, err = f.Write(data)
	}
	if err = errors.Join(err, f.Close()); err == nil {
		err = os.Rename(tmp, path)
	}
	if err != nil {
		_ = os.Remove(tmp)
	}
	return err
}

func parseManifestVersion(body []byte) string {
	var obj map[string]json.RawMessage
	if err := json.Unmarshal(body, &obj); err != nil || obj == nil {
		return ""
	}
	raw, ok := obj["version"]
	if !ok {
		return ""
	}
	raw = bytes.TrimSpace(raw)
	if len(raw) == 0 || raw[0] != '"' {
		return ""
	}
	var ver string
	if err := json.Unmarshal(raw, &ver); err != nil {
		return ""
	}
	if !broker.ValidCLIVersion(ver) {
		return ""
	}
	return ver
}

func (u *cliUpdater) fetchManifest(ctx context.Context, manifestURL string) string {
	timeout := u.timeout
	if timeout <= 0 {
		timeout = cliUpdateTimeout
	}
	reqCtx, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()
	req, err := http.NewRequestWithContext(reqCtx, http.MethodGet, manifestURL, nil)
	if err != nil {
		return ""
	}
	// Suppress Go's default User-Agent so no extra metadata leaves the host.
	req.Header.Set("User-Agent", "")
	resp, err := u.httpClient().Do(req)
	if err != nil {
		u.logLine("cli-update=failed")
		return ""
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		u.logLine("cli-update=failed")
		return ""
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, cliManifestMaxBytes+1))
	if err != nil || len(body) > cliManifestMaxBytes {
		u.logLine("cli-update=invalid")
		return ""
	}
	ver := parseManifestVersion(body)
	if ver == "" {
		u.logLine("cli-update=invalid")
	}
	return ver
}

func (u *cliUpdater) checkOnce(ctx context.Context) (installed, latest string) {
	if u == nil || u.state == "" {
		return "", ""
	}
	manifestURL := cliManifestURL(u.goos, u.goarch)
	if manifestURL == "" {
		return "", ""
	}
	installed = u.verifiedInstalled()
	if installed == "" {
		return "", ""
	}
	now := u.nowTime()
	if cached, ok := u.readCache(); ok {
		if now.Before(time.Unix(0, cached.Attempted).Add(cliUpdateInterval)) {
			return offerCLIUpdate(installed, cached.Latest)
		}
	}
	if ctx.Err() != nil {
		return "", ""
	}
	attempted := now.UnixNano()
	if attempted <= 0 {
		return "", ""
	}
	// Persist the 24h lockout before any HTTP call; skip the network if writing fails.
	if err := u.writeCache(cliUpdateCache{Attempted: attempted}); err != nil {
		u.logLine("cli-update=lockout-failed")
		return "", ""
	}
	latest = u.fetchManifest(ctx, manifestURL)
	if latest == "" {
		return "", ""
	}
	if err := u.writeCache(cliUpdateCache{Attempted: attempted, Latest: latest}); err != nil {
		u.logLine("cli-update=cache-not-kept")
	}
	// Re-verify after network I/O so an in-flight CLI replacement cannot publish a stale version.
	return offerCLIUpdate(u.verifiedInstalled(), latest)
}

func (u *cliUpdater) check(ctx context.Context) (installed, latest string) {
	if u == nil {
		return "", ""
	}
	u.mu.Lock()
	if f := u.flight; f != nil {
		u.mu.Unlock()
		select {
		case <-f.done:
			return f.installed, f.latest
		case <-ctx.Done():
			return "", ""
		}
	}
	f := &cliUpdateFlight{done: make(chan struct{})}
	u.flight = f
	u.mu.Unlock()
	defer func() {
		u.mu.Lock()
		f.installed, f.latest = installed, latest
		u.flight = nil
		close(f.done)
		u.mu.Unlock()
	}()
	return u.checkOnce(ctx)
}
