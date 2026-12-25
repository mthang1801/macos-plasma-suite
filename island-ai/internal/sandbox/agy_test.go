package sandbox

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/sandboxtest"
)

func sum(t *testing.T, file string) string {
	t.Helper()
	data, err := os.ReadFile(file)
	if err != nil {
		t.Fatal(err)
	}
	s := sha256.Sum256(data)
	return "sha256:" + hex.EncodeToString(s[:])
}

func verify(t *testing.T, p Paths, last string) (string, string) {
	t.Helper()
	id, err := Verify(t.Context(), p, last)
	var failed *CheckError
	switch {
	case err == nil:
		return id, ""
	case errors.As(err, &failed):
		return id, failed.Word
	}
	t.Fatal(err)
	return "", ""
}

// put moves what is at from over the file at to, as an update does.
func put(t *testing.T, from, to string) {
	t.Helper()
	if err := os.Rename(from, to); err != nil {
		t.Fatal(err)
	}
}

// A changed file is checked before it is used; an unchanged one is not.
func TestReplacedAgyIsChecked(t *testing.T) {
	p := paths(t, "")
	dir := filepath.Dir(p.Agy)
	at := time.Now()
	id, word := verify(t, p, "")
	t.Log("checked in", time.Since(at))
	if word != "" || Version(id) != "9.9.9" || !strings.Contains(id, sum(t, p.Agy)) {
		t.Fatal(word, id)
	}
	// Unchanged: no sandbox is made. One could not be, without the program.
	broken := p
	broken.Self = filepath.Join(dir, "no program")
	if again, word := verify(t, broken, id); word != "" || again != id {
		t.Fatal(word, again)
	}
	// Touched, or the same bytes put there anew: read again, not checked.
	later := time.Now().Add(time.Hour)
	if err := os.Chtimes(p.Agy, later, later); err != nil {
		t.Fatal(err)
	}
	touched, word := verify(t, broken, id)
	if word != "" || touched == id || !strings.Contains(touched, sum(t, p.Agy)) || Version(touched) != "9.9.9" {
		t.Fatal(word, touched)
	}
	// Another file of the same name is checked, and fails or passes for itself.
	put(t, sandboxtest.Agy(t, dir, "noimage"), p.Agy)
	other, word := verify(t, p, touched)
	if word != "abilities" || !strings.Contains(other, sum(t, p.Agy)) {
		t.Fatal(word, other)
	}
	// What did not pass is not taken for passed: given back as last, it must
	// not be reused.
	if _, word := verify(t, p, ""); word != "abilities" {
		t.Fatal(word)
	}
}

// The file that was opened is the one that is hashed and run, whatever the path
// names by then; one that was removed cannot be bound and is not run, which is
// no fault of the CLI if another is at its path.
func TestVerifyUsesTheOpenedFile(t *testing.T) {
	p := paths(t, "")
	dir := filepath.Dir(p.Agy)
	file, err := OpenAgy(p.Agy)
	if err != nil {
		t.Fatal(err)
	}
	defer file.Close()
	p.AgyFile = file
	kept := filepath.Join(dir, "kept")
	put(t, p.Agy, kept)
	put(t, sandboxtest.Agy(t, dir, "noimage"), p.Agy)
	if id, word := verify(t, p, ""); word != "" || !strings.Contains(id, sum(t, kept)) {
		t.Fatal(word, id)
	}
	if err := os.Remove(kept); err != nil {
		t.Fatal(err)
	}
	if id, err := Verify(t.Context(), p, ""); !errors.Is(err, ErrReplaced) || id != "" {
		t.Fatal(id, err)
	}
	// With nothing else at the path it is the CLI that cannot be started.
	if err := os.Remove(p.Agy); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(file.Name()+" none", p.Agy); err != nil {
		t.Fatal(err)
	}
}

func TestVerifyWords(t *testing.T) {
	old := CheckLimit
	defer func() { CheckLimit = old }()
	if old != 20*time.Second {
		t.Fatal("the check is bounded by", old)
	}
	p := paths(t, "")
	dir := filepath.Dir(p.Agy)
	for mode, want := range map[string]string{
		"nosignin": "sign-in", "noimage": "abilities", "noload": "abilities", "noread": "settings", "hang": "timeout",
		// Its settings are read and then still Island's.
		"replaces": "settings", "rewrites": "settings",
		// What it says of its version alone does not fail it.
		"noversion": "", "banner": "",
	} {
		CheckLimit = old
		if mode == "hang" {
			CheckLimit = time.Second
		}
		p.Agy = sandboxtest.Agy(t, dir, mode)
		at := time.Now()
		id, word := verify(t, p, "")
		if word != want {
			t.Errorf("%s: %q, want %q", mode, word, want)
		}
		if version := map[string]string{"noversion": "", "banner": "9.9.9"}; want == "" && Version(id) != version[mode] {
			t.Errorf("%s: version %q", mode, Version(id))
		}
		if mode == "hang" && time.Since(at) > 5*time.Second {
			t.Error("the check was not ended")
		}
	}
	CheckLimit = old
	// A script cannot run here: the sandbox has no shell.
	script := filepath.Join(dir, "script")
	if err := os.WriteFile(script, []byte("#!/bin/sh\necho 1.2.3\n"), 0700); err != nil {
		t.Fatal(err)
	}
	p.Agy = script
	if _, word := verify(t, p, ""); word != "version" {
		t.Error("script:", word)
	}
}

// Only a program of this user or of root that no one else may change is taken.
// The owner's agy is a link; it is followed once.
func TestOpenAgy(t *testing.T) {
	dir := t.TempDir()
	file := filepath.Join(dir, "agy-1")
	if err := os.WriteFile(file, []byte("x"), 0700); err != nil {
		t.Fatal(err)
	}
	link := filepath.Join(dir, "agy")
	if err := os.Symlink(file, link); err != nil {
		t.Fatal(err)
	}
	f, err := OpenAgy(link)
	if err != nil {
		t.Fatal(err)
	}
	f.Close()
	for _, mode := range []os.FileMode{0722, 0702, 0600} {
		if err := os.Chmod(file, mode); err != nil {
			t.Fatal(err)
		}
		if f, err := OpenAgy(link); err == nil {
			f.Close()
			t.Error("taken with mode", mode)
		}
	}
	fifo := filepath.Join(dir, "fifo")
	if err := mkfifo(fifo); err != nil {
		t.Fatal(err)
	}
	for _, bad := range []string{dir, fifo, filepath.Join(dir, "none"), "", "agy"} {
		if f, err := OpenAgy(bad); err == nil {
			f.Close()
			t.Error("opened:", bad)
		}
	}
}

// The program inside refuses a sandbox that holds more than it should: here a
// home with something in it, a link to the outside, or the caller's own
// namespaces.
func TestProbeRefusesAnOpenSandbox(t *testing.T) {
	p := paths(t, "")
	word := func(p Paths, parent string) string {
		t.Helper()
		ctx, cancel := context.WithTimeout(t.Context(), 20*time.Second)
		defer cancel()
		out, err := Command(ctx, p, false, "worker", "probe", parent).Output()
		if err != nil {
			t.Fatal(err)
		}
		var said struct{ Version, Word string }
		if err := json.Unmarshal(out, &said); err != nil {
			t.Fatal(err, string(out))
		}
		return said.Word
	}
	clean := p
	clean.Home, clean.Egress = "", ""
	if got := word(clean, namespaces()); got != "" {
		t.Fatal("the clean sandbox:", got)
	}
	full := clean
	full.Home = p.Home
	if err := os.WriteFile(filepath.Join(p.Home, "something"), nil, 0600); err != nil {
		t.Fatal(err)
	}
	linked := clean
	linked.Egress = p.Egress
	for name, got := range map[string]string{
		"home":          word(full, namespaces()),
		"link":          word(linked, namespaces()),
		"no namespaces": word(clean, "a,b,c"),
	} {
		if got != "containment" {
			t.Errorf("%s: %q", name, got)
		}
	}
}
