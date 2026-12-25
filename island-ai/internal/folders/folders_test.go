package folders

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"testing"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/text"
)

func mustMkdir(t *testing.T, p string) {
	t.Helper()
	if err := os.MkdirAll(p, 0o700); err != nil {
		t.Fatalf("mkdir %s: %v", p, err)
	}
}

func mustWrite(t *testing.T, p string, data []byte) {
	t.Helper()
	mustMkdir(t, filepath.Dir(p))
	if err := os.WriteFile(p, data, 0o600); err != nil {
		t.Fatalf("write %s: %v", p, err)
	}
}

func mustAdd(t *testing.T, s *Set, dir string) string {
	t.Helper()
	before := map[string]bool{}
	for _, f := range s.List() {
		before[f.ID] = true
	}
	if err := s.Add(dir); err != nil {
		t.Fatalf("Add(%q): %v", dir, err)
	}
	for _, f := range s.List() {
		if !before[f.ID] {
			return f.ID
		}
	}
	t.Fatalf("Add(%q) succeeded but folder missing from List()", dir)
	return ""
}

func hasMatchRel(matches []Match, rel string) bool {
	for _, m := range matches {
		if m.Rel == rel {
			return true
		}
	}
	return false
}

func isCleanDisplay(s string) bool {
	if !utf8.ValidString(s) {
		return false
	}
	for _, r := range s {
		if unicode.IsControl(r) {
			return false
		}
	}
	return true
}

func TestSearchIgnoresVietnameseMarks(t *testing.T) {
	// Every Vietnamese vowel base with every tone (none, grave, acute, hook, tilde, dot),
	// upper and lower case, both precomposed (NFC) and decomposed (NFD).
	type vowelCase struct {
		base       string
		accentMark string // empty for plain vowels, or combining breve/circumflex/horn
		lower      [6]rune
		upper      [6]rune
	}
	tones := [6]string{"", "\u0300", "\u0301", "\u0309", "\u0303", "\u0323"}
	cases := []vowelCase{
		{"a", "", [6]rune{'a', 'à', 'á', 'ả', 'ã', 'ạ'}, [6]rune{'A', 'À', 'Á', 'Ả', 'Ã', 'Ạ'}},
		{"a", "\u0306", [6]rune{'ă', 'ằ', 'ắ', 'ẳ', 'ẵ', 'ặ'}, [6]rune{'Ă', 'Ằ', 'Ắ', 'Ẳ', 'Ẵ', 'Ặ'}},
		{"a", "\u0302", [6]rune{'â', 'ầ', 'ấ', 'ẩ', 'ẫ', 'ậ'}, [6]rune{'Â', 'Ầ', 'Ấ', 'Ẩ', 'Ẫ', 'Ậ'}},
		{"e", "", [6]rune{'e', 'è', 'é', 'ẻ', 'ẽ', 'ẹ'}, [6]rune{'E', 'È', 'É', 'Ẻ', 'Ẽ', 'Ẹ'}},
		{"e", "\u0302", [6]rune{'ê', 'ề', 'ế', 'ể', 'ễ', 'ệ'}, [6]rune{'Ê', 'Ề', 'Ế', 'Ể', 'Ễ', 'Ệ'}},
		{"i", "", [6]rune{'i', 'ì', 'í', 'ỉ', 'ĩ', 'ị'}, [6]rune{'I', 'Ì', 'Í', 'Ỉ', 'Ĩ', 'Ị'}},
		{"o", "", [6]rune{'o', 'ò', 'ó', 'ỏ', 'õ', 'ọ'}, [6]rune{'O', 'Ò', 'Ó', 'Ỏ', 'Õ', 'Ọ'}},
		{"o", "\u0302", [6]rune{'ô', 'ồ', 'ố', 'ổ', 'ỗ', 'ộ'}, [6]rune{'Ô', 'Ồ', 'Ố', 'Ổ', 'Ỗ', 'Ộ'}},
		{"o", "\u031B", [6]rune{'ơ', 'ờ', 'ớ', 'ở', 'ỡ', 'ợ'}, [6]rune{'Ơ', 'Ờ', 'Ớ', 'Ở', 'Ỡ', 'Ợ'}},
		{"u", "", [6]rune{'u', 'ù', 'ú', 'ủ', 'ũ', 'ụ'}, [6]rune{'U', 'Ù', 'Ú', 'Ủ', 'Ũ', 'Ụ'}},
		{"u", "\u031B", [6]rune{'ư', 'ừ', 'ứ', 'ử', 'ữ', 'ự'}, [6]rune{'Ư', 'Ừ', 'Ứ', 'Ử', 'Ữ', 'Ự'}},
		{"y", "", [6]rune{'y', 'ỳ', 'ý', 'ỷ', 'ỹ', 'ỵ'}, [6]rune{'Y', 'Ỳ', 'Ý', 'Ỷ', 'Ỹ', 'Ỵ'}},
	}

	for _, vc := range cases {
		for ti, tone := range tones {
			compLower := string(vc.lower[ti])
			compUpper := string(vc.upper[ti])
			decompLower := vc.base + vc.accentMark + tone
			decompUpper := strings.ToUpper(vc.base) + vc.accentMark + tone
			for label, in := range map[string]string{
				"compLower":   compLower,
				"compUpper":   compUpper,
				"decompLower": decompLower,
				"decompUpper": decompUpper,
			} {
				if got := text.Fold(in); got != vc.base {
					t.Errorf("fold(%s %q %U) = %q, want %q", label, in, []rune(in), got, vc.base)
				}
			}
			// Partially decomposed: precomposed vowel with accent mark + separate tone mark.
			if vc.accentMark != "" && tone != "" {
				partLower := string(vc.lower[0]) + tone
				partUpper := string(vc.upper[0]) + tone
				if got := text.Fold(partLower); got != vc.base {
					t.Errorf("fold(partLower %q) = %q, want %q", partLower, got, vc.base)
				}
				if got := text.Fold(partUpper); got != vc.base {
					t.Errorf("fold(partUpper %q) = %q, want %q", partUpper, got, vc.base)
				}
			}
		}
	}
	for _, tc := range []struct{ in, want string }{
		{"đ", "d"},
		{"Đ", "d"},
		{"Đường dẫn", "duong dan"},
		{"d\u0335", "d"}, // combining short stroke overlay (U+0335) in U+0300..U+036F
		{"a\u0300\u036f", "a"},
	} {
		if got := text.Fold(tc.in); got != tc.want {
			t.Errorf("fold(%q) = %q, want %q", tc.in, got, tc.want)
		}
	}

	dir := t.TempDir()
	composed := "Báo cáo.pdf"
	decomposed := "Ba\u0301o ca\u0301o.md"
	dbar := "Đường đi.txt"
	mustWrite(t, filepath.Join(dir, composed), []byte("%PDF-1.4\n"))
	mustWrite(t, filepath.Join(dir, decomposed), []byte("notes"))
	mustWrite(t, filepath.Join(dir, dbar), []byte("road"))
	mustWrite(t, filepath.Join(dir, "other.txt"), []byte("unrelated"))

	var s Set
	mustAdd(t, &s, dir)

	matches, partial := s.Search(context.Background(), "bao cao")
	if partial {
		t.Fatalf("unexpected partial result")
	}
	if !hasMatchRel(matches, composed) || !hasMatchRel(matches, decomposed) {
		t.Fatalf("query 'bao cao' got %+v, want both %q and %q", matches, composed, decomposed)
	}
	if hasMatchRel(matches, dbar) || hasMatchRel(matches, "other.txt") {
		t.Fatalf("query 'bao cao' returned unexpected match: %+v", matches)
	}

	dMatches, _ := s.Search(context.Background(), "duong di")
	if !hasMatchRel(dMatches, dbar) {
		t.Fatalf("query 'duong di' got %+v, want %q", dMatches, dbar)
	}
	dMatches2, _ := s.Search(context.Background(), "ĐUONG")
	if !hasMatchRel(dMatches2, dbar) {
		t.Fatalf("query 'ĐUONG' got %+v, want %q", dMatches2, dbar)
	}
}

func TestSearchRanking(t *testing.T) {
	dir := t.TempDir()
	// Give path-substring matches newer mtimes than name-substring, and name-substring
	// newer mtimes than prefix, so ranking order is proved independent of mtime.
	baseTime := time.Date(2026, 12, 1, 10, 0, 0, 0, time.UTC)
	files := []struct {
		rel string
		age time.Duration
	}{
		{"plan-alpha.md", 1 * time.Hour},
		{"PLAN-beta.txt", 2 * time.Hour},
		{"my-plan.md", 30 * time.Minute},
		{"replan.txt", 20 * time.Minute},
		{"plan/notes.txt", 10 * time.Minute},
		{"sub/planner/info.md", 5 * time.Minute},
		{"unrelated.txt", 1 * time.Minute},
	}
	for _, f := range files {
		p := filepath.Join(dir, f.rel)
		mustWrite(t, p, []byte("x"))
		mt := baseTime.Add(-f.age)
		if err := os.Chtimes(p, mt, mt); err != nil {
			t.Fatalf("chtimes %s: %v", p, err)
		}
	}

	var s Set
	mustAdd(t, &s, dir)

	matches, partial := s.Search(context.Background(), "plan")
	if partial {
		t.Fatal("unexpected partial")
	}
	if len(matches) != 6 {
		t.Fatalf("got %d matches (%+v), want 6", len(matches), matches)
	}
	// Tier 0: prefix ("plan-alpha.md", "PLAN-beta.txt")
	for _, m := range matches[0:2] {
		if m.Rel != "plan-alpha.md" && m.Rel != "PLAN-beta.txt" {
			t.Fatalf("prefix tier got %q in %+v", m.Rel, matches)
		}
	}
	// Tier 1: name substring ("my-plan.md", "replan.txt")
	for _, m := range matches[2:4] {
		if m.Rel != "my-plan.md" && m.Rel != "replan.txt" {
			t.Fatalf("name substring tier got %q in %+v", m.Rel, matches)
		}
	}
	// Tier 2: path substring ("plan/notes.txt", "sub/planner/info.md")
	for _, m := range matches[4:6] {
		if m.Rel != "plan/notes.txt" && m.Rel != "sub/planner/info.md" {
			t.Fatalf("path substring tier got %q in %+v", m.Rel, matches)
		}
	}

	// Cap at 20 results + empty query returns 20 most recently modified files.
	dir2 := t.TempDir()
	for i := range 28 {
		p := filepath.Join(dir2, fmt.Sprintf("item-%02d.txt", i))
		mustWrite(t, p, []byte("x"))
		mt := baseTime.Add(time.Duration(i) * time.Minute)
		if err := os.Chtimes(p, mt, mt); err != nil {
			t.Fatalf("chtimes %s: %v", p, err)
		}
	}
	var s2 Set
	mustAdd(t, &s2, dir2)

	capped, _ := s2.Search(context.Background(), "item")
	if len(capped) != 20 {
		t.Fatalf("got %d matches for 'item', want 20", len(capped))
	}
	recent, _ := s2.Search(context.Background(), "")
	if len(recent) != 20 {
		t.Fatalf("got %d matches for empty query, want 20", len(recent))
	}
	for i := range 20 {
		want := fmt.Sprintf("item-%02d.txt", 27-i)
		if recent[i].Rel != want {
			t.Fatalf("recent[%d] = %q, want %q", i, recent[i].Rel, want)
		}
	}
}

func TestSearchHidesPrivateFiles(t *testing.T) {
	dir := t.TempDir()
	hidden := []string{
		".secret.txt",
		".hidden/visible.md",
		".env",
		".env.local",
		".ENV.production",
		"id_rsa",
		"ID_ED25519",
		"id_notes.md",
		"cert.pem",
		"CERT.PEM",
		"priv.key",
		"PRIV.KEY",
		"vault.kdbx",
		"VAULT.KDBX",
		".git/config",
		".git/HEAD.txt",
		".GIT/notes.md",
		"node_modules/pkg/index.js",
		"NODE_MODULES/pkg/README.md",
		"app.exe",
		"archive.zip",
		"doc.docx",
		"movie.mp4",
		"data.bin",
		"noext",
	}
	for _, rel := range hidden {
		mustWrite(t, filepath.Join(dir, rel), []byte("secret"))
	}

	allowed := []string{
		"photo.png",
		"pic.jpg",
		"shot.JPEG",
		"report.pdf",
		"notes.txt",
		"main.go",
		"view.qml",
		"Makefile",
		"Dockerfile",
		"LICENSE",
		"README",
		"sub/script.sh",
	}
	for _, rel := range allowed {
		mustWrite(t, filepath.Join(dir, rel), []byte("ok"))
	}

	var s Set
	id := mustAdd(t, &s, dir)

	matches, partial := s.Search(context.Background(), "")
	if partial {
		t.Fatal("unexpected partial")
	}
	if len(matches) != len(allowed) {
		t.Fatalf("got %d matches (%+v), want %d", len(matches), matches, len(allowed))
	}
	for _, rel := range hidden {
		if hasMatchRel(matches, rel) {
			t.Errorf("hidden/disallowed file %q leaked into results", rel)
		}
		if f, err := s.Open(id, rel); err == nil {
			_ = f.Close()
			t.Errorf("Open(%q) succeeded, want error", rel)
		}
	}
	for _, rel := range allowed {
		if !hasMatchRel(matches, rel) {
			t.Errorf("allowed file %q missing from results", rel)
		}
	}
}

func TestSymlinkCannotEscape(t *testing.T) {
	outside := t.TempDir()
	outsideFile := filepath.Join(outside, "outside.txt")
	mustWrite(t, outsideFile, []byte("TOP SECRET"))

	dir := t.TempDir()
	mustWrite(t, filepath.Join(dir, "safe.txt"), []byte("hello"))
	mustWrite(t, filepath.Join(dir, ".env"), []byte("TOKEN=1"))

	if err := os.Symlink(outsideFile, filepath.Join(dir, "escape.txt")); err != nil {
		t.Fatalf("symlink escape.txt: %v", err)
	}
	if err := os.Symlink(outside, filepath.Join(dir, "escape-dir")); err != nil {
		t.Fatalf("symlink escape-dir: %v", err)
	}
	if err := os.Symlink(".", filepath.Join(dir, "loop")); err != nil {
		t.Fatalf("symlink loop: %v", err)
	}
	if err := os.Symlink(filepath.Join(dir, ".env"), filepath.Join(dir, "envlink.txt")); err != nil {
		t.Fatalf("symlink envlink.txt: %v", err)
	}
	if err := syscall.Mkfifo(filepath.Join(dir, "pipe.txt"), 0o600); err != nil {
		t.Fatalf("mkfifo: %v", err)
	}

	var s Set
	id := mustAdd(t, &s, dir)

	matches, partial := s.Search(context.Background(), "")
	if partial {
		t.Fatal("unexpected partial")
	}
	if len(matches) != 1 || matches[0].Rel != "safe.txt" {
		t.Fatalf("got %+v, want only safe.txt", matches)
	}

	for _, rel := range []string{"escape.txt", "escape-dir/outside.txt", "envlink.txt", "../" + filepath.Base(outside) + "/outside.txt", "loop/safe.txt"} {
		if f, err := s.Open(id, rel); err == nil {
			_ = f.Close()
			t.Errorf("Open(%q) succeeded, want error", rel)
		}
	}

	// Swap safe.txt for a symlink pointing outside after Search cached it.
	safePath := filepath.Join(dir, "safe.txt")
	if err := os.Remove(safePath); err != nil {
		t.Fatalf("remove safe.txt: %v", err)
	}
	if err := os.Symlink(outsideFile, safePath); err != nil {
		t.Fatalf("swap safe.txt to symlink: %v", err)
	}
	if f, err := s.Open(id, "safe.txt"); err == nil {
		_ = f.Close()
		t.Fatal("Open succeeded after safe.txt was swapped to an escaping symlink")
	}

	// os.Root follows a relative link that stays inside, so Open must refuse it itself.
	for _, target := range []string{".env", "envlink.txt"} {
		if err := os.Remove(safePath); err != nil {
			t.Fatal(err)
		}
		if err := os.Symlink(target, safePath); err != nil {
			t.Fatal(err)
		}
		if f, err := s.Open(id, "safe.txt"); err == nil {
			_ = f.Close()
			t.Errorf("Open followed safe.txt -> %s", target)
		}
	}

	// Swap safe.txt for a FIFO after Search cached it; Open must fail quickly (O_NONBLOCK).
	if err := os.Remove(safePath); err != nil {
		t.Fatalf("remove safe.txt symlink: %v", err)
	}
	if err := syscall.Mkfifo(safePath, 0o600); err != nil {
		t.Fatalf("mkfifo safe.txt: %v", err)
	}
	done := make(chan error, 1)
	go func() {
		f, err := s.Open(id, "safe.txt")
		if f != nil {
			_ = f.Close()
		}
		done <- err
	}()
	select {
	case err := <-done:
		if err == nil {
			t.Fatal("Open succeeded on FIFO, want error")
		}
	case <-time.After(1 * time.Second):
		t.Fatal("Open blocked on FIFO")
	}
}

func TestSearchIsBounded(t *testing.T) {
	// 60,000 files split across two folders (30,000 each) to verify both the
	// 60,000-file performance budget and that the 50,000-entry cap spans all folders.
	dirA := t.TempDir()
	dirB := t.TempDir()
	for _, root := range []string{dirA, dirB} {
		for d := range 30 {
			sub := filepath.Join(root, fmt.Sprintf("d%02d", d))
			mustMkdir(t, sub)
			for i := range 1000 {
				p := filepath.Join(sub, fmt.Sprintf("f%04d.txt", i))
				f, err := os.OpenFile(p, os.O_CREATE|os.O_WRONLY, 0o600)
				if err != nil {
					t.Fatalf("create %s: %v", p, err)
				}
				if err := f.Close(); err != nil {
					t.Fatalf("close %s: %v", p, err)
				}
			}
		}
	}

	var s Set
	mustAdd(t, &s, dirA)
	mustAdd(t, &s, dirB)

	t0 := time.Now()
	first, partial := s.Search(context.Background(), "f0999")
	firstDur := time.Since(t0)
	if !partial {
		t.Fatal("want partial == true for 60,000 files across two folders")
	}
	if len(first) > 20 {
		t.Fatalf("got %d matches, want <= 20", len(first))
	}
	s.mu.Lock()
	idxLen := 0
	var entriesCopy []indexEntry
	if s.idx != nil {
		idxLen = len(s.idx.entries)
		entriesCopy = append([]indexEntry(nil), s.idx.entries...)
	}
	s.mu.Unlock()
	if idxLen == 0 || idxLen > 50_000 {
		t.Fatalf("indexed %d entries, want 1..50000", idxLen)
	}
	// Verify cap applies across all folders combined, not per folder.
	seenA, seenB := 0, 0
	folderIDs := s.List()
	for _, e := range entriesCopy {
		if e.folderID == folderIDs[0].ID {
			seenA++
		} else if e.folderID == folderIDs[1].ID {
			seenB++
		}
	}
	if seenA+seenB > 50_000 {
		t.Fatalf("combined indexed entries = %d (%d + %d), want <= 50000", seenA+seenB, seenA, seenB)
	}

	t1 := time.Now()
	second, partial2 := s.Search(context.Background(), "f0999")
	secondDur := time.Since(t1)
	if !partial2 {
		t.Fatal("want partial == true on cached search")
	}
	if len(second) != len(first) {
		t.Fatalf("cached search returned %d matches, want %d", len(second), len(first))
	}
	t.Logf("60k files: first=%v second=%v indexed=%d (A=%d B=%d)", firstDur, secondDur, idxLen, seenA, seenB)
	if secondDur >= 300*time.Millisecond {
		t.Fatalf("second search took %v, want < 300ms", secondDur)
	}

	// Pre-cancelled context returns immediately without caching.
	s.Remove(folderIDs[1].ID) // drops cache
	mustAdd(t, &s, dirB)
	cancelled, cancel := context.WithCancel(context.Background())
	cancel()
	tc := time.Now()
	cm, cp := s.Search(cancelled, "f0999")
	if time.Since(tc) >= 100*time.Millisecond {
		t.Fatalf("cancelled search took %v", time.Since(tc))
	}
	s.mu.Lock()
	hasIdx := s.idx != nil
	s.mu.Unlock()
	if len(cm) != 0 || cp || hasIdx {
		t.Fatalf("cancelled search returned (%d, %v, idx=%v), want empty/false/nil", len(cm), cp, hasIdx)
	}

	// Cancelled mid-walk returns promptly and leaves no cached index.
	midCtx, midCancel := context.WithCancel(context.Background())
	timer := time.AfterFunc(2*time.Millisecond, midCancel)
	defer timer.Stop()
	tm := time.Now()
	mm, mp := s.Search(midCtx, "f0999")
	midDur := time.Since(tm)
	if midDur >= 1*time.Second {
		t.Fatalf("mid-walk cancelled search took %v, want < 1s", midDur)
	}
	s.mu.Lock()
	hasIdx = s.idx != nil
	s.mu.Unlock()
	if midCtx.Err() != nil && len(mm) == 0 && (mp || hasIdx) {
		t.Fatalf("interrupted walk left partial=%v idx=%v", mp, hasIdx)
	}

	// Depth 12 limit.
	deepRoot := t.TempDir()
	cur := deepRoot
	for i := 1; i <= 15; i++ {
		cur = filepath.Join(cur, fmt.Sprintf("l%02d", i))
	}
	mustWrite(t, filepath.Join(cur, "deep.txt"), []byte("too deep"))
	mustWrite(t, filepath.Join(deepRoot, "top.txt"), []byte("ok"))
	var sd Set
	mustAdd(t, &sd, deepRoot)
	dm, dp := sd.Search(context.Background(), "")
	if !dp {
		t.Fatal("want partial == true when depth exceeds 12")
	}
	if !hasMatchRel(dm, "top.txt") {
		t.Fatalf("top.txt missing from %+v", dm)
	}
	for _, m := range dm {
		if m.Name == "deep.txt" {
			t.Fatalf("deep.txt at depth 15 should be excluded: %+v", dm)
		}
	}
}

func TestIndexTTLAndRemove(t *testing.T) {
	dir := t.TempDir()
	mustWrite(t, filepath.Join(dir, "before.txt"), []byte("1"))

	now := time.Date(2026, 12, 22, 12, 0, 0, 0, time.UTC)
	var mu sync.Mutex
	s := Set{
		now: func() time.Time {
			mu.Lock()
			defer mu.Unlock()
			return now
		},
	}
	id := mustAdd(t, &s, dir)

	m1, _ := s.Search(context.Background(), "")
	if !hasMatchRel(m1, "before.txt") {
		t.Fatalf("missing before.txt: %+v", m1)
	}

	// Add a file after indexing; cached index stays valid for < 60 s.
	mustWrite(t, filepath.Join(dir, "after.txt"), []byte("2"))
	mu.Lock()
	now = now.Add(59 * time.Second)
	mu.Unlock()
	m2, _ := s.Search(context.Background(), "")
	if hasMatchRel(m2, "after.txt") {
		t.Fatalf("after.txt appeared before 60s TTL expired: %+v", m2)
	}

	// At 60 s, the cached index is dropped and rebuilt.
	mu.Lock()
	now = now.Add(1 * time.Second)
	mu.Unlock()
	m3, _ := s.Search(context.Background(), "")
	if !hasMatchRel(m3, "after.txt") {
		t.Fatalf("after.txt missing after 60s TTL expired: %+v", m3)
	}

	// Remove drops the index immediately.
	s.Remove(id)
	s.mu.Lock()
	idxAfterRemove := s.idx
	s.mu.Unlock()
	if idxAfterRemove != nil {
		t.Fatal("index was not freed immediately by Remove")
	}
	if m4, _ := s.Search(context.Background(), ""); len(m4) != 0 {
		t.Fatalf("expected empty search after Remove, got %+v", m4)
	}
}

func TestAddRejects(t *testing.T) {
	fakeHome := t.TempDir()
	t.Setenv("HOME", fakeHome)

	homeLink := filepath.Join(t.TempDir(), "home-link")
	if err := os.Symlink(fakeHome, homeLink); err != nil {
		t.Fatalf("symlink home: %v", err)
	}
	regularFile := filepath.Join(fakeHome, "file.txt")
	mustWrite(t, regularFile, []byte("hi"))
	missing := filepath.Join(fakeHome, "does-not-exist")

	var s Set
	for _, tc := range []struct {
		name string
		path string
	}{
		{"empty", ""},
		{"relative", "docs"},
		{"root", "/"},
		{"home", fakeHome},
		{"homeTrailingSlash", fakeHome + "/"},
		{"homeSymlink", homeLink},
		{"file", regularFile},
		{"missing", missing},
	} {
		if err := s.Add(tc.path); err == nil {
			t.Errorf("Add(%s=%q) succeeded, want error", tc.name, tc.path)
		}
	}

	// Up to 8 folders allowed; duplicates and 9th rejected.
	var dirs []string
	for i := range 9 {
		d := filepath.Join(fakeHome, fmt.Sprintf("proj-%d", i))
		mustMkdir(t, d)
		dirs = append(dirs, d)
	}
	for i := range 8 {
		if err := s.Add(dirs[i]); err != nil {
			t.Fatalf("Add(dirs[%d]): %v", i, err)
		}
	}
	if err := s.Add(dirs[0]); err == nil {
		t.Error("Add(duplicate) succeeded, want error")
	}
	if err := s.Add(dirs[8]); err == nil {
		t.Error("Add(9th folder) succeeded, want error")
	}

	list := s.List()
	if len(list) != 8 {
		t.Fatalf("List() returned %d folders, want 8", len(list))
	}
	seenIDs := map[string]bool{}
	for _, f := range list {
		if f.ID == "" || seenIDs[f.ID] {
			t.Fatalf("invalid or duplicate folder ID %q", f.ID)
		}
		seenIDs[f.ID] = true
		if strings.Contains(f.ID, fakeHome) || strings.Contains(f.ID, f.Name) {
			t.Fatalf("folder ID %q leaks path/name %q", f.ID, f.Name)
		}
		if !isCleanDisplay(f.Name) {
			t.Fatalf("folder Name %q is not clean UTF-8", f.Name)
		}
	}

	s.Remove(list[0].ID)
	if err := s.Add(dirs[8]); err != nil {
		t.Fatalf("Add(9th after Remove): %v", err)
	}
}

func TestDisplayFieldsAndControlChars(t *testing.T) {
	base := t.TempDir()
	// Folder basename containing a control character.
	badFolder := filepath.Join(base, "proj\x07\nname")
	mustMkdir(t, badFolder)
	mustWrite(t, filepath.Join(badFolder, "ok.txt"), []byte("ok"))
	// Files with invalid UTF-8 or control characters must be skipped.
	badNames := []string{
		"bad\xff.txt",
		"bad\n.txt",
		"bad\x07.txt",
		"bad\x7f.txt",
		"sub\n/child.txt",
		"sub\xff/child.txt",
	}
	for _, rel := range badNames {
		mustWrite(t, filepath.Join(badFolder, rel), []byte("nope"))
	}

	var s Set
	id := mustAdd(t, &s, badFolder)
	for _, f := range s.List() {
		if !isCleanDisplay(f.Name) || f.Name == "" {
			t.Fatalf("Folder.Name %q invalid", f.Name)
		}
	}

	matches, _ := s.Search(context.Background(), "")
	if len(matches) != 1 || matches[0].Rel != "ok.txt" {
		t.Fatalf("got %+v, want only ok.txt", matches)
	}
	for _, m := range matches {
		if !isCleanDisplay(m.Rel) || !isCleanDisplay(m.Name) {
			t.Fatalf("match has dirty display fields: %+v", m)
		}
	}
	for _, rel := range badNames {
		if f, err := s.Open(id, rel); err == nil {
			_ = f.Close()
			t.Errorf("Open(%q) succeeded, want error", rel)
		}
	}
}

func TestOpenRegularFilesOnly(t *testing.T) {
	dir := t.TempDir()
	want := []byte("hello world")
	mustWrite(t, filepath.Join(dir, "docs/hello.txt"), want)
	mustMkdir(t, filepath.Join(dir, "docs/subdir.txt"))

	var s Set
	id := mustAdd(t, &s, dir)

	f, err := s.Open(id, "docs/hello.txt")
	if err != nil {
		t.Fatalf("Open(docs/hello.txt): %v", err)
	}
	got, err := io.ReadAll(f)
	_ = f.Close()
	if err != nil || !bytes.Equal(got, want) {
		t.Fatalf("read got %q (err=%v), want %q", got, err, want)
	}

	for _, tc := range []struct{ id, rel string }{
		{"unknown", "docs/hello.txt"},
		{id, ""},
		{id, "."},
		{id, ".."},
		{id, "/etc/passwd"},
		{id, "docs/subdir.txt"},
		{id, "docs//hello.txt"},
		{id, "docs/../docs/hello.txt"},
	} {
		f, err := s.Open(tc.id, tc.rel)
		if err == nil {
			_ = f.Close()
			t.Errorf("Open(%q, %q) succeeded, want error", tc.id, tc.rel)
		} else if !errors.Is(err, ErrNotFound) && !errors.Is(err, os.ErrNotExist) {
			// Accept ErrNotFound or os errors; just ensure it fails.
			t.Logf("Open(%q, %q) -> %v", tc.id, tc.rel, err)
		}
	}
}

func TestConcurrentAccess(t *testing.T) {
	dir1 := t.TempDir()
	dir2 := t.TempDir()
	for i := range 50 {
		mustWrite(t, filepath.Join(dir1, fmt.Sprintf("a%02d.txt", i)), []byte("a"))
		mustWrite(t, filepath.Join(dir2, fmt.Sprintf("b%02d.md", i)), []byte("b"))
	}
	var s Set
	id1 := mustAdd(t, &s, dir1)
	id2 := mustAdd(t, &s, dir2)

	var wg sync.WaitGroup
	for g := range 6 {
		wg.Add(1)
		go func(g int) {
			defer wg.Done()
			for i := range 20 {
				_, _ = s.Search(context.Background(), "a")
				_ = s.List()
				id := id1
				rel := "a00.txt"
				if (g+i)%2 == 1 {
					id = id2
					rel = "b00.md"
				}
				if f, err := s.Open(id, rel); err == nil {
					_ = f.Close()
				}
			}
		}(g)
	}
	wg.Add(1)
	go func() {
		defer wg.Done()
		cur := id2
		for range 10 {
			s.Remove(cur)
			if err := s.Add(dir2); err == nil {
				for _, f := range s.List() {
					if f.ID != id1 {
						cur = f.ID
					}
				}
			}
		}
	}()
	wg.Wait()
}

// deadlineAfter expires once the walk has looked at the context n times.
type deadlineAfter struct {
	context.Context
	n   *atomic.Int64
	err error
}

func (d deadlineAfter) Err() error {
	if d.n.Add(-1) < 0 {
		return d.err
	}
	return nil
}

func TestSearchTimeoutKeepsWhatWasFound(t *testing.T) {
	dir := t.TempDir()
	for d := range 40 {
		sub := filepath.Join(dir, fmt.Sprintf("d%02d", d))
		mustMkdir(t, sub)
		mustWrite(t, filepath.Join(sub, "note.txt"), []byte("x"))
	}
	for _, c := range []struct {
		err  error
		keep bool
	}{{context.DeadlineExceeded, true}, {context.Canceled, false}} {
		var s Set
		mustAdd(t, &s, dir)
		n := new(atomic.Int64)
		n.Store(30)
		got, partial := s.Search(deadlineAfter{t.Context(), n, c.err}, "note")
		if partial != c.keep || (len(got) > 0) != c.keep {
			t.Errorf("%v: %d matches, partial=%v", c.err, len(got), partial)
		}
		if !c.keep {
			continue
		}
		// The next key must not walk again.
		n.Store(1 << 30)
		again, partial := s.Search(deadlineAfter{t.Context(), n, c.err}, "note")
		if !partial || len(again) != len(got) {
			t.Errorf("second search: %d matches, partial=%v, want %d", len(again), partial, len(got))
		}
	}
}

// A folder can be swapped for a link between two system calls, so the kernel
// has to refuse links in the same call that opens the file.
func TestOpenBeneathFollowsNoLink(t *testing.T) {
	dir := t.TempDir()
	mustMkdir(t, filepath.Join(dir, ".secrets"))
	mustMkdir(t, filepath.Join(dir, "sub"))
	mustWrite(t, filepath.Join(dir, ".secrets", "a.txt"), []byte("x"))
	mustWrite(t, filepath.Join(dir, "sub", "a.txt"), []byte("x"))
	for link, target := range map[string]string{"linked": ".secrets", "sub/file.txt": "../.secrets/a.txt", "out": ".."} {
		if err := os.Symlink(target, filepath.Join(dir, link)); err != nil {
			t.Fatal(err)
		}
	}
	top, err := os.Open(dir)
	if err != nil {
		t.Fatal(err)
	}
	defer top.Close()
	for rel, ok := range map[string]bool{"sub/a.txt": true, "linked/a.txt": false, "sub/file.txt": false, "../" + filepath.Base(dir) + "/sub/a.txt": false} {
		f, err := openBeneath(top, rel, fileOpenFlags)
		if (err == nil) != ok {
			t.Errorf("%s: err=%v, want ok=%v", rel, err, ok)
		}
		if f != nil {
			_ = f.Close()
		}
	}
	for rel, ok := range map[string]bool{".": true, "sub": true, "linked": false, "out": false} {
		f, err := openBeneath(top, rel, dirOpenFlags)
		if (err == nil) != ok {
			t.Errorf("%s: err=%v, want ok=%v", rel, err, ok)
		}
		if f != nil {
			_ = f.Close()
		}
	}
}
