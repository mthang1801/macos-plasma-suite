// P0.5N.2. Guest-only test broker, no host D-Bus, disk or prompt logs.
package main

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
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
	"github.com/mthang1801/macos-plasma-suite/island-ai/tests/internal/tunnel"
	"golang.org/x/sys/unix"
)

const trialName = "org.example.IslandTrial"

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
type trial struct {
	mu             sync.Mutex
	pipeMu         sync.Mutex
	folderMu       sync.Mutex
	prefMu         sync.Mutex
	voiceMu        sync.Mutex
	view           trialView
	bus            *dbus.Conn
	pipe           *os.File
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
	damaged      bool
	resumeFailed bool
	startAfresh  bool // "reset": the next "send" begins a new conversation
	noSeparator  bool
	rev          int
	turn         turnStatus
	pending      *pendingTurn
	opening      *openStep
	live         *liveTurn
	held         string // the session the worker has, "" if unknown
	heldFresh    bool   // it has had no turn
	spent        string // had no turn, but a stored conversation may name it
	run          string // random, set with the history and never logged
	// Answers that could not be saved, by conversation: one per turn at most,
	// so never more than the turns of the trial.
	kept        map[string][]keptAnswer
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

func (t *trial) savedModelPref() (string, string) {
	t.mu.Lock()
	defer t.mu.Unlock()
	if !strings.HasPrefix(t.pref.Model, "gemini-") || !isSafeModelValue(t.pref.Model) {
		return "", ""
	}
	effort := t.pref.Effort
	if !isSafeModelValue(effort) {
		effort = ""
	}
	return t.pref.Model, effort
}

func (t *trial) Dispatch(sender dbus.Sender, request string) (string, *dbus.Error) {
	if !t.checkOwner(sender) {
		return "", dbus.NewError("org.freedesktop.DBus.Error.AccessDenied", nil)
	}
	if !t.await() {
		return "", dbus.NewError("org.example.Ended", nil)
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
		view, n, k, ok := parsePoll(strings.TrimPrefix(request, "poll:"))
		if !ok {
			t.mu.Unlock()
			return "", dbus.NewError("org.example.InvalidAction", nil)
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
		}
		data, ok := t.page(n, k)
		if ok {
			t.unseenClip = ""
		}
		t.mu.Unlock()
		if !ok {
			return "", dbus.NewError("org.example.InvalidAction", nil)
		}
		return string(data), nil
	case strings.HasPrefix(request, "model:"), strings.HasPrefix(request, "effort:"):
		kind, val, _ := strings.Cut(request, ":")
		if (v.State != "ready" && v.State != "choose") || !t.hasCatalog || v.Recording != nil {
			t.mu.Unlock()
			return "", dbus.NewError("org.example.InvalidAction", nil)
		}
		if kind == "model" {
			if val == "default" {
				if !hasChoice(v.Models, defaultModelID) ||
					(currentChoice(v.Models) == defaultModelID && len(v.Efforts) > 0 && !hasChoice(v.Efforts, defaultEffortValue)) {
					t.mu.Unlock()
					return "", dbus.NewError("org.example.InvalidAction", nil)
				}
			} else if !strings.HasPrefix(val, "gemini-") || !isSafeModelValue(val) || !hasChoice(v.Models, val) {
				t.mu.Unlock()
				return "", dbus.NewError("org.example.InvalidAction", nil)
			}
		} else if !isSafeModelValue(val) || !hasChoice(v.Efforts, val) {
			t.mu.Unlock()
			return "", dbus.NewError("org.example.InvalidAction", nil)
		}
		msg := workerMsg{Kind: kind, Value: val}
		open := t.modelNeedsOpenLocked()
		if open {
			t.opening = &openStep{chat: t.chat, value: t.session.ACP, state: v.State, model: &msg}
		}
		v.State = "connecting"
		v.ModelNotice = ""
		t.pendingModel = true
		data, _ := marshalViewWire(t.copyViewWireLocked(true))
		ask := t.openMsgLocked(t.session.ACP)
		t.mu.Unlock()
		if open {
			go t.post(ask)
			return string(data), nil
		}
		if err := t.sendWorkerMsg(msg); err != nil {
			notice := "[Không gửi được yêu cầu đổi mô hình.]"
			if kind == "effort" {
				notice = "[Không gửi được yêu cầu đổi mức suy luận.]"
			}
			return t.failWrite(notice), nil
		}
		return string(data), nil
	case request == "verified" && v.Model == "fixture" && v.Used == 3 && v.State == "ready":
		fmt.Println("ISLAND_TRIAL smoke-pass")
		data, _ := json.Marshal(t.copyView())
		t.mu.Unlock()
		return string(data), nil
	case request == "reset" && v.State == "interrupted" && v.Used < trialLimit && v.Recording == nil:
		t.reconnectLocked()
		t.startAfresh, t.noSeparator = t.hist != nil, false
		data, _ := json.Marshal(t.copyView())
		t.mu.Unlock()
		if err := t.sendWorkerMsg(workerMsg{Kind: "reset"}); err != nil {
			return t.failWrite("[Không gửi được yêu cầu đặt lại.]"), nil
		}
		return string(data), nil
	case request == "logout" || request == "stop":
		t.mu.Unlock()
		return t.signOut()
	case strings.HasPrefix(request, "send:"):
		text := strings.TrimPrefix(request, "send:")
		t.leaveOldChatLocked()
		if !t.canSendLocked() || !validText(text) {
			t.mu.Unlock()
			return "", dbus.NewError("org.example.InvalidTurn", nil)
		}
		if len(t.staged) > 0 {
			t.mu.Unlock()
			return "", dbus.NewError("org.example.ItemsChanged", nil)
		}
		return t.startTurnLocked("", text)
	default:
		t.mu.Unlock()
		return "", dbus.NewError("org.example.InvalidAction", nil)
	}
}

// validSession bounds what the worker calls its session to what the history
// holds.
func validSession(value string) bool {
	return value != "" && len(value) <= 1<<10 && utf8.ValidString(value)
}

func (t *trial) event(e trialEvent) bool {
	var saveModelPref, ask bool
	var then func()
	switch e.Kind {
	case "delta", "done", "empty", "cancelled", "interrupted":
		t.delivered(nil) // the worker answers only what it has
	}
	t.mu.Lock()
	v := &t.view
	switch {
	case e.Kind == "caps":
		if v.State != "login" || v.Model == "fixture" || t.hasAudioCap || t.hasCatalog || e.Value != "audio" {
			t.mu.Unlock()
			return false
		}
		t.hasAudioCap = true
	case e.Kind == "catalog" && v.Model != "fixture" && (v.State == "login" || v.State == "connecting" || v.State == "ready" || v.State == "choose"):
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
			if !strings.HasPrefix(e.Value, "gemini-") || !isSafeModelValue(e.Value) || currentChoice(v.Models) != e.Value {
				t.mu.Unlock()
				return false
			}
		} else if e.Value != "fixture" || t.hasAudioCap {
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
		fmt.Println("ISLAND_TRIAL ready")
		if t.hasCatalog {
			fmt.Println("ISLAND_TRIAL model=" + e.Value)
		}
		t.held, t.heldFresh = "", false
		ask = t.learnLocked()
	case e.Kind == "chosen" && v.State == "connecting" && t.pendingModel && t.opening == nil && t.hasCatalog:
		if !strings.HasPrefix(e.Value, "gemini-") || !isSafeModelValue(e.Value) || currentChoice(v.Models) != e.Value {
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
		t.pref.Effort = currentChoice(v.Efforts)
		saveModelPref = true
		fmt.Println("ISLAND_TRIAL model=" + e.Value)
		ask = t.learnLocked()
	case e.Kind == "choose" && (v.State == "login" || v.State == "connecting") && t.hasCatalog && t.live == nil:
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
		t.openFailedLocked(e.Value)
	case e.Kind == "delta" && v.State == "streaming":
		if lt := t.live; lt != nil {
			if !utf8.ValidString(e.Value) || len(e.Value) > trialOutput-lt.text.Len() {
				t.mu.Unlock()
				return false
			}
			lt.text.WriteString(e.Value)
			if t.chat != lt.chat {
				break
			}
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
			fmt.Println("ISLAND_TRIAL interrupted=" + e.Value)
			if v.Used >= trialLimit {
				v.State = "limit"
			}
		}
	case (e.Kind == "cancelled" || e.Kind == "done" || e.Kind == "empty") && v.State == "streaming":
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
		cleanDir, cleanPaths = t.takeStageCleanupLocked()
	}
	open := t.openMsgLocked("")
	t.mu.Unlock()
	if saveModelPref {
		t.savePref()
	}
	if atLimit {
		t.cancelVoice()
		removeStageFiles(cleanDir, cleanPaths)
	}
	if ask {
		t.post(open)
	}
	if then != nil {
		then()
	}
	return true
}

func interactive() int {
	args, _ := os.ReadFile("/proc/cmdline")
	if !inGuest() || os.Getuid() != 1000 || !strings.Contains(" "+strings.TrimSpace(string(args))+" ", " island.interactive=1 ") {
		return 70
	}
	_, err := os.Stat("/run/island/smoke")
	mode, ok := trialMode(string(args), err == nil)
	if !ok {
		return 70
	}
	alive, quit := brokerContext()
	defer quit()
	// A terminal that has gone must not kill the broker before it closes the
	// store. Notify, unlike Ignore, is not inherited by the sandbox.
	signal.Notify(make(chan os.Signal, 1), syscall.SIGPIPE)
	// The worker's time. The history stays readable after it.
	ctx, cancel := context.WithTimeout(alive, 40*time.Minute)
	defer cancel()
	if os.Mkdir(bridgeDir, 0700) != nil {
		return 71
	}
	defer os.RemoveAll(bridgeDir)
	// The scripted agent reaches nothing, so it gets no way out either.
	if mode != "demo" {
		l, err := net.Listen("unix", bridgeDir+"/proxy")
		if err != nil {
			return 72
		}
		defer l.Close()
		go serveLimited(ctx, l, 4, func(parent context.Context, c net.Conn) {
			if reason := tunnel.Channel(parent, c, "interactive"); reason != "" {
				fmt.Println("ISLAND_TRIAL tunnel=" + reason)
			}
		})
	}
	check, stop := context.WithTimeout(ctx, 35*time.Second)
	defer stop()
	for _, step := range preflight(mode) {
		if err := sandbox(check, false, step).Run(); err != nil {
			fmt.Println("ISLAND_TRIAL failed=" + step)
			return 73
		}
		fmt.Println("ISLAND_TRIAL " + step)
	}
	if mode == "media" {
		pair, err := unix.Socketpair(unix.AF_UNIX, unix.SOCK_STREAM|unix.SOCK_CLOEXEC, 0)
		if err != nil {
			return 75
		}
		pipe := os.NewFile(uintptr(pair[0]), "ui")
		defer pipe.Close()
		child := os.NewFile(uintptr(pair[1]), "worker")
		defer child.Close()
		cmd := sandbox(ctx, false, "media")
		cmd.Stdin, cmd.Stdout = os.Stdin, child
		if cmd.Start() != nil {
			return 78
		}
		child.Close()
		forwardMediaLines(pipe, os.Stdout)
		pipe.Close()
		if err := cmd.Wait(); err != nil || ctx.Err() != nil {
			return 79
		}
		return 0
	}
	bus, err := dbus.ConnectSessionBus()
	if err != nil {
		return 74
	}
	defer bus.Close()
	pair, err := unix.Socketpair(unix.AF_UNIX, unix.SOCK_STREAM|unix.SOCK_CLOEXEC, 0)
	if err != nil {
		return 75
	}
	pipe := os.NewFile(uintptr(pair[0]), "ui")
	defer pipe.Close()
	child := os.NewFile(uintptr(pair[1]), "worker")
	defer child.Close()
	used := initialUsed()
	if used >= trialLimit {
		return 80
	}
	fmt.Printf("ISLAND_TRIAL used=%d\n", used)
	broker := newTrial(trialView{State: "login", Used: used}, bus, pipe, cancel, defaultStateDir(), defaultStageRoot())
	broker.quit = quit
	defer broker.cleanupStaging()
	return broker.hold(alive, bus, filepath.Join(defaultStateDir(), "island-ai", "history"), func() int {
		// A locked screen ends recording and playback.
		if mode == "manual" {
			broker.subscribeScreenLock()
		}
		cmd := sandbox(ctx, false, mode)
		if mode == "manual" {
			if m, e := broker.savedModelPref(); m != "" {
				cmd.Env = append(cmd.Env, "ISLAND_MODEL="+m)
				if e != "" {
					cmd.Env = append(cmd.Env, "ISLAND_EFFORT="+e)
				}
			}
		}
		cmd.Stdin, cmd.Stdout = os.Stdin, child
		if cmd.Start() != nil {
			return 78
		}
		child.Close()
		code := broker.serveWorker(alive, ctx, cancel, pipe, func() error {
			pipe.Close()
			return cmd.Wait()
		})
		<-alive.Done()
		// Let the reply to "logout" leave before the bus closes.
		time.Sleep(200 * time.Millisecond)
		return code
	})
}

// brokerContext ends the broker. Sign-out ends it too.
func brokerContext() (context.Context, context.CancelFunc) {
	return signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM, syscall.SIGHUP)
}

// serveWorker passes on what one worker says until it ends, settles what that
// leaves and returns the exit code. The broker itself goes on.
func (t *trial) serveWorker(broker, worker context.Context, stop context.CancelFunc, pipe io.Reader, wait func() error) int {
	failure := "transport"
	scanner := bufio.NewScanner(pipe)
	for scanner.Scan() {
		if strings.HasPrefix(scanner.Text(), "ISLAND_ACP ") {
			switch scanner.Text() {
			case "ISLAND_ACP phase=login":
				fmt.Println("ISLAND_TRIAL login")
			case "ISLAND_ACP phase=login-exited private=verified":
				fmt.Println("ISLAND_TRIAL authenticated")
			case "ISLAND_ACP session_failure=quota", "ISLAND_ACP session_failure=access", "ISLAND_ACP session_failure=model", "ISLAND_ACP session_failure=timeout", "ISLAND_ACP session_failure=protocol", "ISLAND_ACP session_failure=transport", "ISLAND_ACP session_failure=sign-in":
				failure = strings.TrimPrefix(scanner.Text(), "ISLAND_ACP session_failure=")
				fmt.Println("ISLAND_TRIAL session_failure=" + failure)
			}
			continue
		}
		var event trialEvent
		if json.Unmarshal(scanner.Bytes(), &event) != nil || !t.event(event) {
			stop()
			break
		}
	}
	err := wait()
	expired := errors.Is(worker.Err(), context.DeadlineExceeded)
	stop()
	if broker.Err() != nil {
		t.workerEnded() // nothing more is recorded or sent
		fmt.Println("ISLAND_TRIAL discarded")
		return 0
	}
	t.mu.Lock()
	complete, signedOut := t.view.State == "limit", t.signedOut
	t.mu.Unlock()
	// A sign-out that is not complete keeps the broker, with nothing to read.
	if signedOut {
		fmt.Println("ISLAND_TRIAL discarded")
		return 0
	}
	code := 0
	if complete && (err == nil || expired) {
		t.workerEnded()
		fmt.Println("ISLAND_TRIAL discarded")
	} else {
		var exit *exec.ExitError
		status := 0
		if errors.As(err, &exit) {
			status = exit.ExitCode()
		}
		if expired {
			failure = "timeout"
		}
		fmt.Printf("ISLAND_TRIAL failed=worker exit=%d\n", status)
		t.failSession(failure)
		code = 79
	}
	// session.sh gives the terminal back on this line.
	fmt.Println("ISLAND_TRIAL worker-ended")
	return code
}

// hold exports the object, takes the bus name, opens the history and runs.
// Whoever sees the name finds the object, and its request waits for the history.
// The profile belongs to one broker: it is opened only once the name is ours,
// and closed on every way out.
func (t *trial) hold(alive context.Context, bus *dbus.Conn, historyDir string, run func() int) (code int) {
	over, end := context.WithCancel(alive)
	defer end()
	t.historyOpen, t.over = make(chan struct{}), over.Done()
	if bus.Export(t, "/Chat", trialName) != nil {
		return 76
	}
	if result, err := bus.RequestName(trialName, dbus.NameFlagDoNotQueue); err != nil || result != dbus.RequestNameReplyPrimaryOwner {
		_ = bus.Export(nil, "/Chat", trialName)
		return 77
	}
	// Only now is no other broker using these files.
	cleanStaleStaging(t.stageRoot)
	t.step("history")
	t.openHistory(historyDir, time.Now)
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
func (t *trial) await() bool {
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

// Only the headless fixture can start this action. No CLI or link mounted.
type smokeEcho struct{ interrupted bool }

// The smoke run has one fixed session, whatever is asked for.
func (smokeEcho) NewSession(context.Context) error     { return nil }
func (smokeEcho) Resume(context.Context, string) error { return nil }
func (smokeEcho) SessionID() string                    { return "fixture" }

func (s smokeEcho) Prompt(_ context.Context, t acp.Turn) error {
	if t.Text != "Kiểm tra 43" {
		return acp.ErrDenied
	}
	if s.interrupted {
		if err := t.Delta("Một phần"); err != nil {
			return err
		}
		return acp.ErrProtocol
	}
	return t.Delta("Đã nhận 43")
}

func echoSession() int {
	first := true
	err := dialog(context.Background(), os.Stdout, os.Stdout, initialUsed(), func(ctx context.Context, send func(prompter) error) error {
		if err := json.NewEncoder(os.Stdout).Encode(trialEvent{"ready", "fixture"}); err != nil {
			return err
		}
		fake := smokeEcho{first}
		first = false
		return send(fake)
	})
	if err != nil {
		return 81
	}
	return 0
}
