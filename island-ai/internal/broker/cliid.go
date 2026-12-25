package broker

import (
	"crypto/rand"
	"io"
	"os"
	"path/filepath"
	"strings"
	"syscall"
)

// The CLI keeps its sessions in its home, and a stored conversation names the
// home its session is in by the ID in <state>/island-ai/cli.id. The ID stays as
// long as the home does. A file that is not one this program wrote is replaced:
// what was stored under the old ID can then not be continued, which is safe.

const cliIDLength = 26 // of rand.Text

// cliID reads the ID, or makes it. Without a place to keep it, it is one that
// lasts as long as the broker; kept is false then.
func cliID(stateDir string) (id string, kept bool) {
	dir := filepath.Join(stateDir, "island-ai")
	path := filepath.Join(dir, "cli.id")
	if id = readCLIID(path); id != "" {
		return id, true
	}
	id = rand.Text()
	return id, stateDir != "" && writeCLIID(dir, path, id) == nil
}

func readCLIID(path string) string {
	// A link is not followed and a pipe in its place is not waited for.
	f, err := os.OpenFile(path, os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0)
	if err != nil {
		return ""
	}
	defer f.Close()
	if info, err := f.Stat(); err != nil || !info.Mode().IsRegular() {
		return ""
	}
	raw, err := io.ReadAll(io.LimitReader(f, cliIDLength+1))
	if err != nil || len(raw) != cliIDLength || strings.Trim(string(raw), "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567") != "" {
		return ""
	}
	return string(raw)
}

// writeCLIID puts the whole ID in place or nothing.
func writeCLIID(dir, path, id string) error {
	if err := os.MkdirAll(dir, 0700); err != nil {
		return err
	}
	f, err := os.CreateTemp(dir, ".cli.id-*")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	defer f.Close()
	if err := f.Chmod(0600); err != nil {
		return err
	}
	if _, err := f.WriteString(id); err != nil {
		return err
	}
	if err := f.Sync(); err != nil {
		return err
	}
	return os.Rename(f.Name(), path)
}
