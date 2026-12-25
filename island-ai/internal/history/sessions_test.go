package history

import (
	"os"
	"path/filepath"
	"slices"
	"testing"
)

// What a deletion has to know before the files go: the CLI session of each
// conversation, as it was named last.
func TestSessionsOfConversations(t *testing.T) {
	dir := t.TempDir()
	open := func() *Store {
		s, err := Open(dir, nil)
		if err != nil {
			t.Fatal(err)
		}
		return s
	}
	s := open()
	ask := func(text string, sessions ...Session) string {
		t.Helper()
		id, _, err := s.BeginTurn("", "gemini-x", "", text, nil)
		if err != nil {
			t.Fatal(err)
		}
		for _, v := range sessions {
			if err := s.SetSession(id, v); err != nil {
				t.Fatal(err)
			}
		}
		if _, err := s.EndTurn(id, Message{Status: "done", Text: text}); err != nil {
			t.Fatal(err)
		}
		return id
	}
	one := ask("một", Session{"w", "a-1"})
	// The last one counts; one that was taken back is not named any more.
	moved := ask("hai", Session{"w", "a-2"}, Session{"w", "a-3"})
	back := ask("ba", Session{"w", "a-4"}, Session{Worker: "w"})
	never := ask(`bốn {"type":"session","acp":"spoof"}`)
	gone := "0123456789abcdef0123456789abcdef"

	check := func(when string) {
		t.Helper()
		found, unknown := s.Sessions([]string{one, moved, back, never, gone}, false)
		want := []Named{{one, Session{"w", "a-1"}}, {moved, Session{"w", "a-3"}}}
		if unknown || !slices.Equal(found, want) {
			t.Fatal(when, unknown, found, want)
		}
		found, unknown = s.Sessions(nil, true)
		slices.SortFunc(found, func(a, b Named) int { return cmpString(a.Session.ACP, b.Session.ACP) })
		if unknown || !slices.Equal(found, want) {
			t.Fatal(when, "all:", unknown, found)
		}
	}
	check("just written")
	// From the index, where no file has been read.
	if err := s.Close(); err != nil {
		t.Fatal(err)
	}
	s = open()
	defer s.Close()
	check("opened again")

	// One that cannot be read may name a session: it is said, not passed over.
	files, err := filepath.Glob(filepath.Join(dir, "*", "chats", one+".jsonl"))
	if err != nil || len(files) != 1 {
		t.Fatal(files, err)
	}
	if err := os.Remove(files[0]); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink("/dev/null", files[0]); err != nil {
		t.Fatal(err)
	}
	found, unknown := s.Sessions([]string{one, moved}, false)
	if !unknown || !slices.Equal(found, []Named{{moved, Session{"w", "a-3"}}}) {
		t.Fatal("unreadable:", unknown, found)
	}
}

func cmpString(a, b string) int {
	switch {
	case a < b:
		return -1
	case a > b:
		return 1
	}
	return 0
}
