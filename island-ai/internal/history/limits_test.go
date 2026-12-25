package history

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"reflect"
	"runtime"
	"slices"
	"strings"
	"syscall"
	"testing"
	"time"

	"golang.org/x/sys/unix"
)

// onDisk is what the conversations of the only profile take.
func onDisk(t *testing.T, dir string) (total int64) {
	t.Helper()
	found, err := filepath.Glob(filepath.Join(profileDir(t, dir), "chats", "*.jsonl"))
	if err != nil {
		t.Fatal(err)
	}
	for _, path := range found {
		fi, err := os.Lstat(path)
		if err != nil {
			t.Fatal(err)
		}
		total += fi.Size()
	}
	return total
}

var longestAnswer = Message{Text: strings.Repeat("\x01", maxText), Status: "done"}

// Only the question must fit. Its answer may then take the store past Limit,
// after which no question is taken and everything else still works.
func TestRunningAnswerMayPassTheLimit(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	chat, _ := ask(t, s, "", "một")
	answer := reply(t, s, chat, "hai")
	other, _ := ask(t, s, "", "ba")
	reply(t, s, other, "bốn")
	closeStore(t, s)
	big := filler(t, dir, 49<<20-onDisk(t, dir))
	s = open(t, dir, c)
	ask(t, s, chat, "ở 49 MiB")
	if _, err := s.EndTurn(chat, longestAnswer); err != nil {
		t.Fatal("the answer:", err)
	}
	if over := onDisk(t, dir) - Limit; over <= 1<<20 {
		t.Fatal("not past the limit:", over)
	}
	full := func() {
		t.Helper()
		for _, id := range []string{chat, ""} {
			if _, _, err := s.BeginTurn(id, "m", "e", "nữa", nil); !errors.Is(err, ErrFull) {
				t.Fatalf("BeginTurn = %v, want ErrFull", err)
			}
		}
	}
	changes := func() {
		t.Helper()
		for what, err := range map[string]error{
			"Rename":      s.Rename(chat, "tên mới"),
			"SetPinned":   s.SetPinned(chat, true),
			"SetArchived": s.SetArchived([]string{chat}, true),
			"SetSession":  s.SetSession(chat, Session{Worker: "w", ACP: "a"}),
			"Rate":        s.Rate(chat, answer, "up"),
		} {
			if err != nil {
				t.Errorf("%s when past the limit = %v", what, err)
			}
		}
	}
	full()
	changes()
	closeStore(t, s)

	// Reopened, with a line torn by a crash at the end.
	path := chatPath(t, dir, chat)
	put(t, path, append(contents(t, path), `{"v":1,"seq":99,"type":"ren`...))
	s = open(t, dir, c)
	meta, msgs := read(t, s, chat)
	if meta.Title != "tên mới" || !meta.Pinned || !meta.Archived || len(msgs) != 4 || msgs[3].Text != longestAnswer.Text {
		t.Fatalf("reopened: %q %v %v, %d messages", meta.Title, meta.Pinned, meta.Archived, len(msgs))
	}
	full()
	changes()
	if err := s.Delete([]string{other}); err != nil {
		t.Fatal("Delete:", err)
	}
	full()
	if err := s.Delete([]string{big}); err != nil {
		t.Fatal(err)
	}
	ask(t, s, chat, "lại hỏi được")
}

// A turn cut off by a crash at a full store is recovered.
func TestOpenTurnOfAFullStoreIsRecovered(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	chat, _ := ask(t, s, "", "một")
	reply(t, s, chat, "hai")
	closeStore(t, s)
	big := filler(t, dir, Limit-onDisk(t, dir)-4<<10)
	s = open(t, dir, c)
	ask(t, s, chat, "hỏi")
	closeStore(t, s)
	filler := filepath.Join(profileDir(t, dir), "chats", big+".jsonl")
	if err := os.Truncate(filler, Limit+2<<20); err != nil {
		t.Fatal(err)
	}
	s = open(t, dir, c)
	if _, msgs := read(t, s, chat); len(msgs) != 4 || msgs[3].Status != "interrupted" {
		t.Fatalf("%d messages", len(msgs))
	}
	if err := s.Rename(chat, "tên"); err != nil {
		t.Fatal(err)
	}
	if err := s.Delete([]string{chat}); err != nil {
		t.Fatal(err)
	}
}

// The question is taken when it fits, to the byte.
func TestQuestionFitsToTheByte(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	chat, _ := ask(t, s, "", "một")
	reply(t, s, chat, "hai")
	before := onDisk(t, dir)
	if _, _, err := s.BeginTurn(chat, "m", "e", "ba", nil); err != nil {
		t.Fatal(err)
	}
	size := onDisk(t, dir) - before
	reply(t, s, chat, "bốn")
	closeStore(t, s)
	id := filler(t, dir, Limit-onDisk(t, dir)-size+1)
	s = open(t, dir, c)
	if _, _, err := s.BeginTurn(chat, "m", "e", "ba", nil); !errors.Is(err, ErrFull) {
		t.Fatalf("one byte too many: %v", err)
	}
	if err := os.Truncate(filepath.Join(profileDir(t, dir), "chats", id+".jsonl"), Limit-(onDisk(t, dir)-fileSize(t, dir, id))-size); err != nil {
		t.Fatal(err)
	}
	closeStore(t, s)
	s = open(t, dir, c)
	if _, _, err := s.BeginTurn(chat, "m", "e", "ba", nil); err != nil {
		t.Fatalf("exactly enough: %v", err)
	}
}

func fileSize(t *testing.T, dir, id string) int64 {
	t.Helper()
	fi, err := os.Lstat(filepath.Join(profileDir(t, dir), "chats", id+".jsonl"))
	if err != nil {
		t.Fatal(err)
	}
	return fi.Size()
}

func TestMetadataPassesTheLimitByOneMiBAtMost(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	chat, _ := ask(t, s, "", "một")
	answer := reply(t, s, chat, "hai")
	closeStore(t, s)
	const over = Limit + metaRoom
	filler(t, dir, over-onDisk(t, dir)-2000)
	s = open(t, dir, c)
	changes := []func(i int) error{
		func(i int) error { return s.Rename(chat, strings.Repeat("đ", 70)+fmt.Sprint(i)) },
		func(i int) error { return s.SetPinned(chat, i%2 == 0) },
		func(i int) error { return s.SetArchived([]string{chat}, i%2 == 0) },
		func(i int) error { return s.SetSession(chat, Session{Worker: fmt.Sprint(i), ACP: "a"}) },
		func(i int) error { return s.Rate(chat, answer, []string{"up", "down"}[i%2]) },
	}
	for n, change := range changes {
		var err error
		for i := 0; i < 100 && err == nil; i++ {
			err = change(i)
		}
		if !errors.Is(err, ErrFull) {
			t.Errorf("change %d = %v, want ErrFull", n, err)
		}
	}
	if used := onDisk(t, dir); used > over {
		t.Fatalf("%d bytes past the allowance", used-over)
	}
	if err := s.Delete([]string{chat}); err != nil {
		t.Fatalf("Delete when full = %v", err)
	}
	if err := s.DeleteAll(); err != nil {
		t.Fatalf("DeleteAll when full = %v", err)
	}
}

func TestLargestInputIsAccepted(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	// Control characters and bytes that are not UTF-8 both grow six times in
	// JSON; the latter also read back three times as long.
	for _, b := range []string{"\x01", "\xff"} {
		items := slices.Repeat([]Item{{Name: strings.Repeat(b, maxName), Kind: "image"}}, maxItems)
		field := strings.Repeat(b, maxField)
		chat, _, err := s.BeginTurn("", field, field, strings.Repeat(b, maxText), items)
		if err != nil {
			t.Fatalf("BeginTurn: %v", err)
		}
		answer := longestAnswer
		answer.Text, answer.Items = strings.Repeat(b, maxText), items
		if _, err := s.EndTurn(chat, answer); err != nil {
			t.Fatalf("EndTurn: %v", err)
		}
		if err := s.SetSession(chat, Session{Worker: field, ACP: field}); err != nil {
			t.Fatalf("SetSession: %v", err)
		}
		for _, l := range lines(contents(t, chatPath(t, dir, chat))) {
			if len(l) > maxLine {
				t.Fatalf("line of %d bytes", len(l))
			}
		}
		meta, msgs := read(t, s, chat)
		if meta.Damaged || len(msgs) != 2 {
			t.Fatalf("damaged %v, %d messages", meta.Damaged, len(msgs))
		}
	}
}

func TestLinesBeyondTheLimitsAreDamage(t *testing.T) {
	long := func(n int) string { return strings.Repeat("a", n) }
	items := func(n int, name, kind string) string {
		data, _ := json.Marshal(slices.Repeat([]Item{{Name: name, Kind: kind}}, n))
		return string(data)
	}
	for name, rest := range map[string]string{
		"long text":   `"type":"user","text":"` + long(3*maxText+1) + `"`,
		"long answer": `"type":"answer","text":"` + long(3*maxText+1) + `"`,
		"many items":  `"type":"user","items":` + items(maxItems+1, "a", "text"),
		"long name":   `"type":"user","items":` + items(1, long(3*maxName+1), "text"),
		"long kind":   `"type":"user","items":` + items(1, "a", long(maxName+1)),
		"long title":  `"type":"title","title":"` + long(321) + `"`,
		"long model":  `"type":"user","model":"` + long(3*maxField+1) + `"`,
		"long effort": `"type":"user","effort":"` + long(3*maxField+1) + `"`,
		"long worker": `"type":"session","worker":"` + long(3*maxField+1) + `"`,
		"long acp":    `"type":"session","acp":"` + long(3*maxField+1) + `"`,
		"long status": `"type":"answer","status":"` + long(maxName+1) + `"`,
		"long value":  `"type":"rate","msg":1,"value":"` + long(maxName+1) + `"`,
	} {
		dir, c := t.TempDir(), newClock()
		s := open(t, dir, c)
		chat, _ := ask(t, s, "", "một")
		path := chatPath(t, dir, chat)
		put(t, path, append(contents(t, path), `{"v":1,"seq":9,"at":"2026-12-23T00:00:00Z",`+rest+"}\n"...))
		meta, msgs := read(t, s, chat)
		if !meta.Damaged || len(msgs) != 2 || meta.Title != "một" {
			t.Errorf("%s: damaged %v, %d messages, title of %d bytes", name, meta.Damaged, len(msgs), len(meta.Title))
		}
	}
}

func allocated(f func()) uint64 {
	var before, after runtime.MemStats
	runtime.ReadMemStats(&before)
	f()
	runtime.ReadMemStats(&after)
	return after.TotalAlloc - before.TotalAlloc
}

func TestHugeIndexIsNotRead(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	ask(t, s, "", "một")
	closeStore(t, s)
	if err := os.Truncate(filepath.Join(profileDir(t, dir), "index.json"), 1<<30); err != nil {
		t.Fatal(err)
	}
	var got uint64
	got = allocated(func() { s = open(t, dir, c) })
	if got > 2<<20 {
		t.Fatalf("Open allocated %d bytes", got)
	}
	wantTitles(t, list(t, s, Query{}).Rows, "một")
}

// forged opens a store whose index was changed by hand and returns its titles.
func forged(t *testing.T, dir string, c *clock, change func([]byte) []byte) []string {
	t.Helper()
	index := filepath.Join(profileDir(t, dir), "index.json")
	before := contents(t, index)
	after := change(slices.Clone(before))
	if bytes.Equal(before, after) {
		t.Fatal("the index was not changed, so this proves nothing")
	}
	put(t, index, after)
	s := open(t, dir, c)
	defer closeStore(t, s)
	return titles(list(t, s, Query{}).Rows)
}

func TestIndexThatCannotBeOursIsRejected(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	ask(t, s, "", "trong tệp")
	closeStore(t, s)
	lie := func(data []byte) []byte {
		return bytes.Replace(data, []byte("trong tệp"), []byte("giả"), 1)
	}
	for name, change := range map[string]func([]byte) []byte{
		"a name that is not an ID": func(data []byte) []byte {
			return bytes.Replace(lie(data), []byte(`"chats":{`), []byte(`"chats":{"../x":{"size":1},`), 1)
		},
		"an empty entry": func(data []byte) []byte {
			return bytes.Replace(lie(data), []byte(`"chats":{`), []byte(`"chats":{"`+strings.Repeat("a", 32)+`":null,`), 1)
		},
		"larger than 4 MiB": func(data []byte) []byte {
			return append(lie(data), bytes.Repeat([]byte(" "), 4<<20)...)
		},
	} {
		if got := forged(t, dir, c, change); !slices.Equal(got, []string{"trong tệp"}) {
			t.Errorf("index with %s: %q", name, got)
		}
	}
}

func TestIndexDisagreementIsRepaired(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	chat, _ := ask(t, s, "", "một")
	closeStore(t, s)
	want := Meta{ID: chat, Title: "một", Model: "gemini-pro", Effort: "high", Updated: c.now()}
	index := filepath.Join(profileDir(t, dir), "index.json")
	for field, change := range map[string][2]string{
		"model":    {`"model":"gemini-pro"`, `"model":"khác"`},
		"effort":   {`"effort":"high"`, `"effort":"khác"`},
		"pinned":   {`"title":`, `"pinned":true,"title":`},
		"archived": {`"title":`, `"archived":true,"title":`},
	} {
		data := contents(t, index)
		if !bytes.Contains(data, []byte(change[0])) {
			t.Fatalf("%s: nothing to change in %s", field, data)
		}
		put(t, index, bytes.Replace(data, []byte(change[0]), []byte(change[1]), 1))
		s := open(t, dir, c)
		read(t, s, chat) // the file corrects what is in memory
		closeStore(t, s)
		s = open(t, dir, c)
		rows := append(list(t, s, Query{}).Rows, list(t, s, Query{Archived: true}).Rows...)
		if len(rows) != 1 || rows[0] != want {
			t.Errorf("%s: %+v", field, rows)
		}
		closeStore(t, s)
	}
}

func TestReplacedFileWinsOverTheIndex(t *testing.T) {
	for _, how := range []string{"rewritten in place", "replaced by another file"} {
		dir, c := t.TempDir(), newClock()
		s := open(t, dir, c)
		chat, _ := ask(t, s, "", "cũ rích")
		closeStore(t, s)
		path := chatPath(t, dir, chat)
		before, err := os.Stat(path)
		if err != nil {
			t.Fatal(err)
		}
		data := bytes.ReplaceAll(contents(t, path), []byte("cũ rích"), []byte("mới tinh")[:len("cũ rích")])
		time.Sleep(20 * time.Millisecond) // past the tick of the file system clock
		target := path
		if how == "replaced by another file" {
			target = path + ".copy"
		}
		put(t, target, data)
		if err := os.Chtimes(target, before.ModTime(), before.ModTime()); err != nil {
			t.Fatal(err)
		}
		if err := os.Rename(target, path); err != nil {
			t.Fatal(err)
		}
		after, err := os.Stat(path)
		if err != nil || after.Size() != before.Size() || !after.ModTime().Equal(before.ModTime()) {
			t.Fatal("size or time differ, so this proves nothing", err)
		}
		s = open(t, dir, c)
		if got := titles(list(t, s, Query{}).Rows); got[0] == "cũ rích" {
			t.Errorf("%s: the index won with %q", how, got)
		}
	}
}

func TestEmptyOrOversizedFileIsNeverTakenFromTheIndex(t *testing.T) {
	for name, size := range map[string]int64{"empty": 0, "oversized": maxChat + 1} {
		dir, c := t.TempDir(), newClock()
		closeStore(t, open(t, dir, c))
		id := filler(t, dir, size)
		closeStore(t, open(t, dir, c))
		var st unix.Stat_t
		if err := unix.Stat(filepath.Join(profileDir(t, dir), "chats", id+".jsonl"), &st); err != nil {
			t.Fatal(err)
		}
		got := forged(t, dir, c, func([]byte) []byte {
			return fmt.Appendf(nil, `{"v":1,"chats":{%q:{"size":%d,"mtime":%d,"ino":%d,"ctime":%d,"title":"giả","updated":"2026-12-23T00:00:00Z"}}}`,
				id, st.Size, st.Mtim.Nano(), st.Ino, st.Ctim.Nano())
		})
		if !slices.Equal(got, []string{""}) {
			t.Errorf("%s file: %q", name, got)
		}
	}
}

func TestUpdatedNeverGoesBack(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	chat, _ := ask(t, s, "", "một")
	latest := c.now()
	check := func(when string) {
		t.Helper()
		if meta, _ := read(t, s, chat); !meta.Updated.Equal(latest) {
			t.Fatalf("%s: updated %v, want %v", when, meta.Updated, latest)
		}
		if rows := list(t, s, Query{}).Rows; !rows[0].Updated.Equal(latest) {
			t.Fatalf("%s: listed %v, want %v", when, rows[0].Updated, latest)
		}
	}
	c.add(-time.Hour)
	reply(t, s, chat, "hai")
	check("an answer with the clock set back")
	ask(t, s, chat, "ba")
	check("a question with the clock set back")
	if _, err := s.EndTurn(chat, Message{Status: "done", At: latest.Add(-24 * time.Hour)}); err != nil {
		t.Fatal(err)
	}
	closeStore(t, s)
	s = open(t, dir, c)
	check("after reopening")
	// The messages keep their own times.
	if _, msgs := read(t, s, chat); !msgs[1].At.Equal(latest.Add(-time.Hour)) {
		t.Fatalf("answer at %v", msgs[1].At)
	}
}

func TestFallingOrRepeatedNumbersAreDamage(t *testing.T) {
	line := func(seq int, kind string) string {
		return fmt.Sprintf(`{"v":1,"seq":%d,"at":"2026-12-23T00:00:00Z","type":%q,"text":"thêm"}`+"\n", seq, kind)
	}
	// The file holds chat 1, user 2, answer 3, user 4; 5 is reserved.
	for name, tail := range map[string]string{
		"a question twice":             line(4, "user"),
		"a question on a reserved one": line(5, "user"),
		"falling":                      line(2, "user"),
		"an old answer again":          line(3, "answer"),
		"the open answer twice":        line(5, "answer") + line(5, "answer"),
		"unknown type, falling":        line(1, "later"),
		"metadata, repeated":           line(4, "pin"),
	} {
		dir, c := t.TempDir(), newClock()
		s := open(t, dir, c)
		chat, _ := ask(t, s, "", "một")
		reply(t, s, chat, "hai")
		ask(t, s, chat, "ba")
		path := chatPath(t, dir, chat)
		put(t, path, append(contents(t, path), tail...))
		meta, msgs := read(t, s, chat)
		if !meta.Damaged {
			t.Errorf("%s: not damaged: %+v", name, msgs)
		}
		uniqueIDs(t, msgs)
	}
}

func TestNoNumberReachesTheMaximum(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	chat, _ := ask(t, s, "", "một")
	reply(t, s, chat, "hai")
	path := chatPath(t, dir, chat)
	put(t, path, append(contents(t, path), fmt.Sprintf(`{"v":1,"seq":%d,"type":"later"}`+"\n", maxSeq-2)...))
	before := contents(t, path)
	// The answer would be numbered maxSeq, which reads as damage.
	if _, _, err := s.BeginTurn(chat, "m", "e", "ba", nil); !errors.Is(err, ErrDamaged) {
		t.Fatalf("BeginTurn = %v", err)
	}
	if !bytes.Equal(before, contents(t, path)) {
		t.Fatal("the file changed")
	}
	if err := s.Rename(chat, "tên"); err != nil {
		t.Fatal(err)
	}
	if err := s.Rename(chat, "tên khác"); !errors.Is(err, ErrDamaged) {
		t.Fatalf("Rename = %v", err)
	}
	if meta, _ := read(t, s, chat); meta.Damaged {
		t.Fatal("damaged")
	}
}

// failOnce makes the sync with the given number fail.
func failOnce(s *Store, number int) (truncations *int) {
	real := s.io
	syncs, cuts := 0, 0
	s.io.sync = func(f *os.File) error {
		if syncs++; syncs == number {
			return syscall.EIO
		}
		return real.sync(f)
	}
	s.io.truncate = func(f *os.File, size int64) error {
		cuts++
		return real.truncate(f, size)
	}
	return &cuts
}

func TestCutIsRepeatedUntilItIsSynced(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	chat, _ := ask(t, s, "", "một")
	reply(t, s, chat, "hai")
	path := chatPath(t, dir, chat)
	put(t, path, append(contents(t, path), "rách"...))
	truncations := failOnce(s, 1)
	if _, _, err := s.BeginTurn(chat, "m", "e", "ba", nil); !errors.Is(err, syscall.EIO) {
		t.Fatalf("BeginTurn = %v", err)
	}
	// Reading does not settle it: the shorter file may not be on disk.
	read(t, s, chat)
	*truncations = 0
	ask(t, s, chat, "ba")
	if *truncations != 1 {
		t.Fatalf("%d truncations before the append", *truncations)
	}
	ask(t, s, chat, "bốn")
	if *truncations != 1 {
		t.Fatal("truncated again after it was synced")
	}
}

func TestRestoreIsRepeatedUntilItIsSynced(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	chat, _ := ask(t, s, "", "một")
	reply(t, s, chat, "hai")
	real := s.io
	s.io.sync = func(*os.File) error { return syscall.EIO }
	if _, _, err := s.BeginTurn(chat, "m", "e", "ba", nil); !errors.Is(err, syscall.EIO) {
		t.Fatalf("BeginTurn = %v", err)
	}
	s.io = real
	truncations := failOnce(s, 0)
	ask(t, s, chat, "ba")
	if *truncations != 1 {
		t.Fatalf("%d truncations before the append", *truncations)
	}
	_, msgs := read(t, s, chat)
	wantTexts(t, msgs, "một", "hai", "ba", "(interrupted)")
}

// recordingDisk notes which folders were synced.
func recordingDisk(synced *[]uint64) disk {
	d := realDisk
	d.sync = func(f *os.File) error {
		var st unix.Stat_t
		if unix.Fstat(int(f.Fd()), &st) == nil && st.Mode&unix.S_IFMT == unix.S_IFDIR {
			*synced = append(*synced, st.Ino)
		}
		return f.Sync()
	}
	return d
}

func inode(t *testing.T, path string) uint64 {
	t.Helper()
	var st unix.Stat_t
	if err := unix.Stat(path, &st); err != nil {
		t.Fatal(err)
	}
	return st.Ino
}

func TestRemadeChatFolderIsSynced(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	closeStore(t, open(t, dir, c))
	profile := profileDir(t, dir)
	if err := os.Remove(filepath.Join(profile, "chats")); err != nil {
		t.Fatal(err)
	}
	var synced []uint64
	s, err := openWith(dir, c.now, recordingDisk(&synced))
	if err != nil {
		t.Fatal(err)
	}
	defer closeStore(t, s)
	if !slices.Contains(synced, inode(t, profile)) {
		t.Fatal("the folder that holds the new chats folder was not synced")
	}
}

func TestNewChatIsRemovedWhenItCannotBeStated(t *testing.T) {
	dir := t.TempDir()
	s := open(t, dir, newClock())
	var synced []uint64
	s.io = recordingDisk(&synced)
	s.io.stat = func(*os.File, *unix.Stat_t) error { return syscall.EIO }
	if _, _, err := s.BeginTurn("", "m", "e", "x", nil); !errors.Is(err, syscall.EIO) {
		t.Fatalf("BeginTurn = %v", err)
	}
	chats := filepath.Join(profileDir(t, dir), "chats")
	if found, _ := filepath.Glob(filepath.Join(chats, "*")); len(found) != 0 {
		t.Fatalf("chat folder = %q", found)
	}
	// Once for the new file and once for its removal.
	if want := []uint64{inode(t, chats), inode(t, chats)}; !slices.Equal(synced, want) {
		t.Fatalf("synced folders %v, want %v", synced, want)
	}
}

func TestOtherProcessIsRefusedWhileFilesAreRead(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	ask(t, s, "", "một")
	closeStore(t, s)
	if err := os.Remove(filepath.Join(profileDir(t, dir), "index.json")); err != nil {
		t.Fatal(err)
	}
	// The first store stops while it writes the index, at the end of its scan.
	scanning, resume := make(chan struct{}), make(chan struct{})
	slow := realDisk
	slow.write = func(f *os.File, p []byte) (int, error) {
		close(scanning)
		<-resume
		return f.Write(p)
	}
	first := make(chan *Store)
	go func() {
		s, err := openWith(dir, c.now, slow)
		if err != nil {
			t.Error(err)
		}
		first <- s
	}()
	<-scanning
	second := make(chan error, 1)
	go func() {
		s, err := Open(dir, c.now)
		if err == nil {
			s.Close()
		}
		second <- err
	}()
	select {
	case err := <-second:
		if !errors.Is(err, ErrBusy) {
			t.Errorf("Open = %v", err)
		}
	case <-time.After(5 * time.Second):
		t.Error("the second Open waits for the first to finish reading")
	}
	close(resume)
	if s := <-first; s != nil {
		closeStore(t, s)
	}
}

func TestScanForMetadataBuildsNoMessages(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	chat, _ := ask(t, s, "", "một")
	if err := s.Rate(chat, reply(t, s, chat, "hai"), "up"); err != nil {
		t.Fatal(err)
	}
	ask(t, s, chat, "ba")
	data := contents(t, chatPath(t, dir, chat))
	full, err := parse(bytes.NewReader(data), true)
	if err != nil {
		t.Fatal(err)
	}
	bare, err := parse(bytes.NewReader(data), false)
	if err != nil {
		t.Fatal(err)
	}
	if len(full.msgs) != 4 || bare.msgs != nil || bare.answers != nil {
		t.Fatalf("messages %d, %d and %v", len(full.msgs), len(bare.msgs), bare.answers)
	}
	full.msgs, full.answers = nil, nil
	if !reflect.DeepEqual(full, bare) {
		t.Fatalf("the two scans differ: %+v and %+v", full, bare)
	}
}

func TestLimitsDoNotBindLaterTypes(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	chat, _ := ask(t, s, "", "một")
	path := chatPath(t, dir, chat)
	long := strings.Repeat("a", 3*maxText+1) // past every field, two in a line
	put(t, path, append(contents(t, path), fmt.Sprintf(
		`{"v":1,"seq":9,"type":"later","text":%q,"value":%q}`+"\n"+`{"v":1,"seq":10,"type":"cut","title":%q}`+"\n", long, long, long)...))
	meta, msgs := read(t, s, chat)
	if meta.Damaged || meta.Title != "một" || len(msgs) != 2 {
		t.Fatalf("damaged %v, title of %d bytes, %d messages", meta.Damaged, len(meta.Title), len(msgs))
	}
}
