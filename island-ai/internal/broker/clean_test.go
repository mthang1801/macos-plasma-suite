package broker

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

// cleanerStub stands in for the removal of the CLI's copies.
type cleanerStub struct {
	mu       sync.Mutex
	rig      *cliRig
	calls    [][]Copy
	overlap  bool // a run of the CLI was on or starting while it ran
	stopped  int  // calls that were told to end
	fail     bool
	release  chan struct{} // if set, a call waits for it
	arrivals chan struct{}
	linger   time.Duration // how long a call takes to end once told to
	early    int           // runs that had been started when such a call returned
	onCall   func(n int)   // run in the nth call, from 1
	forget   *forgetter
}

func (f *cleanerStub) clean(ctx context.Context, copies []Copy) []bool {
	f.mu.Lock()
	rig, release := f.rig, f.release
	f.mu.Unlock()
	alive := func() (yes bool) {
		if rig == nil {
			return false
		}
		rig.mu.Lock()
		defer rig.mu.Unlock()
		for _, run := range rig.runs {
			select {
			case <-run.done:
			default:
				yes = true
			}
		}
		return yes
	}
	before := alive()
	f.mu.Lock()
	f.calls = append(f.calls, slices.Clone(copies))
	f.overlap = f.overlap || before
	n, onCall, linger := len(f.calls), f.onCall, f.linger
	f.mu.Unlock()
	if onCall != nil {
		onCall(n)
	}
	select {
	case f.arrivals <- struct{}{}:
	default:
	}
	if release != nil {
		select {
		case <-release:
		case <-ctx.Done():
		}
	}
	if ctx.Err() != nil && linger > 0 {
		time.Sleep(linger)
		started := rig.started()
		f.mu.Lock()
		f.early += started
		f.mu.Unlock()
	}
	after := alive()
	f.mu.Lock()
	defer f.mu.Unlock()
	f.overlap = f.overlap || after
	gone := make([]bool, len(copies))
	if ctx.Err() != nil {
		f.stopped++
		return gone
	}
	for i := range gone {
		gone[i] = !f.fail
	}
	return gone
}

// hold makes the calls from now on wait until release, or until they are told
// to end.
func (f *cleanerStub) hold() (release func()) {
	f.mu.Lock()
	defer f.mu.Unlock()
	ch := make(chan struct{})
	f.release = ch
	return sync.OnceFunc(func() {
		f.mu.Lock()
		f.release = nil
		f.mu.Unlock()
		close(ch)
	})
}

func (f *cleanerStub) failing(yes bool) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.fail = yes
}

// asked lists what every call was given.
func (f *cleanerStub) asked() [][]Copy {
	f.mu.Lock()
	defer f.mu.Unlock()
	return slices.Clone(f.calls)
}

func (f *cleanerStub) ids() (all []string) {
	for _, call := range f.asked() {
		for _, c := range call {
			all = append(all, c.ID)
		}
	}
	return all
}

func (f *cleanerStub) sound(t *testing.T) {
	t.Helper()
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.overlap {
		t.Error("a removal and a run of the CLI shared the home")
	}
}

func newCleanRig(t *testing.T, state string) (*cliRig, *cleanerStub) {
	t.Helper()
	forget := &forgetter{}
	f := &cleanerStub{arrivals: make(chan struct{}, 64), forget: forget}
	r := newCLIRig(t, newScriptAgent(t), state, func(c *Config) {
		c.Desktop = &Desktop{Forget: forget.forget, Clean: f.clean}
	})
	f.mu.Lock()
	f.rig = r
	f.mu.Unlock()
	t.Cleanup(func() { f.sound(t) })
	return r, f
}

type copiesView struct{ Unclean, Cleaning bool }

func (r *cliRig) copies() (v copiesView) {
	r.t.Helper()
	raw, derr, err := r.dispatchTimed("poll:0:0")
	if err != nil || derr != nil {
		r.t.Fatal(err, derr)
	}
	if err := json.Unmarshal([]byte(raw), &v); err != nil {
		r.t.Fatal(err)
	}
	return v
}

func (r *cliRig) await(what string, done func() bool) {
	r.t.Helper()
	for deadline := time.Now().Add(5 * time.Second); !done(); time.Sleep(time.Millisecond) {
		if time.Now().After(deadline) {
			r.t.Fatal("never ", what, ": ", r.log(), r.kept("clean.json"))
		}
	}
}

// settled waits until nothing is being removed.
func (r *cliRig) settled() {
	r.t.Helper()
	r.await("settled", func() bool { return !r.copies().Cleaning })
}

// quiet is a moment in which nothing may begin.
func quiet() { time.Sleep(30 * time.Millisecond) }

func (r *cliRig) delete(chats ...string) chatReply {
	r.t.Helper()
	ids, _ := json.Marshal(chats)
	return r.must(fmt.Sprintf(`chat-delete:{"IDs":%s,"Run":%q}`, ids, r.state_().Run))
}

// stored writes a conversation that names session, without a run.
func (r *cliRig) stored(session string) string {
	r.t.Helper()
	r.state_() // the history is open
	return r.old(r.tr.worker, session, "hỏi "+session, "đáp")
}

func copyOf(ids ...string) (all []Copy) {
	for _, id := range ids {
		all = append(all, Copy{ID: id})
	}
	return all
}

func TestDeletedConversationIsCleaned(t *testing.T) {
	r, f := newCleanRig(t, "")
	chat := r.stored("abc-1")
	other := r.stored("abc-2")
	r.delete(chat)
	r.await("asked", func() bool { return len(f.asked()) == 1 })
	r.settled()
	if got := f.asked(); !slices.Equal(got[0], copyOf("abc-1")) {
		t.Fatal(got)
	}
	if kept := r.kept("clean.json"); kept != "" {
		t.Error("still queued:", kept)
	}
	if v := r.copies(); v.Unclean || r.started() != 0 {
		t.Error(v, r.started())
	}
	if len(r.chats()) != 1 || r.chats()[0].ID != other {
		t.Error(r.chats())
	}
}

// The clean run and the CLI's run share the home.
func TestCleanWaitsForTheRun(t *testing.T) {
	r, f := newCleanRig(t, "")
	chat := r.answer("một").Chat
	r.must("chat-new")
	r.delete(chat)
	quiet()
	if n := len(f.asked()); n != 0 || r.copies().Cleaning {
		t.Fatal("removed beside the run:", n)
	}
	// The queue is on disk, for this user only, and holds no text.
	info, err := os.Stat(filepath.Join(r.state, "island-ai", "clean.json"))
	if err != nil || info.Mode().Perm() != 0600 {
		t.Fatal(err, info)
	}
	if kept := r.kept("clean.json"); !strings.Contains(kept, `"s1"`) || strings.Contains(kept, "một") {
		t.Fatal(kept)
	}
	r.release()
	r.await("asked", func() bool { return len(f.asked()) == 1 })
	r.settled()
	if got := f.ids(); !slices.Equal(got, []string{"s1"}) || r.kept("clean.json") != "" {
		t.Fatal(got, r.kept("clean.json"))
	}
}

// A message is not held up by a removal: the removal is stopped and done later.
func TestStartStopsAClean(t *testing.T) {
	r, f := newCleanRig(t, "")
	chat := r.stored("abc-1")
	done := f.hold()
	defer done()
	r.delete(chat)
	r.await("asked", func() bool { return len(f.asked()) == 1 })
	if !r.copies().Cleaning {
		t.Error("the tab is not told to look again")
	}
	begun := time.Now()
	r.answer("vẫn gửi")
	if took := time.Since(begun); took > 2*time.Second {
		t.Error("the message waited", took)
	}
	f.mu.Lock()
	stopped := f.stopped
	f.mu.Unlock()
	if stopped != 1 {
		t.Error("the removal was not told to end:", stopped)
	}
	if v := r.copies(); v.Unclean || v.Cleaning {
		t.Error("a removal that made way is no failure:", v)
	}
	done()
	r.release()
	r.await("asked again", func() bool { return len(f.asked()) == 2 })
	r.settled()
	if got := f.ids(); !slices.Equal(got, []string{"abc-1", "abc-1"}) || r.kept("clean.json") != "" {
		t.Fatal(got, r.kept("clean.json"))
	}
}

// The run begins only once the removal has returned, however long that takes
// after it is told to end: the two never share the home.
func TestStartWaitsForTheCleanToReturn(t *testing.T) {
	r, f := newCleanRig(t, "")
	chat := r.stored("abc-1")
	done := f.hold()
	defer done()
	f.linger = 100 * time.Millisecond
	r.delete(chat)
	r.await("asked", func() bool { return len(f.asked()) == 1 })
	r.answer("vẫn gửi")
	var early int
	r.await("returned", func() bool {
		f.mu.Lock()
		defer f.mu.Unlock()
		early = f.early
		return f.stopped == 1
	})
	if early != 0 {
		t.Fatal("started before the removal returned:", early)
	}
	done()
	r.release()
	r.settled()
}

// Deleting goes on as fast as ever while something is being removed.
func TestDeleteDuringClean(t *testing.T) {
	r, f := newCleanRig(t, "")
	one, two := r.stored("abc-1"), r.stored("abc-2")
	done := f.hold()
	defer done()
	r.delete(one)
	r.await("asked", func() bool { return len(f.asked()) == 1 })
	r.delete(two)
	done()
	r.await("asked again", func() bool { return len(f.asked()) == 2 })
	r.settled()
	if got := f.ids(); !slices.Equal(got, []string{"abc-1", "abc-2"}) || r.kept("clean.json") != "" {
		t.Fatal(got, r.kept("clean.json"))
	}
}

func TestCleanIsRetried(t *testing.T) {
	state := t.TempDir()
	r, f := newCleanRig(t, state)
	chat := r.stored("abc-1")
	f.failing(true)
	r.delete(chat)
	r.await("tried", func() bool { return len(f.asked()) == 1 && r.copies().Unclean })
	r.settled()
	if kept := r.kept("clean.json"); !strings.Contains(kept, `"abc-1"`) {
		t.Fatal(kept)
	}
	// Not again and again: the next try waits, and each one longer.
	quiet()
	r.advance(30 * time.Second)
	quiet()
	if n := len(f.asked()); n != 1 {
		t.Fatal("tries", n)
	}
	r.advance(31 * time.Second)
	r.await("tried again", func() bool { return len(f.asked()) == 2 })
	r.settled()
	r.advance(5 * time.Minute)
	quiet()
	if n := len(f.asked()); n != 2 {
		t.Fatal("tries", n)
	}
	r.advance(6 * time.Minute)
	r.await("third", func() bool { return len(f.asked()) == 3 })
	r.settled()
	if r.started() != 0 {
		t.Fatal("the CLI was started for it")
	}
	r.quit()
	<-r.code

	// Another helper finds it, says it at once and tries.
	next, g := newCleanRig(t, state)
	next.await("asked by the next helper", func() bool { return len(g.asked()) == 1 })
	next.settled()
	if got := g.ids(); !slices.Equal(got, []string{"abc-1"}) {
		t.Fatal(got)
	}
	if v := next.copies(); v.Unclean || next.kept("clean.json") != "" {
		t.Fatal(v, next.kept("clean.json"))
	}
}

// What was left is still said by the helper that comes next, before it tried.
func TestLeftIsSaidAfterARestart(t *testing.T) {
	state := t.TempDir()
	r, f := newCleanRig(t, state)
	chat := r.stored("abc-1")
	f.failing(true)
	r.delete(chat)
	r.await("tried", func() bool { return r.copies().Unclean })
	r.quit()
	<-r.code

	g := &cleanerStub{arrivals: make(chan struct{}, 64)}
	done := g.hold()
	defer done()
	next := newCLIRig(t, newScriptAgent(t), state, func(c *Config) { c.Desktop = &Desktop{Clean: g.clean} })
	next.await("tried", func() bool { return len(g.asked()) == 1 })
	if !next.copies().Unclean {
		t.Fatal("not said")
	}
	done()
	next.settled()
	if next.copies().Unclean {
		t.Fatal("it is gone now")
	}
}

// A run that ends does not bring the next try forward.
func TestARunDoesNotHurryTheNextTry(t *testing.T) {
	r, f := newCleanRig(t, "")
	chat := r.stored("abc-1")
	f.failing(true)
	r.delete(chat)
	r.await("tried", func() bool { return r.copies().Unclean })
	r.settled()
	r.answer("một")
	r.lastRun().die()
	r.waitRun(runOff)
	quiet()
	if n := len(f.asked()); n != 1 {
		t.Fatal("tries", n)
	}
}

func TestArchiveNeverCleans(t *testing.T) {
	r, f := newCleanRig(t, "")
	chat := r.stored("abc-1")
	// While a run has the home, what is queued stays where it can be seen.
	r.tr.mu.Lock()
	r.tr.startRunLocked()
	r.tr.mu.Unlock()
	r.waitRun(runOn)
	for _, on := range []bool{true, false, true} {
		r.must(fmt.Sprintf(`chat-archive:{"IDs":[%q],"On":%t}`, chat, on))
		if kept := r.kept("clean.json"); kept != "" {
			t.Fatal("queued:", kept)
		}
	}
	quiet()
	if n := len(f.asked()); n != 0 || r.kept("clean.json") != "" {
		t.Fatal(n, r.kept("clean.json"))
	}
}

// Only an ID of the CLI's sessions is handed on. It is never taken for a path
// or an option.
func TestOnlySessionIDsAreQueued(t *testing.T) {
	r, f := newCleanRig(t, "")
	quietOne := r.stored("")
	r.delete(quietOne)
	quiet()
	if len(f.asked()) != 0 || r.kept("clean.json") != "" || r.copies().Unclean {
		t.Fatal("a conversation that never reached the CLI:", f.asked(), r.kept("clean.json"))
	}
	var chats []string
	for _, id := range []string{"-rf", "--yes", "a/b", "../x", ".hidden", "a b", "a\nb", strings.Repeat("a", 129)} {
		chats = append(chats, r.stored(id))
	}
	r.delete(chats...)
	quiet()
	if got := f.ids(); len(got) != 0 {
		t.Fatalf("handed on: %q", got)
	}
	// Something of them may be there, and only disconnecting removes it.
	if !r.copies().Unclean {
		t.Error("not said")
	}
	if kept := r.kept("clean.json"); strings.Contains(kept, "rf") || strings.Contains(kept, "a/b") || strings.Contains(kept, "hidden") {
		t.Error(kept)
	}
	if !slices.ContainsFunc(r.log(), func(l string) bool { return l == "clean=refused" }) {
		t.Error(r.log())
	}
	good := r.stored("A1._-z")
	r.delete(good)
	r.await("asked", func() bool { return len(f.asked()) == 1 })
	r.settled()
	if got := f.ids(); !slices.Equal(got, []string{"A1._-z"}) || !r.copies().Unclean {
		t.Fatal(got)
	}
}

// A conversation of an earlier home is marked, so that it is only looked for.
func TestCopyOfAnEarlierHome(t *testing.T) {
	r, f := newCleanRig(t, "")
	r.state_()
	chat := r.old("EARLIERHOMEEARLIERHOMEAAAA", "abc-9", "cũ", "đáp")
	r.delete(chat)
	r.await("asked", func() bool { return len(f.asked()) == 1 })
	r.settled()
	if got := f.asked()[0]; !slices.Equal(got, []Copy{{ID: "abc-9", Old: true}}) {
		t.Fatal(got)
	}
}

func TestDeleteAllCleansInSteps(t *testing.T) {
	r, f := newCleanRig(t, "")
	var want []string
	for n := range 20 {
		id := fmt.Sprintf("abc-%02d", n)
		r.stored(id)
		want = append(want, id)
	}
	r.stored("")
	r.must(fmt.Sprintf(`chat-delete-all:{"Run":%q}`, r.state_().Run))
	r.await("all asked", func() bool { return len(f.ids()) == len(want) })
	r.settled()
	got := f.ids()
	slices.Sort(got)
	if !slices.Equal(got, want) || r.kept("clean.json") != "" || r.copies().Unclean {
		t.Fatal(got, r.kept("clean.json"))
	}
	for _, call := range f.asked() {
		if len(call) > CleanBatch {
			t.Fatal("one call was given", len(call))
		}
	}
}

func TestClosedNoticeStaysClosed(t *testing.T) {
	state := t.TempDir()
	r, f := newCleanRig(t, state)
	one, two := r.stored("abc-1"), r.stored("abc-2")
	f.failing(true)
	r.delete(one)
	r.await("said", func() bool { return r.copies().Unclean })
	r.settled()
	r.must("clean-close")
	if r.copies().Unclean {
		t.Fatal("not closed")
	}
	r.advance(2 * time.Minute)
	r.await("tried again", func() bool { return len(f.asked()) == 2 })
	r.settled()
	if r.copies().Unclean {
		t.Fatal("the same copy is said again")
	}
	r.quit()
	<-r.code

	next, g := newCleanRig(t, state)
	g.failing(true)
	next.await("tried", func() bool { return len(g.asked()) >= 1 })
	next.settled()
	if next.copies().Unclean {
		t.Fatal("said again by the next helper")
	}
	// Another one that stays is news.
	next.delete(two)
	next.await("said", func() bool { return next.copies().Unclean })
}

// A damaged queue does not stop the helper. What waited is not known, so the
// owner is told: only disconnecting removes it for sure.
func TestDamagedQueue(t *testing.T) {
	for name, spoil := range map[string]func(t *testing.T, path string){
		"not JSON": func(t *testing.T, path string) {
			mustWriteFile(t, filepath.Dir(path), "clean.json", []byte(`{"v":1,"jobs":[`))
		},
		"another version": func(t *testing.T, path string) { mustWriteFile(t, filepath.Dir(path), "clean.json", []byte(`{"v":2}`)) },
		"a bad ID": func(t *testing.T, path string) {
			mustWriteFile(t, filepath.Dir(path), "clean.json", []byte(`{"v":1,"jobs":[{"id":"--all","chat":"x"},{"id":"../x","chat":"y"},null]}`))
		},
		"too large": func(t *testing.T, path string) {
			mustWriteFile(t, filepath.Dir(path), "clean.json", []byte(`{"v":1}`+strings.Repeat(" ", maxCleanFile)))
		},
		"a link": func(t *testing.T, path string) {
			target := mustWriteFile(t, t.TempDir(), "target", []byte(`{"v":1,"jobs":[{"id":"abc-7","chat":"x"}]}`))
			if err := os.Symlink(target, path); err != nil {
				t.Fatal(err)
			}
			t.Cleanup(func() {
				if data, err := os.ReadFile(target); err != nil || !strings.Contains(string(data), "abc-7") {
					t.Error("the link was followed", err)
				}
			})
		},
	} {
		t.Run(name, func(t *testing.T) {
			state := t.TempDir()
			path := filepath.Join(state, "island-ai", "clean.json")
			if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
				t.Fatal(err)
			}
			spoil(t, path)
			r, f := newCleanRig(t, state)
			if !r.copies().Unclean {
				t.Fatal("not said", r.kept("clean.json"))
			}
			if got := f.ids(); len(got) != 0 {
				t.Fatalf("handed on: %q", got)
			}
			// It is written anew, and deleting goes on as ever.
			if info, err := os.Lstat(path); err != nil || !info.Mode().IsRegular() || info.Mode().Perm() != 0600 {
				t.Fatal(err, info)
			}
			r.delete(r.stored("abc-1"))
			r.await("asked", func() bool { return len(f.asked()) == 1 })
			r.settled()
			if !r.copies().Unclean || !strings.Contains(r.kept("clean.json"), `"lost":true`) {
				t.Fatal(r.kept("clean.json"))
			}
		})
	}
}

// A folder in the queue's place cannot be written over. The helper goes on.
func TestQueueThatCannotBeKept(t *testing.T) {
	state := t.TempDir()
	path := filepath.Join(state, "island-ai", "clean.json")
	if err := os.MkdirAll(filepath.Join(path, "in"), 0700); err != nil {
		t.Fatal(err)
	}
	r, f := newCleanRig(t, state)
	r.delete(r.stored("abc-1"))
	r.await("asked", func() bool { return len(f.asked()) == 1 })
	r.settled()
	if !slices.Contains(r.log(), "clean=unkept") || len(r.chats()) != 0 {
		t.Fatal(r.log())
	}
}

// failingSync makes the syncs of the queue's folder fail as fail says, the nth
// from 1, and notes what was there at each.
func failingSync(t *testing.T, fail func(n int) bool) (seen func() []string) {
	t.Helper()
	var mu sync.Mutex
	var found []string
	was := syncFolder
	syncFolder = func(dir string) error {
		mu.Lock()
		defer mu.Unlock()
		data, _ := os.ReadFile(filepath.Join(dir, "clean.json"))
		found = append(found, string(data))
		if fail(len(found)) {
			return errors.New("no room")
		}
		return was(dir)
	}
	t.Cleanup(func() { syncFolder = was })
	return func() []string {
		mu.Lock()
		defer mu.Unlock()
		return slices.Clone(found)
	}
}

// The folder is synced once the new queue is in it. One that could not be kept
// before the deletion is written again after it, when there is room.
func TestQueueIsKeptAfterTheDeletion(t *testing.T) {
	seen := failingSync(t, func(n int) bool { return n == 1 })
	r, f := newCleanRig(t, "")
	chat := r.stored("abc-1")
	done := f.hold()
	defer done()
	r.delete(chat)
	r.await("asked", func() bool { return len(f.asked()) == 1 })
	got := seen()
	if len(got) != 2 || !strings.Contains(got[0], `"abc-1"`) || !strings.Contains(got[1], `"abc-1"`) {
		t.Fatalf("synced %q", got)
	}
	if r.copies().Unclean || !strings.Contains(r.kept("clean.json"), `"abc-1"`) {
		t.Fatal(r.kept("clean.json"))
	}
}

// A queue that cannot be kept is said for as long as it holds something.
func TestQueueThatDoesNotLastIsSaid(t *testing.T) {
	failingSync(t, func(int) bool { return true })
	r, f := newCleanRig(t, "")
	done := f.hold()
	defer done()
	r.delete(r.stored("abc-1"))
	r.await("asked", func() bool { return len(f.asked()) == 1 })
	if !r.copies().Unclean || !slices.Contains(r.log(), "clean=unkept") {
		t.Fatal(r.log())
	}
	done()
	r.settled()
	if r.copies().Unclean {
		t.Fatal("said of a copy that is gone")
	}
}

func TestQueueKeptAgainIsNotSaid(t *testing.T) {
	var full atomic.Bool
	full.Store(true)
	failingSync(t, func(int) bool { return full.Load() })
	r, f := newCleanRig(t, "")
	done := f.hold()
	defer done()
	r.delete(r.stored("abc-1"))
	r.await("asked", func() bool { return len(f.asked()) == 1 })
	if !r.copies().Unclean {
		t.Fatal("not said")
	}
	full.Store(false)
	r.delete(r.stored("abc-2"))
	if r.copies().Unclean {
		t.Fatal("said of a queue that is on disk")
	}
}

func TestQueueThatDoesNotLastCanBeClosed(t *testing.T) {
	failingSync(t, func(int) bool { return true })
	r, f := newCleanRig(t, "")
	done := f.hold()
	defer done()
	r.delete(r.stored("abc-1"))
	r.await("asked", func() bool { return len(f.asked()) == 1 })
	if !r.copies().Unclean {
		t.Fatal("not said")
	}
	r.must("clean-close")
	if r.copies().Unclean {
		t.Fatal("not closed")
	}
}

// A deletion that failed leaves the conversation, and nothing to say of it.
func TestQueueOfADeletionThatFailed(t *testing.T) {
	failingSync(t, func(int) bool { return true })
	r, f := newCleanRig(t, "")
	chat := r.stored("abc-1")
	r.tr.mu.Lock()
	r.tr.hist = &hookedStore{histStore: r.tr.hist, onDelete: func([]string) error { return errors.New("no room") }}
	r.tr.mu.Unlock()
	if _, _, err := r.dispatchTimed(fmt.Sprintf(`chat-delete:{"IDs":[%q],"Run":%q}`, chat, r.state_().Run)); err != nil {
		t.Fatal(err)
	}
	r.settled()
	if len(r.chats()) != 1 || len(f.ids()) != 0 || r.copies().Unclean {
		t.Fatal(r.chats(), f.ids(), r.copies())
	}
}

// What is lost after the notice was closed is news.
func TestASecondLossIsSaid(t *testing.T) {
	r, _ := newCleanRig(t, "")
	r.delete(r.stored("-rf"))
	r.await("said", func() bool { return r.copies().Unclean })
	r.must("clean-close")
	if r.copies().Unclean {
		t.Fatal("not closed")
	}
	r.delete(r.stored("a/b"))
	if !r.copies().Unclean {
		t.Fatal("the second loss is not said")
	}
}

func TestClosedLossStaysClosed(t *testing.T) {
	state := t.TempDir()
	mustWriteFile(t, filepath.Join(state, "island-ai"), "clean.json", []byte("{"))
	r, _ := newCleanRig(t, state)
	if !r.copies().Unclean {
		t.Fatal("not said")
	}
	r.must("clean-close")
	if r.copies().Unclean {
		t.Fatal("not closed")
	}
	r.quit()
	<-r.code
	next, _ := newCleanRig(t, state)
	if next.copies().Unclean {
		t.Fatal("said again by the next helper")
	}
}

// A copy that a conversation which is still there names is not taken from it.
func TestCopyNamedByAnotherConversationStays(t *testing.T) {
	r, f := newCleanRig(t, "")
	one, two := r.stored("abc-1"), r.stored("abc-1")
	other := r.stored("abc-2")
	r.delete(one, other)
	r.await("asked", func() bool { return len(f.asked()) == 1 })
	r.settled()
	if got := f.ids(); !slices.Equal(got, []string{"abc-2"}) || r.kept("clean.json") != "" || r.copies().Unclean {
		t.Fatal(got, r.kept("clean.json"))
	}
	r.delete(two)
	r.await("asked", func() bool { return len(f.asked()) == 2 })
	r.settled()
	if got := f.ids(); !slices.Equal(got, []string{"abc-2", "abc-1"}) {
		t.Fatal(got)
	}
}

// Copies that fail wait behind the others, so that each comes to be tried.
func TestFailedCopiesGoToTheEnd(t *testing.T) {
	r, f := newCleanRig(t, "")
	var all []string
	for n := range 2*CleanBatch + 1 {
		id := fmt.Sprintf("abc-%02d", n)
		r.stored(id)
		all = append(all, id)
	}
	f.failing(true)
	// The first batch is due again while the second is tried.
	f.onCall = func(n int) {
		if n == 2 {
			r.advance(2 * time.Minute)
		}
	}
	r.must(fmt.Sprintf(`chat-delete-all:{"Run":%q}`, r.state_().Run))
	r.await("third batch", func() bool { return len(f.asked()) >= 3 })
	calls := f.asked()
	for _, id := range all {
		if !slices.ContainsFunc(calls[:3], func(call []Copy) bool { return slices.Contains(call, Copy{ID: id}) }) {
			t.Fatal(id, "was not tried:", calls[:3])
		}
	}
}

// A queue that was written before the deletion was done must not take the copy
// of a conversation that is still there.
func TestCopyOfAConversationThatStayed(t *testing.T) {
	state := t.TempDir()
	first, _ := newCleanRig(t, state)
	chat := first.stored("abc-1")
	first.quit()
	<-first.code
	mustWriteFile(t, filepath.Join(state, "island-ai"), "clean.json",
		[]byte(fmt.Sprintf(`{"v":1,"jobs":[{"id":"abc-1","chat":%q},{"id":"abc-2","chat":"0123456789abcdef0123456789abcdef"}]}`, chat)))

	r, f := newCleanRig(t, state)
	r.await("asked", func() bool { return len(f.asked()) == 1 })
	r.settled()
	if got := f.ids(); !slices.Equal(got, []string{"abc-2"}) || r.kept("clean.json") != "" || r.copies().Unclean {
		t.Fatal(got, r.kept("clean.json"))
	}
}

// A home that a disconnect could not remove goes on the next connect, and the
// queue with it.
func TestConnectEmptiesTheQueue(t *testing.T) {
	r, f := newCleanRig(t, "")
	chat := r.stored("abc-1")
	f.failing(true)
	r.delete(chat)
	r.await("said", func() bool { return r.copies().Unclean })
	r.settled()
	f.forget.fail.Store(true)
	r.must("logout")
	if r.kept("clean.json") == "" {
		t.Fatal("the home is still there")
	}
	f.forget.fail.Store(false)
	r.must("connect")
	if v := r.copies(); v.Unclean || r.kept("clean.json") != "" {
		t.Fatal(v, r.kept("clean.json"))
	}
}

// Disconnecting removes the whole home, so nothing is left to remove.
func TestDisconnectEmptiesTheQueue(t *testing.T) {
	r, f := newCleanRig(t, "")
	chat := r.stored("abc-1")
	f.failing(true)
	r.delete(chat)
	r.await("said", func() bool { return r.copies().Unclean })
	r.settled()
	r.must("logout")
	if v := r.copies(); v.Unclean || r.kept("clean.json") != "" {
		t.Fatal(v, r.kept("clean.json"))
	}
	r.advance(12 * time.Hour)
	quiet()
	r.must("connect")
	quiet()
	if n := len(f.asked()); n != 1 || r.copies().Unclean {
		t.Fatal(n, r.copies())
	}
}

func TestDisconnectStopsAClean(t *testing.T) {
	r, f := newCleanRig(t, "")
	chat := r.stored("abc-1")
	done := f.hold()
	defer done()
	r.delete(chat)
	r.await("asked", func() bool { return len(f.asked()) == 1 })
	r.must("logout")
	f.mu.Lock()
	stopped := f.stopped
	f.mu.Unlock()
	if stopped != 1 || r.kept("clean.json") != "" || r.copies().Cleaning {
		t.Fatal(stopped, r.kept("clean.json"))
	}
}

func TestCleanEndsWithTheHelper(t *testing.T) {
	r, f := newCleanRig(t, "")
	chat := r.stored("abc-1")
	done := f.hold()
	defer done()
	r.delete(chat)
	r.await("asked", func() bool { return len(f.asked()) == 1 })
	r.quit()
	select {
	case <-r.code:
	case <-time.After(3 * time.Second):
		t.Fatal("the helper does not end")
	}
	if kept := r.kept("clean.json"); !strings.Contains(kept, `"abc-1"`) || strings.Contains(kept, `"left":true`) {
		t.Fatal(kept)
	}
}

func TestCleanHasATimeLimit(t *testing.T) {
	was := cleanLimit
	cleanLimit = 50 * time.Millisecond
	t.Cleanup(func() { cleanLimit = was })
	r, f := newCleanRig(t, "")
	chat := r.stored("abc-1")
	done := f.hold()
	defer done()
	r.delete(chat)
	r.await("given up", func() bool { return r.copies().Unclean })
	r.settled()
	quiet()
	if n := len(f.asked()); n != 1 {
		t.Fatal("tries", n)
	}
}

// Nothing of the queue reaches the log but how many.
func TestCleanLogHasNoID(t *testing.T) {
	r, f := newCleanRig(t, "")
	f.failing(true)
	r.delete(r.stored("secret-id-1"), r.stored("-secret-option"))
	r.await("said", func() bool { return r.copies().Unclean })
	r.settled()
	for _, line := range r.log() {
		if strings.Contains(line, "secret") {
			t.Fatal(line)
		}
	}
	if !slices.Contains(r.log(), "clean=failed n=1") {
		t.Fatal(r.log())
	}
}

// The trial's home goes with its VM: it keeps no queue and says nothing.
func TestNoQueueWithoutTheDesktop(t *testing.T) {
	r := newCLIRig(t, newScriptAgent(t), "")
	r.delete(r.stored("abc-1"))
	r.must(fmt.Sprintf(`chat-delete-all:{"Run":%q}`, r.state_().Run))
	if v := r.copies(); v.Unclean || v.Cleaning || r.kept("clean.json") != "" {
		t.Fatal(v, r.kept("clean.json"))
	}
}

// A removal that still waits for the history runs no CLI yet: a start does not
// wait for it, and it runs none beside that start.
func TestStartDoesNotWaitForTheHistory(t *testing.T) {
	r, f := newCleanRig(t, t.TempDir())
	chat := r.stored("abc-1")
	f.failing(true)
	r.delete(chat)
	r.await("tried", func() bool { return len(f.asked()) == 1 })
	r.settled()
	f.failing(false)
	// The history is busy when the next try is due.
	r.tr.histMu.Lock()
	release := sync.OnceFunc(r.tr.histMu.Unlock)
	defer release()
	r.advance(time.Minute)
	r.tr.mu.Lock()
	r.tr.startRunLocked()
	r.tr.mu.Unlock()
	r.await("started", func() bool { return r.started() == 1 })
	release()
	quiet()
	if n := len(f.asked()); n != 1 {
		t.Fatal("a removal beside the run:", n)
	}
}
