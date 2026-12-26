package history

import (
	"cmp"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"slices"
	"strconv"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/text"
	"golang.org/x/sys/unix"
)

const (
	// A larger index is neither read nor written; the files are read instead.
	maxIndex = 4 << 20
	maxTitle = 80
	maxRows  = 50
)

// Meta describes a conversation without its messages.
type Meta struct {
	ID, Title, Model, Effort  string
	Pinned, Archived, Damaged bool
	Updated                   time.Time // of the last message
}

// stamp is how a file is known not to have changed.
type stamp struct {
	Size  int64  `json:"size"`
	MTime int64  `json:"mtime"`
	Ino   uint64 `json:"ino"`
	CTime int64  `json:"ctime"`
}

func stampOf(st unix.Stat_t) stamp {
	return stamp{st.Size, st.Mtim.Nano(), st.Ino, st.Ctim.Nano()}
}

// cached is what the index holds of a conversation.
type cached struct {
	stamp
	Title    string    `json:"title"`
	Model    string    `json:"model,omitempty"`
	Effort   string    `json:"effort,omitempty"`
	Pinned   bool      `json:"pinned,omitempty"`
	Archived bool      `json:"archived,omitempty"`
	Damaged  bool      `json:"damaged,omitempty"`
	Updated  time.Time `json:"updated"`
}

type entry struct {
	cached

	// Known only once the file has been read; never taken from the index.
	loaded   bool
	seq      int
	question int
	users    []int // sorted question IDs, kept only in memory
	session  Session
	good     int64
	torn     bool // something follows good that is not yet cut for certain
	broken   bool // a failed write could not be undone
	unsafe   bool
	unread   bool
	folded   string // of foldedOf, for search
	foldedOf string
}

// touch moves the date of a conversation forward, never back.
func (e *entry) touch(at time.Time) {
	if at.After(e.Updated) {
		e.Updated = at
	}
}

type indexData struct {
	V     int               `json:"v"`
	Chats map[string]*entry `json:"chats"`
}

func (e *entry) meta(id string) Meta {
	return Meta{
		ID: id, Title: e.Title, Model: e.Model, Effort: e.Effort,
		Pinned: e.Pinned, Archived: e.Archived, Damaged: e.Damaged || e.broken, Updated: e.Updated,
	}
}

// apply takes what was just read from the file.
func (s *Store) apply(e *entry, c *conversation, st unix.Stat_t) {
	updated := c.updated
	if updated.IsZero() {
		updated = c.created
	}
	if updated.IsZero() {
		updated = time.Unix(0, st.Mtim.Nano()).UTC()
	}
	old, unread := e.cached, e.unread
	s.used += st.Size - e.Size
	e.cached = cached{
		stamp: stampOf(st), Title: c.title, Model: c.model, Effort: c.effort,
		Pinned: c.pinned, Archived: c.archived, Damaged: c.damaged || c.valid == 0, Updated: updated,
	}
	if unread || old != e.cached {
		s.dirty = true
	}
	e.loaded, e.seq, e.question, e.session = true, c.seq, c.question, c.session
	e.users = c.users
	e.unread = false
	e.good, e.torn = c.good, e.torn || c.good < st.Size
}

// scan learns the conversations of the profile: from the index where the size
// and time of a file still match, otherwise from the file.
func (s *Store) scan() error {
	removeTemps(s.profile)
	removeTemps(s.chats)
	known, err := s.readIndex()
	if err != nil {
		return err
	}
	names, err := dirNames(s.chats)
	if err != nil {
		return err
	}
	kept := 0
	for _, name := range names {
		id, ok := chatID(name)
		if !ok {
			continue
		}
		var st unix.Stat_t
		if err := unix.Fstatat(int(s.chats.Fd()), name, &st, unix.AT_SYMLINK_NOFOLLOW); err != nil {
			return wrap(err)
		}
		if st.Mode&unix.S_IFMT != unix.S_IFREG {
			s.entries[id] = &entry{unsafe: true}
			continue
		}
		// An empty or oversized file has nothing the index could know.
		if e := known[id]; e != nil && e.stamp == stampOf(st) && st.Size > 0 && st.Size <= maxChat {
			s.entries[id] = e
			s.used += st.Size
			kept++
			continue
		}
		s.refresh(id, st)
		s.dirty = true
	}
	if kept != len(known) {
		s.dirty = true
	}
	if s.dirty {
		s.saveIndex(false) // only a cache
	}
	return nil
}

// refresh reads one changed file and cuts a half-written last line.
func (s *Store) refresh(id string, found unix.Stat_t) {
	e := &entry{}
	s.entries[id] = e
	f, st, err := s.openChat(id, unix.O_RDONLY)
	var c *conversation
	if err == nil {
		c, err = parse(io.NewSectionReader(f, 0, st.Size), false)
		f.Close()
	}
	if err != nil {
		// One unreadable file must not take the others with it.
		e.stamp, e.Damaged, e.unread = stampOf(found), true, true
		e.Updated = time.Unix(0, e.MTime).UTC()
		s.used += e.Size
		return
	}
	s.apply(e, c, st)
	if e.torn && !e.Damaged {
		// A failure here is met again before the next append.
		if _, f, _, err := s.writable(id, false); err == nil {
			f.Close()
		}
	}
}

func (s *Store) readIndex() (map[string]*entry, error) {
	data, err := readWhole(s.profile, indexFile, maxIndex)
	if errors.Is(err, ErrUnsafe) {
		return nil, err
	}
	var index indexData
	if err != nil || json.Unmarshal(data, &index) != nil || index.V != 1 {
		s.dirty = true
		return nil, nil
	}
	for id, e := range index.Chats {
		if !validID(id) || e == nil { // not written by a Store
			s.dirty = true
			return nil, nil
		}
	}
	return index.Chats, nil
}

// saveIndex is called when opening found the index out of date, after deleting,
// and on Close; not after every message, which would cost a second fsync. A
// stale entry is harmless: its file no longer matches and is read again.
func (s *Store) saveIndex(durable bool) error {
	index := indexData{V: 1, Chats: map[string]*entry{}}
	for id, e := range s.entries {
		if !e.unsafe && !e.broken && !e.unread && !e.torn {
			index.Chats[id] = e
		}
	}
	data, err := json.Marshal(index)
	if err == nil && len(data) <= maxIndex {
		if _, _, err = s.replace(s.profile, indexFile, data, durable); err == nil {
			s.dirty = false
			return nil
		}
	}
	// Better none than an old one, which may name deleted conversations.
	if rerr := unix.Unlinkat(int(s.profile.Fd()), indexFile, 0); rerr != nil && !errors.Is(rerr, unix.ENOENT) {
		return wrap(rerr)
	}
	if durable {
		return wrap(s.io.sync(s.profile))
	}
	return nil
}

func lineBreak(r rune) bool {
	switch r {
	case '\n', '\r', '\v', '\f', '\u0085', '\u2028', '\u2029':
		return true
	}
	return false
}

// cleanTitle drops what would break a row or a file name, or reorder the text
// around it.
func cleanTitle(s string) string {
	s = strings.Map(func(r rune) rune {
		switch {
		case r == '\t':
			return ' '
		case unicode.IsControl(r), unicode.In(r, unicode.Bidi_Control, unicode.Zl, unicode.Zp):
			return -1
		}
		return r
	}, strings.ToValidUTF8(s, "\uFFFD"))
	return strings.TrimSpace(s)
}

// shorten keeps at most maxTitle characters and never parts a letter from its
// marks, as in decomposed Vietnamese.
func shorten(s string) string {
	runes := []rune(s)
	if len(runes) <= maxTitle {
		return s
	}
	cut := maxTitle
	for cut > 0 && unicode.Is(unicode.M, runes[cut]) {
		cut--
	}
	if cut == 0 {
		cut = maxTitle
	}
	return strings.TrimSpace(string(runes[:cut]))
}

// titleOf is the first line of the first message, or else the first file name.
func titleOf(message string, items []Item) string {
	for _, line := range strings.FieldsFunc(message, lineBreak) {
		if title := cleanTitle(line); title != "" {
			return shorten(title)
		}
	}
	for _, item := range items {
		if title := cleanTitle(item.Name); title != "" {
			return shorten(title)
		}
	}
	return ""
}

// Rename gives a conversation another title. Its date stays.
func (s *Store) Rename(chat, title string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if err := s.ready(); err != nil {
		return err
	}
	title = cleanTitle(title)
	if n := utf8.RuneCountInString(title); n < 1 || n > maxTitle {
		return ErrInvalid
	}
	return s.change(chat, record{Type: "title", Title: title},
		func(e *entry) bool { return e.Title == title },
		func(e *entry) { e.Title = title })
}

// SetPinned keeps a conversation at the top of the list.
func (s *Store) SetPinned(chat string, on bool) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.change(chat, record{Type: "pin", On: on},
		func(e *entry) bool { return e.Pinned == on },
		func(e *entry) { e.Pinned = on })
}

// SetArchived moves conversations out of the list, or back.
func (s *Store) SetArchived(chats []string, on bool) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if err := s.ready(); err != nil {
		return err
	}
	var errs []error
	for _, chat := range chats {
		errs = append(errs, s.change(chat, record{Type: "archive", On: on},
			func(e *entry) bool { return e.Archived == on },
			func(e *entry) { e.Archived = on }))
	}
	return errors.Join(errs...)
}

// change appends one metadata line, unless the conversation already says so.
func (s *Store) change(chat string, r record, done func(*entry) bool, apply func(*entry)) error {
	e, f, _, err := s.writable(chat, false)
	if err != nil {
		return err
	}
	defer f.Close()
	if done(e) {
		return nil
	}
	if err := s.add(e, f, r); err != nil {
		return err
	}
	apply(e)
	return nil
}

// Query selects one page of the list.
type Query struct {
	Search   string // part of a title; case and accents are ignored
	Archived bool
	Cursor   string // Page.Next of the page before
	Limit    int    // at most 50
}

// Page is part of the list: pinned first unless archived, then the newest. The
// counts are of all conversations, whatever was searched for.
type Page struct {
	Rows            []Meta
	Next            string
	Archived, Total int
}

// order is the sort key of a row. The cursor holds one, so that changes between
// two pages do not shift the next.
type order struct {
	pinned  bool
	updated time.Time
	id      string
}

func compare(a, b order) int {
	if a.pinned != b.pinned {
		if a.pinned {
			return -1
		}
		return 1
	}
	return cmp.Or(b.updated.Compare(a.updated), strings.Compare(a.id, b.id))
}

func (o order) cursor() string {
	pinned := 0
	if o.pinned {
		pinned = 1
	}
	return fmt.Sprintf("%d.%d.%d.%s", pinned, o.updated.Unix(), o.updated.Nanosecond(), o.id)
}

func parseCursor(s string) (order, error) {
	part := strings.Split(s, ".")
	if len(part) != 4 || part[0] != "0" && part[0] != "1" || !validID(part[3]) {
		return order{}, ErrInvalid
	}
	seconds, err1 := strconv.ParseInt(part[1], 10, 64)
	nanos, err2 := strconv.ParseInt(part[2], 10, 64)
	if err1 != nil || err2 != nil {
		return order{}, ErrInvalid
	}
	return order{part[0] == "1", time.Unix(seconds, nanos), part[3]}, nil
}

// List reads no file. A row unpinned between two pages can appear again; the
// history page drops rows by ID.
func (s *Store) List(q Query) (Page, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if err := s.ready(); err != nil {
		return Page{}, err
	}
	var after order
	if q.Cursor != "" {
		var err error
		if after, err = parseCursor(q.Cursor); err != nil {
			return Page{}, err
		}
		if q.Archived {
			after.pinned = false
		}
	}
	limit := q.Limit
	if limit <= 0 || limit > maxRows {
		limit = maxRows
	}
	search := text.Fold(strings.TrimSpace(q.Search))

	var page Page
	var found []order
	for id, e := range s.entries {
		if e.unsafe {
			continue
		}
		page.Total++
		if e.Archived {
			page.Archived++
		}
		if e.Archived != q.Archived {
			continue
		}
		if search != "" {
			if e.foldedOf != e.Title {
				e.folded, e.foldedOf = text.Fold(e.Title), e.Title
			}
			if !strings.Contains(e.folded, search) {
				continue
			}
		}
		if key := (order{e.Pinned && !q.Archived, e.Updated, id}); q.Cursor == "" || compare(after, key) < 0 {
			found = append(found, key)
		}
	}
	slices.SortFunc(found, compare)
	if len(found) > limit {
		page.Next = found[limit-1].cursor()
		found = found[:limit]
	}
	for _, key := range found {
		page.Rows = append(page.Rows, s.entries[key.id].meta(key.id))
	}
	return page, nil
}

// Group names the heading of a row by the local day of now: today, yesterday,
// week, month, or the month as 2026-11.
func Group(updated, now time.Time) string {
	day := func(t time.Time) time.Time {
		y, m, d := t.In(now.Location()).Date()
		return time.Date(y, m, d, 0, 0, 0, 0, time.UTC) // every day is 24 hours here
	}
	switch days := int(day(now).Sub(day(updated)) / (24 * time.Hour)); {
	case days <= 0:
		return "today"
	case days == 1:
		return "yesterday"
	case days <= 7:
		return "week"
	case days <= 30:
		return "month"
	}
	return updated.In(now.Location()).Format("2006-01")
}
