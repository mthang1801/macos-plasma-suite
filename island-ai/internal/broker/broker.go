package broker

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"syscall"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/godbus/dbus/v5"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/folders"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/history"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/pref"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/voice"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/worker"
)

type recView struct {
	Seconds float64
	Level   float64
}

type trialView struct {
	State, Model  string
	Used          int
	Items         []stagedItem
	ShareAccepted bool
	Models        []acp.Choice `json:",omitempty"`
	Efforts       []acp.Choice `json:",omitempty"`
	ModelNotice   string       `json:",omitempty"`
	Audio         bool         `json:",omitempty"` // the session accepts clips
	CanRecord     bool         `json:",omitempty"`
	Recording     *recView     `json:",omitempty"`
	Playing       string       `json:",omitempty"`
	VoiceNotice   string       `json:",omitempty"`
	*ChatView
}

// Broker is what the AI tab talks to on the bus. It holds the history and
// passes messages to one worker.
type Broker struct {
	mu             sync.Mutex
	pipeMu         sync.Mutex
	folderMu       sync.Mutex
	prefMu         sync.Mutex
	voiceMu        sync.Mutex
	view           trialView
	name           string
	limit          int // messages a worker takes; 0 is no limit
	until          time.Time
	logf           func(line string)
	note           func(answer string) string
	other          func(request, state, model string, used int) string
	plain          string // the model of a worker that offers no choice
	start          func(ctx context.Context, model, effort string) (*Run, error)
	sup            *supervisor // nil: one worker
	loginHint      string
	desk           *desk // nil: not the owner's desktop
	bus            *dbus.Conn
	pipe           *os.File
	pipeRun        int // the run the line goes to; under pipeMu
	cancel         context.CancelFunc
	panel          trialPanel
	folders        folders.Set
	folderPaths    map[string]string
	pref           pref.Pref
	prefDir        string
	stageRoot      string
	stageDir       string
	ownerCheck     func(sender dbus.Sender) bool
	pasteCmd       func(ctx context.Context) ([]byte, error)
	recorder       *voice.Recorder
	dumpCmd        []string
	microphoneCmd  func(ctx context.Context, dump []string) string
	lockSubscribed bool
	watching       sync.Once // the screen lock
	screenLocked   bool
	voiceCtx       context.Context
	voiceCancel    context.CancelFunc
	voiceChecking  chan struct{}
	voiceChecked   bool
	hasAudioCap    bool
	recDone        chan struct{}
	discardClip    bool
	recCount       int
	unseenClip     string // ended by itself and no poll has shown it yet
	hasCatalog     bool
	catalogDirty   bool
	pendingModel   bool
	pendingReset   bool
	gen            uint64
	editing        *editView
	aside          []internalStaged
	asideThrough   uint64                      // reads begun before the edit belong to the draft
	staged         []internalStaged            // of the viewed conversation
	drafts         map[string][]internalStaged // of the others, "" is a new one

	// History and the viewed and live conversations (history.go).
	histMu       sync.Mutex // held across the store and taken before mu
	records      bool       // openHistory was called
	hist         histStore
	histDir      string
	now          func() time.Time
	worker       string       // names this worker in stored sessions
	turnStep     func(string) // set by tests
	viewNo       int
	chat, title  string
	session      history.Session // stored with chat
	archived     bool
	damaged      bool
	resumeFailed bool
	startAfresh  bool // "reset": the next "send" begins a new conversation
	noSeparator  bool
	rev          int
	turn         turnStatus
	queue        messageQueue
	turnChat     string
	turnView     int
	turnNew      bool
	turnDone     bool
	prevTurn     string
	prevTurnChat string
	prevTurnView int
	prevTurnNew  bool
	pending      *pendingTurn
	opening      *openStep
	live         *liveTurn
	held         string // the session the worker has, "" if unknown
	heldFresh    bool   // it has had no turn
	spent        string // had no turn, but a stored conversation may name it
	run          string // random, set with the history and never logged
	// Answers that could not be saved, by conversation; keptLimit in all.
	kept   map[string][]keptAnswer
	keptNo int
	// The answer that is being copied, part by part, so that the conversation is
	// read once for all of them. Empty after the last part.
	copying struct {
		chat string
		msg  int
		text string
	}
	historyOpen chan struct{} // closed once requests can be served
	over        <-chan struct{}
	workerGone  bool
	signedOut   bool
	mutatingAll int
	mutating    map[string]int
	readSeq     uint64
	reads       map[uint64]string  // active read token -> conversation ID ("" is new chat)
	quit        context.CancelFunc // ends the broker
	export      *exportJob
	closing     bool          // the end has had its last look at sign-out
	endComplete bool          // what closeHistory reported; under histMu
	exportGrace time.Duration // set by tests
}

func (t *Broker) savedModelPref() (string, string) {
	t.mu.Lock()
	defer t.mu.Unlock()
	if !strings.HasPrefix(t.pref.Model, "gemini-") || !worker.SafeModelValue(t.pref.Model) {
		return "", ""
	}
	effort := t.pref.Effort
	if !worker.SafeModelValue(effort) {
		effort = ""
	}
	return t.pref.Model, effort
}

func (t *Broker) Dispatch(sender dbus.Sender, request string) (string, *dbus.Error) {
	if !t.checkOwner(sender) {
		return "", dbus.NewError("org.freedesktop.DBus.Error.AccessDenied", nil)
	}
	if !t.await() {
		return "", busError("Ended")
	}
	if t.desk != nil {
		if handled, reply, derr := t.dispatchDesktop(request); handled {
			return reply, derr
		}
	}
	if handled, reply, derr := t.dispatchChat(request); handled {
		return reply, derr
	}
	if handled, reply, derr := t.dispatchCompose(request); handled {
		return reply, derr
	}
	t.mu.Lock()
	v := &t.view
	switch {
	case strings.HasPrefix(request, "poll:"):
		raw, edits := strings.CutPrefix(strings.TrimPrefix(request, "poll:"), "edit:")
		view, n, k, ok := parsePoll(raw)
		if !ok {
			t.mu.Unlock()
			return "", busError("InvalidAction")
		}
		if t.recDone != nil {
			t.recorder.Beat()
		}
		// The process can finish before its collector acquires mu. Join
		// only an already-ended capture, so the first poll gets the clip.
		if pending := t.recDone; pending != nil && !t.recorder.Status().Active {
			t.mu.Unlock()
			<-pending
			t.mu.Lock()
		}
		// A cursor of another view starts the viewed conversation over.
		if view >= 0 && view != t.viewNo {
			n, k = 0, 0
			if t.queueHereLocked() && len(t.queue.messages) > 0 {
				t.queue.dirty, t.queue.sentEmpty = true, false
			}
		}
		data, ok := t.pollPage(n, k, edits)
		if ok {
			t.unseenClip = ""
			t.pagedLocked()
		}
		t.mu.Unlock()
		if !ok {
			return "", busError("InvalidAction")
		}
		return string(data), nil
	case strings.HasPrefix(request, "model:"), strings.HasPrefix(request, "effort:"):
		kind, val, _ := strings.Cut(request, ":")
		if (v.State != "ready" && v.State != "choose" && v.State != "idle") || !t.hasCatalog || v.Recording != nil || t.live != nil {
			t.mu.Unlock()
			return "", busError("InvalidAction")
		}
		if kind == "model" {
			if val == "default" {
				if !worker.HasChoice(v.Models, worker.DefaultModel) ||
					(worker.CurrentChoice(v.Models) == worker.DefaultModel && len(v.Efforts) > 0 && !worker.HasChoice(v.Efforts, worker.DefaultEffort)) {
					t.mu.Unlock()
					return "", busError("InvalidAction")
				}
			} else if !strings.HasPrefix(val, "gemini-") || !worker.SafeModelValue(val) || !worker.HasChoice(v.Models, val) {
				t.mu.Unlock()
				return "", busError("InvalidAction")
			}
		} else if !worker.SafeModelValue(val) || !worker.HasChoice(v.Efforts, val) {
			t.mu.Unlock()
			return "", busError("InvalidAction")
		}
		msg := worker.Message{Kind: kind, Value: val}
		open, value, state := t.modelNeedsOpenLocked(), t.session.ACP, v.State
		down := t.downLocked()
		if down { // the next run sets it on the session it opens
			if t.accessLocked() != "open" {
				value = ""
			}
			open, state = true, "ready"
		}
		if open {
			t.opening = &openStep{chat: t.chat, value: value, state: state, model: &msg, run: t.runLocked()}
		}
		if down {
			t.opening.run = 0
			if !t.needLocked() {
				t.opening = nil
				t.mu.Unlock()
				return "", busError("InvalidAction")
			}
		}
		t.touchLocked()
		v.State = "connecting"
		v.ModelNotice = ""
		t.pendingModel = true
		data, _ := marshalViewWire(t.copyViewWireLocked(true))
		ask, n := t.openMsgLocked(value), t.runLocked()
		t.mu.Unlock()
		if open {
			if !down {
				go t.post(n, ask)
			}
			return string(data), nil
		}
		if err := t.sendWorkerMsg(n, msg); err != nil {
			notice := "[Không gửi được yêu cầu đổi mô hình.]"
			if kind == "effort" {
				notice = "[Không gửi được yêu cầu đổi mức suy luận.]"
			}
			return t.failWrite(n, notice), nil
		}
		return string(data), nil
	case request == "warm" && t.sup != nil: // the owner is typing
		if composeAllowedState(v.State) && !t.sup.cold {
			t.wantLocked()
		}
		data, _ := json.Marshal(t.copyView())
		t.mu.Unlock()
		return string(data), nil
	case request == "models" && t.sup != nil && composeAllowedState(v.State):
		t.wantLocked()
		data, _ := json.Marshal(t.copyView())
		t.mu.Unlock()
		return string(data), nil
	case request == "retry" && (v.State == "stopped" || v.State == "idle" && t.desk != nil && t.desk.trouble.word != ""):
		s := t.sup
		s.stopped, s.lock, s.cold, s.deaths = false, "", false, nil
		v.State = "idle"
		t.wantLocked()
		data, _ := json.Marshal(t.copyView())
		t.mu.Unlock()
		return string(data), nil
	case request == "reset" && v.State == "interrupted" && !t.full(v.Used) && v.Recording == nil:
		if t.editing != nil {
			t.switchDraftLocked("")
			t.clearChatLocked()
		}
		t.reconnectLocked()
		t.startAfresh, t.noSeparator = t.hist != nil, false
		data, _ := json.Marshal(t.copyView())
		n := t.runLocked()
		t.mu.Unlock()
		if err := t.sendWorkerMsg(n, worker.Message{Kind: "reset"}); err != nil {
			return t.failWrite(n, "[Không gửi được yêu cầu đặt lại.]"), nil
		}
		return string(data), nil
	case request == "logout" || request == "stop":
		t.mu.Unlock()
		return t.signOut()
	case strings.HasPrefix(request, "send:"):
		text := strings.TrimPrefix(request, "send:")
		t.leaveOldChatLocked()
		if t.editing != nil || !t.canSendLocked() || !worker.ValidText(text) {
			return t.rejectTurnLocked("InvalidTurn")
		}
		if len(t.staged) > 0 {
			return t.rejectTurnLocked("ItemsChanged")
		}
		return t.startTurnLocked("", text)
	default:
		line := ""
		if t.other != nil {
			line = t.other(request, v.State, v.Model, v.Used)
		}
		if line == "" {
			t.mu.Unlock()
			return "", busError("InvalidAction")
		}
		t.log(line)
		data, _ := json.Marshal(t.copyView())
		t.mu.Unlock()
		return string(data), nil
	}
}

// validSession bounds what the worker calls its session to what the history
// holds.
func validSession(value string) bool {
	return value != "" && len(value) <= 1<<10 && utf8.ValidString(value)
}

func (t *Broker) event(e worker.Event) bool {
	var saveModelPref, ask bool
	var then func()
	if t.sup != nil {
		if handled, ok := t.runEvent(e); handled {
			return ok
		}
	}
	switch e.Kind {
	case "delta", "done", "empty", "limit", "refused", "cancelled", "interrupted", "cli-gone":
		t.delivered(nil) // the worker answers only what it has, or passes it on
	}
	if e.Kind == "cli-gone" {
		t.step("gone")
	}
	t.mu.Lock()
	v := &t.view
	switch {
	case e.Kind == "caps":
		if v.State != "login" || t.isPlain(v.Model) || t.hasAudioCap || t.hasCatalog || e.Value != "audio" {
			t.mu.Unlock()
			return false
		}
		t.hasAudioCap = true
	case e.Kind == "cli-gone" && t.sup != nil && e.Value == "":
		if !t.workerGone {
			then = t.cliGoneLocked()
		}
	case e.Kind == "catalog" && !t.isPlain(v.Model) && (v.State == "login" || v.State == "connecting" || v.State == "ready" || v.State == "choose" || t.waitingLocked()):
		ms, es, ok := validateCatalog(e.Value)
		if !ok {
			t.mu.Unlock()
			return false
		}
		v.Models = ms
		v.Efforts = es
		t.hasCatalog = true
		t.catalogDirty = true
	case e.Kind == "ready" && (v.State == "login" || (v.State == "connecting" && !t.pendingModel && t.opening == nil && t.pending == nil && t.live == nil)):
		if len(e.Value) > 128 || !utf8.ValidString(e.Value) || strings.IndexFunc(e.Value, unicode.IsControl) >= 0 {
			t.mu.Unlock()
			return false
		}
		if t.hasCatalog {
			if !strings.HasPrefix(e.Value, "gemini-") || !worker.SafeModelValue(e.Value) || worker.CurrentChoice(v.Models) != e.Value {
				t.mu.Unlock()
				return false
			}
		} else if !t.isPlain(e.Value) || t.hasAudioCap {
			t.mu.Unlock()
			return false
		}
		if t.hasCatalog && !t.beforeReadyLocked(e.Value) {
			t.mu.Unlock()
			return false
		}
		if v.State == "connecting" && !t.noSeparator {
			t.panel.newConversation()
		}
		t.pendingReset = false
		v.State = "ready"
		v.Model = e.Value
		v.ModelNotice = ""
		t.log("ready")
		if t.hasCatalog {
			t.log("model=" + e.Value)
		}
		t.held, t.heldFresh = "", false
		ask = t.learnLocked()
	case e.Kind == "chosen" && v.State == "connecting" && t.pendingModel && t.opening == nil && t.hasCatalog:
		if !strings.HasPrefix(e.Value, "gemini-") || !worker.SafeModelValue(e.Value) || worker.CurrentChoice(v.Models) != e.Value {
			t.mu.Unlock()
			return false
		}
		if !t.beforeReadyLocked(e.Value) {
			t.mu.Unlock()
			return false
		}
		t.pendingModel = false
		v.State = "ready"
		v.Model = e.Value
		v.ModelNotice = ""
		t.pref.Model = e.Value
		t.pref.Effort = worker.CurrentChoice(v.Efforts)
		saveModelPref = true
		t.log("model=" + e.Value)
		ask = t.learnLocked()
	case e.Kind == "choose" && t.hasCatalog && ((v.State == "login" || v.State == "connecting") && t.live == nil || t.waitingLocked()):
		if e.Value != "missing" && e.Value != "failed" {
			t.mu.Unlock()
			return false
		}
		if t.opening != nil { // it takes effect when the session is open
			t.opening.choose = e.Value
			break
		}
		if t.pendingReset && !t.noSeparator {
			t.panel.newConversation()
		}
		t.pendingReset = false
		t.pendingModel = false
		t.chooseLocked(e.Value)
	case e.Kind == "opened":
		if t.opening == nil { // nothing waits, as after a sign-out
			break
		}
		if !validSession(e.Value) {
			t.mu.Unlock()
			return false
		}
		then = t.openedLocked(e.Value)
	case e.Kind == "open-failed":
		if t.opening == nil {
			break
		}
		switch e.Value {
		case "gone", "quota", "denied", "sign-in":
		default:
			t.mu.Unlock()
			return false
		}
		then = t.openFailedLocked(e.Value)
	case e.Kind == "delta" && v.State == "streaming":
		if lt := t.live; lt != nil {
			if !utf8.ValidString(e.Value) || len(e.Value) > worker.AnswerLimit-lt.text.Len() {
				t.mu.Unlock()
				return false
			}
			lt.text.WriteString(e.Value)
			lt.send = worker.Message{} // the CLI has it
			if t.chat == lt.chat {
				t.panel.preview = &lt.text
			}
			break
		}
		if !t.panel.appendPreview(e.Value) {
			t.mu.Unlock()
			return false
		}
	case e.Kind == "interrupted" && (v.State == "streaming" || (v.State == "connecting" && (t.pendingModel || t.opening != nil))):
		switch e.Value {
		case "timeout", "session", "protocol", "event", "result", "frame", "response-id", "eof", "rpc", "rpc-internal", "max_tokens", "max_turn_requests", "refusal", "cancelled", "stop-reason":
		default:
			t.mu.Unlock()
			return false
		}
		switch {
		case v.State == "streaming":
			t.mu.Unlock()
			t.turnEnded(e)
			return true
		case t.opening != nil:
			t.openInterruptedLocked(e.Value)
		default:
			v.State = "interrupted"
			t.pendingModel = false
			t.held, t.heldFresh = "", false
			t.appendNotice(modelNotChangedNotice)
			t.log("interrupted=" + e.Value)
			if t.full(v.Used) {
				v.State = "limit"
			}
		}
	case (e.Kind == "cancelled" || e.Kind == "done" || e.Kind == "empty" || e.Kind == "limit" || e.Kind == "refused") && v.State == "streaming":
		t.mu.Unlock()
		t.turnEnded(e)
		return true
	default:
		t.mu.Unlock()
		return false
	}
	var cleanDir string
	var cleanPaths []string
	atLimit := v.State == "limit"
	if atLimit {
		cleanDir, cleanPaths = t.takeDraftCleanupLocked(true)
	}
	open, n := t.openMsgLocked(""), t.runLocked()
	t.mu.Unlock()
	if saveModelPref {
		t.savePref()
	}
	if atLimit {
		t.cancelVoice()
		removeStageFiles(cleanDir, cleanPaths)
	}
	if ask {
		t.post(n, open)
	}
	if then != nil {
		then()
	}
	return true
}

// Config is what the program that runs a broker decides.
type Config struct {
	BusName              string // the object "/Chat" is exported under it too
	StateDir, RuntimeDir string // where history and settings, and where staged files, are kept
	Limit, Used          int    // messages a worker takes and those gone already; a Limit of 0 is no limit
	Until                time.Time
	// ReleaseAfter, if set, starts the worker when it is first needed and lets it
	// go that long after its last use. 0 is one worker for the life of the broker.
	ReleaseAfter time.Duration
	Now          func() time.Time              // nil: time.Now
	Log          func(line string)             // fixed words only; nil: nothing is written
	Owner        func(sender dbus.Sender) bool // who may call; nil: plasmashell
	// What only a trial of the broker needs.
	PlainModel string                     // a worker that offers no choice of models is ready with this; "" is none
	Note       func(answer string) string // a line of fixed words for the log about an answer
	// Other takes a request the broker does not know, by returning a line of
	// fixed words for the log.
	Other func(request, state, model string, used int) string
	// Start starts the worker. Its ctx ends when the worker has to: at Until,
	// at sign-out or with the broker.
	Start   func(ctx context.Context, model, effort string) (*Run, error)
	Desktop *Desktop // set on the owner's desktop, nil in the trial's VM
	// LoginHint tells the owner how to finish signing in while the worker waits
	// for it; "" leaves that to the tab.
	LoginHint string
}

// Run is a started worker.
type Run struct {
	Pipe *os.File // the broker's end of the line to it
	Wait func() error
}

// New is a broker that is not yet on the bus. Serve puts it there.
func New(bus *dbus.Conn, c Config) *Broker {
	stageRoot := ""
	if filepath.IsAbs(c.RuntimeDir) {
		stageRoot = filepath.Join(c.RuntimeDir, stageDirName)
	}
	t := newBroker(trialView{State: "login", Used: c.Used}, bus, nil, nil, c.StateDir, stageRoot)
	t.name, t.limit, t.until, t.now = c.BusName, c.Limit, c.Until, c.Now
	t.logf, t.ownerCheck, t.start = c.Log, c.Owner, c.Start
	t.note, t.other, t.plain = c.Note, c.Other, c.PlainModel
	t.loginHint = c.LoginHint
	if c.Desktop != nil {
		t.desk = &desk{Desktop: *c.Desktop}
	}
	if c.ReleaseAfter > 0 {
		t.sup = newSupervisor(c.ReleaseAfter)
		t.view.State = "idle"
		t.hasAudioCap = true // until a run says otherwise
	}
	return t
}

// Serve takes the bus name, runs one worker, or one at a time on need if
// Config.ReleaseAfter is set, and serves until ctx ends or the user signs out;
// the history stays readable after the worker. It returns the exit code of the
// program.
func (t *Broker) Serve(ctx context.Context) int {
	alive, quit := context.WithCancel(ctx)
	defer quit()
	if t.sup != nil {
		t.quit, t.sup.over = quit, alive
		t.WatchScreenLock()
		defer t.cleanupStaging()
		return t.hold(alive, t.bus, filepath.Join(t.prefDir, "island-ai", "history"), func() int {
			return t.supervise(alive)
		})
	}
	work, cancel := context.WithCancel(alive)
	if !t.until.IsZero() {
		work, cancel = context.WithDeadline(alive, t.until)
	}
	defer cancel()
	t.quit, t.cancel = quit, cancel
	defer t.cleanupStaging()
	return t.hold(alive, t.bus, filepath.Join(t.prefDir, "island-ai", "history"), func() int {
		model, effort := t.savedModelPref()
		run, err := t.start(work, model, effort)
		if err != nil {
			return 78
		}
		t.pipeMu.Lock()
		t.pipe = run.Pipe
		t.pipeMu.Unlock()
		code := t.serveWorker(alive, work, cancel, run.Pipe, func() error {
			run.Pipe.Close()
			return run.Wait()
		})
		<-alive.Done()
		// Let the reply to "logout" leave before the bus closes.
		time.Sleep(200 * time.Millisecond)
		return code
	})
}

// SignalContext ends on the signals that end a broker.
func SignalContext() (context.Context, context.CancelFunc) {
	return signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM, syscall.SIGHUP)
}

// WatchScreenLock ends recording and playback when the screen is locked. It
// takes effect once, however often it is called.
func (t *Broker) WatchScreenLock() { t.watching.Do(t.subscribeScreenLock) }

// VoiceOnly puts a broker that has no worker into the state in which a session
// that takes clips leaves it, for a check of the audio path alone. done removes
// what was staged.
func (t *Broker) VoiceOnly() (done func()) {
	t.view.State = "ready"
	t.hasAudioCap = true
	t.subscribeScreenLock()
	return t.cleanupStaging
}

// log writes a line of fixed words.
func (t *Broker) log(line string) {
	if t.logf != nil {
		t.logf(line)
	}
}

// What a worker says of the tools of a turn: numbers and a kind that ACP names,
// so that nothing else of the turn can reach the log.
var turnLine = regexp.MustCompile(`^ISLAND_ACP turn (tools=[0-9]{1,6} kind=(?:none|read|edit|delete|move|search|execute|think|fetch|other) asked=[0-9]{1,6})$`)

// readWorker passes on what a worker says until its line ends or it says what
// cannot be, which stops it. It returns why it says it failed.
func (t *Broker) readWorker(stop context.CancelFunc, pipe io.Reader) (failure string) {
	failure = "transport"
	scanner := bufio.NewScanner(pipe)
	for scanner.Scan() {
		if strings.HasPrefix(scanner.Text(), "ISLAND_ACP ") {
			switch scanner.Text() {
			case "ISLAND_ACP phase=login":
				t.log("login")
			case "ISLAND_ACP phase=login-exited private=verified":
				t.log("authenticated")
			case "ISLAND_ACP session_failure=quota", "ISLAND_ACP session_failure=access", "ISLAND_ACP session_failure=model", "ISLAND_ACP session_failure=timeout", "ISLAND_ACP session_failure=protocol", "ISLAND_ACP session_failure=transport", "ISLAND_ACP session_failure=sign-in":
				failure = strings.TrimPrefix(scanner.Text(), "ISLAND_ACP session_failure=")
				t.log("session_failure=" + failure)
			}
			if counts := turnLine.FindStringSubmatch(scanner.Text()); counts != nil {
				t.log("turn " + counts[1])
			}
			continue
		}
		var event worker.Event
		if json.Unmarshal(scanner.Bytes(), &event) != nil || !t.event(event) {
			stop()
			break
		}
	}
	return failure
}

// isPlain reports that model is that of a worker without a choice of models.
func (t *Broker) isPlain(model string) bool { return t.plain != "" && model == t.plain }

// noteLocked lets Config.Note say something of an answer of a real session.
func (t *Broker) noteLocked(answer string) {
	if t.note != nil && t.hasCatalog && answer != "" {
		t.log(t.note(answer))
	}
}

// full reports that a worker that has had used messages takes no more.
func (t *Broker) full(used int) bool { return t.limit > 0 && used >= t.limit }

// serveWorker passes on what one worker says until it ends, settles what that
// leaves and returns the exit code. The broker itself goes on.
func (t *Broker) serveWorker(broker, work context.Context, stop context.CancelFunc, pipe io.Reader, wait func() error) int {
	failure := t.readWorker(stop, pipe)
	err := wait()
	expired := errors.Is(work.Err(), context.DeadlineExceeded)
	stop()
	if broker.Err() != nil {
		t.workerEnded() // nothing more is recorded or sent
		t.log("discarded")
		return 0
	}
	t.mu.Lock()
	complete, signedOut := t.view.State == "limit", t.signedOut
	t.mu.Unlock()
	// A sign-out that is not complete keeps the broker, with nothing to read.
	if signedOut {
		t.log("discarded")
		return 0
	}
	code := 0
	if complete && (err == nil || expired) {
		t.workerEnded()
		t.log("discarded")
	} else {
		var exit *exec.ExitError
		status := 0
		if errors.As(err, &exit) {
			status = exit.ExitCode()
		}
		if expired {
			failure = "timeout"
		}
		t.log(fmt.Sprintf("failed=worker exit=%d", status))
		t.failSession(failure)
		code = 79
	}
	// session.sh gives the terminal back on this line.
	t.log("worker-ended")
	return code
}

// hold exports the object, takes the bus name, opens the history and runs.
// Whoever sees the name finds the object, and its request waits for the history.
// The profile belongs to one broker: it is opened only once the name is ours,
// and closed on every way out.
func (t *Broker) hold(alive context.Context, bus *dbus.Conn, historyDir string, run func() int) (code int) {
	over, end := context.WithCancel(alive)
	defer end()
	t.historyOpen, t.over = make(chan struct{}), over.Done()
	if bus.Export(t, "/Chat", t.name) != nil {
		return 76
	}
	if result, err := bus.RequestName(t.name, dbus.NameFlagDoNotQueue); err != nil || result != dbus.RequestNameReplyPrimaryOwner {
		_ = bus.Export(nil, "/Chat", t.name)
		return 77
	}
	// Only now is no other broker using these files.
	cleanStaleStaging(t.stageRoot)
	t.step("history")
	now := t.now
	if now == nil {
		now = time.Now
	}
	t.openHistory(historyDir, now)
	t.loadCopies()
	defer func() {
		// A sign-out that is not on disk must not end like one that is.
		if !t.closeHistory() && code == 0 {
			code = 82
		}
	}()
	close(t.historyOpen)
	return run()
}

// await holds a request back until the history is open. It reports false if the
// broker ends first.
func (t *Broker) await() bool {
	if t.historyOpen == nil {
		return true
	}
	select {
	case <-t.historyOpen:
		return true
	default:
	}
	select {
	case <-t.historyOpen:
		return true
	case <-t.over:
		return false
	}
}
