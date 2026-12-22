package folders

import (
	"os"
	"path/filepath"
	"testing"
	"time"
)

// Adding a parent of the home directory would add the home directory too.
func TestAddRejectsParentsOfHome(t *testing.T) {
	base := t.TempDir()
	home := filepath.Join(base, "home", "me")
	if err := os.MkdirAll(filepath.Join(home, "Dự án"), 0o755); err != nil {
		t.Fatal(err)
	}
	link := filepath.Join(base, "link")
	if err := os.Symlink(filepath.Join(base, "home"), link); err != nil {
		t.Fatal(err)
	}
	t.Setenv("HOME", home)
	var s Set
	for _, p := range []string{home, filepath.Dir(home), base, link} {
		if err := s.Add(p); err != ErrRejected {
			t.Errorf("Add(%s) = %v", p, err)
		}
	}
	if err := s.Add(filepath.Join(home, "Dự án")); err != nil {
		t.Error(err)
	}
}

func TestIndexIsFreedWithoutAnotherSearch(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("HOME", t.TempDir())
	if err := os.WriteFile(filepath.Join(dir, "a.txt"), nil, 0o600); err != nil {
		t.Fatal(err)
	}
	var delay time.Duration
	var fire []func()
	s := Set{after: func(d time.Duration, f func()) { delay, fire = d, append(fire, f) }}
	if err := s.Add(dir); err != nil {
		t.Fatal(err)
	}
	s.Search(t.Context(), "a")
	s.Search(t.Context(), "a")
	if len(fire) != 1 || delay != indexTTL || s.idx == nil {
		t.Fatalf("%d timers, delay %v", len(fire), delay)
	}
	fire[0]()
	if s.idx != nil {
		t.Fatal("index kept")
	}
	// A timer of an older index must not drop a newer one.
	s.Search(t.Context(), "a")
	fire[0]()
	if s.idx == nil {
		t.Fatal("newer index dropped")
	}
}
