package broker

import (
	"context"
	"errors"
	"slices"
	"sync"
	"time"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/worker"
)

// A broker with Config.ReleaseAfter starts the CLI when it is first needed, lets
// it go that long after its last use and starts it again: many runs, one at a
// time, each off → starting → on → ending → off.
//
// Who owns what:
//   - The supervisor has no lock. Its fields are guarded by Broker.mu.
//   - The run goroutine (drive) is the only one that calls Start, reads the line
//     to the CLI, calls Wait and takes the state back to off. It holds no lock
//     while it does.
//   - The line (Broker.pipe, Broker.pipeRun) is used under pipeMu only, and every
//     write names the run it is meant for, so none reaches a later one.
//   - Everyone else only asks: needLocked starts a run or orders the next one;
//     loseLocked and the idle timer cancel the run and mark it ending.
//
// A message that waits for a run has run 0: no CLI has any part of it, so it
// goes to the next one. One that a run was given is given up with that run,
// unless its worker says "cli-gone": then its CLI never had it (cligone.go).

// ReleaseAfter is how long the CLI is kept after it was last used.
const ReleaseAfter = 30 * time.Minute

// startLimit is how long a run may take to be ready.
const startLimit = 2 * time.Minute

const (
	holdCheck   = time.Minute // how often a CLI in use is looked at again
	deathWindow = time.Minute
	deathLimit  = 3
)

const (
	keptLimit         = 32
	keptDroppedNotice = "Có quá nhiều câu trả lời chưa lưu được. Câu cũ nhất đã bị bỏ khỏi bộ nhớ."
	lostNotice        = "Câu trả lời bị ngắt. Tin nhắn không tự gửi lại."
	modelLostNotice   = "Không đổi được mô hình. Hãy chọn lại."
	quotaNotice       = "Tài khoản Google đã hết lượt. Thử lại sau."
	signInNotice      = "agy chưa đăng nhập."
	stoppedNotice     = "Phiên Gemini đã dừng."
	resendNotice      = "Phiên Gemini đã dừng. Gửi lại để tiếp tục."
)

type runState int

const (
	runOff runState = iota
	runStarting
	runOn
	runEnding
)

type supervisor struct {
	keep  time.Duration // unused for this long, the CLI is let go
	grace time.Duration // how long a Start that was told to end is waited for
	// linger lets the reply to "logout" leave before the bus closes.
	linger time.Duration
	after  func(time.Duration, func()) (stop func())
	over   context.Context // ends with the broker
	done   sync.WaitGroup  // the run goroutines

	state    runState
	run      int    // the number of the last run, 0 before the first
	ready    bool   // it has been on
	released bool   // it is ending because it was not used
	excused  bool   // ending it is not a death
	audio    bool   // it takes clips
	wanted   bool   // typing or the model list asked for the next one
	cold     bool   // the last one failed: typing alone starts none
	stopped  bool   // too many deaths or a locked start: only the owner starts it again
	lock     string // the word of a locked start
	used     time.Time
	deaths   []time.Time
	idle     func() // stops the timer
}

// startGrace is how long a Start that was told to end is waited for.
const startGrace = 5 * time.Second

func newSupervisor(keep time.Duration) *supervisor {
	return &supervisor{keep: keep, grace: startGrace, linger: 200 * time.Millisecond, over: context.Background(), after: func(d time.Duration, f func()) func() {
		timer := time.AfterFunc(d, f)
		return func() { timer.Stop() }
	}}
}

// restingLocked is the state of a view that waits for nothing.
func (t *Broker) restingLocked() string {
	switch {
	case t.offLocked():
		return stateOff
	case t.sup == nil || t.sup.state == runOn:
		return "ready"
	case t.sup.stopped:
		return "stopped"
	}
	return "idle"
}

// runLocked is the run that a message written now is meant for.
func (t *Broker) runLocked() int {
	if t.sup == nil {
		return 0
	}
	return t.sup.run
}

// downLocked reports that there is no run that could be told anything.
func (t *Broker) downLocked() bool { return t.sup != nil && t.sup.state != runOn }

// needLocked is a use of the CLI: it starts one if none is there. It reports
// false if none may be started.
func (t *Broker) needLocked() bool {
	s := t.sup
	if s.stopped || t.signedOut || t.offLocked() || t.workerGone || s.over.Err() != nil {
		return false
	}
	s.used = t.clock()
	if s.state == runOff {
		t.startRunLocked()
	}
	return true
}

// wantLocked is needLocked for a use that leaves no message behind: a run that
// is ending has to know that another one is wanted.
func (t *Broker) wantLocked() {
	if t.needLocked() && t.sup.state == runEnding {
		t.sup.wanted = true
	}
}

func (t *Broker) touchLocked() {
	if t.sup != nil {
		t.sup.used = t.clock()
	}
}

func (t *Broker) startRunLocked() {
	s := t.sup
	s.state = runStarting
	s.run++
	s.ready, s.released, s.excused, s.audio, s.wanted = false, false, false, false, false
	// The session an earlier run held is not held by this one.
	t.held, t.heldFresh = "", false
	ctx, cancel := context.WithCancel(s.over)
	t.cancel = cancel
	if t.desk != nil {
		t.desk.trouble = trouble{}
		s.done.Add(1)
		go t.watchWallet(ctx, s.run)
	}
	n := s.run
	s.idle = s.after(startLimit, func() { t.overdue(n) })
	s.done.Add(1)
	// The run and a removal share the home: the removal is stopped and waited for.
	go t.drive(ctx, cancel, n, t.stopCleanLocked())
}

// overdue gives up run n if it is not ready yet.
func (t *Broker) overdue(n int) {
	t.mu.Lock()
	defer t.mu.Unlock()
	if s := t.sup; s.run == n && s.state == runStarting {
		t.log("start-overdue")
		t.loseLocked(n, false)
	}
}

// startWithin calls Start. One that pays no heed to the end of ctx is waited for
// only for a while: what it hands over later is closed.
func (t *Broker) startWithin(ctx context.Context) (*Run, error) {
	type started struct {
		run *Run
		err error
	}
	done := make(chan started, 1)
	model, effort := t.savedModelPref()
	go func() {
		run, err := t.start(ctx, model, effort)
		done <- started{run, err}
	}()
	select {
	case s := <-done:
		return s.run, s.err
	case <-ctx.Done():
	}
	select {
	case s := <-done:
		return s.run, s.err
	case <-time.After(t.sup.grace):
	}
	t.log("start-stuck")
	go func() {
		if s := <-done; s.err == nil {
			_ = s.run.Pipe.Close()
			_ = s.run.Wait()
		}
	}()
	return nil, ctx.Err()
}

// drive is one run from Start to Wait. Start comes after cleaned, if set, is
// closed.
func (t *Broker) drive(ctx context.Context, cancel context.CancelFunc, n int, cleaned <-chan struct{}) {
	defer t.sup.done.Done()
	defer cancel()
	failure := "transport"
	var refused *Refused
	var run *Run
	var err error
	if cleaned != nil {
		select {
		case <-cleaned:
		case <-ctx.Done():
			err = ctx.Err()
		}
	}
	if err == nil {
		run, err = t.startWithin(ctx)
	}
	if errors.As(err, &refused) {
		failure = refused.Word
	}
	if err == nil {
		t.pipeMu.Lock()
		t.pipe, t.pipeRun = run.Pipe, n
		t.pipeMu.Unlock()
		if ctx.Err() == nil {
			failure = t.readWorker(cancel, run.Pipe)
		}
		// From here on nothing is told to it, and what waits goes to the next one.
		t.mu.Lock()
		t.endingLocked()
		t.mu.Unlock()
		cancel()
		_ = run.Pipe.Close() // which frees a write that waits, and with it pipeMu
		t.pipeMu.Lock()
		t.pipe = nil
		t.pipeMu.Unlock()
		_ = run.Wait()
	}
	failure, refused = t.blameWallet(failure, refused)
	t.settle(failure, refused)
}

// endingLocked marks the run as one that takes nothing any more.
func (t *Broker) endingLocked() {
	s := t.sup
	if s.state == runEnding {
		return
	}
	s.state = runEnding
	t.held, t.heldFresh = "", false
	if s.idle != nil {
		s.idle()
	}
	t.syncCompactBusyLocked()
}

// loseLocked ends run n because it can no longer be used. It counts as a death
// unless excused.
func (t *Broker) loseLocked(n int, excused bool) {
	s := t.sup
	if n != s.run || s.state == runOff || s.state == runEnding {
		return
	}
	s.excused = excused
	t.endingLocked()
	t.cancel()
	if lt := t.live; lt != nil && lt.writing {
		lt.gone = true // its writer ends the answer
	}
	if t.view.State == "ready" || t.view.State == "interrupted" || t.view.State == "choose" {
		t.view.State = t.restingLocked()
	}
}

// settle takes stock of a run that has ended, and starts the next one if
// something waits for it. refused is what Start said if it would not start one.
func (t *Broker) settle(failure string, refused *Refused) {
	t.mu.Lock()
	s := t.sup
	s.state = runOff
	if s.idle != nil {
		s.idle()
	}
	if s.over.Err() != nil {
		t.mu.Unlock()
		t.workerEnded()
		t.log("discarded")
		return
	}
	if t.workerGone { // signed out
		t.mu.Unlock()
		return
	}
	failed := !s.released
	said := false
	if failed {
		t.log("session-failed=" + failure)
		switch {
		case refused != nil: // no CLI was there to die
			said = true
			if refused.Lock {
				s.stopped, s.lock = true, refused.Word
			}
		case failure == "quota", failure == "sign-in", failure == "access", failure == "model", failure == "wallet": // the account's, not the program's
			said = true
		default:
			if !s.excused {
				t.deathLocked()
			}
		}
		s.cold = s.cold || !s.excused
	}
	// What this run was given goes with it, and so does everything if it failed
	// before it was ready or no other one will come.
	if o := t.opening; o != nil && (s.stopped || failed && (o.run == s.run || !s.ready)) {
		t.opening = nil
		t.refuseLocked(o.turn, reasonStart)
		if o.model != nil {
			t.pendingModel = false
			t.appendNotice(modelLostNotice)
		}
	}
	if t.pendingModel && t.opening == nil {
		t.pendingModel = false
		t.appendNotice(modelLostNotice)
	}
	answering := false
	if lt := t.live; lt != nil && !t.waitingLocked() {
		if lt.writing {
			lt.gone = true
		} else {
			answering = true
		}
	}
	t.syncCompactBusyLocked()
	// The tab's words for this run's end come before the next run, which clears
	// them: they are not true of it.
	named := failed && said && t.troubledLocked(failure, refused)
	if !s.stopped && (t.opening != nil || s.wanted) {
		t.startRunLocked()
	}
	if t.view.State != "closed" && t.pending == nil && t.opening == nil && t.live == nil {
		t.view.State = t.restingLocked()
	}
	t.kickCleanLocked() // if no run follows, the home is free
	t.mu.Unlock()
	if answering {
		t.delivered(nil) // a turn that waited may not be on the page yet
		t.endLiveAnswer(t.cutAnswerNotice())
	}
	if failed && said && !named {
		notice := residentNotice(failure)
		if refused != nil {
			notice = refused.Notice
		}
		t.mu.Lock()
		t.appendNotice(notice)
		t.mu.Unlock()
	}
}

func (t *Broker) deathLocked() {
	s, now := t.sup, t.clock()
	s.deaths = append(slices.DeleteFunc(s.deaths, func(at time.Time) bool { return now.Sub(at) >= deathWindow }), now)
	if len(s.deaths) >= deathLimit {
		s.stopped = true
		t.log("stopped")
	}
}

// residentNotice says why the account, not the program, ended a run of the
// resident helper.
func residentNotice(reason string) string {
	switch reason {
	case "quota":
		return quotaNotice
	case "sign-in":
		return signInNotice
	}
	return stoppedNotice
}

// cutAnswerNotice says of an answer that its run did not finish it.
func (t *Broker) cutAnswerNotice() string {
	if t.sup != nil { // which counts no messages
		return lostNotice
	}
	return answerInterruptedNotice
}

// startEventLocked takes what a run says before it is ready. mu is held, and is
// let go while the microphone is looked for.
func (t *Broker) startEventLocked(e worker.Event) bool {
	s, v := t.sup, &t.view
	switch e.Kind {
	case "caps":
		if s.audio || e.Value != "audio" {
			return false
		}
		s.audio = true
	case "catalog":
		ms, es, ok := validateCatalog(e.Value)
		if !ok {
			return false
		}
		v.Models, v.Efforts = ms, es
		t.hasCatalog, t.catalogDirty = true, true
	case "choose":
		if !t.hasCatalog || e.Value != "missing" && e.Value != "failed" {
			return false
		}
		t.hearsLocked()
		t.readyLocked(e.Value)
	case "ready":
		if !t.hasCatalog || !acp.IsSupportedModel(e.Value) || worker.CurrentChoice(v.Models) != e.Value {
			return false
		}
		t.hearsLocked()
		n := s.run
		if s.audio {
			t.checkCanRecordLocked()
		}
		if s.run != n || s.state != runStarting || t.workerGone {
			return true // it was lost or signed out meanwhile
		}
		v.Model, v.ModelNotice = e.Value, ""
		t.log("ready")
		t.log("model=" + e.Value)
		t.readyLocked("")
	default:
		return false
	}
	return true
}

// hearsLocked notes whether this run takes clips, as soon as it has said all it
// takes.
func (t *Broker) hearsLocked() {
	t.hasAudioCap = t.sup.audio
	if t.sup.audio {
		return
	}
	t.view.CanRecord = false
	t.warnAudioLocked()
}

// A draft may return after the run has announced its capabilities.
func (t *Broker) warnAudioLocked() {
	if t.sup != nil && !t.hasAudioCap && (t.view.Recording != nil || slices.ContainsFunc(t.staged, isClip)) {
		t.view.VoiceNotice = "audio"
	}
}

// readyLocked turns the run on and gives it what waits. The message that asks
// for the session is left in t.ask.
func (t *Broker) readyLocked(choose string) {
	s := t.sup
	s.state, s.ready, s.cold = runOn, true, false
	if t.desk != nil {
		t.desk.trouble = trouble{}
	}
	t.armLocked(s.keep)
	o := t.opening
	if choose != "" && (o == nil || o.model == nil) {
		t.chooseLocked(choose)
		if o != nil { // a message cannot go out without a model
			t.opening = nil
			t.refuseLocked(o.turn, reasonStart)
		}
		return
	}
	// A model the owner has chosen already is set as if none were asked for.
	if t.view.State == "idle" {
		t.view.State = "ready"
	}
	if o == nil {
		return
	}
	o.run = s.run
	if o.turn != nil {
		o.turn.run = s.run
	}
}

func (t *Broker) armLocked(d time.Duration) {
	s := t.sup
	if s.idle != nil {
		s.idle()
	}
	n := s.run
	s.idle = s.after(d, func() { t.unused(n) })
}

// inUseLocked reports what holds the CLI: a turn, a recording, an attachment
// that waits or a download.
func (t *Broker) inUseLocked() bool {
	return len(t.queue.messages) > 0 && !t.queue.held || t.pending != nil || t.opening != nil || t.live != nil || t.pendingModel ||
		t.view.Recording != nil || t.recDone != nil || len(t.reads) > 0 || t.draftCountLocked(t.chat) > 0 || len(t.drafts) > 0 ||
		t.export != nil && t.export.view.State == exportRunning
}

// unused is the idle timer of run n.
func (t *Broker) unused(n int) {
	t.mu.Lock()
	defer t.mu.Unlock()
	s := t.sup
	if s.run != n || s.state != runOn || t.workerGone {
		return
	}
	if t.inUseLocked() {
		s.used = t.clock()
		t.armLocked(holdCheck)
		return
	}
	if left := s.keep - t.clock().Sub(s.used); left > 0 {
		t.armLocked(left)
		return
	}
	s.released = true
	t.log("released")
	t.endingLocked()
	t.cancel()
	if t.view.State != "closed" {
		t.view.State = t.restingLocked()
	}
}

// supervise serves runs until the broker ends.
func (t *Broker) supervise(alive context.Context) int {
	<-alive.Done()
	t.workerEnded()
	t.sup.done.Wait()
	time.Sleep(t.sup.linger)
	return 0
}

// runEvent takes an event of a run that is starting or ending. It reports false
// for one of a run that is on, which is taken as any worker's.
func (t *Broker) runEvent(e worker.Event) (handled, ok bool) {
	t.mu.Lock()
	s := t.sup
	var waited *liveTurn
	if t.waitingLocked() {
		waited = t.opening.live
	}
	switch s.state {
	case runOn:
		t.mu.Unlock()
		return false, false
	case runStarting:
	default: // it has been given up
		t.mu.Unlock()
		return true, true
	}
	ok = t.startEventLocked(e)
	// A run that asks for a model takes no turn that waited.
	dropped := waited != nil && t.opening == nil && t.live == waited
	n, ask := s.run, (*worker.Message)(nil)
	if o := t.opening; ok && s.state == runOn && o != nil && o.run == n {
		msg := t.openMsgLocked(o.value)
		ask = &msg
	}
	t.mu.Unlock()
	if dropped {
		t.endUnsent(waited)
	}
	if ask != nil {
		t.post(n, *ask)
	}
	return true, ok
}
