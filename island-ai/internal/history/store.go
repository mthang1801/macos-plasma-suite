// Package history keeps each conversation in its own append-only JSONL file.
package history

import (
	"bufio"
	"bytes"
	"cmp"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"syscall"
	"time"
	"unicode/utf8"

	"golang.org/x/sys/unix"
)

var (
	ErrBusy     = errors.New("history: in use by another process")
	ErrUnsafe   = errors.New("history: not a plain file or folder")
	ErrFull     = errors.New("history: full")
	ErrNotFound = errors.New("history: no such conversation or message")
	ErrDamaged  = errors.New("history: damaged")
	ErrInvalid  = errors.New("history: invalid request")
	ErrLocked   = errors.New("history: profile is locked")
	// A file past what a Store writes is not read at all. It is damage too.
	errTooLarge = fmt.Errorf("%w: too large", ErrDamaged)
)

// Limit is the room all conversations of a profile may take.
const Limit = 50 << 20

const (
	maxText  = 512 << 10 // the longest answer the broker keeps; questions are far shorter
	maxItems = 32
	maxName  = 512
	maxField = 1 << 10
	// The longest line there can be: in JSON one byte takes up to six.
	maxLine = 6*(maxText+maxItems*maxName+2*maxField) + maxItems*64 + 1<<10
	// Lines that are not messages may pass Limit by this much: a running answer
	// may have passed it by its own line, and there is 1 MiB besides.
	metaRoom = maxLine + 1<<20
	// No file is written past what can be read back.
	maxChat = Limit + 8<<20
	maxInfo = 4 << 10
	maxSeq  = 1 << 40

	chatSuffix  = ".jsonl"
	profileFile = "profile.json"
	indexFile   = "index.json"
	chatsDir    = "chats"
)

// Item names an attachment. Its content and path are never stored.
type Item struct {
	Name string `json:"name"`
	Kind string `json:"kind"` // image, text, pdf, audio
}

// Message is one question or answer. An ID never changes within its conversation.
type Message struct {
	ID     int
	Role   string // user, assistant
	Text   string
	Items  []Item
	At     time.Time // UTC. For an answer: when it ended
	Millis int64     // answers: how long it took
	Status string    // answers: done, empty, stopped, interrupted, limit (too long)
	Model  string    // answers: safe confirmed model ID from the turn
	Rating string    // answers: "", up, down
	Edited bool      // questions replaced by a later one
	Unsent bool      // closing record of an edit the worker never received
}

// Session points at the CLI session of a conversation.
type Session struct{ Worker, ACP string }

type record struct {
	V      int       `json:"v"`
	Seq    int       `json:"seq"`
	At     time.Time `json:"at"`
	Type   string    `json:"type"`
	Title  string    `json:"title,omitempty"`
	Text   string    `json:"text,omitempty"`
	Items  []Item    `json:"items,omitempty"`
	Model  string    `json:"model,omitempty"`
	Effort string    `json:"effort,omitempty"`
	Millis int64     `json:"millis,omitempty"`
	Status string    `json:"status,omitempty"`
	On     bool      `json:"on,omitempty"`
	Worker string    `json:"worker,omitempty"`
	ACP    string    `json:"acp,omitempty"`
	Msg    int       `json:"msg,omitempty"`
	Value  string    `json:"value,omitempty"`
	Edits  int       `json:"edits,omitempty"`
	Unsent bool      `json:"unsent,omitempty"`
}

// conversation is what the lines of one file add up to.
type conversation struct {
	title, model, effort string
	pinned, archived     bool
	session              Session
	created, updated     time.Time
	seq                  int   // highest number taken or reserved
	question             int   // the question without an answer, or 0
	valid                int   // readable lines
	good                 int64 // length up to the last newline
	damaged              bool
	msgs                 []Message
	users                []int
	answers              map[int]int // answers that have a line, by ID, to their place in msgs
}

type profileInfo struct {
	Format int  `json:"format"`
	Locked bool `json:"locked"`
	Epoch  int  `json:"epoch"`
}

// disk is replaced by tests to inject faults.
type disk struct {
	write    func(*os.File, []byte) (int, error)
	sync     func(*os.File) error
	truncate func(*os.File, int64) error
	stat     func(*os.File, *unix.Stat_t) error
}

var realDisk = disk{(*os.File).Write, (*os.File).Sync, (*os.File).Truncate,
	func(f *os.File, st *unix.Stat_t) error { return unix.Fstat(int(f.Fd()), st) }}

// Store is the one writer of a profile. It is safe for concurrent use.
type Store struct {
	mu      sync.Mutex
	now     func() time.Time
	io      disk
	profile *os.File
	chats   *os.File
	lock    *os.File
	info    profileInfo
	entries map[string]*entry
	used    int64
	running map[string]bool // turns begun here and not yet ended
	dirty   bool            // the index on disk is out of date
	closed  bool
	locked  bool
	saved   bool     // the lock is on disk
	deleted []string // active-profile IDs removed by the latest Delete, DeleteAll, or Purge
}

// Open takes the unlocked profile below dir, or creates one.
func Open(dir string, now func() time.Time) (*Store, error) {
	return openWith(dir, now, realDisk)
}

func openWith(dir string, now func() time.Time, io disk) (*Store, error) {
	if !filepath.IsAbs(dir) {
		return nil, ErrInvalid
	}
	if now == nil {
		now = time.Now
	}
	s := &Store{now: now, io: io, entries: map[string]*entry{}, running: map[string]bool{}}
	root, err := s.openRoot(filepath.Clean(dir))
	if err != nil {
		return nil, err
	}
	// The folder is locked only while a profile is chosen: two first starts must
	// not make two, and a second process must not wait while files are read.
	err = wrap(flock(root, unix.LOCK_EX))
	if err == nil {
		err = s.takeProfile(root)
		flock(root, unix.LOCK_UN)
	}
	root.Close()
	if err != nil {
		s.release()
		return nil, err
	}
	if err := s.scan(); err != nil {
		s.release()
		return nil, err
	}
	return s, nil
}

func (s *Store) openRoot(dir string) (*os.File, error) {
	var missing []string
	for p := dir; p != filepath.Dir(p); p = filepath.Dir(p) {
		if _, err := os.Lstat(p); err == nil {
			break
		}
		missing = append(missing, p)
	}
	if err := os.MkdirAll(dir, 0o700); err != nil {
		if fi, lerr := os.Lstat(dir); lerr == nil && !fi.IsDir() {
			return nil, ErrUnsafe
		}
		return nil, wrap(err)
	}
	// A new folder survives a power cut only once its parent is synced.
	for _, p := range missing {
		parent, err := os.Open(filepath.Dir(p))
		if err != nil {
			return nil, wrap(err)
		}
		err = parent.Sync()
		parent.Close()
		if err != nil {
			return nil, wrap(err)
		}
	}
	fd, err := unix.Open(dir, unix.O_RDONLY|unix.O_DIRECTORY|unix.O_NOFOLLOW|unix.O_CLOEXEC, 0)
	if err != nil {
		return nil, unsafeOr(err)
	}
	root := os.NewFile(uintptr(fd), "history")
	if err := root.Chmod(0o700); err != nil {
		root.Close()
		return nil, wrap(err)
	}
	return root, nil
}

// takeProfile picks the unlocked profile used last and locks it for this process.
func (s *Store) takeProfile(root *os.File) error {
	names, err := dirNames(root)
	if err != nil {
		return err
	}
	type candidate struct {
		name  string
		used  int64
		epoch int
	}
	var open []candidate
	damaged, epoch := false, 0
	for _, name := range names {
		if !validID(name) {
			continue
		}
		dir, err := openDir(root, name)
		if err != nil {
			return err
		}
		info, err := readInfo(dir)
		if errors.Is(err, ErrDamaged) {
			dir.Close()
			damaged = true
			continue
		}
		if err != nil {
			dir.Close()
			return err
		}
		epoch = max(epoch, info.Epoch)
		if !info.Locked {
			open = append(open, candidate{name, lastUse(dir), info.Epoch})
		}
		dir.Close()
	}
	var name string
	switch {
	case len(open) > 0:
		name = slices.MaxFunc(open, func(a, b candidate) int {
			return cmp.Or(cmp.Compare(a.used, b.used), cmp.Compare(a.epoch, b.epoch), strings.Compare(a.name, b.name))
		}).name
	case damaged:
		// It may be the current one. A new profile would hide its conversations.
		return ErrDamaged
	default:
		if name, err = s.createProfile(root, epoch+1); err != nil {
			return err
		}
	}

	if s.profile, err = openDir(root, name); err != nil {
		return err
	}
	if s.lock, err = openFile(s.profile, "lock", unix.O_RDWR|unix.O_CREAT); err != nil {
		return err
	}
	if err := s.lock.Chmod(0o600); err != nil {
		return wrap(err)
	}
	if err := flock(s.lock, unix.LOCK_EX|unix.LOCK_NB); err != nil {
		if errors.Is(err, unix.EWOULDBLOCK) {
			return ErrBusy
		}
		return wrap(err)
	}
	// Whoever held the lock before may have signed out meanwhile.
	if s.info, err = readInfo(s.profile); err != nil {
		return err
	}
	if s.info.Locked {
		s.release()
		return s.takeProfile(root)
	}
	switch err := unix.Mkdirat(int(s.profile.Fd()), chatsDir, 0o700); {
	case err == nil:
		if err := s.io.sync(s.profile); err != nil {
			return wrap(err)
		}
	case !errors.Is(err, unix.EEXIST):
		return wrap(err)
	}
	if s.chats, err = openDir(s.profile, chatsDir); err != nil {
		return err
	}
	for _, dir := range []*os.File{s.profile, s.chats} {
		if err := dir.Chmod(0o700); err != nil {
			return wrap(err)
		}
	}
	return nil
}

// createProfile builds the folder under another name, so that a profile is
// never seen half made.
func (s *Store) createProfile(root *os.File, epoch int) (string, error) {
	name, err := randomID()
	if err != nil {
		return "", err
	}
	tmp := ".new-" + name
	if err := unix.Mkdirat(int(root.Fd()), tmp, 0o700); err != nil {
		return "", wrap(err)
	}
	dir, err := openDir(root, tmp)
	if err != nil {
		return "", err
	}
	defer dir.Close()
	if err := dir.Chmod(0o700); err != nil {
		return "", wrap(err)
	}
	if err := unix.Mkdirat(int(dir.Fd()), chatsDir, 0o700); err != nil {
		return "", wrap(err)
	}
	data, err := json.Marshal(profileInfo{Format: 1, Epoch: epoch})
	if err != nil {
		return "", wrap(err)
	}
	if _, _, err := s.replace(dir, profileFile, data, true); err != nil {
		return "", err
	}
	if err := unix.Renameat(int(root.Fd()), tmp, int(root.Fd()), name); err != nil {
		return "", wrap(err)
	}
	if err := s.io.sync(root); err != nil {
		return "", wrap(err)
	}
	return name, nil
}

func readInfo(dir *os.File) (profileInfo, error) {
	var info profileInfo
	data, err := readWhole(dir, profileFile, maxInfo)
	if errors.Is(err, os.ErrNotExist) {
		return info, ErrDamaged
	}
	if err != nil {
		return info, err
	}
	// A field that is missing or null must not read as unlocked.
	var found struct {
		Format int   `json:"format"`
		Locked *bool `json:"locked"`
		Epoch  *int  `json:"epoch"`
	}
	if json.Unmarshal(data, &found) != nil || found.Format != 1 || found.Locked == nil ||
		found.Epoch == nil || *found.Epoch < 1 || *found.Epoch >= maxSeq {
		return info, ErrDamaged
	}
	return profileInfo{Format: found.Format, Locked: *found.Locked, Epoch: *found.Epoch}, nil
}

// lastUse is when a conversation of the profile last changed.
func lastUse(profile *os.File) int64 {
	chats, err := openDir(profile, chatsDir)
	if err != nil {
		return 0
	}
	defer chats.Close()
	names, err := dirNames(chats)
	if err != nil {
		return 0
	}
	var last int64
	for _, name := range names {
		var st unix.Stat_t
		if _, ok := chatID(name); ok && unix.Fstatat(int(chats.Fd()), name, &st, unix.AT_SYMLINK_NOFOLLOW) == nil {
			last = max(last, st.Mtim.Nano())
		}
	}
	return last
}

// Close writes the index and lets another process take the profile.
func (s *Store) Close() error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.closed {
		return nil
	}
	if s.dirty && !s.locked {
		s.saveIndex(false) // only a cache
	}
	s.closed = true
	s.deleted = nil
	s.release()
	return nil
}

func (s *Store) release() {
	for _, f := range []**os.File{&s.chats, &s.profile, &s.lock} {
		if *f != nil {
			(*f).Close()
			*f = nil
		}
	}
}

func (s *Store) ready() error {
	if s.closed {
		return ErrInvalid
	}
	if s.locked {
		return ErrLocked
	}
	return nil
}

// LockProfile is sign-out. It waits for a running write; after it nothing is
// read or written, and the next Open starts a new profile. It locks every
// profile left unlocked, or the next sign-in would be shown an older one.
func (s *Store) LockProfile() error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.closed {
		return ErrInvalid
	}
	if s.saved {
		return ErrLocked
	}
	// Shut even if the write fails: the person has signed out.
	s.locked = true
	// The others first: until its own lock is written this profile is the one
	// that would be shown.
	others := s.lockOthers()
	if err := errors.Join(others, s.writeLock(s.profile, s.info)); err != nil {
		return err
	}
	s.saved = true
	return nil
}

func (s *Store) writeLock(profile *os.File, info profileInfo) error {
	info.Locked = true
	data, err := json.Marshal(info)
	if err != nil {
		return wrap(err)
	}
	_, _, err = s.replace(profile, profileFile, data, true)
	return err
}

func (s *Store) lockOthers() error {
	root, err := openDir(s.profile, "..")
	if err != nil {
		return err
	}
	defer root.Close()
	// Not while another process chooses a profile.
	if err := flock(root, unix.LOCK_EX); err != nil {
		return wrap(err)
	}
	defer flock(root, unix.LOCK_UN)
	own, err := s.profile.Stat()
	if err != nil {
		return wrap(err)
	}
	names, err := dirNames(root)
	if err != nil {
		return err
	}
	var errs []error
	for _, name := range names {
		if validID(name) {
			errs = append(errs, s.lockOther(root, name, own))
		}
	}
	return errors.Join(errs...)
}

func (s *Store) lockOther(root *os.File, name string, own os.FileInfo) error {
	dir, err := openDir(root, name)
	if err != nil {
		return err
	}
	defer dir.Close()
	if fi, err := dir.Stat(); err != nil || os.SameFile(fi, own) {
		return wrap(err)
	}
	info, err := readInfo(dir)
	switch {
	case errors.Is(err, ErrDamaged):
		return nil // it is never taken for an unlocked one
	case err != nil || info.Locked:
		return err
	}
	return s.writeLock(dir, info)
}

// BeginTurn records a question before it is sent. An empty chat starts a new one.
func (s *Store) BeginTurn(chat, model, effort, text string, items []Item) (string, int, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if err := s.ready(); err != nil {
		return "", 0, err
	}
	return s.beginTurn(chat, model, effort, text, items, 0)
}

// BeginEdit records a new question that replaces an earlier one.
func (s *Store) BeginEdit(chat, model, effort, text string, items []Item, edits int) (string, int, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if err := s.ready(); err != nil {
		return "", 0, err
	}
	if edits <= 0 || chat == "" {
		return "", 0, ErrInvalid
	}
	id, msg, err := s.beginTurn(chat, model, effort, text, items, edits)
	if errors.Is(err, ErrNotFound) {
		return "", 0, ErrInvalid
	}
	return id, msg, err
}

func (s *Store) beginTurn(chat, model, effort, text string, items []Item, edits int) (string, int, error) {
	if len(model) > maxField || len(effort) > maxField || len(text) > maxText || !validItems(items) ||
		(strings.TrimSpace(text) == "" && len(items) == 0) {
		return "", 0, ErrInvalid
	}
	question := record{At: s.now().UTC(), Type: "user", Text: text, Items: items, Model: model, Effort: effort, Edits: edits}
	if chat == "" {
		return s.create(question)
	}
	e, f, _, err := s.writableFor(chat, false, edits)
	if err != nil {
		return "", 0, err
	}
	defer f.Close()
	question.Seq = e.seq + 1
	if question.Seq+1 >= maxSeq {
		return "", 0, ErrDamaged
	}
	data, err := encode(question)
	if err != nil {
		return "", 0, err
	}
	if err := s.room(len(data), Limit); err != nil {
		return "", 0, err
	}
	if err := s.write(e, f, data); err != nil {
		return "", 0, err
	}
	// The next number is kept for the answer.
	e.question, e.seq = question.Seq, question.Seq+1
	e.users = append(e.users, question.Seq)
	e.Model, e.Effort = model, effort
	e.touch(question.At)
	s.running[chat] = true
	return chat, question.Seq, nil
}

func (s *Store) create(question record) (string, int, error) {
	id, err := randomID()
	if err != nil {
		return "", 0, err
	}
	title := titleOf(question.Text, question.Items)
	question.Seq = 2
	var data []byte
	for _, r := range []record{{Seq: 1, At: question.At, Type: "chat", Title: title}, question} {
		line, err := encode(r)
		if err != nil {
			return "", 0, err
		}
		data = append(data, line...)
	}
	if err := s.room(len(data), Limit); err != nil {
		return "", 0, err
	}
	// Renamed into place, so that a conversation never exists half written.
	name := id + chatSuffix
	st, renamed, err := s.replace(s.chats, name, data, true)
	if err != nil {
		if renamed { // the question is not sent
			unix.Unlinkat(int(s.chats.Fd()), name, 0)
			s.io.sync(s.chats)
		}
		return "", 0, err
	}
	s.entries[id] = &entry{
		cached: cached{stamp: stampOf(st), Title: title, Model: question.Model, Effort: question.Effort, Updated: question.At},
		loaded: true, seq: 3, question: 2, users: []int{2},
	}
	s.used += st.Size
	s.running[id] = true
	s.dirty = true
	return id, 2, nil
}

// EndTurn records how the open question was answered.
func (s *Store) EndTurn(chat string, answer Message) (int, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if err := s.ready(); err != nil {
		return 0, err
	}
	switch answer.Status {
	case "done", "empty", "stopped", "interrupted", "limit", "refused":
	default:
		return 0, ErrInvalid
	}
	if len(answer.Text) > maxText || answer.Millis < 0 || !validItems(answer.Items) {
		return 0, ErrInvalid
	}
	at := answer.At
	if at.IsZero() {
		at = s.now()
	}
	// The turn is over, written or not: it must not keep its room, nor stay out
	// of a download as one still running.
	defer delete(s.running, chat)
	e, f, _, err := s.writable(chat, false)
	if err != nil {
		return 0, err
	}
	defer f.Close()
	if e.question == 0 {
		return 0, ErrInvalid
	}
	if e.question+1 >= maxSeq {
		return 0, ErrDamaged
	}
	line := record{Seq: e.question + 1, At: at.UTC(), Type: "answer", Text: answer.Text, Items: answer.Items, Millis: answer.Millis, Status: answer.Status, Unsent: answer.Unsent}
	data, err := encode(line)
	if err != nil {
		return 0, err
	}
	// Not held to Limit: an answer to an accepted question is kept.
	if err := s.write(e, f, data); err != nil {
		return 0, err
	}
	e.question, e.seq = 0, max(e.seq, line.Seq)
	e.touch(line.At)
	return line.Seq, nil
}

// SetSession remembers the CLI session of a conversation.
func (s *Store) SetSession(chat string, v Session) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if err := s.ready(); err != nil {
		return err
	}
	if len(v.Worker) > maxField || len(v.ACP) > maxField {
		return ErrInvalid
	}
	e, f, _, err := s.writable(chat, false)
	if err != nil {
		return err
	}
	defer f.Close()
	if e.session == v {
		return nil
	}
	if err := s.add(e, f, record{Type: "session", Worker: v.Worker, ACP: v.ACP}); err != nil {
		return err
	}
	e.session = v
	return nil
}

// Meta returns a conversation's summary from memory without reading its file.
func (s *Store) Meta(chat string) (Meta, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	e, err := s.entryOf(chat)
	if err != nil {
		return Meta{}, err
	}
	return e.meta(chat), nil
}

// Session returns the zero value for a conversation that never had one.
func (s *Store) Session(chat string) (Session, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	_, c, err := s.load(chat, false)
	if err != nil {
		return Session{}, err
	}
	return c.session, nil
}

// Read returns a conversation. A question that was never answered is followed by
// an empty answer with status "interrupted".
func (s *Store) Read(chat string) (Meta, []Message, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	e, c, err := s.load(chat, true)
	if err != nil {
		return Meta{}, nil, err
	}
	return e.meta(chat), c.msgs, nil
}

// Rate stores a thumb up or down on an answer; "" takes it back.
func (s *Store) Rate(chat string, msg int, value string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if err := s.ready(); err != nil {
		return err
	}
	if value != "" && value != "up" && value != "down" {
		return ErrInvalid
	}
	e, f, c, err := s.writable(chat, true)
	if err != nil {
		return err
	}
	defer f.Close()
	at, ok := c.answers[msg]
	if !ok {
		if slices.ContainsFunc(c.msgs, func(m Message) bool { return m.ID == msg }) {
			return ErrInvalid
		}
		return ErrNotFound
	}
	if c.msgs[at].Rating == value {
		return nil
	}
	return s.add(e, f, record{Type: "rate", Msg: msg, Value: value})
}

// Delete removes conversations. One that is already gone is not an error, and
// one that fails does not keep the others.
func (s *Store) Delete(chats []string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.deleted = nil
	if err := s.ready(); err != nil {
		return err
	}
	return s.remove(chats)
}

// DeleteAll removes every conversation of this profile.
func (s *Store) DeleteAll() error {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.deleted = nil
	if err := s.ready(); err != nil {
		return err
	}
	return s.removeAll()
}

// Purge deletes chats, or every conversation if all is set, also from a profile
// that LockProfile has shut: a deletion confirmed before a sign-out still happens.
func (s *Store) Purge(chats []string, all bool) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.deleted = nil
	if s.closed {
		return ErrInvalid
	}
	if all {
		return s.removeAll()
	}
	return s.remove(chats)
}

// TakeDeleted returns and clears the active-profile conversation IDs removed by
// the latest Delete, DeleteAll, or Purge call.
func (s *Store) TakeDeleted() []string {
	s.mu.Lock()
	defer s.mu.Unlock()
	ids := s.deleted
	s.deleted = nil
	return ids
}

func (s *Store) removeAll() error {
	names, err := dirNames(s.chats)
	if err != nil {
		return err
	}
	// Also those in memory whose file something else has removed.
	chats := slices.Collect(maps.Keys(s.entries))
	for _, name := range names {
		if id, ok := chatID(name); ok {
			chats = append(chats, id)
		}
	}
	slices.Sort(chats)
	removeTemps(s.chats)
	return s.remove(slices.Compact(chats))
}

func (s *Store) remove(chats []string) error {
	var errs []error
	var removed []string
	for _, id := range chats {
		if !validID(id) {
			errs = append(errs, ErrInvalid)
			continue
		}
		err := unix.Unlinkat(int(s.chats.Fd()), id+chatSuffix, 0)
		if err != nil && !errors.Is(err, unix.ENOENT) {
			errs = append(errs, wrap(err))
			continue
		}
		e := s.entries[id]
		if e != nil {
			s.used -= e.Size
			delete(s.entries, id)
		}
		delete(s.running, id)
		if err == nil || (e != nil && !e.unsafe) {
			removed = append(removed, id)
		}
	}
	s.deleted = removed
	if err := s.io.sync(s.chats); err != nil {
		errs = append(errs, wrap(err))
	}
	// At once: the old index still holds the titles.
	if err := s.saveIndex(true); err != nil {
		errs = append(errs, err)
	}
	return errors.Join(errs...)
}

// entryOf finds a conversation that may be opened.
func (s *Store) entryOf(chat string) (*entry, error) {
	if err := s.ready(); err != nil {
		return nil, err
	}
	if !validID(chat) {
		return nil, ErrInvalid
	}
	e := s.entries[chat]
	switch {
	case e == nil:
		return nil, ErrNotFound
	case e.unsafe:
		return nil, ErrUnsafe
	}
	return e, nil
}

func (s *Store) openChat(chat string, flags int) (*os.File, unix.Stat_t, error) {
	var st unix.Stat_t
	f, err := openFile(s.chats, chat+chatSuffix, flags)
	if errors.Is(err, os.ErrNotExist) {
		return nil, st, ErrNotFound
	}
	if err != nil {
		return nil, st, err
	}
	if err := unix.Fstat(int(f.Fd()), &st); err != nil {
		f.Close()
		return nil, st, wrap(err)
	}
	if st.Size > maxChat {
		f.Close()
		return nil, st, errTooLarge
	}
	return f, st, nil
}

// load reads the whole file of a conversation.
func (s *Store) load(chat string, messages bool) (*entry, *conversation, error) {
	e, err := s.entryOf(chat)
	if err != nil {
		return nil, nil, err
	}
	f, st, err := s.openChat(chat, unix.O_RDONLY)
	if err != nil {
		return nil, nil, err
	}
	defer f.Close()
	c, err := parse(io.NewSectionReader(f, 0, st.Size), messages)
	if err != nil {
		return nil, nil, err
	}
	s.apply(e, c, st)
	return e, c, nil
}

// writable opens a conversation for appending. What it knows about the file
// comes from the file itself, never from the index. The conversation is nil if
// the file did not have to be read again and the messages were not asked for.
func (s *Store) writable(chat string, messages bool) (*entry, *os.File, *conversation, error) {
	return s.writableFor(chat, messages, 0)
}

func (s *Store) writableFor(chat string, messages bool, edits int) (*entry, *os.File, *conversation, error) {
	e, err := s.entryOf(chat)
	if err != nil {
		return nil, nil, nil, err
	}
	f, st, err := s.openChat(chat, unix.O_RDWR|unix.O_APPEND)
	if err != nil {
		return nil, nil, nil, err
	}
	var c *conversation
	if messages || !e.loaded || e.stamp != stampOf(st) {
		if c, err = parse(io.NewSectionReader(f, 0, st.Size), messages); err == nil {
			s.apply(e, c, st)
		}
	}
	if err == nil && (e.Damaged || e.broken) {
		err = ErrDamaged
	}
	// A bad edit must not even cut a torn last line.
	if err == nil && edits != 0 {
		if _, ok := slices.BinarySearch(e.users, edits); !ok {
			err = ErrInvalid
		}
	}
	if err == nil && e.torn {
		err = s.cut(e, f)
	}
	if err != nil {
		f.Close()
		return nil, nil, nil, err
	}
	return e, f, c, nil
}

// cut removes what follows the last whole line. The file stays marked as torn
// until the shorter one is on disk.
func (s *Store) cut(e *entry, f *os.File) error {
	err := s.io.truncate(f, e.good)
	if err == nil {
		err = s.io.sync(f)
	}
	s.resize(e, f)
	s.dirty = true
	if err == nil {
		e.torn = false
	}
	return wrap(err)
}

// room refuses data that would take the conversations past most.
func (s *Store) room(data int, most int64) error {
	if s.used+int64(data) > most {
		return ErrFull
	}
	return nil
}

// add appends a line that is not a message.
func (s *Store) add(e *entry, f *os.File, r record) error {
	r.Seq, r.At = e.seq+1, s.now().UTC()
	if r.Seq >= maxSeq {
		return ErrDamaged
	}
	data, err := encode(r)
	if err != nil {
		return err
	}
	if err := s.room(len(data), Limit+metaRoom); err != nil {
		return err
	}
	if err := s.write(e, f, data); err != nil {
		return err
	}
	e.seq = r.Seq
	return nil
}

// write appends one line durably, or leaves the file as it was.
func (s *Store) write(e *entry, f *os.File, data []byte) error {
	size := e.Size
	if size+int64(len(data)) > maxChat {
		return ErrFull
	}
	n, err := s.io.write(f, data)
	if err == nil && n != len(data) {
		err = io.ErrShortWrite
	}
	if err == nil {
		err = s.io.sync(f)
	}
	if err != nil {
		if s.io.truncate(f, size) != nil {
			e.broken = true
		} else if s.io.sync(f) != nil {
			e.good, e.torn = size, true // to be done again before the next append
		}
	}
	s.resize(e, f)
	s.dirty = true
	return wrap(err)
}

// resize notes the state the file has now.
func (s *Store) resize(e *entry, f *os.File) {
	var st unix.Stat_t
	if unix.Fstat(int(f.Fd()), &st) != nil {
		e.loaded = false
		return
	}
	s.used += st.Size - e.Size
	e.stamp = stampOf(st)
}

func encode(r record) ([]byte, error) {
	r.V = 1
	var b bytes.Buffer
	enc := json.NewEncoder(&b)
	enc.SetEscapeHTML(false)
	// Bytes that are not UTF-8 become U+FFFD here.
	if enc.Encode(r) != nil || b.Len() > maxLine {
		return nil, ErrInvalid
	}
	return b.Bytes(), nil
}

// known reports a type this version reads.
func known(kind string) bool {
	switch kind {
	case "chat", "title", "pin", "archive", "session", "user", "answer", "rate":
		return true
	}
	return false
}

func decode(line []byte) (record, bool) {
	var r record
	if json.Unmarshal(line, &r) != nil {
		// A later version may give a field of a new type another shape.
		var head struct {
			V    int    `json:"v"`
			Seq  int    `json:"seq"`
			Type string `json:"type"`
		}
		if json.Unmarshal(line, &head) != nil || known(head.Type) {
			return r, false
		}
		r = record{V: head.V, Seq: head.Seq, Type: head.Type}
	}
	// Nothing of an unknown type is kept, so its fields have no limits of ours.
	return r, r.V == 1 && r.Seq > 0 && r.Seq < maxSeq && r.Type != "" && (!known(r.Type) || r.within())
}

// within reports that a line holds no more than a Store writes. A byte that was
// not UTF-8 reads back as the three of U+FFFD.
func (r *record) within() bool {
	if len(r.Text) > 3*maxText || len(r.Title) > utf8.UTFMax*maxTitle || len(r.Items) > maxItems ||
		len(r.Status) > maxName || len(r.Value) > maxName {
		return false
	}
	for _, field := range []string{r.Model, r.Effort, r.Worker, r.ACP} {
		if len(field) > 3*maxField {
			return false
		}
	}
	for _, item := range r.Items {
		if len(item.Name) > 3*maxName || len(item.Kind) > maxName {
			return false
		}
	}
	return true
}

// nextLine reads up to a newline. Of a line over maxLine it keeps nothing.
func nextLine(r *bufio.Reader, buf []byte) (line []byte, n int64, long, complete bool, err error) {
	line = buf[:0]
	for {
		part, err := r.ReadSlice('\n')
		n += int64(len(part))
		if long = long || len(line)+len(part) > maxLine; !long {
			line = append(line, part...)
		}
		switch {
		case err == nil:
			return line, n, long, true, nil
		case errors.Is(err, io.EOF):
			return line, n, long, false, nil
		case !errors.Is(err, bufio.ErrBufferFull):
			return nil, n, long, false, err
		}
	}
}

// parse reads the lines of a conversation. Without messages it keeps nothing of
// their text.
func parse(src io.Reader, messages bool) (*conversation, error) {
	c := &conversation{}
	if messages {
		c.answers = map[int]int{}
	}
	r := bufio.NewReaderSize(src, 32<<10)
	var buf []byte
	var asked time.Time
	var openModel string
	newMark := -1
	interrupted := func() {
		if messages && c.question != 0 {
			c.msgs = append(c.msgs, Message{ID: c.question + 1, Role: "assistant", Status: "interrupted", At: asked, Model: openModel})
		}
		openModel = ""
	}
	// The date of a conversation never goes back, whatever the clock did.
	touch := func(at time.Time) {
		if at.After(c.updated) {
			c.updated = at
		}
	}
	for {
		line, n, long, complete, err := nextLine(r, buf)
		if err != nil {
			return nil, wrap(err)
		}
		if !complete {
			break
		}
		buf = line
		c.good += n
		v, ok := decode(line)
		// Numbers rise from line to line. Only an answer may take the one its
		// question reserved.
		reserved := v.Type == "answer" && c.question != 0 && v.Seq == c.question+1
		if long || !ok || v.Seq <= c.seq && !reserved {
			c.damaged = true
			continue
		}
		c.valid++
		c.seq = max(c.seq, v.Seq)
		switch v.Type {
		case "chat":
			c.title, c.created = v.Title, v.At.UTC()
		case "title":
			c.title = v.Title
		case "pin":
			c.pinned = v.On
		case "archive":
			c.archived = v.On
		case "session":
			c.session = Session{Worker: v.Worker, ACP: v.ACP}
		case "user":
			interrupted()
			c.users = append(c.users, v.Seq)
			c.question, asked = v.Seq, v.At.UTC()
			c.seq = max(c.seq, v.Seq+1)
			c.model, c.effort = v.Model, v.Effort
			openModel = safeModelID(v.Model)
			touch(asked)
			newMark = -1
			if messages && v.Edits > 0 {
				i, ok := slices.BinarySearchFunc(c.msgs, v.Edits, func(m Message, id int) int {
					return cmp.Compare(m.ID, id)
				})
				if ok && c.msgs[i].Role == "user" && !c.msgs[i].Edited {
					newMark = i
					c.msgs[i].Edited = true
				}
			}
			if messages {
				c.msgs = append(c.msgs, Message{ID: v.Seq, Role: "user", Text: v.Text, Items: v.Items, At: asked})
			}
		case "answer":
			// A failed write only undoes its own mark.
			if v.Unsent && newMark >= 0 && reserved {
				c.msgs[newMark].Edited = false
			}
			model := openModel
			c.question, openModel = 0, ""
			touch(v.At.UTC())
			if messages {
				c.answers[v.Seq] = len(c.msgs)
				c.msgs = append(c.msgs, Message{ID: v.Seq, Role: "assistant", Text: v.Text, Items: v.Items, At: v.At.UTC(), Millis: v.Millis, Status: v.Status, Model: model, Unsent: v.Unsent})
			}
		case "rate":
			if i, ok := c.answers[v.Msg]; ok {
				c.msgs[i].Rating = v.Value
			}
		}
	}
	interrupted()
	return c, nil
}

// replace writes name through a temporary file. It returns the state of the new
// file and whether it is in place, which can be so although a later step failed.
func (s *Store) replace(dir *os.File, name string, data []byte, durable bool) (st unix.Stat_t, renamed bool, err error) {
	random, err := randomID()
	if err != nil {
		return st, false, err
	}
	tmp := "." + random + ".tmp"
	f, err := openFile(dir, tmp, unix.O_WRONLY|unix.O_CREAT|unix.O_EXCL)
	if err != nil {
		return st, false, err
	}
	// Closed last: the state is that after the rename. What is durable is synced
	// by then, and a short index is rejected when read.
	defer f.Close()
	err = f.Chmod(0o600)
	if err == nil {
		var n int
		if n, err = s.io.write(f, data); err == nil && n != len(data) {
			err = io.ErrShortWrite
		}
	}
	if err == nil && durable {
		err = s.io.sync(f)
	}
	if err == nil {
		err = unix.Renameat(int(dir.Fd()), tmp, int(dir.Fd()), name)
	}
	if err != nil {
		unix.Unlinkat(int(dir.Fd()), tmp, 0)
		return st, false, wrap(err)
	}
	if durable {
		err = s.io.sync(dir)
	}
	if err == nil {
		err = s.io.stat(f, &st)
	}
	return st, true, wrap(err)
}

// removeTemps clears what a crash left between writing and renaming.
func removeTemps(dir *os.File) {
	names, _ := dirNames(dir)
	for _, name := range names {
		if strings.HasPrefix(name, ".") && strings.HasSuffix(name, ".tmp") {
			unix.Unlinkat(int(dir.Fd()), name, 0)
		}
	}
}

// openAt never follows a link. Errors carry no path, because file names must
// not reach a log.
func openAt(dir *os.File, name string, flags int) (*os.File, error) {
	for {
		fd, err := unix.Openat(int(dir.Fd()), name, flags|unix.O_NOFOLLOW|unix.O_CLOEXEC|unix.O_NONBLOCK, 0o600)
		if errors.Is(err, unix.EINTR) {
			continue
		}
		if err != nil {
			return nil, unsafeOr(err)
		}
		return os.NewFile(uintptr(fd), "history"), nil
	}
}

func openDir(dir *os.File, name string) (*os.File, error) {
	return openAt(dir, name, unix.O_RDONLY|unix.O_DIRECTORY)
}

func openFile(dir *os.File, name string, flags int) (*os.File, error) {
	f, err := openAt(dir, name, flags)
	if err != nil {
		return nil, err
	}
	if fi, err := f.Stat(); err != nil || !fi.Mode().IsRegular() {
		f.Close()
		return nil, ErrUnsafe
	}
	return f, nil
}

func unsafeOr(err error) error {
	for _, kind := range []syscall.Errno{unix.ELOOP, unix.ENOTDIR, unix.EISDIR, unix.ENXIO} {
		if errors.Is(err, kind) {
			return ErrUnsafe
		}
	}
	return wrap(err)
}

func readWhole(dir *os.File, name string, limit int64) ([]byte, error) {
	f, err := openFile(dir, name, unix.O_RDONLY)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	// A file that says it is too large is not read at all.
	fi, err := f.Stat()
	if err != nil {
		return nil, wrap(err)
	}
	if fi.Size() > limit {
		return nil, ErrDamaged
	}
	data, err := io.ReadAll(io.LimitReader(f, limit+1))
	if err != nil {
		return nil, wrap(err)
	}
	if int64(len(data)) > limit {
		return nil, ErrDamaged
	}
	return data, nil
}

// dirNames lists a folder through its own descriptor, from the start each time.
func dirNames(dir *os.File) ([]string, error) {
	again, err := openDir(dir, ".")
	if err != nil {
		return nil, err
	}
	defer again.Close()
	names, err := again.Readdirnames(-1)
	if err != nil {
		return nil, wrap(err)
	}
	return names, nil
}

func flock(f *os.File, how int) error {
	for {
		if err := unix.Flock(int(f.Fd()), how); !errors.Is(err, unix.EINTR) {
			return err
		}
	}
}

func wrap(err error) error {
	if err == nil {
		return nil
	}
	return fmt.Errorf("history: %w", err)
}

func randomID() (string, error) {
	var b [16]byte
	if _, err := rand.Read(b[:]); err != nil {
		return "", wrap(err)
	}
	return hex.EncodeToString(b[:]), nil
}

// validID accepts the only form of name that may appear in a path.
func validID(id string) bool {
	if len(id) != 32 {
		return false
	}
	for _, c := range []byte(id) {
		if (c < '0' || c > '9') && (c < 'a' || c > 'f') {
			return false
		}
	}
	return true
}

func chatID(name string) (string, bool) {
	id, ok := strings.CutSuffix(name, chatSuffix)
	return id, ok && validID(id)
}

func validItems(items []Item) bool {
	if len(items) > maxItems {
		return false
	}
	for _, item := range items {
		switch item.Kind {
		case "image", "text", "pdf", "audio":
		default:
			return false
		}
		if len(item.Name) > maxName {
			return false
		}
	}
	return true
}

// safeModelID echoes only bounded ASCII IDs from supported model families.
func safeModelID(s string) string {
	if len(s) == 0 || len(s) > 128 || !utf8.ValidString(s) || strings.HasSuffix(s, "-") {
		return ""
	}
	for _, r := range s {
		ok := (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') ||
			(r >= '0' && r <= '9') || r == '.' || r == '_' || r == '-'
		if !ok {
			return ""
		}
	}
	if strings.HasPrefix(s, "gemini-") && len(s) > len("gemini-") {
		return s
	}
	for _, family := range []string{"claude-sonnet", "claude-opus"} {
		if s == family || (strings.HasPrefix(s, family+"-") && len(s) > len(family)+1) {
			return s
		}
	}
	return ""
}
