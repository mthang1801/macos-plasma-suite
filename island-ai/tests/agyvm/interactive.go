// P0.5N.2. Guest-only test broker, no host D-Bus, disk or prompt logs.
package main

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"net"
	"os"
	"strings"
	"sync"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/godbus/dbus/v5"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/folders"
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
	staged         []internalStaged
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
	turnWriting    bool
	turnCancel     bool
	hasCatalog     bool
	catalogDirty   bool
	pendingModel   bool
	pendingReset   bool
	gen            uint64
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
	if handled, reply, derr := t.dispatchCompose(request); handled {
		return reply, derr
	}
	t.mu.Lock()
	v := &t.view
	switch {
	case strings.HasPrefix(request, "poll:"):
		n, k, ok := parseCursor(strings.TrimPrefix(request, "poll:"))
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
		v.State = "connecting"
		v.ModelNotice = ""
		t.pendingModel = true
		data, _ := marshalViewWire(t.copyViewWireLocked(true))
		t.mu.Unlock()
		if err := t.sendWorkerMsg(workerMsg{Kind: kind, Value: val}); err != nil {
			t.mu.Lock()
			notice := "[Không gửi được yêu cầu đổi mô hình.]"
			if kind == "effort" {
				notice = "[Không gửi được yêu cầu đổi mức suy luận.]"
			}
			failedJSON, dir, paths := t.failSendLocked(notice)
			t.mu.Unlock()
			t.cancelVoice()
			removeStageFiles(dir, paths)
			return failedJSON, nil
		}
		return string(data), nil
	case request == "verified" && v.Model == "fixture" && v.Used == 3 && v.State == "ready":
		fmt.Println("ISLAND_TRIAL smoke-pass")
		data, _ := json.Marshal(t.copyView())
		t.mu.Unlock()
		return string(data), nil
	case request == "reset" && v.State == "interrupted" && v.Used < trialLimit && v.Recording == nil:
		v.State = "connecting"
		t.pendingReset = true
		t.pendingModel = false
		data, _ := json.Marshal(t.copyView())
		t.mu.Unlock()
		if err := t.sendWorkerMsg(workerMsg{Kind: "reset"}); err != nil {
			t.mu.Lock()
			failedJSON, dir, paths := t.failSendLocked("[Không gửi được yêu cầu đặt lại.]")
			t.mu.Unlock()
			t.cancelVoice()
			removeStageFiles(dir, paths)
			return failedJSON, nil
		}
		return string(data), nil
	case request == "logout" || request == "stop":
		*v = trialView{State: "closed", Used: v.Used, ShareAccepted: v.ShareAccepted}
		t.hasCatalog, t.catalogDirty, t.pendingModel, t.pendingReset = false, false, false, false
		dir, paths := t.takeStageCleanupLocked()
		t.panel.clear()
		data, _ := json.Marshal(t.copyView())
		cancel := t.cancel
		t.mu.Unlock()
		t.cancelVoice()
		removeStageFiles(dir, paths)
		if cancel != nil {
			cancel()
		}
		return string(data), nil
	case strings.HasPrefix(request, "send:"):
		text := strings.TrimPrefix(request, "send:")
		if v.State != "ready" || v.Used >= trialLimit || !validText(text) || v.Recording != nil {
			t.mu.Unlock()
			return "", dbus.NewError("org.example.InvalidTurn", nil)
		}
		if len(t.staged) > 0 {
			t.mu.Unlock()
			return "", dbus.NewError("org.example.ItemsChanged", nil)
		}
		v.Used++
		v.State = "streaming"
		v.VoiceNotice = ""
		t.panel.appendMessage("user", "text", text, "")
		fmt.Printf("ISLAND_TRIAL reserved=%d\n", v.Used)
		t.turnWriting = true
		t.turnCancel = false
		data, _ := json.Marshal(t.copyView())
		t.mu.Unlock()
		return t.writeTurnOutsideLock(workerMsg{Kind: "send", Text: text}, string(data))
	default:
		t.mu.Unlock()
		return "", dbus.NewError("org.example.InvalidAction", nil)
	}
}

func (t *trial) event(e trialEvent) bool {
	var cleanDir string
	var cleanPaths []string
	var saveModelPref bool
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
	case e.Kind == "ready" && (v.State == "login" || (v.State == "connecting" && !t.pendingModel)):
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
		if v.State == "connecting" {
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
	case e.Kind == "chosen" && v.State == "connecting" && t.pendingModel && t.hasCatalog:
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
	case e.Kind == "choose" && (v.State == "login" || v.State == "connecting") && t.hasCatalog:
		if e.Value != "missing" && e.Value != "failed" {
			t.mu.Unlock()
			return false
		}
		if t.pendingReset {
			t.panel.newConversation()
		}
		t.pendingReset = false
		t.pendingModel = false
		v.State = "choose"
		v.ModelNotice = e.Value
		if e.Value == "missing" {
			v.Model = ""
		} else {
			v.Model = currentChoice(v.Models)
		}
		fmt.Println("ISLAND_TRIAL choose=" + e.Value)
	case e.Kind == "opened" || e.Kind == "open-failed":
		// Nothing asks the worker to open a session yet.
	case e.Kind == "delta" && v.State == "streaming":
		if !t.panel.appendPreview(e.Value) {
			t.mu.Unlock()
			return false
		}
	case e.Kind == "interrupted" && (v.State == "streaming" || (v.State == "connecting" && t.pendingModel)):
		switch e.Value {
		case "timeout", "session", "protocol", "event", "result", "frame", "response-id", "eof", "rpc", "rpc-internal", "max_tokens", "max_turn_requests", "refusal", "cancelled", "stop-reason":
		default:
			t.mu.Unlock()
			return false
		}
		t.finishReply()
		v.State = "interrupted"
		if t.pendingModel {
			t.pendingModel = false
			t.appendNotice("[Không đổi được mô hình · " + e.Value + " · Bấm ＋ Cuộc mới để tiếp tục.]")
		} else {
			t.appendNotice("[Lượt bị ngắt · " + e.Value + " · Đã tính lượt, không tự gửi lại.]")
		}
		fmt.Println("ISLAND_TRIAL interrupted=" + e.Value)
		if v.Used >= trialLimit {
			v.State = "limit"
		}
	case e.Kind == "cancelled" && v.State == "streaming":
		t.finishReply()
		t.panel.appendMessage("notice", "text", "[Đã dừng.]", "")
		v.State = "ready"
		fmt.Println("ISLAND_TRIAL cancelled")
		if v.Used >= trialLimit {
			v.State = "limit"
		}
	case (e.Kind == "done" || e.Kind == "empty") && v.State == "streaming":
		t.finishReply()
		if e.Kind == "empty" {
			t.panel.appendMessage("notice", "text", "[Gemini không trả về văn bản.]", "")
		}
		v.State = "ready"
		fmt.Printf("ISLAND_TRIAL done=%d\n", v.Used)
		if v.Used == trialLimit {
			v.State = "limit"
		}
	default:
		t.mu.Unlock()
		return false
	}
	atLimit := v.State == "limit"
	if atLimit {
		cleanDir, cleanPaths = t.takeStageCleanupLocked()
	}
	t.mu.Unlock()
	if saveModelPref {
		t.savePref()
	}
	if atLimit {
		t.cancelVoice()
		removeStageFiles(cleanDir, cleanPaths)
	}
	return true
}

func interactive() int {
	args, _ := os.ReadFile("/proc/cmdline")
	if !inGuest() || os.Getuid() != 1000 || !strings.Contains(" "+strings.TrimSpace(string(args))+" ", " island.interactive=1 ") {
		return 70
	}
	media := hasMediaArg(string(args))
	if media {
		if _, err := os.Stat("/run/island/smoke"); err == nil {
			return 70
		}
	}
	ctx, cancel := context.WithTimeout(context.Background(), 40*time.Minute)
	defer cancel()
	if os.Mkdir(bridgeDir, 0700) != nil {
		return 71
	}
	defer os.RemoveAll(bridgeDir)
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
	check, stop := context.WithTimeout(ctx, 35*time.Second)
	defer stop()
	for _, mode := range []string{"fresh", "tls"} {
		if err := sandbox(check, false, mode).Run(); err != nil {
			fmt.Println("ISLAND_TRIAL failed=" + mode)
			return 73
		}
		fmt.Println("ISLAND_TRIAL " + mode)
	}
	if media {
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
	mode := "manual"
	if _, err := os.Stat("/run/island/smoke"); err == nil {
		mode = "echo"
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
	defer broker.cleanupStaging()
	if mode == "manual" {
		broker.subscribeScreenLock()
	}
	if bus.Export(broker, "/Chat", trialName) != nil {
		return 76
	}
	if result, err := bus.RequestName(trialName, dbus.NameFlagDoNotQueue); err != nil || result != dbus.RequestNameReplyPrimaryOwner {
		return 77
	}
	// Only now is no other broker using these files.
	cleanStaleStaging(broker.stageRoot)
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
		if json.Unmarshal(scanner.Bytes(), &event) != nil || !broker.event(event) {
			cancel()
			break
		}
	}
	pipe.Close()
	err = cmd.Wait()
	broker.mu.Lock()
	complete := broker.view.State == "limit"
	broker.mu.Unlock()
	if ctx.Err() == nil && (err != nil || !complete) {
		fmt.Printf("ISLAND_TRIAL failed=worker exit=%d\n", cmd.ProcessState.ExitCode())
		broker.failSession(failure)
		<-ctx.Done()
		return 79
	}
	fmt.Println("ISLAND_TRIAL discarded")
	if complete {
		<-ctx.Done()
	}
	return 0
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
