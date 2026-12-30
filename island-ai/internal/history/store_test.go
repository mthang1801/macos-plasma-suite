package history

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"
	"unicode/utf8"
)

type clock struct {
	mu sync.Mutex
	at time.Time
}

func newClock() *clock {
	return &clock{at: time.Date(2026, 12, 23, 9, 30, 0, 123456789, time.UTC)}
}

func (c *clock) now() time.Time {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.at
}

func (c *clock) add(d time.Duration) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.at = c.at.Add(d)
}

func open(t testing.TB, dir string, c *clock) *Store {
	t.Helper()
	s, err := Open(dir, c.now)
	if err != nil {
		t.Fatalf("Open: %v", err)
	}
	t.Cleanup(func() { s.Close() })
	return s
}

func closeStore(t testing.TB, s *Store) {
	t.Helper()
	if err := s.Close(); err != nil {
		t.Fatalf("Close: %v", err)
	}
}

func ask(t testing.TB, s *Store, chat, text string) (string, int) {
	t.Helper()
	id, msg, err := s.BeginTurn(chat, "gemini-pro", "high", text, nil)
	if err != nil {
		t.Fatalf("BeginTurn: %v", err)
	}
	return id, msg
}

func reply(t testing.TB, s *Store, chat, text string) int {
	t.Helper()
	msg, err := s.EndTurn(chat, Message{Text: text, Millis: 8000, Status: "done"})
	if err != nil {
		t.Fatalf("EndTurn: %v", err)
	}
	return msg
}

func read(t testing.TB, s *Store, chat string) (Meta, []Message) {
	t.Helper()
	meta, msgs, err := s.Read(chat)
	if err != nil {
		t.Fatalf("Read: %v", err)
	}
	return meta, msgs
}

func texts(msgs []Message) []string {
	out := []string{}
	for _, m := range msgs {
		if m.Status == "interrupted" && m.Text == "" {
			out = append(out, "(interrupted)")
		} else {
			out = append(out, m.Text)
		}
	}
	return out
}

func wantTexts(t testing.TB, msgs []Message, want ...string) {
	t.Helper()
	if got := texts(msgs); !slices.Equal(got, want) {
		t.Fatalf("messages = %q, want %q", got, want)
	}
}

func uniqueIDs(t testing.TB, msgs []Message) {
	t.Helper()
	seen := map[int]bool{}
	for _, m := range msgs {
		if m.ID <= 0 || seen[m.ID] {
			t.Fatalf("message ID %d is zero or used twice in %+v", m.ID, msgs)
		}
		seen[m.ID] = true
	}
}

// profileDir returns the only profile folder.
func profileDir(t testing.TB, dir string) string {
	t.Helper()
	found, err := filepath.Glob(filepath.Join(dir, "*", "profile.json"))
	if err != nil || len(found) != 1 {
		t.Fatalf("profiles = %q, %v", found, err)
	}
	return filepath.Dir(found[0])
}

func chatPath(t testing.TB, dir, id string) string {
	t.Helper()
	found, err := filepath.Glob(filepath.Join(dir, "*", "chats", id+".jsonl"))
	if err != nil || len(found) != 1 {
		t.Fatalf("chat files = %q, %v", found, err)
	}
	return found[0]
}

func contents(t testing.TB, path string) []byte {
	t.Helper()
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	return data
}

func put(t testing.TB, path string, data []byte) {
	t.Helper()
	if err := os.WriteFile(path, data, 0o600); err != nil {
		t.Fatal(err)
	}
}

// lines splits a chat file and keeps the newlines.
func lines(data []byte) [][]byte {
	out := bytes.SplitAfter(data, []byte("\n"))
	if len(out[len(out)-1]) == 0 {
		out = out[:len(out)-1]
	}
	return out
}

func TestEditKeepsVersionOne(t *testing.T) {
	dir := t.TempDir()
	s := open(t, dir, newClock())
	chat, q := ask(t, s, "", "old")
	reply(t, s, chat, "answer")
	if _, _, err := s.BeginEdit(chat, "gemini-pro", "high", "new", nil, q); err != nil {
		t.Fatal(err)
	}
	path := chatPath(t, dir, chat)
	data := lines(contents(t, path))
	if len(data) != 4 {
		t.Fatalf("lines = %q", data)
	}
	// The installed reader ignores extra fields on a version 1 question.
	for i, line := range data {
		var old struct {
			V, Seq                    int
			Type, Text, Model, Effort string
			At                        time.Time
		}
		if err := json.Unmarshal(line, &old); err != nil || old.V != 1 || old.Seq != i+1 {
			t.Fatalf("line %d: %+v, %v", i, old, err)
		}
		if i == 3 && (old.Type != "user" || old.Text != "new" || old.At.IsZero() || old.Model != "gemini-pro" || old.Effort != "high") {
			t.Fatalf("old reader got %+v", old)
		}
		var fields map[string]json.RawMessage
		if err := json.Unmarshal(line, &fields); err != nil {
			t.Fatal(err)
		}
		if i == 3 {
			if len(fields) != 8 || string(fields["edits"]) != "2" {
				t.Errorf("edit = %s", line)
			}
		} else if fields["edits"] != nil {
			t.Errorf("unexpected edits in %s", line)
		}
	}
	if fi, err := os.Stat(path); err != nil || fi.Mode().Perm() != 0o600 {
		t.Fatalf("edited file = %v, %v", fi, err)
	}
}

func TestEditMarksTheOldMessage(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	chat, q := ask(t, s, "", "first\n📎 typed")
	reply(t, s, chat, "answer")
	ask(t, s, chat, "other")
	reply(t, s, chat, "kept")
	closeStore(t, s)
	s = open(t, dir, c)
	id, replacement, err := s.BeginEdit(chat, "m", "", " corrected ", nil, q)
	if err != nil || id != chat {
		t.Fatal(id, err)
	}
	reply(t, s, chat, "new answer")
	closeStore(t, s)
	meta, msgs := read(t, open(t, dir, c), chat)
	wantTexts(t, msgs, "first\n📎 typed", "answer", "other", "kept", " corrected ", "new answer")
	if meta.Damaged || msgs[0].ID != q || msgs[4].ID != replacement || !msgs[0].Edited ||
		slices.ContainsFunc(msgs[1:], func(m Message) bool { return m.Edited }) {
		t.Fatalf("%+v, %+v", meta, msgs)
	}
}

func TestStrayEditsIsIgnored(t *testing.T) {
	dir := t.TempDir()
	s := open(t, dir, newClock())
	chat, _ := ask(t, s, "", "old")
	reply(t, s, chat, "answer")
	path := chatPath(t, dir, chat)
	put(t, path, append(contents(t, path), []byte(`{"v":1,"seq":4,"type":"user","text":"answer target","edits":3}
{"v":1,"seq":6,"type":"user","text":"later","edits":8}
{"v":1,"seq":8,"type":"user","text":"self","edits":8}
{"v":1,"seq":10,"type":"user","text":"negative","edits":-2}
{"v":1,"seq":12,"type":"user","text":"missing","edits":99}
{"v":1,"seq":14,"type":"user","text":"valid","edits":2}
`)...))
	meta, msgs := read(t, s, chat)
	if meta.Damaged || len(msgs) != 14 {
		t.Fatalf("%+v, %+v", meta, msgs)
	}
	for _, m := range msgs {
		if m.Edited != (m.ID == 2) {
			t.Errorf("wrong mark on %+v", m)
		}
	}
}

func TestEditOfUnknownMessageIsRefused(t *testing.T) {
	dir := t.TempDir()
	s := open(t, dir, newClock())
	chat, q := ask(t, s, "", "kept")
	answer := reply(t, s, chat, "answer")
	other, _ := ask(t, s, "", "other")
	reply(t, s, other, "other answer")
	_, foreign := ask(t, s, other, "only there")
	path := chatPath(t, dir, chat)
	before, used := contents(t, path), onDisk(t, dir)
	for _, tc := range []struct {
		chat   string
		target int
	}{
		{"", 0}, {"", q}, {chat, 0}, {chat, -1}, {chat, 1}, {chat, answer},
		{chat, foreign}, {chat, 500}, {strings.Repeat("f", 32), q},
	} {
		id, msg, err := s.BeginEdit(tc.chat, "m", "", "refused", nil, tc.target)
		if !errors.Is(err, ErrInvalid) || id != "" || msg != 0 {
			t.Errorf("edit %+v = %q, %d, %v", tc, id, msg, err)
		}
	}
	if !bytes.Equal(before, contents(t, path)) || used != onDisk(t, dir) || s.running[chat] {
		t.Fatal("a refused edit changed history")
	}
	if err := s.LockProfile(); err != nil {
		t.Fatal(err)
	}
	for _, target := range []int{0, q} {
		if err := second(s.BeginEdit(chat, "m", "", "locked", nil, target)); !errors.Is(err, ErrLocked) {
			t.Errorf("locked edit = %v", err)
		}
	}
}

func TestEditOfAnswerAfterReopen(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	chat, _ := ask(t, s, "", "question")
	answer := reply(t, s, chat, "answer")
	closeStore(t, s)

	s = open(t, dir, c)
	path := chatPath(t, dir, chat)
	before := contents(t, path)
	if err := second(s.BeginEdit(chat, "m", "", "refused", nil, answer)); !errors.Is(err, ErrInvalid) {
		t.Errorf("edit of answer = %v", err)
	}
	if !bytes.Equal(before, contents(t, path)) || s.running[chat] {
		t.Fatal("a refused edit changed history")
	}
}

func TestEditTwice(t *testing.T) {
	s := open(t, t.TempDir(), newClock())
	chat, _ := ask(t, s, "", "first")
	reply(t, s, chat, "one")
	_, q := ask(t, s, chat, "second")
	reply(t, s, chat, "two")
	for _, text := range []string{"third", "fourth"} {
		_, next, err := s.BeginEdit(chat, "m", "", text, nil, q)
		if err != nil {
			t.Fatalf("edit of %d: %v", q, err)
		}
		reply(t, s, chat, "ok")
		q = next
	}
	_, msgs := read(t, s, chat)
	wantTexts(t, msgs, "first", "one", "second", "two", "third", "ok", "fourth", "ok")
	for i, m := range msgs {
		if m.Edited != (i == 2 || i == 4) {
			t.Errorf("wrong mark on %+v", m)
		}
	}
}

func TestEditChecksTheFileBeforeRepair(t *testing.T) {
	dir := t.TempDir()
	s := open(t, dir, newClock())
	chat, q := ask(t, s, "", "first")
	reply(t, s, chat, "answer")
	path := chatPath(t, dir, chat)
	before := contents(t, path)
	_, lost := ask(t, s, chat, "lost")
	torn := append(before, []byte(`{"v":1,"seq":4,"type":"user"`)...)
	put(t, path, torn)
	if err := second(s.BeginEdit(chat, "m", "", "missing", nil, lost)); !errors.Is(err, ErrInvalid) {
		t.Fatalf("edit of lost line = %v", err)
	}
	if !bytes.Equal(contents(t, path), torn) {
		t.Fatal("invalid edit changed a torn file")
	}
	if err := second(s.BeginEdit(chat, "m", "", "valid", nil, q)); err != nil {
		t.Fatal(err)
	}
	meta, msgs := read(t, s, chat)
	wantTexts(t, msgs, "first", "answer", "valid", "(interrupted)")
	if meta.Damaged || !msgs[0].Edited {
		t.Fatalf("%+v, %+v", meta, msgs)
	}
	broken := append(contents(t, path), []byte("broken\n")...)
	put(t, path, broken)
	if err := second(s.BeginEdit(chat, "m", "", "rejected", nil, q)); !errors.Is(err, ErrDamaged) || !bytes.Equal(contents(t, path), broken) {
		t.Fatalf("edit of damaged file = %v", err)
	}
}

func TestConversationSurvivesReopen(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	items := []Item{{Name: "ảnh chụp.png", Kind: "image"}, {Name: "a.pdf", Kind: "pdf"}}
	asked := c.now()
	chat, q, err := s.BeginTurn("", "gemini-flash", "low", "Lịch đi Đà Lạt 🌲\ncuối tuần <b>&</b>", items)
	if err != nil {
		t.Fatal(err)
	}
	c.add(8 * time.Second)
	ended := c.now()
	a, err := s.EndTurn(chat, Message{Text: "Ngày 1:\n```go\nfmt.Println(\"x\")\n```", Millis: 8123, Status: "stopped"})
	if err != nil {
		t.Fatal(err)
	}
	if !validID(chat) || q <= 0 || a <= q {
		t.Fatalf("chat %q, question %d, answer %d", chat, q, a)
	}
	if err := s.SetSession(chat, Session{Worker: "worker-1", ACP: "acp-1"}); err != nil {
		t.Fatal(err)
	}
	if err := s.Rate(chat, a, "up"); err != nil {
		t.Fatal(err)
	}
	check := func(s *Store) {
		t.Helper()
		meta, msgs := read(t, s, chat)
		want := Meta{ID: chat, Title: "Lịch đi Đà Lạt 🌲", Model: "gemini-flash", Effort: "low", Updated: ended}
		if meta != want {
			t.Fatalf("meta = %+v, want %+v", meta, want)
		}
		if len(msgs) != 2 {
			t.Fatalf("messages = %+v", msgs)
		}
		u, m := msgs[0], msgs[1]
		if u.ID != q || u.Role != "user" || u.Text != "Lịch đi Đà Lạt 🌲\ncuối tuần <b>&</b>" || !slices.Equal(u.Items, items) || !u.At.Equal(asked) || u.At.Location() != time.UTC || u.Status != "" {
			t.Fatalf("question = %+v", u)
		}
		if m.ID != a || m.Role != "assistant" || m.Text != "Ngày 1:\n```go\nfmt.Println(\"x\")\n```" || !m.At.Equal(ended) || m.Millis != 8123 || m.Status != "stopped" || m.Rating != "up" {
			t.Fatalf("answer = %+v", m)
		}
		session, err := s.Session(chat)
		if err != nil || session != (Session{Worker: "worker-1", ACP: "acp-1"}) {
			t.Fatalf("session = %+v, %v", session, err)
		}
	}
	check(s)
	closeStore(t, s)
	check(open(t, dir, c))
}

func TestFilesArePrivate(t *testing.T) {
	old := syscall.Umask(0)
	defer syscall.Umask(old)
	dir, c := filepath.Join(t.TempDir(), "island-ai", "history"), newClock()
	s := open(t, dir, c)
	chat, _ := ask(t, s, "", "xin chào")
	reply(t, s, chat, "chào bạn")
	closeStore(t, s)
	files := 0
	err := filepath.WalkDir(filepath.Dir(dir), func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		info, err := d.Info()
		if err != nil {
			return err
		}
		want := os.FileMode(0o600)
		if d.IsDir() {
			want = 0o700
		} else {
			files++
		}
		if info.Mode().Perm() != want {
			t.Errorf("%s has mode %v, want %v", path, info.Mode().Perm(), want)
		}
		return nil
	})
	if err != nil || files != 4 { // profile.json, lock, index.json and the chat
		t.Fatalf("files = %d, %v", files, err)
	}

	profile := profileDir(t, dir)
	for _, target := range []string{
		dir,
		profile,
		filepath.Join(profile, "chats"),
		filepath.Join(profile, "index.json"),
		filepath.Join(profile, "profile.json"),
		filepath.Join(profile, "lock"),
	} {
		for _, kind := range []string{"symlink", "FIFO"} {
			moved := filepath.Join(t.TempDir(), "moved")
			if err := os.Rename(target, moved); err != nil {
				t.Fatal(err)
			}
			var err error
			switch {
			case kind == "symlink":
				err = os.Symlink(moved, target)
			case target == profile:
				err = os.Rename(moved, target) // a FIFO there is another profile entry
				if err == nil {
					err = syscall.Mkfifo(filepath.Join(dir, strings.Repeat("0", 32)), 0o600)
				}
			default:
				err = syscall.Mkfifo(target, 0o600)
			}
			if err != nil {
				t.Fatal(err)
			}
			if s, err := Open(dir, c.now); !errors.Is(err, ErrUnsafe) {
				t.Errorf("Open with a %s at %s = %v, %v", kind, filepath.Base(target), s, err)
				if s != nil {
					s.Close()
				}
			}
			if kind == "FIFO" && target == profile {
				if err := os.Remove(filepath.Join(dir, strings.Repeat("0", 32))); err != nil {
					t.Fatal(err)
				}
				continue
			}
			if err := os.Remove(target); err != nil {
				t.Fatal(err)
			}
			if err := os.Rename(moved, target); err != nil {
				t.Fatal(err)
			}
		}
	}

	// One bad chat costs that chat only, and its target is never touched.
	s = open(t, dir, c)
	other, _ := ask(t, s, "", "khác")
	closeStore(t, s)
	path := chatPath(t, dir, chat)
	elsewhere := filepath.Join(t.TempDir(), "elsewhere")
	if err := os.Rename(path, elsewhere); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(elsewhere, path); err != nil {
		t.Fatal(err)
	}
	before := contents(t, elsewhere)
	s = open(t, dir, c)
	if _, _, err := s.Read(chat); !errors.Is(err, ErrUnsafe) {
		t.Errorf("Read of a symlinked chat = %v", err)
	}
	if _, _, err := s.BeginTurn(chat, "m", "e", "x", nil); !errors.Is(err, ErrUnsafe) {
		t.Errorf("BeginTurn on a symlinked chat = %v", err)
	}
	if err := s.Rename(chat, "x"); !errors.Is(err, ErrUnsafe) {
		t.Errorf("Rename of a symlinked chat = %v", err)
	}
	read(t, s, other)
	if !bytes.Equal(before, contents(t, elsewhere)) {
		t.Error("the target of the link changed")
	}

	// A FIFO that appears under an open store must be refused without blocking.
	path = chatPath(t, dir, other)
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	if err := syscall.Mkfifo(path, 0o600); err != nil {
		t.Fatal(err)
	}
	if _, _, err := s.Read(other); !errors.Is(err, ErrUnsafe) {
		t.Errorf("Read of a FIFO = %v", err)
	}
	if _, _, err := s.BeginTurn(other, "m", "e", "x", nil); !errors.Is(err, ErrUnsafe) {
		t.Errorf("BeginTurn on a FIFO = %v", err)
	}
	// And one that is there at Open.
	closeStore(t, s)
	s = open(t, dir, c)
	if _, _, err := s.Read(other); !errors.Is(err, ErrUnsafe) {
		t.Errorf("Read of a FIFO found at Open = %v", err)
	}
}

func TestTornLastLineIsCut(t *testing.T) {
	for _, last := range []string{"answer", "question"} {
		t.Run(last, func(t *testing.T) {
			dir, c := t.TempDir(), newClock()
			s := open(t, dir, c)
			chat, _ := ask(t, s, "", "một")
			reply(t, s, chat, "hai")
			_, q := ask(t, s, chat, "ba")
			cutID := q
			if last == "answer" {
				cutID = reply(t, s, chat, "bốn Đà Lạt 🌲 e\u0302\u0301")
			} else {
				reply(t, s, chat, "bốn")
				_, cutID = ask(t, s, chat, "năm Đà Lạt 🌲 e\u0302\u0301")
			}
			closeStore(t, s)
			path := chatPath(t, dir, chat)
			full := contents(t, path)
			all := lines(full)
			start := len(full) - len(all[len(all)-1])
			want := []string{"một", "hai", "ba", "(interrupted)"}
			if last == "question" {
				want = []string{"một", "hai", "ba", "bốn"}
			}
			// len(full)-1 is the case of a line that lacks only its newline.
			for n := start; n < len(full); n++ {
				put(t, path, full[:n])
				s := open(t, dir, c)
				meta, msgs := read(t, s, chat)
				if meta.Damaged {
					t.Fatalf("cut at %d: damaged", n-start)
				}
				wantTexts(t, msgs, want...)
				uniqueIDs(t, msgs)
				_, q := ask(t, s, chat, "tiếp")
				// An answer's number stays reserved by its question. A torn
				// question never returned one.
				if last == "answer" && q <= cutID {
					t.Fatalf("cut at %d: ID %d used again after %d", n-start, q, cutID)
				}
				a := reply(t, s, chat, "xong")
				closeStore(t, s)
				s = open(t, dir, c)
				meta, msgs = read(t, s, chat)
				if meta.Damaged {
					t.Fatalf("cut at %d: damaged after the next append", n-start)
				}
				wantTexts(t, msgs, append(slices.Clone(want), "tiếp", "xong")...)
				uniqueIDs(t, msgs)
				onlyDesignTypes(t, path)
				if msgs[len(msgs)-2].ID != q || msgs[len(msgs)-1].ID != a {
					t.Fatalf("cut at %d: IDs changed: %+v", n-start, msgs)
				}
				closeStore(t, s)
			}
		})
	}

	// The same without reopening in between: the append itself finds the torn line.
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	chat, _ := ask(t, s, "", "một")
	reply(t, s, chat, "hai")
	path := chatPath(t, dir, chat)
	full := contents(t, path)
	put(t, path, append(slices.Clone(full), `{"v":1,"seq":9,"at":`...))
	wantMsgs := []string{"một", "hai"}
	_, msgs := read(t, s, chat)
	wantTexts(t, msgs, wantMsgs...)
	ask(t, s, chat, "ba")
	meta, msgs := read(t, s, chat)
	if meta.Damaged {
		t.Fatal("damaged")
	}
	wantTexts(t, msgs, "một", "hai", "ba", "(interrupted)")
}

func onlyDesignTypes(t *testing.T, path string) {
	t.Helper()
	for _, l := range lines(contents(t, path)) {
		var head struct{ Type string }
		if err := json.Unmarshal(l, &head); err != nil {
			t.Fatal(err)
		}
		if !slices.Contains([]string{"chat", "title", "pin", "archive", "session", "user", "answer", "rate"}, head.Type) {
			t.Fatalf("line of type %q", head.Type)
		}
	}
}

func TestDamagedMiddleLineAffectsOneChat(t *testing.T) {
	for name, bad := range map[string]string{
		"garbage":    "not json\n",
		"empty":      "\n",
		"nulls":      "\x00\x00\x00\n",
		"null":       "null\n",
		"newer":      `{"v":2,"seq":3,"at":"2026-12-23T00:00:00Z","type":"user"}` + "\n",
		"no seq":     `{"v":1,"at":"2026-12-23T00:00:00Z","type":"user"}` + "\n",
		"bad field":  `{"v":1,"seq":3,"at":"2026-12-23T00:00:00Z","type":"user","text":5}` + "\n",
		"over limit": `{"v":1,"seq":3,"at":"2026-12-23T00:00:00Z","type":"x","text":"` + strings.Repeat("a", maxLine) + `"}` + "\n",
	} {
		t.Run(name, func(t *testing.T) {
			dir, c := t.TempDir(), newClock()
			s := open(t, dir, c)
			chat, _ := ask(t, s, "", "một")
			reply(t, s, chat, "hai")
			_, q := ask(t, s, chat, "ba")
			other, _ := ask(t, s, "", "khác")
			closeStore(t, s)
			path := chatPath(t, dir, chat)
			all := lines(contents(t, path))
			damaged := slices.Concat(bytes.Join(all[:3], nil), []byte(bad), bytes.Join(all[3:], nil), []byte("torn"))
			put(t, path, damaged)
			s = open(t, dir, c)
			meta, msgs := read(t, s, chat)
			if !meta.Damaged || meta.Title != "một" {
				t.Fatalf("meta = %+v", meta)
			}
			wantTexts(t, msgs, "một", "hai", "ba", "(interrupted)")
			for what, err := range map[string]error{
				"BeginTurn":   second(s.BeginTurn(chat, "m", "e", "x", nil)),
				"EndTurn":     only(s.EndTurn(chat, Message{Text: "x", Status: "done"})),
				"Rename":      s.Rename(chat, "x"),
				"SetPinned":   s.SetPinned(chat, true),
				"SetArchived": s.SetArchived([]string{chat}, true),
				"SetSession":  s.SetSession(chat, Session{Worker: "w"}),
				"Rate":        s.Rate(chat, q+1, "up"),
			} {
				if !errors.Is(err, ErrDamaged) {
					t.Errorf("%s = %v, want ErrDamaged", what, err)
				}
			}
			if !bytes.Equal(damaged, contents(t, path)) {
				t.Error("a damaged chat was rewritten")
			}
			if meta, _ := read(t, s, other); meta.Damaged {
				t.Error("the other chat is damaged too")
			}
			ask(t, s, other, "vẫn được")
			if err := s.Delete([]string{chat}); err != nil {
				t.Fatal(err)
			}
		})
	}
}

func second(_ string, _ int, err error) error { return err }

func only(_ int, err error) error { return err }

func TestUnknownTypeIsSkipped(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	chat, _ := ask(t, s, "", "một")
	closeStore(t, s)
	path := chatPath(t, dir, chat)
	// A later version may give a known field name another shape.
	later := []byte(`{"v":1,"seq":40,"at":"2027-01-01T00:00:00Z","type":"reaction","text":{"a":1},"items":7}` + "\n")
	put(t, path, append(contents(t, path), later...))
	s = open(t, dir, c)
	meta, msgs := read(t, s, chat)
	if meta.Damaged {
		t.Fatal("damaged")
	}
	wantTexts(t, msgs, "một", "(interrupted)")
	a := reply(t, s, chat, "hai")
	_, q := ask(t, s, chat, "ba")
	if q <= 40 || a >= 40 {
		t.Fatalf("answer %d, next question %d", a, q)
	}
	if err := s.Rename(chat, "tên mới"); err != nil {
		t.Fatal(err)
	}
	closeStore(t, s)
	if !bytes.Contains(contents(t, path), later) {
		t.Fatal("the unknown line was not kept as it was")
	}
}

func TestQuestionWithoutAnswerIsInterrupted(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	chat, q1 := ask(t, s, "", "một")
	_, msgs := read(t, s, chat)
	wantTexts(t, msgs, "một", "(interrupted)")
	if m := msgs[1]; m.Role != "assistant" || m.Status != "interrupted" || m.ID <= q1 {
		t.Fatalf("interrupted answer = %+v", m)
	}
	lost := msgs[1].ID
	if err := s.Rate(chat, lost, "up"); !errors.Is(err, ErrInvalid) && !errors.Is(err, ErrNotFound) {
		t.Fatalf("Rate of a missing answer = %v", err)
	}
	// The next question leaves the old one readable.
	closeStore(t, s)
	s = open(t, dir, c)
	_, q2 := ask(t, s, chat, "hai")
	a2 := reply(t, s, chat, "ba")
	_, msgs = read(t, s, chat)
	wantTexts(t, msgs, "một", "(interrupted)", "hai", "ba")
	uniqueIDs(t, msgs)
	if msgs[1].ID != lost || msgs[2].ID != q2 || msgs[3].ID != a2 {
		t.Fatalf("IDs = %+v", msgs)
	}
}

func TestEndTurnNeedsAnOpenQuestion(t *testing.T) {
	s := open(t, t.TempDir(), newClock())
	chat, _ := ask(t, s, "", "một")
	reply(t, s, chat, "hai")
	if _, err := s.EndTurn(chat, Message{Text: "x", Status: "done"}); !errors.Is(err, ErrInvalid) {
		t.Fatalf("second EndTurn = %v", err)
	}
	if _, err := s.EndTurn(strings.Repeat("0", 32), Message{Status: "done"}); !errors.Is(err, ErrNotFound) {
		t.Fatalf("EndTurn of a missing chat = %v", err)
	}
}

func TestInvalidInputWritesNothing(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	chat, q := ask(t, s, "", "một")
	path := chatPath(t, dir, chat)
	before := contents(t, path)
	long := strings.Repeat("a", maxText+1)
	begin := func(chat, model, text string, items []Item) error {
		return second(s.BeginTurn(chat, model, "high", text, items))
	}
	end := func(m Message) error { return only(s.EndTurn(chat, m)) }
	for what, err := range map[string]error{
		"empty question":  begin(chat, "m", "", nil),
		"long question":   begin(chat, "m", long, nil),
		"long new chat":   begin("", "m", long, nil),
		"long model":      begin(chat, long, "x", nil),
		"bad kind":        begin(chat, "m", "x", []Item{{Name: "a", Kind: "video"}}),
		"long name":       begin(chat, "m", "x", []Item{{Name: long, Kind: "text"}}),
		"too many items":  begin(chat, "m", "x", slices.Repeat([]Item{{Name: "a", Kind: "text"}}, maxItems+1)),
		"path as chat":    begin("../../x", "m", "x", nil),
		"long answer":     end(Message{Text: long, Status: "done"}),
		"bad status":      end(Message{Status: "ok"}),
		"no status":       end(Message{}),
		"negative millis": end(Message{Status: "done", Millis: -1}),
		"bad year":        end(Message{Status: "done", At: time.Date(20000, 1, 1, 0, 0, 0, 0, time.UTC)}),
		"bad rating":      s.Rate(chat, q, "meh"),
		"rating question": s.Rate(chat, q, "up"),
		"long session":    s.SetSession(chat, Session{ACP: long}),
	} {
		if !errors.Is(err, ErrInvalid) {
			t.Errorf("%s = %v, want ErrInvalid", what, err)
		}
	}
	for _, id := range []string{"", "x", "../" + chat, strings.ToUpper(chat), chat + "0"} {
		if _, _, err := s.Read(id); !errors.Is(err, ErrInvalid) {
			t.Errorf("Read(%q) = %v", id, err)
		}
		if err := s.Delete([]string{id}); !errors.Is(err, ErrInvalid) {
			t.Errorf("Delete(%q) = %v", id, err)
		}
	}
	if err := s.Rate(chat, 99, "up"); !errors.Is(err, ErrNotFound) {
		t.Errorf("Rate of no message = %v", err)
	}
	if !bytes.Equal(before, contents(t, path)) {
		t.Fatal("a refused call wrote to the chat")
	}
	if found, _ := filepath.Glob(filepath.Join(dir, "*", "chats", "*")); len(found) != 1 {
		t.Fatalf("chat folder = %q", found)
	}
	for _, bad := range []string{"", "relative"} {
		if _, err := Open(bad, c.now); !errors.Is(err, ErrInvalid) {
			t.Errorf("Open(%q) = %v", bad, err)
		}
	}
}

func TestLongestAnswerFitsOneLine(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	// Control characters grow six times in JSON.
	worst := strings.Repeat("\x01", maxText)
	chat, _ := ask(t, s, "", worst)
	reply(t, s, chat, worst)
	for _, l := range lines(contents(t, chatPath(t, dir, chat))) {
		if len(l) > maxLine {
			t.Fatalf("line of %d bytes", len(l))
		}
	}
	closeStore(t, s)
	meta, msgs := read(t, open(t, dir, c), chat)
	if meta.Damaged {
		t.Fatal("damaged")
	}
	wantTexts(t, msgs, worst, worst)
}

func TestInvalidUTF8IsReplaced(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	chat, _, err := s.BeginTurn("", "m", "e", "a\xffb\xe1\xbb", []Item{{Name: "n\xfe.txt", Kind: "text"}})
	if err != nil {
		t.Fatal(err)
	}
	reply(t, s, chat, "c\x80d\n\u2028e")
	closeStore(t, s)
	if !utf8.Valid(contents(t, chatPath(t, dir, chat))) {
		t.Fatal("the file is not UTF-8")
	}
	meta, msgs := read(t, open(t, dir, c), chat)
	if meta.Damaged || len(msgs) != 2 {
		t.Fatalf("meta = %+v, messages = %+v", meta, msgs)
	}
	if got := msgs[0].Text; got != "a\ufffdb\ufffd\ufffd" {
		t.Errorf("question = %q", got)
	}
	if got := msgs[0].Items[0].Name; got != "n\ufffd.txt" {
		t.Errorf("item = %q", got)
	}
	if got := msgs[1].Text; got != "c\ufffdd\n\u2028e" {
		t.Errorf("answer = %q", got)
	}
}

func TestSecondWriterIsRefused(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	if other, err := Open(dir, c.now); !errors.Is(err, ErrBusy) {
		t.Fatalf("second Open = %v, %v", other, err)
	}
	closeStore(t, s)
	open(t, dir, c)
}

func TestSimultaneousFirstOpensMakeOneProfile(t *testing.T) {
	dir, c := filepath.Join(t.TempDir(), "history"), newClock()
	var wg sync.WaitGroup
	stores := make([]*Store, 8)
	errs := make([]error, len(stores))
	for i := range stores {
		wg.Go(func() { stores[i], errs[i] = Open(dir, c.now) })
	}
	wg.Wait()
	opened := 0
	for i, s := range stores {
		if errs[i] == nil {
			opened++
			closeStore(t, s)
		} else if !errors.Is(errs[i], ErrBusy) {
			t.Errorf("Open = %v", errs[i])
		}
	}
	profileDir(t, dir)
	if opened != 1 {
		t.Fatalf("%d stores opened", opened)
	}
}

// filler adds a sparse file that takes room without holding a conversation.
func filler(t *testing.T, dir string, size int64) string {
	t.Helper()
	id := strings.Repeat("f", 32)
	path := filepath.Join(profileDir(t, dir), "chats", id+".jsonl")
	put(t, path, nil)
	if err := os.Truncate(path, size); err != nil {
		t.Fatal(err)
	}
	return id
}

func TestFullStoreRefusesBeforeWriting(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	chat, _ := ask(t, s, "", "một")
	closeStore(t, s)
	path := chatPath(t, dir, chat)
	used := int64(len(contents(t, path)))

	big := filler(t, dir, Limit-used-10)
	s = open(t, dir, c)
	before := contents(t, path)
	if _, _, err := s.BeginTurn(chat, "m", "e", "hai", nil); !errors.Is(err, ErrFull) {
		t.Fatalf("BeginTurn = %v", err)
	}
	if _, _, err := s.BeginTurn("", "m", "e", "hai", nil); !errors.Is(err, ErrFull) {
		t.Fatalf("BeginTurn of a new chat = %v", err)
	}
	if !bytes.Equal(before, contents(t, path)) {
		t.Fatal("the chat changed")
	}
	if found, _ := filepath.Glob(filepath.Join(dir, "*", "chats", "*")); len(found) != 2 {
		t.Fatalf("chat folder = %q", found)
	}
	reply(t, s, chat, strings.Repeat("\x01", maxText))
	// Deleting frees the room at once.
	if err := s.Delete([]string{big}); err != nil {
		t.Fatal(err)
	}
	ask(t, s, chat, "hai")
	closeStore(t, s)

	// Exactly enough room is enough.
	used = int64(len(contents(t, path)))
	filler(t, dir, Limit-used-1000)
	s = open(t, dir, c)
	ask(t, s, chat, "ba")
}

func TestLockedProfileStartsClean(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	chat, _ := ask(t, s, "", "bí mật")
	oldPath := chatPath(t, dir, chat)
	oldData := contents(t, oldPath)
	if err := s.LockProfile(); err != nil {
		t.Fatal(err)
	}
	_, _, readErr := s.Read(chat)
	for what, err := range map[string]error{
		"BeginTurn":   second(s.BeginTurn("", "m", "e", "x", nil)),
		"EndTurn":     only(s.EndTurn(chat, Message{Status: "done"})),
		"SetSession":  s.SetSession(chat, Session{}),
		"Session":     func() error { _, err := s.Session(chat); return err }(),
		"Read":        readErr,
		"Rename":      s.Rename(chat, "x"),
		"SetPinned":   s.SetPinned(chat, true),
		"SetArchived": s.SetArchived([]string{chat}, true),
		"Delete":      s.Delete([]string{chat}),
		"DeleteAll":   s.DeleteAll(),
		"Rate":        s.Rate(chat, 2, "up"),
		"LockProfile": s.LockProfile(),
	} {
		if !errors.Is(err, ErrLocked) {
			t.Errorf("%s = %v, want ErrLocked", what, err)
		}
	}
	closeStore(t, s)

	s = open(t, dir, c)
	if _, _, err := s.Read(chat); !errors.Is(err, ErrNotFound) {
		t.Fatalf("Read of the old chat = %v", err)
	}
	if !bytes.Equal(oldData, contents(t, oldPath)) {
		t.Fatal("the old chat changed")
	}
	fresh, _ := ask(t, s, "", "mới")
	if filepath.Dir(chatPath(t, dir, fresh)) == filepath.Dir(oldPath) {
		t.Fatal("the new chat is in the locked profile")
	}
	closeStore(t, s)
	s = open(t, dir, c)
	read(t, s, fresh)
}

func TestLockProfileStopsConcurrentAppends(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	var chats []string
	for range 4 {
		chat, _ := ask(t, s, "", "một")
		chats = append(chats, chat)
	}
	var wg sync.WaitGroup
	started := make(chan struct{}, len(chats))
	for _, chat := range chats {
		wg.Go(func() {
			for i := 0; ; i++ {
				_, _, err := s.BeginTurn(chat, "m", "e", "nữa", nil)
				if i == 0 {
					started <- struct{}{}
				}
				if err != nil {
					if !errors.Is(err, ErrLocked) {
						t.Error(err)
					}
					return
				}
				if _, err := s.EndTurn(chat, Message{Status: "done"}); err != nil && !errors.Is(err, ErrLocked) {
					t.Error(err)
					return
				}
				s.Read(chat)
			}
		})
	}
	for range chats {
		<-started
	}
	if err := s.LockProfile(); err != nil {
		t.Fatal(err)
	}
	sizes := func() (out []int) {
		for _, chat := range chats {
			out = append(out, len(contents(t, chatPath(t, dir, chat))))
		}
		return out
	}
	after := sizes()
	wg.Wait()
	if got := sizes(); !slices.Equal(got, after) {
		t.Fatalf("sizes changed after LockProfile: %v, then %v", after, got)
	}
}

func TestLockSurvivesAFailedWrite(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	chat, _ := ask(t, s, "", "một")
	real := s.io.sync
	s.io.sync = func(*os.File) error { return syscall.EIO }
	if err := s.LockProfile(); !errors.Is(err, syscall.EIO) {
		t.Fatalf("LockProfile = %v", err)
	}
	// It stays shut in memory, and can be tried again.
	if _, _, err := s.Read(chat); !errors.Is(err, ErrLocked) {
		t.Fatalf("Read = %v", err)
	}
	s.io.sync = real
	if err := s.LockProfile(); err != nil {
		t.Fatal(err)
	}
	closeStore(t, s)
	if _, _, err := open(t, dir, c).Read(chat); !errors.Is(err, ErrNotFound) {
		t.Fatalf("Read after reopening = %v", err)
	}
}

func TestMostRecentlyUsedProfileWins(t *testing.T) {
	c := newClock()
	var profiles, chats []string
	for _, name := range []string{"cũ", "mới"} {
		other := t.TempDir()
		s := open(t, other, c)
		chat, _ := ask(t, s, "", name)
		closeStore(t, s)
		profiles = append(profiles, profileDir(t, other))
		chats = append(chats, chat)
	}
	for _, newest := range []int{1, 0} {
		dir := t.TempDir()
		for i, p := range profiles {
			target := filepath.Join(dir, filepath.Base(p))
			if err := os.CopyFS(target, os.DirFS(p)); err != nil {
				t.Fatal(err)
			}
			used := c.now()
			if i == newest {
				used = used.Add(time.Hour)
			}
			if err := os.Chtimes(filepath.Join(target, "chats", chats[i]+".jsonl"), used, used); err != nil {
				t.Fatal(err)
			}
		}
		// An empty profile made later must not hide conversations.
		empty := filepath.Join(dir, strings.Repeat("e", 32))
		if err := os.MkdirAll(filepath.Join(empty, "chats"), 0o700); err != nil {
			t.Fatal(err)
		}
		put(t, filepath.Join(empty, "profile.json"), []byte(`{"format":1,"locked":false,"epoch":9}`))
		s := open(t, dir, c)
		read(t, s, chats[newest])
		if _, _, err := s.Read(chats[1-newest]); !errors.Is(err, ErrNotFound) {
			t.Fatalf("the other profile is visible: %v", err)
		}
		closeStore(t, s)
		for i, p := range profiles {
			if _, err := os.Stat(filepath.Join(dir, filepath.Base(p), "chats", chats[i]+".jsonl")); err != nil {
				t.Fatal(err)
			}
		}
	}
}

func TestDamagedProfileIsNotReplaced(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	ask(t, s, "", "một")
	closeStore(t, s)
	info := filepath.Join(profileDir(t, dir), "profile.json")
	good := contents(t, info)
	for _, bad := range []string{"", "{", `{"format":2,"locked":false}`, strings.Repeat(" ", 1<<20)} {
		put(t, info, []byte(bad))
		if s, err := Open(dir, c.now); !errors.Is(err, ErrDamaged) {
			t.Fatalf("Open = %v, %v", s, err)
		}
	}
	if found, _ := filepath.Glob(filepath.Join(dir, "*")); len(found) != 1 {
		t.Fatalf("history folder = %q", found)
	}
	put(t, info, good)
	open(t, dir, c)
}

func TestDiskErrorLeavesNoHalfLine(t *testing.T) {
	half := func(err error) func(*os.File, []byte) (int, error) {
		return func(f *os.File, p []byte) (int, error) {
			n, _ := f.Write(p[:len(p)/2])
			return n, err
		}
	}
	for name, fault := range map[string]struct {
		set  func(*Store)
		want error
	}{
		"no space":    {func(s *Store) { s.io.write = half(syscall.ENOSPC) }, syscall.ENOSPC},
		"short write": {func(s *Store) { s.io.write = half(nil) }, io.ErrShortWrite},
		"fsync":       {func(s *Store) { s.io.sync = func(*os.File) error { return syscall.EIO } }, syscall.EIO},
	} {
		t.Run(name, func(t *testing.T) {
			dir, c := t.TempDir(), newClock()
			s := open(t, dir, c)
			chat, _ := ask(t, s, "", "một")
			reply(t, s, chat, "hai")
			path := chatPath(t, dir, chat)
			before := contents(t, path)
			real := s.io
			fault.set(s)
			_, _, err := s.BeginTurn(chat, "m", "e", "không được gửi", nil)
			if !errors.Is(err, fault.want) {
				t.Fatalf("BeginTurn = %v", err)
			}
			if strings.Contains(err.Error(), chat) || strings.Contains(err.Error(), dir) {
				t.Errorf("the error names the chat or its path: %v", err)
			}
			if !bytes.Equal(before, contents(t, path)) {
				t.Fatal("the file was not restored")
			}
			// A new chat that cannot be written leaves nothing behind.
			if _, _, err := s.BeginTurn("", "m", "e", "không được gửi", nil); !errors.Is(err, fault.want) {
				t.Fatalf("BeginTurn of a new chat = %v", err)
			}
			if found, _ := filepath.Glob(filepath.Join(dir, "*", "chats", "*")); len(found) != 1 {
				t.Fatalf("chat folder = %q", found)
			}
			if found, _ := filepath.Glob(filepath.Join(dir, "*", "chats", ".*")); len(found) != 0 {
				t.Fatalf("temporary files = %q", found)
			}
			s.io = real
			ask(t, s, chat, "ba")
			meta, msgs := read(t, s, chat)
			if meta.Damaged {
				t.Fatal("damaged")
			}
			wantTexts(t, msgs, "một", "hai", "ba", "(interrupted)")
		})
	}
}

func TestFailedRestoreMarksTheChatDamaged(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	chat, _ := ask(t, s, "", "một")
	reply(t, s, chat, "hai")
	other, _ := ask(t, s, "", "khác")
	real := s.io
	s.io.write = func(f *os.File, p []byte) (int, error) {
		n, _ := f.Write(p[:len(p)/2])
		return n, syscall.ENOSPC
	}
	s.io.truncate = func(*os.File, int64) error { return syscall.EIO }
	if _, _, err := s.BeginTurn(chat, "m", "e", "ba", nil); !errors.Is(err, syscall.ENOSPC) {
		t.Fatalf("BeginTurn = %v", err)
	}
	s.io = real
	if _, _, err := s.BeginTurn(chat, "m", "e", "ba", nil); !errors.Is(err, ErrDamaged) {
		t.Fatalf("BeginTurn after a failed restore = %v", err)
	}
	meta, msgs := read(t, s, chat)
	if !meta.Damaged {
		t.Fatal("not marked as damaged")
	}
	wantTexts(t, msgs, "một", "hai")
	ask(t, s, other, "được")
	closeStore(t, s)
	// The torn line is cut at the next start.
	s = open(t, dir, c)
	ask(t, s, chat, "ba")
	meta, msgs = read(t, s, chat)
	if meta.Damaged {
		t.Fatal("still damaged")
	}
	wantTexts(t, msgs, "một", "hai", "ba", "(interrupted)")
}

func TestDeletedChatLeavesNoText(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	chat, _ := ask(t, s, "", "tiêu đề BÍMẬT")
	reply(t, s, chat, "trả lời KÍN")
	if err := s.Rename(chat, "tên RIÊNG"); err != nil {
		t.Fatal(err)
	}
	keep, _ := ask(t, s, "", "giữ lại")
	closeStore(t, s)
	s = open(t, dir, c)
	index := filepath.Join(profileDir(t, dir), "index.json")
	if !bytes.Contains(contents(t, index), []byte("RIÊNG")) {
		t.Fatal("the index holds no title, so this test proves nothing")
	}
	if err := s.Delete([]string{chat}); err != nil {
		t.Fatal(err)
	}
	check := func() {
		t.Helper()
		err := filepath.WalkDir(dir, func(path string, d fs.DirEntry, err error) error {
			if err != nil || d.IsDir() {
				return err
			}
			data := contents(t, path)
			for _, word := range []string{"BÍMẬT", "KÍN", "RIÊNG", chat} {
				if bytes.Contains(data, []byte(word)) || strings.Contains(path, word) {
					t.Errorf("%s still holds %q", path, word)
				}
			}
			return nil
		})
		if err != nil {
			t.Fatal(err)
		}
	}
	check() // at once, not only after Close
	if _, _, err := s.Read(chat); !errors.Is(err, ErrNotFound) {
		t.Fatalf("Read = %v", err)
	}
	if err := s.Delete([]string{chat}); err != nil {
		t.Fatalf("deleting twice = %v", err)
	}
	read(t, s, keep)
	if err := s.DeleteAll(); err != nil {
		t.Fatal(err)
	}
	if found, _ := filepath.Glob(filepath.Join(dir, "*", "chats", "*")); len(found) != 0 {
		t.Fatalf("chat folder = %q", found)
	}
	if bytes.Contains(contents(t, index), []byte("giữ lại")) {
		t.Fatal("the index holds a title after DeleteAll")
	}
	closeStore(t, s)
	check()
}

func TestDeleteContinuesPastAFailure(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	var chats []string
	for range 3 {
		chat, _ := ask(t, s, "", "x")
		chats = append(chats, chat)
	}
	// A folder in place of the file cannot be removed as a file.
	bad := chatPath(t, dir, chats[0])
	if err := os.Remove(bad); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(filepath.Join(bad, "x"), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := s.Delete(append([]string{"nonsense"}, chats...)); err == nil {
		t.Fatal("no error")
	}
	for _, chat := range chats[1:] {
		if _, _, err := s.Read(chat); !errors.Is(err, ErrNotFound) {
			t.Fatalf("Read = %v", err)
		}
	}
}

func TestIndexIsNotTrustedForAppends(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	chat, _ := ask(t, s, "", "một")
	reply(t, s, chat, "hai")
	closeStore(t, s)
	s = open(t, dir, c) // the chat is now known from the index only
	_, q := ask(t, s, chat, "ba")
	a := reply(t, s, chat, "bốn")
	_, msgs := read(t, s, chat)
	wantTexts(t, msgs, "một", "hai", "ba", "bốn")
	uniqueIDs(t, msgs)
	if msgs[2].ID != q || msgs[3].ID != a {
		t.Fatalf("IDs = %+v", msgs)
	}
}

func TestConcurrentUse(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	shared, _ := ask(t, s, "", "chung")
	var wg sync.WaitGroup
	for range 6 {
		wg.Go(func() {
			chat, _ := ask(t, s, "", "riêng")
			for i := range 10 {
				if _, err := s.EndTurn(chat, Message{Status: "done"}); err != nil {
					t.Error(err)
				}
				if _, _, err := s.BeginTurn(chat, "m", "e", "nữa", nil); err != nil {
					t.Error(err)
				}
				if err := s.SetPinned(shared, i%2 == 0); err != nil {
					t.Error(err)
				}
				if _, _, err := s.Read(shared); err != nil {
					t.Error(err)
				}
			}
		})
	}
	wg.Wait()
	closeStore(t, s)
	s = open(t, dir, c)
	if meta, _ := read(t, s, shared); meta.Damaged {
		t.Fatal("damaged")
	}
}

func TestClosedStoreRefuses(t *testing.T) {
	s := open(t, t.TempDir(), newClock())
	closeStore(t, s)
	closeStore(t, s)
	if _, _, err := s.BeginTurn("", "m", "e", "x", nil); !errors.Is(err, ErrInvalid) {
		t.Fatalf("BeginTurn = %v", err)
	}
}

func TestLineShape(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	chat, _ := ask(t, s, "", "một")
	for i, l := range lines(contents(t, chatPath(t, dir, chat))) {
		var head struct {
			V    int
			Seq  int
			At   string
			Type string
		}
		if err := json.Unmarshal(l, &head); err != nil {
			t.Fatal(err)
		}
		if head.V != 1 || head.Seq != i+1 || head.At != "2026-12-23T09:30:00.123456789Z" || head.Type != []string{"chat", "user"}[i] {
			t.Fatalf("line %d = %s", i, l)
		}
	}
}

func TestLockedRefusesEvenEmptyOrBadCalls(t *testing.T) {
	s := open(t, t.TempDir(), newClock())
	chat, _ := ask(t, s, "", "một")
	if err := s.LockProfile(); err != nil {
		t.Fatal(err)
	}
	for what, err := range map[string]error{
		"SetArchived of nothing": s.SetArchived(nil, true),
		"Rename to nothing":      s.Rename(chat, ""),
		"Delete of nothing":      s.Delete(nil),
	} {
		if !errors.Is(err, ErrLocked) {
			t.Errorf("%s = %v, want ErrLocked", what, err)
		}
	}
}

func TestDeleteAllForgetsAFileRemovedOutside(t *testing.T) {
	dir := t.TempDir()
	s := open(t, dir, newClock())
	chat, _ := ask(t, s, "", "một")
	if err := os.Remove(chatPath(t, dir, chat)); err != nil {
		t.Fatal(err)
	}
	if err := s.DeleteAll(); err != nil {
		t.Fatal(err)
	}
	if p := list(t, s, Query{}); p.Total != 0 {
		t.Fatalf("page = %+v", p)
	}
}

func TestUnreadableChatRecovers(t *testing.T) {
	if os.Getuid() == 0 {
		t.Skip("root reads everything")
	}
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	chat, _ := ask(t, s, "", "một")
	other, _ := ask(t, s, "", "hai")
	closeStore(t, s)
	path, index := chatPath(t, dir, chat), filepath.Join(profileDir(t, dir), "index.json")
	if err := os.Remove(index); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(path, 0); err != nil {
		t.Fatal(err)
	}
	s = open(t, dir, c)
	read(t, s, other)
	if _, _, err := s.Read(chat); err == nil {
		t.Fatal("read an unreadable file")
	}
	if p := list(t, s, Query{}); p.Total != 2 {
		t.Fatalf("page = %+v", p)
	}
	if err := os.Chmod(path, 0o600); err != nil {
		t.Fatal(err)
	}
	if meta, _ := read(t, s, chat); meta.Damaged || meta.Title != "một" {
		t.Fatalf("meta = %+v", meta)
	}
	closeStore(t, s)
	if !bytes.Contains(contents(t, index), []byte(chat)) {
		t.Fatal("the chat that can be read again is missing from the index")
	}
}

func TestNewChatIsRemovedWhenItsFolderCannotBeSynced(t *testing.T) {
	dir := t.TempDir()
	s := open(t, dir, newClock())
	real := s.io.sync
	s.io.sync = func(f *os.File) error {
		if fi, err := f.Stat(); err == nil && fi.IsDir() {
			return syscall.EIO
		}
		return real(f)
	}
	if _, _, err := s.BeginTurn("", "m", "e", "x", nil); !errors.Is(err, syscall.EIO) {
		t.Fatalf("BeginTurn = %v", err)
	}
	if found, _ := filepath.Glob(filepath.Join(dir, "*", "chats", "*")); len(found) != 0 {
		t.Fatalf("chat folder = %q", found)
	}
}

func TestMissingChatFolderIsMadeAgain(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	closeStore(t, open(t, dir, c))
	profile := profileDir(t, dir)
	if err := os.Remove(filepath.Join(profile, "chats")); err != nil {
		t.Fatal(err)
	}
	s := open(t, dir, c)
	chat, _ := ask(t, s, "", "một")
	read(t, s, chat)
}

func TestUnsentEditDoesNotMark(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	chat, _ := ask(t, s, "", "original")
	reply(t, s, chat, "answer")
	closeStore(t, s)
	path := chatPath(t, dir, chat)
	put(t, path, append(contents(t, path), []byte(`{"v":1,"seq":4,"type":"user","text":"sent","edits":2}
{"v":1,"seq":5,"type":"answer","status":"interrupted"}
{"v":1,"seq":6,"type":"user","text":"failed","edits":4}
{"v":1,"seq":7,"type":"answer","status":"interrupted","unsent":true}
{"v":1,"seq":8,"type":"user","text":"also failed","edits":2}
{"v":1,"seq":9,"type":"answer","status":"interrupted","unsent":true}
`)...))
	meta, ms := read(t, open(t, dir, c), chat)
	if meta.Damaged || len(ms) != 8 || !ms[0].Edited || ms[2].Edited {
		t.Fatalf("marks after reopen: %+v", ms)
	}
}

func TestUnsentRepeatKeepsTheFirstMark(t *testing.T) {
	s := open(t, t.TempDir(), newClock())
	chat, q := ask(t, s, "", "original")
	reply(t, s, chat, "answer")
	for _, text := range []string{"sent", "failed"} {
		if _, _, err := s.BeginEdit(chat, "m", "", text, nil, q); err != nil {
			t.Fatal(err)
		}
		if text == "sent" {
			reply(t, s, chat, "done")
		} else if _, err := s.EndTurn(chat, Message{Status: "interrupted", Unsent: true}); err != nil {
			t.Fatal(err)
		}
	}
	if _, ms := read(t, s, chat); len(ms) != 6 || !ms[0].Edited || ms[2].Edited {
		t.Fatalf("repeat: %+v", ms)
	}
}

func TestDeleteAllAndPurgeTakeDeleted(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s1 := open(t, dir, c)
	otherProfileChat, _ := ask(t, s1, "", "profile 1")
	if err := s1.LockProfile(); err != nil {
		t.Fatal(err)
	}
	closeStore(t, s1)

	s2 := open(t, dir, c)
	a, _ := ask(t, s2, "", "a")
	b, _ := ask(t, s2, "", "b")
	ext, _ := ask(t, s2, "", "ext")
	never := strings.Repeat("e", 32)

	// Missing, other-profile, duplicate, and invalid IDs are excluded; TakeDeleted drains.
	if err := s2.Delete([]string{otherProfileChat, never, a, a, "bad"}); !errors.Is(err, ErrInvalid) {
		t.Fatalf("Delete = %v, want ErrInvalid", err)
	}
	if got := s2.TakeDeleted(); !slices.Equal(got, []string{a}) {
		t.Fatalf("TakeDeleted after mixed Delete = %q, want [%s]", got, a)
	}
	if got := s2.TakeDeleted(); len(got) != 0 {
		t.Fatalf("second TakeDeleted = %q, want empty", got)
	}
	if err := s2.Delete([]string{otherProfileChat, never}); err != nil {
		t.Fatalf("Delete missing = %v", err)
	}
	if got := s2.TakeDeleted(); len(got) != 0 {
		t.Fatalf("TakeDeleted after missing Delete = %q, want empty", got)
	}

	// Partial DeleteAll tracks externally unlinked active entry and skips blocked dir.
	if err := os.Remove(chatPath(t, dir, ext)); err != nil {
		t.Fatal(err)
	}
	blockB := chatPath(t, dir, b)
	if err := os.Remove(blockB); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(filepath.Join(blockB, "keep"), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := s2.DeleteAll(); err == nil {
		t.Fatal("partial DeleteAll succeeded")
	}
	if got := s2.TakeDeleted(); !slices.Equal(got, []string{ext}) {
		t.Fatalf("TakeDeleted after partial DeleteAll = %q, want [%s]", got, ext)
	}

	// Locked profile: Delete/DeleteAll yield nothing; Purge tracks only actually removed active IDs.
	d1, _ := ask(t, s2, "", "d1")
	d2, _ := ask(t, s2, "", "d2")
	if err := s2.LockProfile(); err != nil {
		t.Fatal(err)
	}
	if err := s2.Delete([]string{d1}); !errors.Is(err, ErrLocked) {
		t.Fatalf("locked Delete = %v", err)
	}
	if got := s2.TakeDeleted(); len(got) != 0 {
		t.Fatalf("TakeDeleted after locked Delete = %q, want empty", got)
	}
	if err := s2.Purge([]string{otherProfileChat, never, d1, b}, false); err == nil {
		t.Fatal("locked partial Purge succeeded")
	}
	if got := s2.TakeDeleted(); !slices.Equal(got, []string{d1}) {
		t.Fatalf("TakeDeleted after locked targeted Purge = %q, want [%s]", got, d1)
	}
	if err := s2.Purge(nil, true); err == nil {
		t.Fatal("locked partial Purge all succeeded")
	}
	if got := s2.TakeDeleted(); !slices.Equal(got, []string{d2}) {
		t.Fatalf("TakeDeleted after locked Purge all = %q, want [%s]", got, d2)
	}
}
