package history

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"
	_ "time/tzdata" // the offline sandbox has no system zone files
	"unicode/utf8"
)

func list(t testing.TB, s *Store, q Query) Page {
	t.Helper()
	p, err := s.List(q)
	if err != nil {
		t.Fatalf("List: %v", err)
	}
	return p
}

// every follows the cursor to the end.
func every(t testing.TB, s *Store, q Query) (rows []Meta) {
	t.Helper()
	for {
		p := list(t, s, q)
		rows = append(rows, p.Rows...)
		if p.Next == "" {
			return rows
		}
		q.Cursor = p.Next
	}
}

func titles(rows []Meta) []string {
	out := []string{}
	for _, r := range rows {
		out = append(out, r.Title)
	}
	return out
}

func wantTitles(t testing.TB, rows []Meta, want ...string) {
	t.Helper()
	if got := titles(rows); !slices.Equal(got, want) {
		t.Fatalf("titles = %q, want %q", got, want)
	}
}

func TestIndexIsRebuilt(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	var chats []string
	for i := range 5 {
		c.add(time.Minute)
		chat, _ := ask(t, s, "", fmt.Sprintf("cuộc %d", i))
		reply(t, s, chat, "vâng")
		chats = append(chats, chat)
	}
	closeStore(t, s)
	profile := profileDir(t, dir)
	index := filepath.Join(profile, "index.json")
	old := contents(t, index)

	s = open(t, dir, c)
	c.add(time.Minute)
	ask(t, s, chats[0], "hỏi tiếp")
	if err := s.Rename(chats[1], "tên mới"); err != nil {
		t.Fatal(err)
	}
	if err := s.SetPinned(chats[2], true); err != nil {
		t.Fatal(err)
	}
	if err := s.SetArchived([]string{chats[3]}, true); err != nil {
		t.Fatal(err)
	}
	wantMain, wantArchive := list(t, s, Query{}), list(t, s, Query{Archived: true})
	closeStore(t, s)
	current := contents(t, index)

	for name, data := range map[string][]byte{
		"current":        current,
		"missing":        nil,
		"damaged":        []byte("{\"v\":1,\"chats\":{"),
		"wrong type":     []byte(`{"v":1,"chats":[1]}`),
		"null entry":     []byte(`{"v":1,"chats":{"` + chats[0] + `":null}}`),
		"newer version":  bytes.Replace(current, []byte(`"v":1`), []byte(`"v":9`), 1),
		"too large":      bytes.Repeat([]byte(" "), maxIndex+1),
		"older":          old,
		"ghost entries":  []byte(`{"v":1,"chats":{"` + strings.Repeat("a", 32) + `":{"size":1,"mtime":1,"title":"ma"}}}`),
		"path as a name": []byte(`{"v":1,"chats":{"../../x":{"size":1,"mtime":1,"title":"ma"}}}`),
	} {
		if data == nil {
			if err := os.Remove(index); err != nil {
				t.Fatal(err)
			}
		} else {
			put(t, index, data)
		}
		s := open(t, dir, c)
		main, archive := list(t, s, Query{}), list(t, s, Query{Archived: true})
		if !slices.Equal(main.Rows, wantMain.Rows) || !slices.Equal(archive.Rows, wantArchive.Rows) || main.Total != 5 || main.Archived != 1 {
			t.Errorf("%s index: %+v and %+v, want %+v and %+v", name, main, archive, wantMain, wantArchive)
		}
		closeStore(t, s)
		var saved indexData
		if err := json.Unmarshal(contents(t, index), &saved); err != nil || len(saved.Chats) != 5 {
			t.Errorf("%s index was not written again: %d, %v", name, len(saved.Chats), err)
		}
	}
}

func TestOnlyChangedChatsAreReadAgain(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	chat, _ := ask(t, s, "", "trong tệp")
	closeStore(t, s)
	index := filepath.Join(profileDir(t, dir), "index.json")
	put(t, index, bytes.Replace(contents(t, index), []byte("trong tệp"), []byte("trong mục lục"), 1))
	s = open(t, dir, c)
	wantTitles(t, list(t, s, Query{}).Rows, "trong mục lục")
	closeStore(t, s)

	// Same size, another time: the file wins.
	path := chatPath(t, dir, chat)
	later := time.Now().Add(time.Second)
	if err := os.Chtimes(path, later, later); err != nil {
		t.Fatal(err)
	}
	s = open(t, dir, c)
	wantTitles(t, list(t, s, Query{}).Rows, "trong tệp")
}

func TestReadCorrectsTheList(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	chat, _ := ask(t, s, "", "một")
	path := chatPath(t, dir, chat)
	put(t, path, append(contents(t, path), "rác\n"...))
	read(t, s, chat)
	if rows := list(t, s, Query{}).Rows; !rows[0].Damaged {
		t.Fatalf("rows = %+v", rows)
	}
}

func TestListShowsDamagedButNotUnsafeChats(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	linked, _ := ask(t, s, "", "liên kết")
	closeStore(t, s)
	path := chatPath(t, dir, linked)
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink("/etc/hostname", path); err != nil {
		t.Fatal(err)
	}
	garbage := filepath.Join(filepath.Dir(path), strings.Repeat("1", 32)+".jsonl")
	put(t, garbage, []byte("chỉ có rác"))
	put(t, filepath.Join(filepath.Dir(path), "notes.txt"), []byte("x"))
	s = open(t, dir, c)
	p := list(t, s, Query{})
	if p.Total != 1 || len(p.Rows) != 1 || !p.Rows[0].Damaged || p.Rows[0].Title != "" || p.Rows[0].Updated.Year() < 2000 {
		t.Fatalf("page = %+v", p)
	}
	if !bytes.Equal(contents(t, garbage), []byte("chỉ có rác")) {
		t.Fatal("a file without one readable line was changed")
	}
	if err := s.DeleteAll(); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Lstat(path); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("the link is still there: %v", err)
	}
	contents(t, filepath.Join(filepath.Dir(path), "notes.txt"))
}

func TestMetaReadsFromMemory(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	chat, _ := ask(t, s, "", "trong bộ nhớ")
	reply(t, s, chat, "đáp")
	if err := s.Rename(chat, "tên mới"); err != nil {
		t.Fatal(err)
	}
	path := chatPath(t, dir, chat)
	if err := os.Chmod(path, 0); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.Chmod(path, 0o600) })
	meta, err := s.Meta(chat)
	if err != nil || meta.Title != "tên mới" || meta.ID != chat {
		t.Fatalf("Meta = %+v, %v", meta, err)
	}
	if _, err := s.Meta("bad"); !errors.Is(err, ErrInvalid) {
		t.Fatalf("invalid Meta = %v", err)
	}
	if _, err := s.Meta(strings.Repeat("0", 32)); !errors.Is(err, ErrNotFound) {
		t.Fatalf("missing Meta = %v", err)
	}
}

func TestArchivedListIgnoresPinnedForOrderAndCursor(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	add := func(title string) string {
		c.add(time.Minute)
		id, _ := ask(t, s, "", title)
		reply(t, s, id, "đáp")
		return id
	}
	id5 := add("t5")
	id10 := add("t10")
	id20 := add("t20")
	add("t30")
	if err := s.SetPinned(id10, true); err != nil {
		t.Fatal(err)
	}
	if err := s.SetArchived([]string{id5, id10, id20}, true); err != nil {
		t.Fatal(err)
	}
	got := list(t, s, Query{Archived: true})
	wantTitles(t, got.Rows, "t20", "t10", "t5")
	if !got.Rows[1].Pinned {
		t.Fatalf("archived pinned row lost Pinned flag: %+v", got.Rows[1])
	}
	var paged []Meta
	q := Query{Archived: true, Limit: 1}
	for {
		p := list(t, s, q)
		paged = append(paged, p.Rows...)
		if p.Next == "" {
			break
		}
		if !strings.HasPrefix(p.Next, "0.") {
			t.Fatalf("archived cursor kept pinned bit: %q", p.Next)
		}
		q.Cursor = p.Next
	}
	wantTitles(t, paged, "t20", "t10", "t5")
	// Passing a cursor whose pinned bit is 1 must still ignore pin when Archived is true.
	pinnedCur := "1." + strings.TrimPrefix(list(t, s, Query{Archived: true, Limit: 1}).Next, "0.")
	after := list(t, s, Query{Archived: true, Cursor: pinnedCur})
	wantTitles(t, after.Rows, "t10", "t5")
	// Un-archiving keeps the pin and restores pinned-first ordering.
	if err := s.SetArchived([]string{id10}, false); err != nil {
		t.Fatal(err)
	}
	wantTitles(t, list(t, s, Query{}).Rows, "t10", "t30")
}

func TestListOrderAndPages(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	var chats []string
	for i := range 120 {
		c.add(time.Minute)
		chat, _ := ask(t, s, "", fmt.Sprintf("%03d", i))
		chats = append(chats, chat)
	}
	for _, i := range []int{5, 70} {
		if err := s.SetPinned(chats[i], true); err != nil {
			t.Fatal(err)
		}
	}
	want := []string{"070", "005"}
	for i := 119; i >= 0; i-- {
		if i != 5 && i != 70 {
			want = append(want, fmt.Sprintf("%03d", i))
		}
	}
	var rows []Meta
	q := Query{Limit: 50}
	for i, size := range []int{50, 50, 20} {
		p := list(t, s, q)
		if len(p.Rows) != size || p.Total != 120 || p.Archived != 0 || (p.Next == "") != (i == 2) {
			t.Fatalf("page %d: %d rows, next %q, total %d", i, len(p.Rows), p.Next, p.Total)
		}
		rows = append(rows, p.Rows...)
		q.Cursor = p.Next
		// Neither a rename nor the loss of the last row may repeat or skip a row.
		if err := s.Rename(p.Rows[size-2].ID, p.Rows[size-2].Title+" (sửa)"); err != nil {
			t.Fatal(err)
		}
		if i == 0 {
			if err := s.Delete([]string{p.Rows[size-1].ID}); err != nil {
				t.Fatal(err)
			}
			c.add(time.Minute)
			ask(t, s, "", "mới")
		}
	}
	wantTitles(t, rows, want...)

	for _, limit := range []int{0, -1, 500} {
		if n := len(list(t, s, Query{Limit: limit}).Rows); n != 50 {
			t.Errorf("Limit %d gave %d rows", limit, n)
		}
	}
	if n := len(list(t, s, Query{Limit: 7}).Rows); n != 7 {
		t.Errorf("Limit 7 gave %d rows", n)
	}
	for _, bad := range []string{"x", "1.2.3", "1.2.3.zz", "2.0.0." + chats[0]} {
		if _, err := s.List(Query{Cursor: bad}); !errors.Is(err, ErrInvalid) {
			t.Errorf("cursor %q = %v", bad, err)
		}
	}
}

func TestChatsOfOneMomentArePagedWithoutRepeats(t *testing.T) {
	s := open(t, t.TempDir(), newClock())
	for range 9 {
		ask(t, s, "", "x")
	}
	rows := every(t, s, Query{Limit: 2})
	seen := map[string]bool{}
	for _, r := range rows {
		seen[r.ID] = true
	}
	if len(rows) != 9 || len(seen) != 9 {
		t.Fatalf("%d rows, %d chats", len(rows), len(seen))
	}
}

func TestSearchIgnoresCaseAndAccents(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	for _, title := range []string{"Lịch đi Đà Lạt cuối tuần", "Lịch họp", "Đa\u0300 La\u0323t gõ tổ hợp"} {
		c.add(time.Minute)
		ask(t, s, "", title)
	}
	archived, _ := ask(t, s, "", "Đà Lạt cũ")
	if err := s.SetArchived([]string{archived}, true); err != nil {
		t.Fatal(err)
	}
	check := func() {
		t.Helper()
		for _, search := range []string{"da lat", "ĐÀ LẠT", "  Đà Lạt ", "đa\u0300 la\u0323t"} {
			p := list(t, s, Query{Search: search})
			wantTitles(t, p.Rows, "Đa\u0300 La\u0323t gõ tổ hợp", "Lịch đi Đà Lạt cuối tuần")
			// The counts are of everything, not of what was found.
			if p.Total != 4 || p.Archived != 1 {
				t.Fatalf("total %d, archived %d", p.Total, p.Archived)
			}
		}
		wantTitles(t, list(t, s, Query{Search: "lich", Limit: 1}).Rows, "Lịch họp")
		wantTitles(t, every(t, s, Query{Search: "lich", Limit: 1}), "Lịch họp", "Lịch đi Đà Lạt cuối tuần")
		wantTitles(t, list(t, s, Query{Search: "dalat"}).Rows)
		wantTitles(t, list(t, s, Query{Search: "da lat", Archived: true}).Rows, "Đà Lạt cũ")
	}
	check()
	closeStore(t, s)
	s = open(t, dir, c)
	check()
}

func TestTitleFromFirstMessage(t *testing.T) {
	long := strings.Repeat("a", 79)
	file := []Item{{Name: "báo cáo.pdf", Kind: "pdf"}, {Name: "b.txt", Kind: "text"}}
	for name, tc := range map[string]struct {
		text  string
		items []Item
		want  string
	}{
		"first line":        {"Dòng đầu\nDòng hai", file, "Dòng đầu"},
		"after blank lines": {"\n \n  Sau dòng trống  \nx", nil, "Sau dòng trống"},
		"windows ends":      {"a\r\nb", nil, "a"},
		"old mac ends":      {"a\rb", nil, "a"},
		"line separator":    {"a\u2028b", nil, "a"},
		"80 characters":     {strings.Repeat("đ", 100), nil, strings.Repeat("đ", 80)},
		"300 emoji":         {strings.Repeat("🌲", 300), nil, strings.Repeat("🌲", 80)},
		"fits exactly":      {long + "ệ", nil, long + "ệ"},
		"decomposed at 80":  {long + "e\u0323\u0302 xong", nil, long},
		"decomposed at 81":  {long[1:] + "e\u0323\u0302 xong", nil, long[1:]},
		"mark after 80":     {long + "e\u0301", nil, long},
		"space at the cut":  {long + " b", nil, long},
		"only marks":        {strings.Repeat("\u0301", 90), nil, strings.Repeat("\u0301", 80)},
		"control and bidi":  {"a\u202eb\x00c\td\u2066e\u061c\u200f", nil, "abc de"},
		"not UTF-8":         {"a\xffb", nil, "a\ufffdb"},
		"no text":           {"", file, "báo cáo.pdf"},
		"blank text":        {"  \n\t", file, "báo cáo.pdf"},
		"long file name":    {"", []Item{{Name: strings.Repeat("n", 200), Kind: "text"}}, strings.Repeat("n", 80)},
		"nothing visible":   {"\u202e", file, "báo cáo.pdf"},
	} {
		dir, c := t.TempDir(), newClock()
		s := open(t, dir, c)
		chat, _, err := s.BeginTurn("", "m", "e", tc.text, tc.items)
		if err != nil {
			t.Fatalf("%s: %v", name, err)
		}
		// A later question never renames the conversation.
		ask(t, s, chat, "câu khác")
		closeStore(t, s)
		s = open(t, dir, c)
		meta, _ := read(t, s, chat)
		if meta.Title != tc.want || !utf8.ValidString(meta.Title) {
			t.Errorf("%s: title %q, want %q", name, meta.Title, tc.want)
		}
		closeStore(t, s)
	}
}

func TestRenameRules(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	chat, _ := ask(t, s, "", "cũ")
	answer := reply(t, s, chat, "x")
	meta, _ := read(t, s, chat)
	updated := meta.Updated
	c.add(48 * time.Hour)
	for _, bad := range []string{"", "   ", "\u202e\x07\n", strings.Repeat("a", 81), strings.Repeat("e\u0301", 41)} {
		if err := s.Rename(chat, bad); !errors.Is(err, ErrInvalid) {
			t.Errorf("Rename(%q) = %v", bad, err)
		}
	}
	for in, want := range map[string]string{
		"a":                     "a",
		strings.Repeat("đ", 80): strings.Repeat("đ", 80),
		"  Tên\u2066 có\nkhoảng\u2028 trắng\x00  ": "Tên cókhoảng trắng",
	} {
		if err := s.Rename(chat, in); err != nil {
			t.Fatalf("Rename(%q) = %v", in, err)
		}
		if meta, _ := read(t, s, chat); meta.Title != want {
			t.Errorf("title %q, want %q", meta.Title, want)
		}
	}
	// Nothing but a message moves a conversation in time.
	for _, err := range []error{
		s.Rename(chat, "mới"), s.SetPinned(chat, true), s.SetArchived([]string{chat}, true),
		s.SetSession(chat, Session{Worker: "w"}), s.Rate(chat, answer, "down"),
	} {
		if err != nil {
			t.Fatal(err)
		}
	}
	closeStore(t, s)
	s = open(t, dir, c)
	rows := list(t, s, Query{Archived: true}).Rows
	wantTitles(t, rows, "mới")
	if !rows[0].Updated.Equal(updated) {
		t.Fatalf("updated %v, want %v", rows[0].Updated, updated)
	}
	// Repeating a choice writes nothing.
	path := chatPath(t, dir, chat)
	before := contents(t, path)
	for _, err := range []error{
		s.Rename(chat, "mới"), s.SetPinned(chat, true), s.SetArchived([]string{chat}, true),
		s.SetSession(chat, Session{Worker: "w"}), s.Rate(chat, answer, "down"),
	} {
		if err != nil {
			t.Fatal(err)
		}
	}
	if !bytes.Equal(before, contents(t, path)) {
		t.Fatal("the file grew")
	}
}

func TestGroupFollowsLocalDay(t *testing.T) {
	zone := func(name string) *time.Location {
		loc, err := time.LoadLocation(name)
		if err != nil {
			t.Fatal(err)
		}
		return loc
	}
	hcm, ny := zone("Asia/Ho_Chi_Minh"), zone("America/New_York")
	at := func(loc *time.Location, month time.Month, day, hour, minute int) time.Time {
		return time.Date(2026, month, day, hour, minute, 0, 0, loc)
	}
	now := at(hcm, 12, 23, 0, 1)
	for _, tc := range []struct {
		updated, now time.Time
		want         string
	}{
		{at(hcm, 12, 23, 0, 0), now, "today"},
		{at(hcm, 12, 23, 9, 0), now, "today"}, // a clock set back
		{at(hcm, 12, 22, 23, 59), now, "yesterday"},
		{at(hcm, 12, 22, 0, 0), now, "yesterday"},
		{at(hcm, 12, 21, 23, 59), now, "week"},
		{at(hcm, 12, 16, 0, 0), now, "week"},    // 7 days
		{at(hcm, 12, 15, 23, 59), now, "month"}, // 8 days
		{at(hcm, 11, 23, 0, 0), now, "month"},   // 30 days
		{at(hcm, 11, 22, 23, 59), now, "2026-11"},
		{at(hcm, 12, 23, 0, 0).AddDate(-1, 0, 0), now, "2025-12"},
		// The same two moments, seen from another zone.
		{at(time.UTC, 12, 22, 18, 0), at(time.UTC, 12, 23, 2, 0), "yesterday"},
		{at(time.UTC, 12, 22, 18, 0), at(time.UTC, 12, 23, 2, 0).In(hcm), "today"},
		{at(time.UTC, 11, 30, 20, 0), at(hcm, 12, 31, 12, 0), "month"},
		{at(time.UTC, 11, 30, 16, 0), at(hcm, 12, 31, 12, 0), "2026-11"},
		// A day of 23 hours and one of 25.
		{at(ny, 3, 8, 0, 30), at(ny, 3, 9, 0, 0), "yesterday"},
		{at(ny, 11, 1, 0, 10), at(ny, 11, 1, 23, 50), "today"},
		{at(ny, 10, 31, 23, 50), at(ny, 11, 1, 23, 50), "yesterday"},
		{at(ny, 3, 1, 23, 59), at(ny, 3, 9, 0, 0), "month"},
	} {
		// Stored times are UTC.
		if got := Group(tc.updated.UTC(), tc.now); got != tc.want {
			t.Errorf("Group(%v, %v) = %q, want %q", tc.updated, tc.now, got, tc.want)
		}
	}
}

func TestArchiveKeepsPin(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	var chats []string
	for _, title := range []string{"một", "hai", "ba"} {
		c.add(time.Minute)
		chat, _ := ask(t, s, "", title)
		chats = append(chats, chat)
	}
	if err := s.SetPinned(chats[0], true); err != nil {
		t.Fatal(err)
	}
	if err := s.SetArchived([]string{chats[0], chats[1]}, true); err != nil {
		t.Fatal(err)
	}
	closeStore(t, s)
	s = open(t, dir, c)
	main, archive := list(t, s, Query{}), list(t, s, Query{Archived: true})
	wantTitles(t, main.Rows, "ba")
	wantTitles(t, archive.Rows, "hai", "một")
	if !archive.Rows[1].Pinned || !archive.Rows[1].Archived || main.Total != 3 || main.Archived != 2 || archive.Total != 3 || archive.Archived != 2 {
		t.Fatalf("main %+v, archive %+v", main, archive)
	}
	// One that cannot be changed does not keep the others.
	err := s.SetArchived([]string{strings.Repeat("0", 32), chats[0]}, false)
	if !errors.Is(err, ErrNotFound) {
		t.Fatalf("SetArchived = %v", err)
	}
	p := list(t, s, Query{})
	wantTitles(t, p.Rows, "một", "ba")
	if !p.Rows[0].Pinned || p.Rows[0].Archived || p.Archived != 1 {
		t.Fatalf("page = %+v", p)
	}
}

func TestLockedProfileListIsEmpty(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	ask(t, s, "", "bí mật")
	if err := s.LockProfile(); err != nil {
		t.Fatal(err)
	}
	if _, err := s.List(Query{}); !errors.Is(err, ErrLocked) {
		t.Fatalf("List = %v", err)
	}
	closeStore(t, s)
	p := list(t, open(t, dir, c), Query{})
	if len(p.Rows) != 0 || p.Total != 0 || p.Archived != 0 || p.Next != "" {
		t.Fatalf("page = %+v", p)
	}
}
