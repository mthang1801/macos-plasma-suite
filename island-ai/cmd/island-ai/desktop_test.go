package main

import (
	"context"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/broker"
)

// What the folder of the CLI held goes, and nothing that a link there leads to.
func TestForgetRemovesOnlyTheHome(t *testing.T) {
	root := t.TempDir()
	h := &helper{state: root, log: func(string) {}}
	at := func(name string) string { return filepath.Join(root, name) }
	for _, dir := range []string{"island-ai/cli/.gemini/island/closed", "island-ai/history", "elsewhere/deep"} {
		if err := os.MkdirAll(at(dir), 0700); err != nil {
			t.Fatal(err)
		}
	}
	for _, name := range []string{"island-ai/cli/.gemini/island/closed/conversation", "island-ai/history/kept",
		"island-ai/agy.path", "elsewhere/deep/kept"} {
		if err := os.WriteFile(at(name), []byte("x"), 0600); err != nil {
			t.Fatal(err)
		}
	}
	for link, to := range map[string]string{
		"island-ai/cli/folder": at("elsewhere"), "island-ai/cli/file": at("elsewhere/deep/kept"),
		"island-ai/cli/.gemini/up": "../..",
	} {
		if err := os.Symlink(to, at(link)); err != nil {
			t.Fatal(err)
		}
	}
	// The CLI may leave a folder that not even its owner can change.
	if err := os.Chmod(at("island-ai/cli/.gemini/island/closed"), 0500); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.Chmod(at("island-ai/cli/.gemini/island/closed"), 0700) })

	if err := h.forget(); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Lstat(at("island-ai/cli")); !os.IsNotExist(err) {
		t.Fatal("the home is there:", err)
	}
	for _, name := range []string{"island-ai/history/kept", "island-ai/agy.path", "elsewhere/deep/kept"} {
		if _, err := os.Stat(at(name)); err != nil {
			t.Error(err)
		}
	}
	if err := h.forget(); err != nil {
		t.Fatal("nothing to remove:", err)
	}
	// A link in the home's place goes, and what it points to stays.
	if err := os.Symlink(at("elsewhere"), at("island-ai/cli")); err != nil {
		t.Fatal(err)
	}
	if err := h.forget(); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Lstat(at("island-ai/cli")); !os.IsNotExist(err) {
		t.Fatal(err)
	}
	if _, err := os.Stat(at("elsewhere/deep/kept")); err != nil {
		t.Fatal(err)
	}
}

// windows puts a stand-in for systemd-run in place, which notes what it was
// asked to run and runs nothing.
func windows(t *testing.T, i *island, exit string) func() []string {
	t.Helper()
	noted := i.path("windows")
	script := "#!/bin/sh\nfor word; do printf '%s\\n' \"$word\"; done >>'" + noted + "'\nexit " + exit + "\n"
	if err := os.WriteFile(i.path("systemd-run"), []byte(script), 0700); err != nil {
		t.Fatal(err)
	}
	was := systemdRun
	systemdRun = i.path("systemd-run")
	t.Cleanup(func() { systemdRun = was })
	return func() []string {
		words, _ := os.ReadFile(noted)
		return strings.Fields(string(words))
	}
}

// helper is one in this process, with the island's certificates: the machine's
// may not be there.
func (i *island) helper(t *testing.T) *helper {
	was := certificates
	certificates = func() (string, error) { return i.path("ca.pem"), nil }
	t.Cleanup(func() { certificates = was })
	return &helper{state: i.path("state"), runtime: i.path("run"), bus: i.bus, log: func(line string) { t.Log(line) }}
}

// The window is Konsole with agy's own sign-in, outside the helper's unit, and
// no shell reads any of it.
func TestSignInOpensAgyLogin(t *testing.T) {
	i := newIsland(t, "")
	asked := windows(t, i, "0")
	if err := i.helper(t).signIn(context.Background()); err != nil {
		t.Fatal(err)
	}
	// A service of its own, not a scope: the window takes nothing of the
	// helper's limits, and the helper's end does not reach it.
	// Only Konsole is ended with the service: agy may have started a browser,
	// with all the owner's tabs, as a child of its own.
	want := []string{"--user", "--wait", "--collect", "--quiet", "--property=KillMode=process", "--",
		"/usr/bin/konsole", "--separate", "--nofork", "-e", i.agy, "login"}
	if got := asked(); !slices.Equal(got, want) {
		t.Fatalf("%q", got)
	}
}

// A CLI that a start would refuse is not run in a window either.
func TestSignInChecksTheCLIFirst(t *testing.T) {
	i := newIsland(t, "noimage")
	asked := windows(t, i, "0")
	err := i.helper(t).signIn(context.Background())
	refused, ok := err.(*broker.Refused)
	if !ok || refused.Word != "check" || refused.Version != "9.9.9" || len(asked()) != 0 {
		t.Fatalf("%#v, %q", err, asked())
	}
}

func TestSignInWindowThatFails(t *testing.T) {
	i := newIsland(t, "")
	windows(t, i, "1")
	if err := i.helper(t).signIn(context.Background()); err == nil {
		t.Fatal("no error")
	}
}

// The sign-in belongs to agy and to every other program that uses it: nothing
// the helper runs ever signs out. The stand-in notes each way it is called,
// outside the home a disconnect removes.
func TestDisconnectNeverCallsLogout(t *testing.T) {
	i := newIsland(t, "")
	i.serve(t)
	// Whatever a logout did in the sandbox would be noted in the home's file, so
	// that file gets a second name: it outlives the home.
	keep := func(name string) {
		t.Helper()
		if err := os.Link(i.path("state/island-ai/cli/argv"), i.path(name)); err != nil {
			t.Fatal(err)
		}
	}
	calls := func(names ...string) {
		t.Helper()
		var noted []byte
		for _, name := range names {
			data, err := os.ReadFile(i.path(name))
			if err != nil && !(name == "calls" && os.IsNotExist(err)) { // none from the host
				t.Fatal(err)
			}
			noted = append(noted, data...)
		}
		for _, line := range strings.Split(strings.TrimSpace(string(noted)), "\n") {
			if !strings.HasPrefix(line, "acp --app-data-dir=island ") && line != "--version" {
				t.Errorf("agy was called with %q", line)
			}
			for _, word := range []string{"login", "logout", "reset", "revoke"} {
				if strings.Contains(line, word) {
					t.Errorf("agy was called with %q", line)
				}
			}
		}
	}
	i.ask(t, "một")
	keep("first")
	if _, err := i.call("logout"); err != nil {
		t.Fatal(err, "\n", i.log.String())
	}
	if _, err := os.Lstat(i.path("state/island-ai/cli")); !os.IsNotExist(err) || len(i.sandboxes()) != 0 {
		t.Fatal("after a disconnect:", err, i.sandboxes())
	}
	i.see(t, "not disconnected", func(v view) bool { return v.State == "disconnected" })
	calls("first", "calls")
	if _, err := i.call("connect"); err != nil {
		t.Fatal(err)
	}
	i.ask(t, "hai")
	keep("second")
	calls("second", "calls")
}
