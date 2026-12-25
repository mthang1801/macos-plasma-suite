package sandbox

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	"golang.org/x/sys/unix"
)

// CheckError is a CLI that did not pass, or could not be checked: "rights",
// "containment", "start", "version", "settings", "sign-in", "abilities" or
// "timeout".
type CheckError struct{ Word string }

func (e *CheckError) Error() string { return e.Word }

// CheckLimit bounds the check of a new CLI.
var CheckLimit = 20 * time.Second

// ErrReplaced is a CLI that could not be run because another file took its
// path while it was being checked, as an update does. It is opened anew.
var ErrReplaced = errors.New("agy was replaced")

// OpenAgy opens the CLI at path, following the link the owner's agy is. It takes
// only a program of this user's or root's that nobody else may change.
func OpenAgy(path string) (*os.File, error) {
	if !filepath.IsAbs(path) {
		return nil, &CheckError{"rights"}
	}
	f, err := os.OpenFile(path, os.O_RDONLY|syscall.O_NONBLOCK, 0) // a pipe is not waited for
	if err != nil {
		return nil, err
	}
	info, err := f.Stat()
	if err == nil {
		st, ok := info.Sys().(*syscall.Stat_t)
		if !ok || !info.Mode().IsRegular() || info.Mode().Perm()&0022 != 0 || info.Mode().Perm()&0100 == 0 ||
			st.Uid != 0 && int(st.Uid) != os.Getuid() {
			err = &CheckError{"rights"}
		}
	}
	if err != nil {
		f.Close()
		return nil, err
	}
	return f, nil
}

// Replaced reports that path no longer names the file that f is.
func Replaced(f *os.File, path string) bool {
	now, err := os.Stat(path)
	if err != nil {
		return true
	}
	opened, err := f.Stat()
	return err != nil || !os.SameFile(now, opened)
}

// An id is "version sha256:<hex> stamp", where the stamp says which file on disk
// was read and how it looked then.
type identity struct{ version, sum, stamp string }

func parseID(id string) identity {
	f := strings.Fields(id)
	if len(f) != 3 {
		return identity{}
	}
	return identity{f[0], f[1], f[2]}
}

func (i identity) String() string { return i.version + " " + i.sum + " " + i.stamp }

// Version is the version of the CLI in an id of Verify, "" if it says none.
func Version(id string) string {
	if v := parseID(id).version; v != "-" {
		return v
	}
	return ""
}

func stamp(f *os.File) (string, int64, error) {
	var st unix.Stat_t
	if err := unix.Fstat(int(f.Fd()), &st); err != nil {
		return "", 0, err
	}
	return fmt.Sprintf("%d:%d:%d:%d:%d", st.Dev, st.Ino, st.Size, st.Mtim.Nano(), st.Ctim.Nano()), st.Size, nil
}

// hash streams the file and drops it from the page cache behind itself: it is
// hundreds of MB, which would else count against the service's memory.
func hash(ctx context.Context, f *os.File, size int64) (string, error) {
	const step = 4 << 20
	h := sha256.New()
	buf := make([]byte, 256<<10)
	for at := int64(0); at < size; at += step {
		if ctx.Err() != nil {
			return "", ctx.Err()
		}
		if _, err := io.CopyBuffer(h, io.NewSectionReader(f, at, min(step, size-at)), buf); err != nil {
			return "", err
		}
		_ = unix.Fadvise(int(f.Fd()), at, step, unix.FADV_DONTNEED)
	}
	return "sha256:" + hex.EncodeToString(h.Sum(nil)), nil
}

// Verify returns the id of the CLI at p.Agy, or of p.AgyFile: its version and
// SHA-256. last is the id of the one that passed last, "" if none. A file that
// is not as it was then is read, and one with other contents is checked in an
// empty home with no door and no way out, without a message: the sandbox holds,
// the CLI reads Island's settings, asks for a sign-in and offers the abilities
// the tab needs. A *CheckError comes with the id of what failed.
func Verify(ctx context.Context, p Paths, last string) (string, error) {
	if p.AgyFile == nil {
		f, err := OpenAgy(p.Agy)
		if err != nil {
			return "", err
		}
		defer f.Close()
		p.AgyFile = f
	}
	now, size, err := stamp(p.AgyFile)
	if err != nil {
		return "", err
	}
	before := parseID(last)
	if last != "" && before.stamp == now {
		return last, nil
	}
	sum, err := hash(ctx, p.AgyFile, size)
	if err != nil {
		return "", err
	}
	if last != "" && before.sum == sum {
		return identity{before.version, sum, now}.String(), nil
	}
	said, err := check(ctx, p)
	if err != nil {
		return "", err
	}
	// A file that was removed cannot be bound: that is the update's doing.
	if _, err := os.Stat(p.Agy); said.Word == "start" && err == nil && Replaced(p.AgyFile, p.Agy) {
		return "", ErrReplaced
	}
	id := identity{said.Version, sum, now}
	if id.version == "" {
		id.version = "-"
	}
	if said.Word != "" {
		return id.String(), &CheckError{said.Word}
	}
	return id.String(), nil
}

type verdict struct{ Version, Word string }

// check runs Probe in the sandbox.
func check(ctx context.Context, p Paths) (verdict, error) {
	bounded, cancel := context.WithTimeout(ctx, CheckLimit)
	defer cancel()
	p.Home, p.Egress = "", ""
	cmd := Command(bounded, p, false, "worker", "probe", namespaces())
	out, err := cmd.StdoutPipe()
	if err != nil {
		return verdict{}, err
	}
	var v verdict
	if err = cmd.Start(); err == nil {
		err = json.NewDecoder(io.LimitReader(out, 4096)).Decode(&v)
		_, _ = io.Copy(io.Discard, out)
		if werr := cmd.Wait(); err == nil {
			err = werr
		}
	}
	switch {
	case ctx.Err() != nil:
		return verdict{}, ctx.Err()
	case errors.Is(bounded.Err(), context.DeadlineExceeded):
		return verdict{Word: "timeout"}, nil
	case err != nil:
		return verdict{Word: "start"}, nil
	}
	return v, nil
}
