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
	"unicode/utf8"
)

const (
	// ReplyStyleDefault clears any persisted style and leaves prompts unchanged.
	ReplyStyleDefault = "default"
	// ReplyStyleConcise selects the broker's short concise Vietnamese instruction.
	ReplyStyleConcise = "concise"
	// ReplyStyleDetailed selects the broker's detailed Vietnamese instruction.
	ReplyStyleDetailed = "detailed"
	// ReplyStyleProfessional selects the broker's professional Vietnamese instruction.
	ReplyStyleProfessional = "professional"
	// ReplyStyleDeveloper selects the broker's developer Vietnamese instruction.
	ReplyStyleDeveloper = "developer"
	// ReplyStyleCustom carries an owner-supplied instruction prompt.
	ReplyStyleCustom = "custom"

	// MaxReplyStyleFileBytes bounds one persisted reply-style JSON file and style-set request payload.
	MaxReplyStyleFileBytes = 8 << 10

	replyStylesDirname = "reply-styles"
)

// ReplyStyle is a per-chat reply-style selection. Only ReplyStyleCustom carries Prompt.
type ReplyStyle struct {
	Kind   string
	Prompt string `json:",omitempty"`
}

func validStyleChatID(id string) bool {
	if len(id) != 32 {
		return false
	}
	for _, c := range []byte(id) {
		if (c < '0' || c > '9') && (c < 'a' || c > 'f') {
			return false
		}
	}
	return true
}

func validReplyStyleKind(kind string) bool {
	switch kind {
	case ReplyStyleDefault, ReplyStyleConcise, ReplyStyleDetailed, ReplyStyleProfessional, ReplyStyleDeveloper, ReplyStyleCustom:
		return true
	default:
		return false
	}
}

// DecodeReplyStyle strictly parses a single reply-style JSON object with exact field names,
// no duplicate or unknown fields, and string-only values.
// Prompt is required and validated only for ReplyStyleCustom and rejected for all other kinds.
func DecodeReplyStyle(data []byte) (ReplyStyle, error) {
	if len(data) == 0 || len(data) > MaxReplyStyleFileBytes || !utf8.Valid(data) {
		return ReplyStyle{}, ErrInvalid
	}
	trimmed := bytes.TrimSpace(data)
	if len(trimmed) == 0 || trimmed[0] != '{' {
		return ReplyStyle{}, ErrInvalid
	}
	dec := json.NewDecoder(bytes.NewReader(trimmed))
	tok, err := dec.Token()
	if err != nil || tok != json.Delim('{') {
		return ReplyStyle{}, ErrInvalid
	}
	var (
		haveKind, havePrompt bool
		kind, prompt         string
	)
	for dec.More() {
		keyTok, err := dec.Token()
		if err != nil {
			return ReplyStyle{}, ErrInvalid
		}
		key, ok := keyTok.(string)
		if !ok {
			return ReplyStyle{}, ErrInvalid
		}
		switch key {
		case "Kind":
			if haveKind {
				return ReplyStyle{}, ErrInvalid
			}
			var raw json.RawMessage
			if err := dec.Decode(&raw); err != nil {
				return ReplyStyle{}, ErrInvalid
			}
			v := bytes.TrimSpace(raw)
			if len(v) == 0 || v[0] != '"' || json.Unmarshal(v, &kind) != nil {
				return ReplyStyle{}, ErrInvalid
			}
			haveKind = true
		case "Prompt":
			if havePrompt {
				return ReplyStyle{}, ErrInvalid
			}
			var raw json.RawMessage
			if err := dec.Decode(&raw); err != nil {
				return ReplyStyle{}, ErrInvalid
			}
			v := bytes.TrimSpace(raw)
			if len(v) == 0 || v[0] != '"' || json.Unmarshal(v, &prompt) != nil {
				return ReplyStyle{}, ErrInvalid
			}
			havePrompt = true
		default:
			return ReplyStyle{}, ErrInvalid
		}
	}
	endTok, err := dec.Token()
	if err != nil || endTok != json.Delim('}') {
		return ReplyStyle{}, ErrInvalid
	}
	if _, err := dec.Token(); err != io.EOF {
		return ReplyStyle{}, ErrInvalid
	}
	if !haveKind || !validReplyStyleKind(kind) {
		return ReplyStyle{}, ErrInvalid
	}
	if kind != ReplyStyleCustom {
		if havePrompt {
			return ReplyStyle{}, ErrInvalid
		}
		return ReplyStyle{Kind: kind}, nil
	}
	if !havePrompt || !ValidQuickActionPrompt(prompt) {
		return ReplyStyle{}, ErrInvalid
	}
	return ReplyStyle{Kind: kind, Prompt: prompt}, nil
}

func marshalReplyStyleFile(style ReplyStyle) ([]byte, error) {
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(style); err != nil {
		return nil, ErrInvalid
	}
	data := bytes.TrimSuffix(buf.Bytes(), []byte("\n"))
	if len(data) > MaxReplyStyleFileBytes {
		return nil, ErrTooLarge
	}
	return data, nil
}

func ensurePrivateDir(p string) error {
	fi, err := os.Lstat(p)
	if err != nil {
		if !errors.Is(err, os.ErrNotExist) {
			return ErrInvalid
		}
		if err := os.MkdirAll(p, 0o700); err != nil {
			return ErrInvalid
		}
		fi, err = os.Lstat(p)
		if err != nil || !fi.IsDir() {
			return ErrInvalid
		}
	} else if !fi.IsDir() {
		return ErrInvalid
	}
	if err := os.Chmod(p, 0o700); err != nil {
		return ErrInvalid
	}
	return nil
}

func replyStylesDir(dir string) (sub, styles string, ok bool, err error) {
	if dir == "" || !filepath.IsAbs(dir) {
		return "", "", false, ErrInvalid
	}
	sub = filepath.Join(dir, prefSubdir)
	sfi, err := os.Lstat(sub)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return "", "", false, nil
		}
		return "", "", false, ErrInvalid
	}
	if !sfi.IsDir() {
		return "", "", false, ErrInvalid
	}
	styles = filepath.Join(sub, replyStylesDirname)
	dfi, err := os.Lstat(styles)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return sub, "", false, nil
		}
		return "", "", false, ErrInvalid
	}
	if !dfi.IsDir() {
		return "", "", false, ErrInvalid
	}
	return sub, styles, true, nil
}

// LoadReplyStyle reads <dir>/island-ai/reply-styles/<chat>.json without following symlinks.
// A missing file returns ReplyStyleDefault.
func LoadReplyStyle(dir, chat string) (ReplyStyle, error) {
	if !validStyleChatID(chat) {
		return ReplyStyle{}, ErrInvalid
	}
	_, styles, ok, err := replyStylesDir(dir)
	if err != nil {
		return ReplyStyle{}, err
	}
	if !ok {
		return ReplyStyle{Kind: ReplyStyleDefault}, nil
	}
	p := filepath.Join(styles, chat+".json")
	fd, err := syscall.Open(p, syscall.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_CLOEXEC|syscall.O_NONBLOCK, 0)
	if err != nil {
		if errors.Is(err, syscall.ENOENT) {
			return ReplyStyle{Kind: ReplyStyleDefault}, nil
		}
		return ReplyStyle{}, ErrInvalid
	}
	f := os.NewFile(uintptr(fd), p)
	defer f.Close()

	fi, err := f.Stat()
	if err != nil || !fi.Mode().IsRegular() {
		return ReplyStyle{}, ErrInvalid
	}
	data, err := io.ReadAll(io.LimitReader(f, MaxReplyStyleFileBytes+1))
	if err != nil {
		return ReplyStyle{}, ErrInvalid
	}
	if len(data) > MaxReplyStyleFileBytes {
		return ReplyStyle{}, ErrTooLarge
	}
	style, err := DecodeReplyStyle(data)
	if err != nil || style.Kind == ReplyStyleDefault {
		return ReplyStyle{}, ErrInvalid
	}
	return style, nil
}

// SaveReplyStyle atomically writes a non-default style with mode 0600, or removes the file for default.
func SaveReplyStyle(dir, chat string, style ReplyStyle) (ReplyStyle, error) {
	if dir == "" || !filepath.IsAbs(dir) || !validStyleChatID(chat) || !validReplyStyleKind(style.Kind) {
		return ReplyStyle{}, ErrInvalid
	}
	if style.Kind == ReplyStyleDefault {
		if style.Prompt != "" {
			return ReplyStyle{}, ErrInvalid
		}
		if err := DeleteReplyStyle(dir, chat); err != nil {
			return ReplyStyle{}, err
		}
		return ReplyStyle{Kind: ReplyStyleDefault}, nil
	}
	if style.Kind == ReplyStyleCustom {
		if !ValidQuickActionPrompt(style.Prompt) {
			return ReplyStyle{}, ErrInvalid
		}
	} else if style.Prompt != "" {
		return ReplyStyle{}, ErrInvalid
	}
	data, err := marshalReplyStyleFile(style)
	if err != nil {
		return ReplyStyle{}, err
	}
	sub := filepath.Join(dir, prefSubdir)
	if err := ensurePrivateDir(sub); err != nil {
		return ReplyStyle{}, err
	}
	styles := filepath.Join(sub, replyStylesDirname)
	if err := ensurePrivateDir(styles); err != nil {
		return ReplyStyle{}, err
	}
	dst := filepath.Join(styles, chat+".json")
	if dfi, err := os.Lstat(dst); err == nil && !dfi.Mode().IsRegular() {
		return ReplyStyle{}, ErrInvalid
	} else if err != nil && !errors.Is(err, os.ErrNotExist) {
		return ReplyStyle{}, ErrInvalid
	}
	tmp, err := os.CreateTemp(styles, ".style-*.tmp")
	if err != nil {
		return ReplyStyle{}, ErrInvalid
	}
	tmpName := tmp.Name()
	cleanup := func() {
		_ = tmp.Close()
		_ = os.Remove(tmpName)
	}
	if err := tmp.Chmod(0o600); err != nil {
		cleanup()
		return ReplyStyle{}, ErrInvalid
	}
	if _, err := tmp.Write(data); err != nil {
		cleanup()
		return ReplyStyle{}, ErrInvalid
	}
	if err := tmp.Sync(); err != nil {
		cleanup()
		return ReplyStyle{}, ErrInvalid
	}
	if err := tmp.Close(); err != nil {
		_ = os.Remove(tmpName)
		return ReplyStyle{}, ErrInvalid
	}
	if err := os.Rename(tmpName, dst); err != nil {
		_ = os.Remove(tmpName)
		return ReplyStyle{}, ErrInvalid
	}
	return style, nil
}

// DeleteReplyStyle removes a single chat's style file without following symlinks.
func DeleteReplyStyle(dir, chat string) error {
	if !validStyleChatID(chat) {
		return ErrInvalid
	}
	_, styles, ok, err := replyStylesDir(dir)
	if err != nil || !ok {
		return err
	}
	p := filepath.Join(styles, chat+".json")
	fi, err := os.Lstat(p)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return nil
		}
		return ErrInvalid
	}
	if !fi.Mode().IsRegular() {
		return ErrInvalid
	}
	if err := os.Remove(p); err != nil && !errors.Is(err, os.ErrNotExist) {
		return ErrInvalid
	}
	_ = os.Remove(styles)
	return nil
}

// DeleteAllReplyStyles removes only regular <chat-id>.json files inside reply-styles without following symlinks.
func DeleteAllReplyStyles(dir string) error {
	_, styles, ok, err := replyStylesDir(dir)
	if err != nil || !ok {
		return err
	}
	fd, err := syscall.Open(styles, syscall.O_RDONLY|syscall.O_DIRECTORY|syscall.O_NOFOLLOW|syscall.O_CLOEXEC, 0)
	if err != nil {
		if errors.Is(err, syscall.ENOENT) {
			return nil
		}
		return ErrInvalid
	}
	f := os.NewFile(uintptr(fd), styles)
	entries, rerr := f.ReadDir(-1)
	_ = f.Close()
	if rerr != nil {
		return ErrInvalid
	}
	var firstErr error
	for _, de := range entries {
		name := de.Name()
		id, hasExt := strings.CutSuffix(name, ".json")
		if !hasExt || !validStyleChatID(id) {
			continue
		}
		p := filepath.Join(styles, name)
		fi, err := os.Lstat(p)
		if err != nil {
			if !errors.Is(err, os.ErrNotExist) && firstErr == nil {
				firstErr = ErrInvalid
			}
			continue
		}
		if !fi.Mode().IsRegular() {
			continue
		}
		if err := os.Remove(p); err != nil && !errors.Is(err, os.ErrNotExist) && firstErr == nil {
			firstErr = ErrInvalid
		}
	}
	_ = os.Remove(styles)
	return firstErr
}
