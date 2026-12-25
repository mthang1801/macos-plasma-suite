package sandbox

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"syscall"
	"testing"
	"time"

	"golang.org/x/sys/unix"
)

func TestHomeIsMadePrivate(t *testing.T) {
	home := filepath.Join(t.TempDir(), "island-ai", "cli")
	if err := CheckHome(home); err != nil {
		t.Fatal(err)
	}
	if info, err := os.Lstat(home); err != nil || !info.IsDir() || info.Mode().Perm() != 0700 {
		t.Fatal(err, info)
	}
	file := filepath.Join(home, "a", "b")
	if err := os.MkdirAll(filepath.Dir(file), 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(file, nil, 0644); err != nil {
		t.Fatal(err)
	}
	for _, p := range []string{home, filepath.Dir(file)} {
		if err := os.Chmod(p, 0755); err != nil {
			t.Fatal(err)
		}
	}
	if err := CheckHome(home); err != nil {
		t.Fatal(err)
	}
	for path, want := range map[string]os.FileMode{home: 0700, filepath.Dir(file): 0700, file: 0600} {
		if info, err := os.Lstat(path); err != nil || info.Mode().Perm() != want {
			t.Error(path, err, info.Mode().Perm())
		}
	}
}

// A link that leads out of the home, as the sandbox or as the helper would
// follow it, or that goes round, is removed: it must not lock the owner out. It
// is not followed for that.
func TestHomeLinksStayInside(t *testing.T) {
	for _, c := range []struct {
		name  string
		links map[string]string // name below the home → target
		gone  []string
	}{
		{"beside", map[string]string{"a": "file"}, nil},
		{"into a folder", map[string]string{"d/a": "../file"}, nil},
		{"dangling inside", map[string]string{"a": "d/none"}, nil},
		{"absolute as the sandbox sees it", map[string]string{"a": InnerHome + "/file"}, nil},
		{"the home itself", map[string]string{"a": "."}, nil},
		{"through an inside link", map[string]string{"a": "b/file", "b": "."}, nil},
		{"absolute outside", map[string]string{"a": "/etc/passwd"}, []string{"a"}},
		{"absolute to a neighbour", map[string]string{"a": InnerHome + "2/x"}, []string{"a"}},
		{"up and out", map[string]string{"a": "../outside"}, []string{"a"}},
		{"up and out from below", map[string]string{"d/a": "../../outside"}, []string{"d/a"}},
		{"up and out after going down", map[string]string{"a": "d/../../outside"}, []string{"a"}},
		{"out through another link", map[string]string{"a": "b/..", "b": "."}, []string{"a"}},
		{"dangling outside", map[string]string{"a": "../none"}, []string{"a"}},
		{"to itself", map[string]string{"a": "a"}, []string{"a"}},
	} {
		t.Run(c.name, func(t *testing.T) {
			dir := t.TempDir()
			home := filepath.Join(dir, "cli")
			if err := os.MkdirAll(filepath.Join(home, "d"), 0700); err != nil {
				t.Fatal(err)
			}
			outside := filepath.Join(dir, "outside")
			for _, file := range []string{filepath.Join(home, "file"), outside} {
				if err := os.WriteFile(file, []byte("kept"), 0600); err != nil {
					t.Fatal(err)
				}
			}
			for name, target := range c.links {
				if err := os.Symlink(target, filepath.Join(home, name)); err != nil {
					t.Fatal(err)
				}
			}
			for range 2 { // the second time there is nothing left to do
				if err := CheckHome(home); err != nil {
					t.Fatal(err)
				}
				for name := range c.links {
					_, err := os.Lstat(filepath.Join(home, name))
					if slices.Contains(c.gone, name) != os.IsNotExist(err) {
						t.Error(name, "removed:", os.IsNotExist(err))
					}
				}
				if data, err := os.ReadFile(outside); err != nil || string(data) != "kept" {
					t.Fatal("what it pointed at:", err)
				}
			}
		})
	}
}

func TestHomeRingIsBroken(t *testing.T) {
	home := filepath.Join(t.TempDir(), "cli")
	if err := os.MkdirAll(home, 0700); err != nil {
		t.Fatal(err)
	}
	for name, target := range map[string]string{"a": "b", "b": "c", "c": "a"} {
		if err := os.Symlink(target, filepath.Join(home, name)); err != nil {
			t.Fatal(err)
		}
	}
	if err := CheckHome(home); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"a", "b", "c"} {
		if _, err := os.Stat(filepath.Join(home, name)); errors.Is(err, syscall.ELOOP) {
			t.Error(name, "still goes round")
		}
	}
}

// A folder that the CLI closed, to itself too, is opened again and looked into.
func TestHomeClosedFoldersAreOpened(t *testing.T) {
	home := filepath.Join(t.TempDir(), "cli")
	shut := filepath.Join(home, "shut")
	inner := filepath.Join(shut, "inner")
	if err := os.MkdirAll(inner, 0700); err != nil {
		t.Fatal(err)
	}
	// One link inside the closed folders and one that leads out through them.
	if err := os.Symlink("/etc", filepath.Join(inner, "out")); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink("shut/inner/../../..", filepath.Join(home, "up")); err != nil {
		t.Fatal(err)
	}
	// From the inside out: a closed folder cannot be looked into to close more.
	for _, c := range []struct {
		dir  string
		mode os.FileMode
	}{{inner, 0000}, {shut, 0077}, {home, 0000}} {
		if err := os.Chmod(c.dir, c.mode); err != nil {
			t.Fatal(err)
		}
	}
	t.Cleanup(func() {
		for _, dir := range []string{home, shut, inner} {
			_ = os.Chmod(dir, 0700)
		}
	})
	if err := CheckHome(home); err != nil {
		t.Fatal(err)
	}
	for _, dir := range []string{home, shut, inner} {
		if info, err := os.Lstat(dir); err != nil || info.Mode().Perm() != 0700 {
			t.Fatal(dir, err, info.Mode())
		}
	}
	for _, link := range []string{filepath.Join(inner, "out"), filepath.Join(home, "up")} {
		if _, err := os.Lstat(link); !os.IsNotExist(err) {
			t.Error("kept:", link, err)
		}
	}
}

// A tree deeper than any path can name is looked through all the same.
func TestHomeVeryDeep(t *testing.T) {
	home := filepath.Join(t.TempDir(), "cli")
	if err := os.MkdirAll(home, 0700); err != nil {
		t.Fatal(err)
	}
	fd, err := unix.Open(home, unix.O_RDONLY|unix.O_DIRECTORY, 0)
	if err != nil {
		t.Fatal(err)
	}
	const levels = 1200 // a link's target can still say the way up
	name := strings.Repeat("n", 20)
	step := func(open string) {
		next, err := unix.Openat(fd, open, unix.O_RDONLY|unix.O_DIRECTORY, 0)
		if err != nil {
			t.Fatal(err)
		}
		unix.Close(fd)
		fd = next
	}
	for range levels {
		if err := unix.Mkdirat(fd, name, 0700); err != nil {
			t.Fatal(err)
		}
		step(name)
	}
	up := strings.Repeat("../", levels) // to the home and no further
	for link, target := range map[string]string{"stays": up + "x", "leaves": up + "../x", "absolute": "/etc"} {
		if err := unix.Symlinkat(target, fd, link); err != nil {
			t.Fatal(err)
		}
	}
	if err := unix.Mkdirat(fd, "shut", 0); err != nil {
		t.Fatal(err)
	}
	at := time.Now()
	if err := CheckHome(home); err != nil {
		t.Fatal(err)
	}
	t.Log("1,200 levels looked through in", time.Since(at))
	var st unix.Stat_t
	if err := unix.Fstatat(fd, "stays", &st, unix.AT_SYMLINK_NOFOLLOW); err != nil {
		t.Error("a link that stays is gone:", err)
	}
	for _, link := range []string{"leaves", "absolute"} {
		if err := unix.Fstatat(fd, link, &st, unix.AT_SYMLINK_NOFOLLOW); err != unix.ENOENT {
			t.Error("kept:", link, err)
		}
	}
	if err := unix.Fstatat(fd, "shut", &st, 0); err != nil || st.Mode&0777 != 0700 {
		t.Error("the closed folder:", err, st.Mode)
	}
	unix.Close(fd)
}

func TestHomeHardLinksAndTheHomeItself(t *testing.T) {
	dir := t.TempDir()
	home := filepath.Join(dir, "cli")
	if err := os.MkdirAll(home, 0700); err != nil {
		t.Fatal(err)
	}
	file := filepath.Join(home, "one")
	if err := os.WriteFile(file, nil, 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Link(file, filepath.Join(home, "two")); err != nil {
		t.Fatal(err)
	}
	if err := CheckHome(home); err != nil {
		t.Fatal("two names inside:", err)
	}
	if err := os.Link(file, filepath.Join(dir, "three")); err != nil {
		t.Fatal(err)
	}
	if err := CheckHome(home); err == nil {
		t.Fatal("a name outside is taken")
	}
	// The home a link, and a file in its place.
	link := filepath.Join(dir, "link")
	if err := os.Symlink(home, link); err != nil {
		t.Fatal(err)
	}
	for _, bad := range []string{link, filepath.Join(dir, "three"), "", "relative"} {
		if err := CheckHome(bad); err == nil {
			t.Error("taken:", bad)
		}
	}
	// What a CLI may leave after a crash does not lock its owner out.
	clean := filepath.Join(dir, "other")
	if err := os.MkdirAll(clean, 0700); err != nil {
		t.Fatal(err)
	}
	if err := syscall.Mkfifo(filepath.Join(clean, "fifo"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := CheckHome(clean); err != nil {
		t.Fatal(err)
	}
}

// There is no limit on what the home holds, and looking at it is quick.
func TestLargeHomeStarts(t *testing.T) {
	home := filepath.Join(t.TempDir(), "cli")
	for i := range 5000 {
		dir := filepath.Join(home, fmt.Sprint("d", i/100))
		if i%100 == 0 {
			if err := os.MkdirAll(dir, 0700); err != nil {
				t.Fatal(err)
			}
		}
		if err := os.WriteFile(filepath.Join(dir, fmt.Sprint("f", i)), nil, 0600); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.Symlink("f1", filepath.Join(home, "d0", "link")); err != nil {
		t.Fatal(err)
	}
	at := time.Now()
	if err := CheckHome(home); err != nil {
		t.Fatal(err)
	}
	took := time.Since(at)
	t.Log("5,000 files looked at in", took)
	if took > 2*time.Second {
		t.Fatal(took)
	}
}
