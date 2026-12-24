package main

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
)

const (
	trialLimit         = 5
	trialInput         = 4096
	trialOutput        = 32 << 10
	maxTurnItems       = 5
	workerLineLimit    = 32 << 20
	maxCatalogModels   = 32
	maxCatalogEfforts  = 8
	maxModelValueBytes = 128
	maxModelNameRunes  = 64
	maxCatalogJSON     = 24 << 10
	defaultModelID     = "gemini-4-hydrogen"
	defaultEffortValue = "medium"
)

type trialEvent struct{ Kind, Value string }
type workerMsg struct {
	Kind, Text, Value string
	Items             []acp.Attachment
	// With "open": a session that has had no turn and is not to be given out as
	// new, because a stored conversation may name it.
	Spent string `json:",omitempty"`
}
type catalogPayload struct {
	Models, Efforts []acp.Choice
}
type modelState struct {
	Model, Effort string
	NeedModel     bool
	switchBroken  bool   // the last switch or open lost the connection
	catalogSent   bool   // persists across ACP resets
	untouched     string // a session made here that has had no turn
}
type prompter interface {
	Prompt(context.Context, acp.Turn) error
}
type modelSwitcher interface {
	Models() []acp.Choice
	Efforts() []acp.Choice
	SetModel(context.Context, string) error
	SetEffort(context.Context, string) error
}
type modelApplier interface {
	modelSwitcher
	Select(context.Context, string) (string, error)
}
type sessionOpener interface {
	NewSession(context.Context) error
	Resume(context.Context, string) error
	SessionID() string
}

func isBidiRune(r rune) bool {
	return r == 0x061C || (r >= 0x200E && r <= 0x200F) ||
		(r >= 0x202A && r <= 0x202E) || (r >= 0x2066 && r <= 0x2069)
}

func isSafeModelValue(s string) bool {
	if len(s) == 0 || len(s) > maxModelValueBytes || !utf8.ValidString(s) {
		return false
	}
	for _, r := range s {
		ok := (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') ||
			(r >= '0' && r <= '9') || r == '.' || r == '_' || r == '-'
		if !ok {
			return false
		}
	}
	return true
}

func isValidDisplayName(s string) bool {
	if !utf8.ValidString(s) || strings.TrimSpace(s) == "" || utf8.RuneCountInString(s) > maxModelNameRunes {
		return false
	}
	for _, r := range s {
		// Line separators take six bytes each in a page, which must hold a whole catalog.
		if unicode.IsControl(r) || isBidiRune(r) || unicode.In(r, unicode.Zl, unicode.Zp) {
			return false
		}
	}
	return true
}

func hasChoice(list []acp.Choice, value string) bool {
	for _, c := range list {
		if c.Value == value {
			return true
		}
	}
	return false
}

func currentChoice(list []acp.Choice) string {
	for _, c := range list {
		if c.Current {
			return c.Value
		}
	}
	return ""
}

func encodeCatalog(models, efforts []acp.Choice) (string, error) {
	if models == nil {
		models = []acp.Choice{}
	}
	if efforts == nil {
		efforts = []acp.Choice{}
	}
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(catalogPayload{Models: models, Efforts: efforts}); err != nil {
		return "", err
	}
	return string(bytes.TrimSuffix(buf.Bytes(), []byte("\n"))), nil
}

func validateCatalog(raw string) ([]acp.Choice, []acp.Choice, bool) {
	if len(raw) == 0 || len(raw) > maxCatalogJSON || !utf8.ValidString(raw) {
		return nil, nil, false
	}
	dec := json.NewDecoder(strings.NewReader(raw))
	dec.DisallowUnknownFields()
	var p catalogPayload
	if err := dec.Decode(&p); err != nil {
		return nil, nil, false
	}
	if err := dec.Decode(&struct{}{}); err != io.EOF {
		return nil, nil, false
	}
	if p.Models == nil || p.Efforts == nil || len(p.Models) > maxCatalogModels || len(p.Efforts) > maxCatalogEfforts {
		return nil, nil, false
	}
	seenModel := make(map[string]bool, len(p.Models))
	curModels := 0
	for _, m := range p.Models {
		if !strings.HasPrefix(m.Value, "gemini-") || !isSafeModelValue(m.Value) || !isValidDisplayName(m.Name) || seenModel[m.Value] {
			return nil, nil, false
		}
		seenModel[m.Value] = true
		if m.Current {
			curModels++
		}
	}
	if curModels > 1 {
		return nil, nil, false
	}
	seenEff := make(map[string]bool, len(p.Efforts))
	curEffs := 0
	for _, e := range p.Efforts {
		if !isSafeModelValue(e.Value) || !isValidDisplayName(e.Name) || seenEff[e.Value] {
			return nil, nil, false
		}
		seenEff[e.Value] = true
		if e.Current {
			curEffs++
		}
	}
	if curEffs > 1 || (len(p.Efforts) > 0 && curModels == 0) {
		return nil, nil, false
	}
	return p.Models, p.Efforts, true
}

func initialModelPref() modelState {
	m := os.Getenv("ISLAND_MODEL")
	if !strings.HasPrefix(m, "gemini-") || !isSafeModelValue(m) {
		return modelState{}
	}
	e := os.Getenv("ISLAND_EFFORT")
	if !isSafeModelValue(e) {
		e = ""
	}
	return modelState{Model: m, Effort: e}
}

func isModelRefusal(err error) bool {
	return err == acp.ErrChooseModel || err == acp.ErrQuota || err == acp.ErrDenied
}

func validText(s string) bool {
	return len(s) <= trialInput && utf8.ValidString(s) && strings.TrimSpace(s) != "" && !strings.ContainsRune(s, 0)
}

func validTurnInput(text string, items []acp.Attachment) bool {
	if len(items) == 0 {
		return validText(text)
	}
	if len(items) > maxTurnItems {
		return false
	}
	return len(text) <= trialInput && utf8.ValidString(text) && !strings.ContainsRune(text, 0)
}

type queuedMsg struct {
	msg    workerMsg
	cancel chan struct{}
}

// workerInput reads broker->worker lines in a single goroutine so cancel
// messages are observed while Prompt runs. At most one non-cancel message may
// be queued; any overflow, malformed JSON, or invalid kind fails with ErrDenied.
type workerInput struct {
	mu            sync.Mutex
	turns         int // sends taken and not finished, cancelled or not
	runningCancel chan struct{}
	queuedCancel  chan struct{}
	queue         chan queuedMsg
	err           error
	stopped       bool
}

func newWorkerInput(r io.Reader) *workerInput {
	w := &workerInput{
		queue: make(chan queuedMsg, 1),
	}
	lines := bufio.NewScanner(r)
	lines.Buffer(make([]byte, 4096), workerLineLimit)
	go w.readLoop(lines)
	return w
}

func (w *workerInput) readLoop(lines *bufio.Scanner) {
	for lines.Scan() {
		var msg workerMsg
		if json.Unmarshal(lines.Bytes(), &msg) != nil {
			w.fail(acp.ErrDenied)
			return
		}
		switch msg.Kind {
		case "cancel":
			if msg.Text != "" || msg.Value != "" || len(msg.Items) > 0 {
				w.fail(acp.ErrDenied)
				return
			}
			w.mu.Lock()
			if w.runningCancel != nil {
				close(w.runningCancel)
				w.runningCancel = nil
			} else if w.queuedCancel != nil {
				close(w.queuedCancel)
				w.queuedCancel = nil
			}
			w.mu.Unlock()
		case "send", "reset":
			if len(w.queue) >= cap(w.queue) {
				w.fail(acp.ErrDenied)
				return
			}
			q := queuedMsg{msg: msg}
			if msg.Kind == "send" {
				q.cancel = make(chan struct{})
				w.mu.Lock()
				w.queuedCancel = q.cancel
				w.turns++
				w.mu.Unlock()
			}
			w.queue <- q
		case "model", "effort":
			if msg.Text != "" || len(msg.Items) > 0 || msg.Value == "" {
				w.fail(acp.ErrDenied)
				return
			}
			w.mu.Lock()
			busy := w.runningCancel != nil
			w.mu.Unlock()
			if busy || len(w.queue) >= cap(w.queue) {
				w.fail(acp.ErrDenied)
				return
			}
			w.queue <- queuedMsg{msg: msg}
		case "open":
			if msg.Text != "" || len(msg.Items) > 0 {
				w.fail(acp.ErrDenied)
				return
			}
			w.mu.Lock()
			busy := w.turns > 0
			w.mu.Unlock()
			if busy || len(w.queue) >= cap(w.queue) {
				w.fail(acp.ErrDenied)
				return
			}
			w.queue <- queuedMsg{msg: msg}
		default:
			w.fail(acp.ErrDenied)
			return
		}
	}
	w.fail(lines.Err())
}

func (w *workerInput) fail(err error) {
	w.mu.Lock()
	if !w.stopped {
		w.stopped = true
		w.err = err
		if w.runningCancel != nil {
			close(w.runningCancel)
			w.runningCancel = nil
		}
		if w.queuedCancel != nil {
			close(w.queuedCancel)
			w.queuedCancel = nil
		}
		close(w.queue)
	}
	w.mu.Unlock()
}

func (w *workerInput) next() (queuedMsg, bool, error) {
	w.mu.Lock()
	if w.err != nil {
		err := w.err
		w.mu.Unlock()
		return queuedMsg{}, false, err
	}
	w.mu.Unlock()

	q, ok := <-w.queue
	w.mu.Lock()
	defer w.mu.Unlock()
	if w.err != nil {
		return queuedMsg{}, false, w.err
	}
	if !ok {
		return queuedMsg{}, false, nil
	}
	if q.cancel != nil && w.queuedCancel == q.cancel {
		w.queuedCancel = nil
		w.runningCancel = q.cancel
	}
	return q, true, nil
}

func (w *workerInput) finishTurn(cancel chan struct{}) {
	if cancel == nil {
		return
	}
	w.mu.Lock()
	w.turns--
	if w.runningCancel == cancel {
		w.runningCancel = nil
	}
	w.mu.Unlock()
}

func (w *workerInput) loadErr() error {
	w.mu.Lock()
	defer w.mu.Unlock()
	return w.err
}

// The host sets the previous reservation count in the guest kernel command
// line. Both sides of the sandbox read it independently and fail closed.
func initialUsed() int {
	args, _ := os.ReadFile("/proc/cmdline")
	for _, arg := range strings.Fields(string(args)) {
		if raw, ok := strings.CutPrefix(arg, "island.used="); ok {
			if n, err := strconv.Atoi(raw); err == nil && n >= 0 && n < trialLimit {
				return n
			}
		}
	}
	return trialLimit
}

// Keep the budget and the private input reader outside disposable ACP
// processes. Only the explicit reset control (workerMsg{Kind:"reset"}) can replace one.
func dialog(ctx context.Context, r io.Reader, w io.Writer, used int, run func(context.Context, func(prompter) error) error) error {
	return dialogWithState(ctx, r, w, used, &modelState{}, run)
}

func dialogWithState(ctx context.Context, r io.Reader, w io.Writer, used int, state *modelState, run func(context.Context, func(prompter) error) error) error {
	in := newWorkerInput(r)
	out := json.NewEncoder(w)
	for used < trialLimit {
		start := used
		reason := "protocol"
		err := run(ctx, func(client prompter) error {
			err := readTurnsWithState(ctx, in, out, client, &used, state)
			if c, ok := client.(*acp.Client); ok && c.FailureStage() != "" {
				reason = c.FailureStage()
			}
			return err
		})
		broken := state.switchBroken
		state.switchBroken, state.untouched = false, ""
		if err == errSignedOut && ctx.Err() == nil {
			// "open-failed" has told the broker. It owes a reset.
		} else {
			if err == nil || ctx.Err() != nil || (start == used && !broken) {
				return err
			}
			switch err {
			case context.DeadlineExceeded:
				reason = "timeout"
			case acp.ErrSessionGone:
				reason = "session"
			case acp.ErrProtocol:
			default:
				return err // Includes quota, permissions, authentication and access.
			}
			if err := out.Encode(trialEvent{"interrupted", reason}); err != nil {
				return err
			}
		}
		if used == trialLimit {
			return nil
		}
		q, ok, inErr := in.next()
		if inErr != nil {
			return inErr
		}
		if !ok || q.msg.Kind != "reset" || q.msg.Text != "" || q.msg.Value != "" || len(q.msg.Items) != 0 {
			return acp.ErrDenied
		}
	}
	return nil
}

func readTurns(ctx context.Context, in *workerInput, out *json.Encoder, client prompter, used *int) error {
	return readTurnsWithState(ctx, in, out, client, used, &modelState{})
}

func readTurnsWithState(ctx context.Context, in *workerInput, out *json.Encoder, client prompter, used *int, state *modelState) error {
	for *used < trialLimit {
		q, ok, err := in.next()
		if err != nil {
			return err
		}
		if !ok {
			return nil
		}
		msg := q.msg
		if ctx.Err() != nil {
			return acp.ErrDenied
		}
		if msg.Kind == "model" || msg.Kind == "effort" {
			if err := handleModelSwitch(ctx, out, client, msg, state); err != nil {
				return err
			}
			continue
		}
		if msg.Kind == "open" {
			if msg.Spent != "" && msg.Spent == state.untouched {
				state.untouched = ""
			}
			if err := handleOpen(ctx, out, client, msg.Value, state); err != nil {
				return err
			}
			continue
		}
		if msg.Kind != "send" || msg.Value != "" || !validTurnInput(msg.Text, msg.Items) {
			return acp.ErrDenied
		}
		if state.NeedModel {
			return acp.ErrChooseModel
		}
		*used++
		if so, ok := client.(sessionOpener); ok && so.SessionID() == state.untouched {
			state.untouched = ""
		}
		remaining := trialOutput
		turnCtx, stop := context.WithTimeout(ctx, 65*time.Second)
		err = client.Prompt(turnCtx, acp.Turn{
			Text:        msg.Text,
			Attachments: msg.Items,
			Share:       len(msg.Items) > 0,
			Cancel:      q.cancel,
			Delta: func(delta string) error {
				if len(delta) > remaining {
					return acp.ErrProtocol
				}
				remaining -= len(delta)
				for len(delta) > 0 {
					n := min(len(delta), 4096)
					for n < len(delta) && n > 0 && !utf8.RuneStart(delta[n]) {
						n--
					}
					if n == 0 {
						return acp.ErrProtocol
					}
					if err := out.Encode(trialEvent{"delta", delta[:n]}); err != nil {
						return err
					}
					delta = delta[n:]
				}
				return nil
			},
		})
		stop()
		in.finishTurn(q.cancel)
		if qerr := in.loadErr(); qerr != nil {
			return qerr
		}
		if err == acp.ErrCancelled {
			if err := out.Encode(trialEvent{"cancelled", ""}); err != nil {
				return err
			}
			continue
		}
		if err != nil {
			return err
		}
		kind := "done"
		if remaining == trialOutput {
			kind = "empty"
		}
		if err := out.Encode(trialEvent{kind, ""}); err != nil {
			return err
		}
	}
	return nil
}

func emitCatalog(out *json.Encoder, ms modelSwitcher) error {
	raw, err := encodeCatalog(ms.Models(), ms.Efforts())
	if err != nil {
		return err
	}
	return out.Encode(trialEvent{"catalog", raw})
}

func handleModelSwitch(ctx context.Context, out *json.Encoder, client prompter, msg workerMsg, state *modelState) error {
	ms, ok := client.(modelSwitcher)
	if !ok || msg.Text != "" || len(msg.Items) > 0 || msg.Value == "" {
		return acp.ErrDenied
	}
	switchCtx, stop := context.WithTimeout(ctx, 35*time.Second)
	var err error
	if msg.Kind == "model" {
		if msg.Value == "default" {
			err = ms.SetModel(switchCtx, defaultModelID)
			if err == nil && len(ms.Efforts()) > 0 {
				if !hasChoice(ms.Efforts(), defaultEffortValue) {
					err = acp.ErrChooseModel
				} else {
					err = ms.SetEffort(switchCtx, defaultEffortValue)
				}
			}
		} else {
			err = ms.SetModel(switchCtx, msg.Value)
		}
	} else {
		err = ms.SetEffort(switchCtx, msg.Value)
	}
	stop()
	if err != nil {
		if isModelRefusal(err) {
			state.NeedModel = true
			if cerr := emitCatalog(out, ms); cerr != nil {
				return cerr
			}
			return out.Encode(trialEvent{"choose", "failed"})
		}
		state.switchBroken = true
		return err
	}
	cm := currentChoice(ms.Models())
	if cm == "" || !strings.HasPrefix(cm, "gemini-") {
		state.NeedModel = true
		if cerr := emitCatalog(out, ms); cerr != nil {
			return cerr
		}
		return out.Encode(trialEvent{"choose", "failed"})
	}
	state.NeedModel = false
	state.Model = cm
	state.Effort = currentChoice(ms.Efforts())
	if cerr := emitCatalog(out, ms); cerr != nil {
		return cerr
	}
	return out.Encode(trialEvent{"chosen", cm})
}

// applyModel puts the wanted model and effort on the session in use. A refusal
// is not an error: its reason is returned and the user has to choose.
func applyModel(ctx context.Context, c modelApplier, state *modelState) (chooseReason string, err error) {
	if state.Model != "" {
		if !hasChoice(c.Models(), state.Model) {
			chooseReason = "missing"
		} else {
			err := c.SetModel(ctx, state.Model)
			if err == nil && state.Effort != "" && hasChoice(c.Efforts(), state.Effort) {
				err = c.SetEffort(ctx, state.Effort)
			}
			if err != nil {
				if !isModelRefusal(err) {
					return "", err
				}
				chooseReason = "failed"
			}
		}
	} else if _, err := c.Select(ctx, ""); err != nil {
		switch err {
		case acp.ErrChooseModel:
			chooseReason = "missing"
		case acp.ErrQuota, acp.ErrDenied:
			chooseReason = "failed"
		default:
			return "", err
		}
	}
	cm := currentChoice(c.Models())
	if chooseReason == "" && (cm == "" || !strings.HasPrefix(cm, "gemini-")) {
		chooseReason = "missing"
	}
	return chooseReason, nil
}

// errSignedOut ends the CLI process after "open-failed" has said why.
var errSignedOut = errors.New("sign-in lost while opening a session")

// openFailure names a refused new or resumed session, or returns "". A
// suspended or ineligible account is not one: it ends the worker.
func openFailure(err error) string {
	switch err {
	case acp.ErrSessionGone:
		return "gone"
	case acp.ErrSignIn:
		return "sign-in"
	case acp.ErrQuota:
		return "quota"
	case acp.ErrDenied:
		return "denied"
	}
	return ""
}

func refusedAccount(err error) bool {
	return err == acp.ErrSuspended || err == acp.ErrEntitlement
}

// handleOpen makes value the session in use, or a new one if value is empty.
// It costs no turn. The catalogue, if it changed or a model has to be chosen,
// is sent before "opened".
func handleOpen(ctx context.Context, out *json.Encoder, client prompter, value string, state *modelState) error {
	so, ok := client.(sessionOpener)
	if !ok {
		return acp.ErrDenied
	}
	current := so.SessionID()
	inUse := current != "" && (value == current || (value == "" && current == state.untouched))
	if inUse && !state.NeedModel {
		return out.Encode(trialEvent{"opened", current})
	}
	ma, hasModels := client.(modelApplier)
	var before string
	if hasModels {
		var err error
		if before, err = encodeCatalog(ma.Models(), ma.Efforts()); err != nil {
			return err
		}
	}
	if !inUse {
		openCtx, stop := context.WithTimeout(ctx, 35*time.Second)
		var err error
		if value == "" {
			if err = so.NewSession(openCtx); err == nil {
				state.untouched = so.SessionID()
			}
		} else {
			err = so.Resume(openCtx, value)
		}
		stop()
		if err != nil {
			if reason := openFailure(err); reason != "" {
				if werr := out.Encode(trialEvent{"open-failed", reason}); werr != nil {
					return werr
				}
				if err == acp.ErrSignIn {
					return errSignedOut
				}
				return nil
			}
			state.switchBroken = !refusedAccount(err)
			return err
		}
	}
	if hasModels {
		modelCtx, stop := context.WithTimeout(ctx, 35*time.Second)
		chooseReason, err := applyModel(modelCtx, ma, state)
		stop()
		if err != nil {
			if refusedAccount(err) {
				return err
			}
			// The session has changed already, so this is never "open-failed".
			state.switchBroken = true
			if err == acp.ErrSignIn {
				return acp.ErrProtocol
			}
			return err
		}
		neededModel := state.NeedModel
		state.NeedModel = chooseReason != ""
		after, err := encodeCatalog(ma.Models(), ma.Efforts())
		if err != nil {
			return err
		}
		if after != before || neededModel || state.NeedModel {
			if err := out.Encode(trialEvent{"catalog", after}); err != nil {
				return err
			}
		}
		if state.NeedModel {
			if err := out.Encode(trialEvent{"choose", chooseReason}); err != nil {
				return err
			}
		}
	}
	return out.Encode(trialEvent{"opened", so.SessionID()})
}

// FD 0 belongs to the CLI login terminal. FD 1 is a duplex socketpair
// reserved for the guest UI. Neither descriptor is passed to ACP.
func manualSession(ctx context.Context, c *acp.Client, term io.Writer, send func(prompter) error) error {
	state := initialModelPref()
	return manualSessionWithState(ctx, c, term, &state, send)
}

func manualSessionWithState(ctx context.Context, c *acp.Client, term io.Writer, state *modelState, send func(prompter) error) error {
	return manualSessionIO(ctx, c, os.Stdout, term, state, send)
}

func manualSessionIO(ctx context.Context, c *acp.Client, w, term io.Writer, state *modelState, send func(prompter) error) error {
	setup, stop := context.WithTimeout(ctx, 35*time.Second)
	defer stop()
	if err := c.Open(setup, ""); err != nil {
		return err
	}
	state.untouched = c.SessionID()
	out := json.NewEncoder(w)
	chooseReason, err := applyModel(setup, c, state)
	if err != nil {
		return err
	}
	cm := currentChoice(c.Models())
	if !state.catalogSent && c.Capabilities().Audio {
		if err := out.Encode(trialEvent{"caps", "audio"}); err != nil {
			return err
		}
	}
	if err := emitCatalog(out, c); err != nil {
		return err
	}
	state.catalogSent = true
	if chooseReason != "" {
		state.NeedModel = true
		if err := out.Encode(trialEvent{"choose", chooseReason}); err != nil {
			return err
		}
	} else {
		state.NeedModel = false
		if err := out.Encode(trialEvent{"ready", cm}); err != nil {
			return err
		}
	}
	io.WriteString(term, "\nReady. Minimize Konsole, click Dynamic Island at the top, then AI. Leave this terminal open.\n")
	return send(c)
}
