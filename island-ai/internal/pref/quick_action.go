package pref

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"unicode"
	"unicode/utf8"
)

const (
	// MaxQuickActions caps the custom desktop quick-action template list.
	MaxQuickActions = 12
	// MaxQuickActionNameRunes caps a trimmed template name in Unicode codepoints.
	MaxQuickActionNameRunes = 48
	// MaxQuickActionPromptBytes caps a resolved instruction or template prompt in UTF-8 bytes.
	MaxQuickActionPromptBytes = 1024
	// MaxQuickActionsBytes bounds the JSON file and reply payload to the D-Bus reply limit.
	MaxQuickActionsBytes = 32 << 10

	quickActionsFilename = "quick-actions.json"
)

// QuickAction is one custom prompt template owned by the desktop user.
type QuickAction struct {
	Name   string
	Prompt string
}

type quickActionsFile struct {
	Templates []QuickAction
}

// ValidQuickActionPrompt reports whether s is a non-blank UTF-8 instruction within the byte limit
// containing no control characters other than tab and newline.
func ValidQuickActionPrompt(s string) bool {
	if s == "" || len(s) > MaxQuickActionPromptBytes || !utf8.ValidString(s) || strings.TrimSpace(s) == "" {
		return false
	}
	return strings.IndexFunc(s, func(r rune) bool {
		return unicode.IsControl(r) && r != '\t' && r != '\n'
	}) < 0
}

func invalidQuickActionNameRune(r rune) bool {
	return unicode.IsControl(r) || r == '\u2028' || r == '\u2029'
}

// NormalizeQuickActions validates and trims names for a custom template list without altering prompt text.
func NormalizeQuickActions(in []QuickAction) ([]QuickAction, error) {
	if len(in) > MaxQuickActions {
		return nil, ErrInvalid
	}
	out := make([]QuickAction, 0, len(in))
	seen := make(map[string]bool, len(in))
	for _, item := range in {
		if !utf8.ValidString(item.Name) || strings.IndexFunc(item.Name, invalidQuickActionNameRune) >= 0 {
			return nil, ErrInvalid
		}
		name := strings.TrimSpace(item.Name)
		if name == "" || utf8.RuneCountInString(name) > MaxQuickActionNameRunes || seen[name] {
			return nil, ErrInvalid
		}
		if !ValidQuickActionPrompt(item.Prompt) {
			return nil, ErrInvalid
		}
		seen[name] = true
		out = append(out, QuickAction{Name: name, Prompt: item.Prompt})
	}
	return out, nil
}

// MarshalQuickActions validates list and encodes it without HTML escaping, bounded by MaxQuickActionsBytes.
func MarshalQuickActions(list []QuickAction) ([]byte, error) {
	norm, err := NormalizeQuickActions(list)
	if err != nil {
		return nil, err
	}
	return marshalNormalizedQuickActions(norm)
}

func marshalNormalizedQuickActions(list []QuickAction) ([]byte, error) {
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(quickActionsFile{Templates: list}); err != nil {
		return nil, ErrInvalid
	}
	data := bytes.TrimSuffix(buf.Bytes(), []byte("\n"))
	if len(data) > MaxQuickActionsBytes {
		return nil, ErrTooLarge
	}
	return data, nil
}

func decodeQuickActions(data []byte) ([]QuickAction, error) {
	if len(data) == 0 || len(data) > MaxQuickActionsBytes || !utf8.Valid(data) {
		return nil, ErrInvalid
	}
	trimmed := bytes.TrimSpace(data)
	if len(trimmed) == 0 || trimmed[0] != '{' {
		return nil, ErrInvalid
	}
	var obj struct {
		Templates *[]QuickAction
	}
	dec := json.NewDecoder(bytes.NewReader(trimmed))
	dec.DisallowUnknownFields()
	if err := dec.Decode(&obj); err != nil || obj.Templates == nil {
		return nil, ErrInvalid
	}
	if dec.Decode(&struct{}{}) != io.EOF {
		return nil, ErrInvalid
	}
	return NormalizeQuickActions(*obj.Templates)
}

// LoadQuickActions reads <dir>/island-ai/quick-actions.json, rejecting symlinks, non-regular files,
// invalid UTF-8, unknown fields, and oversized payloads. A missing file returns an empty slice.
func LoadQuickActions(dir string) ([]QuickAction, error) {
	if dir == "" || !filepath.IsAbs(dir) {
		return nil, ErrInvalid
	}
	sub := filepath.Join(dir, prefSubdir)
	sfi, err := os.Lstat(sub)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return []QuickAction{}, nil
		}
		return nil, ErrInvalid
	}
	if !sfi.IsDir() {
		return nil, ErrInvalid
	}
	p := filepath.Join(sub, quickActionsFilename)
	fd, err := syscall.Open(p, syscall.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_CLOEXEC|syscall.O_NONBLOCK, 0)
	if err != nil {
		if errors.Is(err, syscall.ENOENT) {
			return []QuickAction{}, nil
		}
		return nil, ErrInvalid
	}
	f := os.NewFile(uintptr(fd), p)
	defer f.Close()

	fi, err := f.Stat()
	if err != nil || !fi.Mode().IsRegular() {
		return nil, ErrInvalid
	}
	data, err := io.ReadAll(io.LimitReader(f, MaxQuickActionsBytes+1))
	if err != nil {
		return nil, ErrInvalid
	}
	if len(data) > MaxQuickActionsBytes {
		return nil, ErrTooLarge
	}
	return decodeQuickActions(data)
}

// SaveQuickActions validates list and atomically replaces <dir>/island-ai/quick-actions.json with mode 0600.
func SaveQuickActions(dir string, list []QuickAction) ([]QuickAction, error) {
	if dir == "" || !filepath.IsAbs(dir) {
		return nil, ErrInvalid
	}
	norm, err := NormalizeQuickActions(list)
	if err != nil {
		return nil, err
	}
	data, err := marshalNormalizedQuickActions(norm)
	if err != nil {
		return nil, err
	}
	sub := filepath.Join(dir, prefSubdir)
	if err := os.MkdirAll(sub, 0o700); err != nil {
		return nil, ErrInvalid
	}
	fi, err := os.Lstat(sub)
	if err != nil || !fi.IsDir() {
		return nil, ErrInvalid
	}
	if err := os.Chmod(sub, 0o700); err != nil {
		return nil, ErrInvalid
	}
	dst := filepath.Join(sub, quickActionsFilename)
	if dfi, err := os.Lstat(dst); err == nil && !dfi.Mode().IsRegular() {
		return nil, ErrInvalid
	} else if err != nil && !errors.Is(err, os.ErrNotExist) {
		return nil, ErrInvalid
	}
	tmp, err := os.CreateTemp(sub, ".quick-actions-*.tmp")
	if err != nil {
		return nil, ErrInvalid
	}
	tmpName := tmp.Name()
	cleanup := func() {
		_ = tmp.Close()
		_ = os.Remove(tmpName)
	}
	if err := tmp.Chmod(0o600); err != nil {
		cleanup()
		return nil, ErrInvalid
	}
	if _, err := tmp.Write(data); err != nil {
		cleanup()
		return nil, ErrInvalid
	}
	if err := tmp.Sync(); err != nil {
		cleanup()
		return nil, ErrInvalid
	}
	if err := tmp.Close(); err != nil {
		_ = os.Remove(tmpName)
		return nil, ErrInvalid
	}
	if err := os.Rename(tmpName, dst); err != nil {
		_ = os.Remove(tmpName)
		return nil, ErrInvalid
	}
	return norm, nil
}
