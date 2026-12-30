package pref

import (
	"bytes"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestReplyStyleDecodeStrictAndNestedObjects(t *testing.T) {
	valid := []struct {
		raw  string
		want ReplyStyle
	}{
		{`{"Kind":"default"}`, ReplyStyle{Kind: ReplyStyleDefault}},
		{`{"Kind":"concise"}`, ReplyStyle{Kind: ReplyStyleConcise}},
		{`{"Kind":"detailed"}`, ReplyStyle{Kind: ReplyStyleDetailed}},
		{`{"Kind":"professional"}`, ReplyStyle{Kind: ReplyStyleProfessional}},
		{`{"Kind":"developer"}`, ReplyStyle{Kind: ReplyStyleDeveloper}},
		{`{"Kind":"custom","Prompt":"Ngắn gọn\n\tưu tiên code"}`, ReplyStyle{Kind: ReplyStyleCustom, Prompt: "Ngắn gọn\n\tưu tiên code"}},
	}
	for _, tc := range valid {
		got, err := DecodeReplyStyle([]byte(tc.raw))
		if err != nil || got != tc.want {
			t.Fatalf("DecodeReplyStyle(%s) = (%+v, %v), want (%+v, nil)", tc.raw, got, err, tc.want)
		}
	}

	invalid := []struct {
		name string
		raw  string
	}{
		{"lower-kind", `{"kind":"concise"}`},
		{"upper-kind-key", `{"KIND":"concise"}`},
		{"lower-prompt", `{"Kind":"custom","prompt":"ok"}`},
		{"dup-kind", `{"Kind":"bad","Kind":"concise"}`},
		{"dup-kind-same", `{"Kind":"concise","Kind":"concise"}`},
		{"dup-prompt-nested", `{"Kind":"custom","Prompt":{"nested":1},"Prompt":"ok"}`},
		{"dup-prompt-null", `{"Kind":"custom","Prompt":null,"Prompt":"ok"}`},
		{"dup-kind-override", `{"Kind":"default","Prompt":"x","Kind":"custom","Prompt":"ok"}`},
		{"nested-kind", `{"Kind":{"nested":1}}`},
		{"nested-prompt-custom", `{"Kind":"custom","Prompt":{"nested":1}}`},
		{"nested-prompt-preset", `{"Kind":"concise","Prompt":{"nested":1}}`},
		{"nested-extra", `{"Kind":"concise","Extra":{"nested":1}}`},
		{"null-prompt-preset", `{"Kind":"concise","Prompt":null}`},
		{"empty-prompt-preset", `{"Kind":"concise","Prompt":""}`},
		{"null-prompt-default", `{"Kind":"default","Prompt":null}`},
		{"empty-prompt-default", `{"Kind":"default","Prompt":""}`},
		{"null-prompt-custom", `{"Kind":"custom","Prompt":null}`},
		{"trailing-obj", `{"Kind":"concise"}{}`},
	}
	for _, tc := range invalid {
		if got, err := DecodeReplyStyle([]byte(tc.raw)); !errors.Is(err, ErrInvalid) {
			t.Fatalf("%s: DecodeReplyStyle(%s) = (%+v, %v), want ErrInvalid", tc.name, tc.raw, got, err)
		}
	}
}

func TestReplyStyleDeleteAllFailureAndSafety(t *testing.T) {
	dir := t.TempDir()
	chatA := strings.Repeat("a", 32)
	chatB := strings.Repeat("b", 32)
	chatSym := strings.Repeat("c", 32)
	if _, err := SaveReplyStyle(dir, chatA, ReplyStyle{Kind: ReplyStyleConcise}); err != nil {
		t.Fatal(err)
	}
	if _, err := SaveReplyStyle(dir, chatB, ReplyStyle{Kind: ReplyStyleCustom, Prompt: "STYLE_B"}); err != nil {
		t.Fatal(err)
	}
	stylesDir := filepath.Join(dir, "island-ai", "reply-styles")
	unrelated := filepath.Join(stylesDir, "notes.txt")
	if err := os.WriteFile(unrelated, []byte("keep-me"), 0o600); err != nil {
		t.Fatal(err)
	}
	outside := filepath.Join(t.TempDir(), "outside.json")
	outsideBody := []byte(`{"Kind":"custom","Prompt":"OUTSIDE_SECRET"}`)
	if err := os.WriteFile(outside, outsideBody, 0o600); err != nil {
		t.Fatal(err)
	}
	symPath := filepath.Join(stylesDir, chatSym+".json")
	if err := os.Symlink(outside, symPath); err != nil {
		t.Fatal(err)
	}

	// Unwritable reply-styles dir must report an error when regular style files cannot be removed.
	if err := os.Chmod(stylesDir, 0o500); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.Chmod(stylesDir, 0o700) })
	if err := DeleteAllReplyStyles(dir); err == nil {
		t.Fatalf("DeleteAllReplyStyles on read-only dir succeeded despite leftover regular files")
	}

	// Once writable, DeleteAllReplyStyles removes regular style files while leaving unrelated files and symlinks untouched.
	if err := os.Chmod(stylesDir, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := DeleteAllReplyStyles(dir); err != nil {
		t.Fatalf("DeleteAllReplyStyles writable: %v", err)
	}
	for _, id := range []string{chatA, chatB} {
		if _, err := os.Lstat(filepath.Join(stylesDir, id+".json")); !os.IsNotExist(err) {
			t.Fatalf("style %s remained after DeleteAllReplyStyles: err=%v", id, err)
		}
	}
	if got, err := os.ReadFile(unrelated); err != nil || string(got) != "keep-me" {
		t.Fatalf("unrelated file damaged: err=%v got=%q", err, got)
	}
	if fi, err := os.Lstat(symPath); err != nil || fi.Mode()&os.ModeSymlink == 0 {
		t.Fatalf("symlink entry touched: err=%v fi=%v", err, fi)
	}
	if got, err := os.ReadFile(outside); err != nil || !bytes.Equal(got, outsideBody) {
		t.Fatalf("symlink target damaged: err=%v", err)
	}
}
