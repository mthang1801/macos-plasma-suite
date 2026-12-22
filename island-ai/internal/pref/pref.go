// Package pref persists trial preferences atomically below the state directory.
package pref

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"syscall"
)

const (
	maxPrefBytes = 64 << 10
	prefSubdir   = "island-ai"
	prefFilename = "trial.json"
)

var (
	// ErrInvalid indicates a missing dir, unreadable file, or malformed JSON.
	ErrInvalid = errors.New("pref: invalid file")
	// ErrTooLarge indicates a preference file or payload exceeding 64 KiB.
	ErrTooLarge = errors.New("pref: file too large")
)

// Pref stores trial settings persisted at <dir>/island-ai/trial.json.
type Pref struct {
	Model         string
	Effort        string
	ShareAccepted bool
	Folders       []string
}

// Load reads <dir>/island-ai/trial.json. A missing file returns defaults with nil error.
// Any corrupt, oversized, non-regular or symlinked file returns defaults with ShareAccepted false.
func Load(dir string) (Pref, error) {
	if dir == "" || !filepath.IsAbs(dir) {
		return Pref{}, ErrInvalid
	}
	p := filepath.Join(dir, prefSubdir, prefFilename)
	fd, err := syscall.Open(p, syscall.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_CLOEXEC|syscall.O_NONBLOCK, 0)
	if err != nil {
		if errors.Is(err, syscall.ENOENT) {
			return Pref{}, nil
		}
		return Pref{}, ErrInvalid
	}
	f := os.NewFile(uintptr(fd), p)
	defer f.Close()

	fi, err := f.Stat()
	if err != nil || !fi.Mode().IsRegular() {
		return Pref{}, ErrInvalid
	}
	data, err := io.ReadAll(io.LimitReader(f, maxPrefBytes+1))
	if err != nil {
		return Pref{}, ErrInvalid
	}
	if len(data) > maxPrefBytes {
		return Pref{}, ErrTooLarge
	}
	trimmed := bytes.TrimSpace(data)
	if len(trimmed) == 0 || trimmed[0] != '{' {
		return Pref{}, ErrInvalid
	}
	var out Pref
	if json.Unmarshal(trimmed, &out) != nil {
		return Pref{}, ErrInvalid
	}
	return out, nil
}

// Save writes p atomically to <dir>/island-ai/trial.json with mode 0600.
func (p Pref) Save(dir string) error {
	if dir == "" || !filepath.IsAbs(dir) {
		return ErrInvalid
	}
	data, err := json.Marshal(p)
	if err != nil {
		return ErrInvalid
	}
	if len(data) > maxPrefBytes {
		return ErrTooLarge
	}
	sub := filepath.Join(dir, prefSubdir)
	if err := os.MkdirAll(sub, 0o700); err != nil {
		return ErrInvalid
	}
	fi, err := os.Lstat(sub)
	if err != nil || !fi.IsDir() {
		return ErrInvalid
	}
	if err := os.Chmod(sub, 0o700); err != nil {
		return ErrInvalid
	}
	tmp, err := os.CreateTemp(sub, ".trial-*.tmp")
	if err != nil {
		return ErrInvalid
	}
	tmpName := tmp.Name()
	cleanup := func() {
		_ = tmp.Close()
		_ = os.Remove(tmpName)
	}
	if err := tmp.Chmod(0o600); err != nil {
		cleanup()
		return ErrInvalid
	}
	if _, err := tmp.Write(data); err != nil {
		cleanup()
		return ErrInvalid
	}
	if err := tmp.Sync(); err != nil {
		cleanup()
		return ErrInvalid
	}
	if err := tmp.Close(); err != nil {
		_ = os.Remove(tmpName)
		return ErrInvalid
	}
	if err := os.Rename(tmpName, filepath.Join(sub, prefFilename)); err != nil {
		_ = os.Remove(tmpName)
		return ErrInvalid
	}
	return nil
}
