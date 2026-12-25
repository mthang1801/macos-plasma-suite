package broker

// The CLI keeps a copy of every conversation in its home. What Island deletes is
// queued in <state>/island-ai/clean.json until that copy is gone. It is removed
// only while no run of the CLI is on or starting, as the two share the home; a
// start goes first and stops a removal in progress. A copy is removed only of a
// conversation that Island no longer has, and only the desktop's helper keeps a
// queue: the trial's home goes with its VM.
//
// The queue is under mu. clean.file is taken to write it and comes before mu.

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"sync"
	"syscall"
	"time"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/history"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/worker"
)

// Copy is one the CLI has of a conversation that was deleted.
type Copy struct {
	ID string
	// Old is of an earlier home: it is removed only if this one holds something
	// named after it.
	Old bool
}

const (
	maxCopies    = 4096
	maxCleanFile = 1 << 20 // more than maxCopies take
	CleanBatch   = 8       // copies of one call of Desktop.Clean
)

// syncFolder makes a new or removed name in dir last through a power cut.
var syncFolder = func(dir string) error {
	f, err := os.Open(dir)
	if err != nil {
		return err
	}
	defer f.Close()
	return f.Sync()
}

// cleanLimit bounds one call of Desktop.Clean.
var cleanLimit = time.Minute

// cleanAfter is how long after a try that failed the next one comes; the last
// one repeats.
var cleanAfter = []time.Duration{time.Minute, 10 * time.Minute, time.Hour, 6 * time.Hour}

type copyJob struct {
	ID     string `json:"id"`
	Chat   string `json:"chat"` // the conversation it was of
	Old    bool   `json:"old,omitempty"`
	Left   bool   `json:"left,omitempty"`   // a try did not get rid of it
	Closed bool   `json:"closed,omitempty"` // the owner has closed the notice of it
	tries  int
	next   time.Time
}

// copyQueue is clean.json.
type copyQueue struct {
	V    int        `json:"v"`
	Jobs []*copyJob `json:"jobs,omitempty"`
	// Lost is that the CLI may hold something that cannot be removed one by one:
	// only disconnecting does.
	Lost       bool `json:"lost,omitempty"`
	LostClosed bool `json:"lostClosed,omitempty"`
}

// lose notes a loss, which is news even if an earlier notice was closed.
func (q *copyQueue) lose() { q.Lost, q.LostClosed = true, false }

type cleaning struct {
	file sync.Mutex
	copyQueue
	cancel context.CancelFunc
	busy   bool          // a removal is on its way
	ran    chan struct{} // closed when Desktop.Clean has returned; nil: none runs
	stop   func()        // of the timer of the next try
	// unkept is that what waits is not on disk, so that the next start would
	// not know of it. It is said while something waits, and is not stored.
	unkept bool
}

func (t *Broker) cleans() bool { return t.desk != nil && t.desk.Clean != nil && t.sup != nil }

func (t *Broker) cleanPath() string {
	if t.prefDir == "" {
		return ""
	}
	return filepath.Join(t.prefDir, "island-ai", "clean.json")
}

// readCopies reads the queue. A link is not followed and a pipe in its place is
// not waited for.
func readCopies(path string) (q copyQueue, err error) {
	f, err := os.OpenFile(path, os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0)
	if errors.Is(err, fs.ErrNotExist) {
		return q, nil
	}
	if err != nil {
		return q, err
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil || !info.Mode().IsRegular() || info.Size() > maxCleanFile {
		return q, errors.New("not a queue")
	}
	raw, err := io.ReadAll(io.LimitReader(f, maxCleanFile))
	if err == nil {
		err = json.Unmarshal(raw, &q)
	}
	if err == nil && q.V != 1 {
		err = errors.New("not a queue")
	}
	return q, err
}

// loadCopies takes up the queue of an earlier run of the helper. It comes before
// the first request. One that cannot be read named copies that are now unknown.
func (t *Broker) loadCopies() {
	if !t.cleans() {
		return
	}
	if t.offLocked() && !t.desk.unfinished { // the home is gone already
		t.dropCopies()
		return
	}
	q, err := readCopies(t.cleanPath())
	if err != nil {
		t.log("clean=damaged")
		q = copyQueue{Lost: true}
	}
	sound := len(q.Jobs)
	q.Jobs = slices.DeleteFunc(q.Jobs, func(j *copyJob) bool { return j == nil || !worker.SafeSessionID(j.ID) })
	if len(q.Jobs) > maxCopies {
		q.Jobs = q.Jobs[:maxCopies]
	}
	changed := err != nil || len(q.Jobs) != sound
	if len(q.Jobs) != sound {
		q.lose()
	}
	t.mu.Lock()
	t.desk.clean.copyQueue = q
	t.mu.Unlock()
	if changed {
		t.saveCopies(false)
	}
	t.mu.Lock()
	t.kickCleanLocked()
	t.mu.Unlock()
}

// saveCopies puts the whole queue in place or leaves the old one. An empty one
// has no file. last is that there is no later occasion: a failure is to be said.
func (t *Broker) saveCopies(last bool) error {
	c, path := &t.desk.clean, t.cleanPath()
	if path == "" {
		return nil
	}
	c.file.Lock()
	defer c.file.Unlock()
	t.mu.Lock()
	q := c.copyQueue
	q.V = 1
	empty := len(q.Jobs) == 0 && !q.Lost
	raw, err := json.Marshal(q)
	t.mu.Unlock()
	if err == nil && empty {
		if err = os.Remove(path); err == nil {
			err = syncFolder(filepath.Dir(path))
		} else if errors.Is(err, fs.ErrNotExist) {
			err = nil
		}
	} else if err == nil {
		err = writeQueue(path, raw)
	}
	t.mu.Lock()
	c.unkept = err != nil && (last || c.unkept) // under file: the latest write counts
	t.mu.Unlock()
	if err != nil {
		t.log("clean=unkept")
	}
	return err
}

func writeQueue(path string, raw []byte) error {
	dir := filepath.Dir(path)
	if err := os.MkdirAll(dir, 0700); err != nil {
		return err
	}
	f, err := os.CreateTemp(dir, ".clean.json-*")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	defer f.Close()
	if err := f.Chmod(0600); err != nil {
		return err
	}
	if _, err := f.Write(raw); err != nil {
		return err
	}
	if err := f.Sync(); err != nil {
		return err
	}
	if err := os.Rename(f.Name(), path); err != nil {
		return err
	}
	return syncFolder(dir)
}

// queueCopies notes the copies of conversations that are about to be deleted, so
// that they are on disk before the files go. unkept reports that they are not:
// keepCopies is for after the deletion. The caller holds histMu.
func (t *Broker) queueCopies(store histStore, ids []string, all bool) (unkept bool) {
	if !t.cleans() {
		return false
	}
	found, unknown := store.Sessions(ids, all)
	if len(found) == 0 && !unknown {
		return false
	}
	refused := 0
	t.mu.Lock()
	c := &t.desk.clean
	if unknown {
		c.lose()
	}
	queued := map[string]int{}
	for i, j := range c.Jobs {
		queued[j.ID] = i
	}
	for _, n := range found {
		id := n.Session.ACP
		job := &copyJob{ID: id, Chat: n.Chat, Old: n.Session.Worker != t.worker}
		at, again := queued[id]
		switch {
		case !worker.SafeSessionID(id):
			refused++
			c.lose()
		case again:
			c.Jobs[at] = job
		case len(c.Jobs) >= maxCopies:
			c.lose()
		default:
			queued[id] = len(c.Jobs)
			c.Jobs = append(c.Jobs, job)
		}
	}
	t.mu.Unlock()
	if refused > 0 {
		t.log("clean=refused")
	}
	return t.saveCopies(false) != nil
}

// keepCopies writes the queue again, now that the files are gone and there may
// be room. One that still cannot be kept may be gone by the next start, so the
// owner is told for as long as something waits.
func (t *Broker) keepCopies() { _ = t.saveCopies(true) }

// kickCleanLocked begins to remove what is due, if the home is free. mu is held.
func (t *Broker) kickCleanLocked() {
	if !t.cleans() {
		return
	}
	c, s := &t.desk.clean, t.sup
	if c.busy || s.state != runOff || t.desk.off || t.closing || t.signedOut || t.workerGone || t.hist == nil || s.over.Err() != nil {
		return
	}
	if c.stop != nil {
		c.stop()
		c.stop = nil
	}
	now := t.clock()
	var batch []*copyJob
	var next time.Time
	for _, j := range c.Jobs {
		switch {
		case !j.next.After(now):
			if len(batch) < CleanBatch {
				batch = append(batch, j)
			}
		case next.IsZero() || j.next.Before(next):
			next = j.next
		}
	}
	if len(batch) == 0 {
		if !next.IsZero() {
			c.stop = s.after(next.Sub(now), func() {
				t.mu.Lock()
				defer t.mu.Unlock()
				t.kickCleanLocked()
			})
		}
		return
	}
	ctx, cancel := context.WithTimeout(s.over, cleanLimit)
	c.cancel, c.busy = cancel, true
	s.done.Add(1)
	go t.cleanCopies(ctx, cancel, batch)
}

// stopCleanLocked ends a removal in progress. It returns what is closed once
// Desktop.Clean has returned, nil if it does not run: one that has not come to
// it yet will not.
func (t *Broker) stopCleanLocked() <-chan struct{} {
	if !t.cleans() {
		return nil
	}
	c := &t.desk.clean
	if c.stop != nil {
		c.stop()
		c.stop = nil
	}
	if !c.busy {
		return nil
	}
	c.cancel()
	return c.ran
}

// cleanCopies is one try at a batch. Only what Island no longer has is handed
// on: a queue is written before its conversations are deleted.
func (t *Broker) cleanCopies(ctx context.Context, cancel context.CancelFunc, batch []*copyJob) {
	defer t.sup.done.Done()
	defer cancel()
	var jobs []*copyJob
	var ask []Copy
	var unsure []*copyJob
	over := map[*copyJob]bool{} // to leave the queue
	t.histMu.Lock()
	t.mu.Lock()
	store := t.hist
	t.mu.Unlock()
	for _, j := range batch {
		var err error
		if store != nil {
			_, err = store.Meta(j.Chat)
		}
		switch {
		case errors.Is(err, history.ErrNotFound):
			jobs, ask = append(jobs, j), append(ask, Copy{j.ID, j.Old})
		case err == nil && store != nil:
			over[j] = true // it was not deleted after all
		default:
			unsure = append(unsure, j)
		}
	}
	// A copy that a conversation which is still there names is that one's. One
	// that cannot be read names nothing here: it would hold up every removal.
	if len(ask) > 0 {
		kept, _ := store.Sessions(nil, true)
		named := map[string]bool{}
		for _, n := range kept {
			named[n.Session.ACP] = true
		}
		for i := len(jobs) - 1; i >= 0; i-- {
			if named[jobs[i].ID] {
				over[jobs[i]] = true
				jobs, ask = slices.Delete(jobs, i, i+1), slices.Delete(ask, i, i+1)
			}
		}
	}
	t.histMu.Unlock()
	var gone []bool
	var ran chan struct{}
	t.mu.Lock()
	c := &t.desk.clean
	// Under mu with stopCleanLocked: told to end here, the CLI is not run.
	if len(ask) > 0 && ctx.Err() == nil {
		ran = make(chan struct{})
		c.ran = ran
	}
	t.mu.Unlock()
	if ran != nil {
		gone = t.desk.Clean(ctx, ask)
		close(ran)
	}

	failed := map[*copyJob]bool{}
	t.mu.Lock()
	// Told to end by a start, a disconnect or the end of the broker: what is
	// not gone was not tried to the end. Out of time is a failure.
	stopped := errors.Is(ctx.Err(), context.Canceled)
	now := t.clock()
	fail := func(j *copyJob) {
		if stopped {
			return
		}
		failed[j] = true
		j.tries++
		j.next = now.Add(cleanAfter[min(j.tries, len(cleanAfter))-1])
		if !j.Left {
			j.Left, j.Closed = true, false
		}
	}
	for i, j := range jobs {
		if i < len(gone) && gone[i] {
			over[j] = true
		} else {
			fail(j)
		}
	}
	for _, j := range unsure {
		fail(j)
	}
	// What failed goes behind the others, so that it does not keep them from
	// being tried.
	var waiting, behind []*copyJob
	for _, j := range c.Jobs {
		switch {
		case over[j]:
		case failed[j]:
			behind = append(behind, j)
		default:
			waiting = append(waiting, j)
		}
	}
	c.Jobs = append(waiting, behind...)
	t.mu.Unlock()
	if len(failed) > 0 {
		t.log(fmt.Sprintf("clean=failed n=%d", len(failed)))
	}
	t.saveCopies(false) // on disk before it is said to be over
	t.mu.Lock()
	c.busy, c.ran = false, nil
	t.kickCleanLocked() // the next batch, unless a run has the home
	t.mu.Unlock()
}

// dropCopies empties the queue, once the home it speaks of has been removed.
func (t *Broker) dropCopies() {
	if !t.cleans() {
		return
	}
	t.mu.Lock()
	t.desk.clean.copyQueue = copyQueue{}
	t.mu.Unlock()
	t.saveCopies(false)
}

// uncleanLocked reports that the tab is to say that something is left.
func (t *Broker) uncleanLocked() bool {
	if t.offLocked() {
		return false
	}
	c := &t.desk.clean
	return c.Lost && !c.LostClosed || c.unkept && len(c.Jobs) > 0 || slices.ContainsFunc(c.Jobs, func(j *copyJob) bool { return j.Left && !j.Closed })
}

// closeUnclean is the owner closing that notice: the same copies are not said
// again.
func (t *Broker) closeUnclean() {
	if !t.cleans() {
		return
	}
	t.mu.Lock()
	c := &t.desk.clean
	c.LostClosed, c.unkept = c.Lost, false
	for _, j := range c.Jobs {
		j.Closed = j.Left
	}
	t.mu.Unlock()
	t.saveCopies(false)
}
