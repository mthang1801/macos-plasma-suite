package history

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"
)

func TestPurgeDeletesFromALockedProfile(t *testing.T) {
	for _, all := range []bool{false, true} {
		dir, c := t.TempDir(), newClock()
		s := open(t, dir, c)
		a, _ := ask(t, s, "", "bí mật một")
		b, _ := ask(t, s, "", "bí mật hai")
		pathA, pathB := chatPath(t, dir, a), chatPath(t, dir, b)
		if err := s.LockProfile(); err != nil {
			t.Fatal(err)
		}
		if err := s.Purge([]string{a}, all); err != nil {
			t.Fatal(err)
		}
		if _, err := os.Stat(pathA); !errors.Is(err, os.ErrNotExist) {
			t.Fatalf("all=%v: the conversation is still there: %v", all, err)
		}
		if _, err := os.Stat(pathB); errors.Is(err, os.ErrNotExist) != all {
			t.Fatalf("all=%v: the other one: %v", all, err)
		}
		if _, _, err := s.Read(b); !errors.Is(err, ErrLocked) {
			t.Fatalf("Read = %v", err)
		}
		closeStore(t, s)
		if err := s.Purge([]string{b}, false); !errors.Is(err, ErrInvalid) {
			t.Fatalf("after Close: %v", err)
		}
	}
}

// A turn whose end cannot be written is over all the same: it holds no room and
// a download shows it as interrupted.
func TestTurnWhoseEndCannotBeWrittenIsReleased(t *testing.T) {
	for name, breaks := range map[string]func(t *testing.T, s *Store, path string) (repair func()){
		"write": func(_ *testing.T, s *Store, _ string) func() {
			before := s.io
			s.io.write = func(*os.File, []byte) (int, error) { return 0, syscall.EIO }
			return func() { s.io = before }
		},
		"sync": func(_ *testing.T, s *Store, _ string) func() {
			before := s.io
			s.io.sync = func(*os.File) error { return syscall.EIO }
			return func() { s.io = before }
		},
		"open": func(t *testing.T, _ *Store, path string) func() {
			if err := os.Chmod(path, 0o400); err != nil {
				t.Fatal(err)
			}
			return func() { _ = os.Chmod(path, 0o600) }
		},
	} {
		t.Run(name, func(t *testing.T) {
			dir, c := t.TempDir(), newClock()
			s := open(t, dir, c)
			other, _ := ask(t, s, "", "b")
			reply(t, s, other, "x")
			closeStore(t, s)
			filler(t, dir, Limit-onDisk(t, dir)-int64(reserve)-4<<10)
			s = open(t, dir, c)
			chat, _ := ask(t, s, "", "hỏi")
			path := chatPath(t, dir, chat)
			repair := breaks(t, s, path)
			if _, err := s.EndTurn(chat, Message{Text: "đáp", Status: "done"}); err == nil {
				t.Fatal("the answer was written")
			}
			repair()
			out := filepath.Join(t.TempDir(), "a.md")
			if _, err := s.ExportMarkdown(context.Background(), chat, out); err != nil {
				t.Fatal(err)
			}
			if got := string(contents(t, out)); !strings.Contains(got, "*Lượt bị ngắt.*") {
				t.Errorf("download:\n%s", got)
			}
			if _, _, err := s.BeginTurn(other, "m", "e", "nữa", nil); err != nil {
				t.Errorf("its room is still held: %v", err)
			}
		})
	}
}

// twoProfiles makes a history folder with two unlocked profiles, the second
// used last, and returns them with their conversations.
func twoProfiles(t *testing.T, c *clock) (dir string, profiles, chats []string) {
	t.Helper()
	dir = t.TempDir()
	for i, name := range []string{"cũ", "mới"} {
		other := t.TempDir()
		s := open(t, other, c)
		chat, _ := ask(t, s, "", name)
		closeStore(t, s)
		from := profileDir(t, other)
		target := filepath.Join(dir, filepath.Base(from))
		if err := os.CopyFS(target, os.DirFS(from)); err != nil {
			t.Fatal(err)
		}
		used := c.now().Add(time.Duration(i) * time.Hour)
		if err := os.Chtimes(filepath.Join(target, "chats", chat+".jsonl"), used, used); err != nil {
			t.Fatal(err)
		}
		profiles, chats = append(profiles, target), append(chats, chat)
	}
	return dir, profiles, chats
}

func nothingShown(t *testing.T, dir string, c *clock) {
	t.Helper()
	s := open(t, dir, c)
	page, err := s.List(Query{})
	if err != nil || len(page.Rows) != 0 {
		t.Fatalf("shown to the next sign-in: %+v %v", page.Rows, err)
	}
	closeStore(t, s)
}

func TestSignOutLocksEveryUnlockedProfile(t *testing.T) {
	t.Run("both", func(t *testing.T) {
		c := newClock()
		dir, _, chats := twoProfiles(t, c)
		s := open(t, dir, c)
		read(t, s, chats[1])
		if err := s.LockProfile(); err != nil {
			t.Fatal(err)
		}
		closeStore(t, s)
		nothingShown(t, dir, c)
	})
	t.Run("one cannot be locked", func(t *testing.T) {
		c := newClock()
		dir, profiles, _ := twoProfiles(t, c)
		if err := os.Chmod(profiles[0], 0o500); err != nil {
			t.Fatal(err)
		}
		defer os.Chmod(profiles[0], 0o700)
		s := open(t, dir, c)
		for range 2 {
			if err := s.LockProfile(); err == nil || errors.Is(err, ErrLocked) {
				t.Fatalf("LockProfile = %v", err)
			}
		}
		if err := os.Chmod(profiles[0], 0o700); err != nil {
			t.Fatal(err)
		}
		if err := s.LockProfile(); err != nil {
			t.Fatal(err)
		}
		closeStore(t, s)
		nothingShown(t, dir, c)
	})
	t.Run("a damaged one is left as it is", func(t *testing.T) {
		c := newClock()
		dir, profiles, _ := twoProfiles(t, c)
		put(t, filepath.Join(profiles[0], "profile.json"), []byte("{"))
		s := open(t, dir, c)
		if err := s.LockProfile(); err != nil {
			t.Fatal(err)
		}
		if got := contents(t, filepath.Join(profiles[0], "profile.json")); string(got) != "{" {
			t.Fatalf("rewritten: %s", got)
		}
	})
}

// A profile.json that does not clearly say the profile is open is damaged.
func TestProfileThatDoesNotSayItIsOpenIsNotOpened(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	chat, _ := ask(t, s, "", "một")
	closeStore(t, s)
	info := filepath.Join(profileDir(t, dir), "profile.json")
	for _, bad := range []string{
		`{"format":1,"epoch":1}`,
		`{"format":1,"locked":null,"epoch":1}`,
		`{"format":1,"locked":"false","epoch":1}`,
		`{"format":1,"locked":false}`,
		`{"format":1,"locked":false,"epoch":null}`,
		`{"format":1,"locked":false,"epoch":0}`,
		`{"format":1,"locked":false,"epoch":-1}`,
		`{"format":1,"locked":false,"epoch":1.5}`,
		`{"format":1,"locked":false,"epoch":9223372036854775807}`,
	} {
		put(t, info, []byte(bad))
		if s, err := Open(dir, c.now); !errors.Is(err, ErrDamaged) {
			t.Errorf("%s: Open = %v", bad, err)
			if s != nil {
				s.Close()
			}
		}
	}
	put(t, info, []byte(`{"format":1,"locked":false,"epoch":1}`))
	read(t, open(t, dir, c), chat)
}
