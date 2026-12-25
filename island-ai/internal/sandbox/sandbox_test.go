package sandbox

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/sandboxtest"
)

func context_() context.Context { return context.Background() }

func look(t *testing.T, p Paths, door bool) seen {
	t.Helper()
	ctx, cancel := context.WithTimeout(t.Context(), 20*time.Second)
	defer cancel()
	cmd := Command(ctx, p, door, "list")
	var out, errs bytes.Buffer
	cmd.Stdout, cmd.Stderr = &out, &errs
	if err := cmd.Run(); err != nil {
		t.Fatal(err, errs.String())
	}
	var s seen
	if err := json.Unmarshal(out.Bytes(), &s); err != nil {
		t.Fatal(err, out.String())
	}
	return s
}

// The exact contents of the sandbox. A line that appears here is something the
// CLI can read.
func TestSandboxSeesExactly(t *testing.T) {
	p := paths(t, "")
	if err := os.WriteFile(filepath.Join(p.Home, "kept"), nil, 0600); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"proxy", "bus"} {
		l, err := net.Listen("unix", filepath.Join(p.Egress, name))
		if err != nil {
			t.Fatal(err)
		}
		defer l.Close()
	}
	// The helper's own environment must not reach the sandbox.
	t.Setenv("SSH_AUTH_SOCK", "/run/user/1/ssh")
	t.Setenv("GOOGLE_API_KEY", "key")

	for _, door := range []bool{false, true} {
		s := look(t, p, door)
		env := []string{"HOME=/home/island", "LANG=C", "PATH=/bin", "PWD=/workspace", "SSL_CERT_FILE=/ca.pem", "USER=island", "XDG_CONFIG_HOME=/home/island/.config"}
		if door {
			env = append([]string{"DBUS_SESSION_BUS_ADDRESS=unix:path=/link/bus"}, env...)
		}
		want := seen{
			UID: os.Getuid(),
			Dirs: map[string][]string{
				"/":            {"bin", "ca.pem", "dev", "etc", "home", "island-ai", "lib64", "link", "proc", "tmp", "workspace"},
				"/bin":         {"agy"},
				"/etc":         {"passwd"},
				"/home":        {"island"},
				"/home/island": {"kept"},
				"/link":        {"bus", "proxy"},
				"/tmp":         {},
				"/workspace":   {},
				"/dev":         {"core", "fd", "full", "null", "ptmx", "pts", "random", "shm", "stderr", "stdin", "stdout", "tty", "urandom", "zero"},
			},
			Env:        env,
			Passwd:     fmt.Sprintf("island:x:%d:%d:Island:/home/island:/bin/false\n", os.Getuid(), os.Getgid()),
			Interfaces: []string{"lo"},
			// bubblewrap's first process and this one.
			Processes: 2,
			Writable:  []string{"/dev/new", "/home/island/new", "/tmp/new"},
			Hostname:  "island",
			// Its options came through a descriptor: no path of the owner's.
			Init: []string{"/usr/bin/bwrap", "--args", "6", "--", "/island-ai", "list"},
		}
		if !reflect.DeepEqual(s, want) {
			got, _ := json.MarshalIndent(s, "", " ")
			t.Errorf("door %t: the sandbox holds\n%s\nwant %+v", door, got, want)
		}
		_ = os.Remove(filepath.Join(p.Home, "new"))
	}
	// Without the way out there is no folder for it at all.
	p.Egress = ""
	if s := look(t, p, false); s.Dirs["/link"] != nil || slices.Contains(s.Dirs["/"], "link") {
		t.Error("a link without a way out:", s.Dirs["/"])
	}
}

// The pictures and recordings that wait to be sent lie beside the folder of the
// sockets, and only that folder is given to the sandbox.
func TestSandboxSeesNoPreviews(t *testing.T) {
	p := paths(t, "")
	runtime := filepath.Dir(p.Egress)
	preview := filepath.Join(runtime, "island-ai", "compose-1", "preview.png")
	if err := os.MkdirAll(filepath.Dir(preview), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(preview, []byte("picture"), 0600); err != nil {
		t.Fatal(err)
	}
	egress, err := Egress(runtime)
	if err != nil || egress != filepath.Join(runtime, "island-ai", "egress") {
		t.Fatal(egress, err)
	}
	p.Egress = egress
	s := look(t, p, false)
	if len(s.Dirs["/link"]) != 0 || slices.Contains(s.Dirs["/"], "island-ai.d") {
		t.Fatal(s.Dirs["/link"])
	}
	all, _ := json.Marshal(s)
	if strings.Contains(string(all), "preview") || strings.Contains(string(all), "compose-1") {
		t.Fatal("the previews are seen:", string(all))
	}
	if _, err := os.Stat(preview); err != nil {
		t.Fatal("the preview is gone:", err)
	}
}

// A CLI that heeds no signal and has children of its own dies with the context
// at once, and Wait returns.
func TestSandboxDiesWithItsContext(t *testing.T) {
	p := paths(t, "stubborn")
	mark := "mark-" + filepath.Base(filepath.Dir(p.Home))
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	cmd := Command(ctx, p, false, "spawn", mark)
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	waitFor(t, filepath.Join(p.Home, "stubborn"))
	if n := len(sandboxtest.Running(mark)); n < 4 {
		t.Fatal("not running:", n)
	}
	at := time.Now()
	cancel()
	_ = cmd.Wait()
	if took := time.Since(at); took > 2*time.Second {
		t.Fatal("Wait took", took)
	}
	sandboxtest.Gone(t, mark)

	// Also when it ends while the sandbox is still being made: there bubblewrap
	// has moments in which it does not die with its parent.
	for i := range 600 {
		ctx, cancel := context.WithCancel(t.Context())
		cmd := Command(ctx, p, false, "spawn", mark)
		if err := cmd.Start(); err != nil {
			t.Fatal(err)
		}
		time.Sleep(time.Duration(i*37%3000) * time.Microsecond)
		cancel()
		_ = cmd.Wait()
	}
	sandboxtest.Gone(t, mark)
}

// What a CLI leaves running when it ends does not outlive it.
func TestNothingOutlivesTheRun(t *testing.T) {
	p := paths(t, "leaves")
	mark := "mark-" + filepath.Base(filepath.Dir(p.Home))
	ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
	defer cancel()
	cmd := Command(ctx, p, false, "spawn", mark)
	if err := cmd.Run(); err != nil || ctx.Err() != nil {
		t.Fatal(err, ctx.Err())
	}
	if _, err := os.Stat(filepath.Join(p.Home, "stubborn")); err != nil {
		t.Fatal("it left nothing:", err)
	}
	sandboxtest.Gone(t, mark)
}

// The helper killed outright leaves neither a CLI nor a door behind.
func TestNoOrphanAfterTheHelperIsKilled(t *testing.T) {
	p := paths(t, "stubborn")
	mark := "mark-" + filepath.Base(filepath.Dir(p.Home))
	raw, err := json.Marshal(p)
	if err != nil {
		t.Fatal(err)
	}
	helper := exec.Command(os.Args[0])
	helper.Env = append(os.Environ(), "SANDBOX_TEST_HELPER="+string(raw), "SANDBOX_TEST_MARK="+mark, "SANDBOX_TEST_BUS="+sandboxtest.Bus(t))
	if err := helper.Start(); err != nil {
		t.Fatal(err)
	}
	defer func() { _ = helper.Process.Kill(); _ = helper.Wait() }()
	waitFor(t, filepath.Join(p.Home, "stubborn"))
	door := filepath.Join(p.Egress, "bus")
	if len(sandboxtest.Running(door)) != 1 {
		t.Fatal("no door")
	}
	if err := helper.Process.Kill(); err != nil {
		t.Fatal(err)
	}
	_ = helper.Wait()
	sandboxtest.Gone(t, mark)
	sandboxtest.Gone(t, door)
}

func waitFor(t *testing.T, file string) {
	t.Helper()
	for deadline := time.Now().Add(10 * time.Second); ; time.Sleep(5 * time.Millisecond) {
		if _, err := os.Stat(file); err == nil {
			return
		}
		if time.Now().After(deadline) {
			t.Fatal("never there:", file)
		}
	}
}

// The folder of the sockets is made anew, and nothing is followed to make it.
func TestEgressIsMadeAnew(t *testing.T) {
	runtime := t.TempDir()
	base := filepath.Join(runtime, "island-ai")
	egress := filepath.Join(base, "egress")
	other := t.TempDir()
	keep := filepath.Join(other, "keep")
	if err := os.WriteFile(keep, nil, 0600); err != nil {
		t.Fatal(err)
	}
	clean := func() {
		t.Helper()
		got, err := Egress(runtime)
		if err != nil || got != egress {
			t.Fatal(got, err)
		}
		for _, dir := range []string{base, egress} {
			info, err := os.Lstat(dir)
			if err != nil || !info.IsDir() || info.Mode().Perm() != 0700 {
				t.Fatal(dir, err, info)
			}
		}
		if entries, err := os.ReadDir(egress); err != nil || len(entries) != 0 {
			t.Fatal(entries, err)
		}
		if _, err := os.Stat(keep); err != nil {
			t.Fatal("removed through a link")
		}
	}
	clean()
	// Stale sockets, a link to elsewhere, and rights that are too wide.
	if err := os.WriteFile(filepath.Join(egress, "proxy"), nil, 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(other, filepath.Join(egress, "bus")); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(egress, 0777); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(base, 0755); err != nil {
		t.Fatal(err)
	}
	clean()
	// The folder itself a link.
	if err := os.Remove(egress); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(other, egress); err != nil {
		t.Fatal(err)
	}
	clean()
	// The one above it a link: nothing is made through it.
	if err := os.RemoveAll(base); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(other, base); err != nil {
		t.Fatal(err)
	}
	if got, err := Egress(runtime); err == nil {
		t.Fatal("made through a link:", got)
	}
	if entries, _ := os.ReadDir(other); len(entries) != 1 {
		t.Fatal("something was made elsewhere:", entries)
	}
	for _, bad := range []string{"", "relative"} {
		if _, err := Egress(bad); err == nil {
			t.Fatal("made below", bad)
		}
	}
}

func TestCABundleFromTheUsualPlaces(t *testing.T) {
	dir := t.TempDir()
	first, second := filepath.Join(dir, "none"), filepath.Join(dir, "bundle")
	if err := os.WriteFile(second, []byte("x"), 0644); err != nil {
		t.Fatal(err)
	}
	old := caPlaces
	defer func() { caPlaces = old }()
	if old[0] != "/etc/pki/tls/certs/ca-bundle.crt" || !slices.Contains(old, "/etc/ssl/certs/ca-certificates.crt") {
		t.Fatal(old)
	}
	caPlaces = []string{first, dir, second}
	if got, err := CA(); err != nil || got != second {
		t.Fatal(got, err)
	}
	caPlaces = []string{first}
	if got, err := CA(); err == nil {
		t.Fatal(got)
	}
}
