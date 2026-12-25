package main

import (
	"context"
	"errors"
	"io/fs"
	"os"
	"os/exec"
	"sync"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/sandbox"
)

// What the broker asks of the program on the owner's desktop only.

var (
	systemdRun = "/usr/bin/systemd-run"
	konsole    = "/usr/bin/konsole"
)

// checking keeps one check of the CLI at a time: a start and a sign-in may both
// ask for one.
var checking sync.Mutex

// forget removes the home of the CLI, and only that: every name is taken under
// the folder it is in, and no link is followed.
func (h *helper) forget() error {
	dir := h.file("cli")
	at, err := os.OpenRoot(h.file(""))
	if errors.Is(err, fs.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	defer at.Close()
	info, err := at.Lstat("cli")
	switch {
	case errors.Is(err, fs.ErrNotExist):
		return nil
	case err != nil:
		return err
	case !info.IsDir():
		return at.Remove("cli")
	}
	// It opens the folders that the CLI closed to their owner. What it finds
	// wrong beyond that goes with the home.
	_ = sandbox.CheckHome(dir)
	return at.RemoveAll("cli")
}

// signIn opens Konsole with agy's own sign-in, and returns once the window is
// closed. The window is a service of the owner's systemd, not a child of the
// helper: neither the helper's limits nor its NoNewPrivileges, umask and ignored
// SIGPIPE reach it or the browser that agy opens, and it stays when the helper
// stops. When Konsole closes, the service ends Konsole alone: a browser that agy
// started may hold all the owner's tabs. Its environment is the one systemd has,
// so agy gets an absolute path and nothing else of the helper's. The CLI is
// checked as before a start, and no shell reads any of the command.
func (h *helper) signIn(ctx context.Context) error {
	p, agy, err := h.checked(ctx)
	if err != nil {
		return err
	}
	agy.Close()
	return exec.Command(systemdRun, "--user", "--wait", "--collect", "--quiet", "--property=KillMode=process", "--",
		konsole, "--separate", "--nofork", "-e", p.Agy, "login").Run()
}
