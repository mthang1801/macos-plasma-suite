// Package worker is what runs in the sandbox beside the CLI: it takes the
// broker's messages, drives ACP sessions and says what happened.
package worker

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
)

const (
	InputLimit      = 4096      // bytes of the text of a message
	AnswerLimit     = 512 << 10 // bytes of an answer: a guard for memory and disk
	MaxItems        = 5         // attachments of a message
	ModelValueBytes = 128       // of a model or effort value
	DefaultModel    = "gemini-4-hydrogen"
	DefaultEffort   = "medium"

	workerLineLimit = 32 << 20

	// A turn has no time of its own. It is given up once the CLI has sent
	// nothing at all for this long.
	silenceLimit = 3 * time.Minute
)

// Event is a line from the worker to the broker. Kind "cli-gone" says that the
// CLI ended while the worker waited, and that it has not been given anything
// sent to the worker since the last turn's end.
type Event struct{ Kind, Value string }

// Message is a line from the broker to the worker.
type Message struct {
	Kind, Text, Value string
	Items             []acp.Attachment
	// With "open": a session that has had no turn and is not to be given out as
	// new, because a stored conversation may name it.
	Spent string `json:",omitempty"`
}

// Catalog is the value of a "catalog" event.
type Catalog struct {
	Models, Efforts []acp.Choice
}

// ModelState is the model and effort wanted of a session.
type ModelState struct {
	Model, Effort string
	NeedModel     bool
	switchBroken  bool            // the last switch or open lost the connection
	catalogSent   bool            // persists across ACP resets
	untouched     string          // a session made here that has had no turn
	ended         <-chan struct{} // closed once the CLI in use has ended; nil: unknown
}

// Preferred is the state for a remembered choice. What is not a safe Gemini
// value is left out.
func Preferred(model, effort string) ModelState {
	if !strings.HasPrefix(model, "gemini-") || !SafeModelValue(model) {
		return ModelState{}
	}
	if !SafeModelValue(effort) {
		effort = ""
	}
	return ModelState{Model: model, Effort: effort}
}

// Budget is how many messages a worker takes: Limit of them, of which Used are
// gone. A Limit of 0 is no limit.
type Budget struct{ Used, Limit int }

func (b Budget) spent() bool { return b.Limit > 0 && b.Used >= b.Limit }

// Prompter takes one message at a time, as *acp.Client does.
type Prompter interface {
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

// SafeModelValue reports whether s can name a model or effort.
func SafeModelValue(s string) bool {
	if len(s) == 0 || len(s) > ModelValueBytes || !utf8.ValidString(s) {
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

// HasChoice reports whether value is among list.
func HasChoice(list []acp.Choice, value string) bool {
	for _, c := range list {
		if c.Value == value {
			return true
		}
	}
	return false
}

// CurrentChoice is the value of the current one, or "".
func CurrentChoice(list []acp.Choice) string {
	for _, c := range list {
		if c.Current {
			return c.Value
		}
	}
	return ""
}

// EncodeCatalog is the value of a "catalog" event.
func EncodeCatalog(models, efforts []acp.Choice) (string, error) {
	if models == nil {
		models = []acp.Choice{}
	}
	if efforts == nil {
		efforts = []acp.Choice{}
	}
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(Catalog{Models: models, Efforts: efforts}); err != nil {
		return "", err
	}
	return string(bytes.TrimSuffix(buf.Bytes(), []byte("\n"))), nil
}

func isModelRefusal(err error) bool {
	return err == acp.ErrChooseModel || err == acp.ErrQuota || err == acp.ErrDenied
}

// ValidText reports whether s can be the text of a message without attachments.
func ValidText(s string) bool {
	return len(s) <= InputLimit && utf8.ValidString(s) && strings.TrimSpace(s) != "" && !strings.ContainsRune(s, 0)
}

func validTurnInput(text string, items []acp.Attachment) bool {
	if len(items) == 0 {
		return ValidText(text)
	}
	if len(items) > MaxItems {
		return false
	}
	return len(text) <= InputLimit && utf8.ValidString(text) && !strings.ContainsRune(text, 0)
}

type queuedMsg struct {
	msg    Message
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
		var msg Message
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

func (w *workerInput) next() (queuedMsg, bool, error) { return w.nextUnless(nil) }

// nextUnless takes a message. It gives errCLIGone instead once ended is closed,
// also for a message that is there by then.
func (w *workerInput) nextUnless(ended <-chan struct{}) (queuedMsg, bool, error) {
	w.mu.Lock()
	if w.err != nil {
		err := w.err
		w.mu.Unlock()
		return queuedMsg{}, false, err
	}
	w.mu.Unlock()

	var q queuedMsg
	ok := true
	select {
	case q, ok = <-w.queue:
	case <-ended:
	}
	w.mu.Lock()
	defer w.mu.Unlock()
	if w.err != nil {
		return queuedMsg{}, false, w.err
	}
	if !ok {
		return queuedMsg{}, false, nil
	}
	select {
	case <-ended:
		return queuedMsg{}, false, errCLIGone
	default:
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

// Dialog keeps the budget and the private input reader outside disposable ACP
// processes. Only the explicit reset control (Message{Kind:"reset"}) can replace one.
func Dialog(ctx context.Context, r io.Reader, w io.Writer, budget Budget, state *ModelState, run func(context.Context, func(Prompter) error) error) error {
	in := newWorkerInput(r)
	out := json.NewEncoder(w)
	for !budget.spent() {
		start := budget.Used
		reason := "protocol"
		err := run(ctx, func(client Prompter) error {
			err := readTurnsWithState(ctx, in, out, client, &budget, state)
			if c, ok := client.(interface{ FailureStage() string }); ok && c.FailureStage() != "" {
				reason = c.FailureStage()
			}
			return err
		})
		broken := state.switchBroken
		state.switchBroken, state.untouched = false, ""
		if err == errSignedOut && ctx.Err() == nil {
			// "open-failed" has told the broker. It owes a reset.
		} else {
			if err == nil || ctx.Err() != nil || (start == budget.Used && !broken) {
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
			if err := out.Encode(Event{"interrupted", reason}); err != nil {
				return err
			}
		}
		if budget.spent() {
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

func readTurns(ctx context.Context, in *workerInput, out *json.Encoder, client Prompter, budget *Budget) error {
	return readTurnsWithState(ctx, in, out, client, budget, &ModelState{})
}

func readTurnsWithState(ctx context.Context, in *workerInput, out *json.Encoder, client Prompter, budget *Budget, state *ModelState) error {
	for !budget.spent() {
		q, ok, err := in.nextUnless(state.ended)
		if err == errCLIGone {
			return gone(in, out)
		}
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
				if state.diedOf(err) {
					state.switchBroken = false
					return gone(in, out)
				}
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
		budget.Used++
		if so, ok := client.(sessionOpener); ok && so.SessionID() == state.untouched {
			state.untouched = ""
		}
		turnCtx, stop := context.WithCancelCause(ctx)
		// A timer of the runtime counts the time awake only: hours of suspend
		// are not silence. The wall clock is never read here.
		silence := afterFunc(silenceLimit, func() { stop(errSilent) })
		answer := answerWriter{out: out, room: AnswerLimit}
		err = client.Prompt(turnCtx, acp.Turn{
			Text:        msg.Text,
			Attachments: msg.Items,
			Share:       len(msg.Items) > 0,
			Cancel:      q.cancel,
			Alive:       func() { silence.Reset(silenceLimit) },
			Delta:       answer.delta,
		})
		silence.Stop()
		if err != nil && context.Cause(turnCtx) == errSilent {
			err = context.DeadlineExceeded
		}
		stop(nil)
		if errors.Is(err, acp.ErrUnwritten) {
			return gone(in, out)
		}
		in.finishTurn(q.cancel)
		if qerr := in.loadErr(); qerr != nil {
			return qerr
		}
		// Nothing came before the model's limit: there is nothing to continue.
		if err == acp.ErrLength && answer.room == AnswerLimit {
			err = nil
		}
		kind := "done"
		switch {
		// The CLI may have finished before it heard that it was enough.
		case err == acp.ErrLength || answer.full && (err == nil || err == acp.ErrCancelled || err == acp.ErrStop):
			kind = "limit"
		case err == acp.ErrRefused:
			kind = "refused"
		case err == acp.ErrCancelled:
			kind = "cancelled"
		case err != nil:
			return err
		case answer.room == AnswerLimit:
			kind = "empty"
		}
		if err := out.Encode(Event{kind, ""}); err != nil {
			return err
		}
	}
	return nil
}

var (
	errSilent  = errors.New("nothing came from the CLI")
	errCLIGone = errors.New("the CLI ended while the worker waited")
)

// gone says "cli-gone" and then takes what the broker still sends, so that none
// of its writes fails, until it ends the line. None of it is used.
func gone(in *workerInput, out *json.Encoder) error {
	if err := out.Encode(Event{"cli-gone", ""}); err != nil {
		return err
	}
	for {
		if _, ok, err := in.next(); !ok || err != nil {
			return errCLIGone
		}
	}
}

// diedOf reports that err is that the CLI ended: the exchange broke off, and the
// process is gone or goes at once.
func (s *ModelState) diedOf(err error) bool {
	if s.ended == nil || err != acp.ErrProtocol && !errors.Is(err, acp.ErrUnwritten) {
		return false
	}
	select {
	case <-s.ended:
		return true
	case <-time.After(time.Second):
		return false
	}
}

// answerWriter passes an answer on in small pieces, up to room bytes. It keeps
// none of it.
type answerWriter struct {
	out  *json.Encoder
	room int
	full bool // the answer had more
}

func (a *answerWriter) delta(delta string) error {
	if a.full {
		return acp.ErrStop
	}
	if len(delta) > a.room {
		n := a.room
		for n > 0 && !utf8.RuneStart(delta[n]) {
			n--
		}
		delta, a.full = delta[:n], true
	}
	a.room -= len(delta)
	for len(delta) > 0 {
		n := min(len(delta), 4096)
		for n < len(delta) && n > 0 && !utf8.RuneStart(delta[n]) {
			n--
		}
		if n == 0 {
			return acp.ErrProtocol
		}
		if err := a.out.Encode(Event{"delta", delta[:n]}); err != nil {
			return err
		}
		delta = delta[n:]
	}
	if a.full {
		return acp.ErrStop
	}
	return nil
}

func emitCatalog(out *json.Encoder, ms modelSwitcher) error {
	raw, err := EncodeCatalog(ms.Models(), ms.Efforts())
	if err != nil {
		return err
	}
	return out.Encode(Event{"catalog", raw})
}

func handleModelSwitch(ctx context.Context, out *json.Encoder, client Prompter, msg Message, state *ModelState) error {
	ms, ok := client.(modelSwitcher)
	if !ok || msg.Text != "" || len(msg.Items) > 0 || msg.Value == "" {
		return acp.ErrDenied
	}
	switchCtx, stop := context.WithTimeout(ctx, 35*time.Second)
	var err error
	if msg.Kind == "model" {
		if msg.Value == "default" {
			err = ms.SetModel(switchCtx, DefaultModel)
			if err == nil && len(ms.Efforts()) > 0 {
				if !HasChoice(ms.Efforts(), DefaultEffort) {
					err = acp.ErrChooseModel
				} else {
					err = ms.SetEffort(switchCtx, DefaultEffort)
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
			return out.Encode(Event{"choose", "failed"})
		}
		state.switchBroken = true
		return err
	}
	cm := CurrentChoice(ms.Models())
	if cm == "" || !strings.HasPrefix(cm, "gemini-") {
		state.NeedModel = true
		if cerr := emitCatalog(out, ms); cerr != nil {
			return cerr
		}
		return out.Encode(Event{"choose", "failed"})
	}
	state.NeedModel = false
	state.Model = cm
	state.Effort = CurrentChoice(ms.Efforts())
	if cerr := emitCatalog(out, ms); cerr != nil {
		return cerr
	}
	return out.Encode(Event{"chosen", cm})
}

// applyModel puts the wanted model and effort on the session in use. A refusal
// is not an error: its reason is returned and the user has to choose.
func applyModel(ctx context.Context, c modelApplier, state *ModelState) (chooseReason string, err error) {
	if state.Model != "" {
		if !HasChoice(c.Models(), state.Model) {
			chooseReason = "missing"
		} else {
			err := c.SetModel(ctx, state.Model)
			if err == nil && state.Effort != "" && HasChoice(c.Efforts(), state.Effort) {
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
	cm := CurrentChoice(c.Models())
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
func handleOpen(ctx context.Context, out *json.Encoder, client Prompter, value string, state *ModelState) error {
	so, ok := client.(sessionOpener)
	if !ok {
		return acp.ErrDenied
	}
	current := so.SessionID()
	inUse := current != "" && (value == current || (value == "" && current == state.untouched))
	if inUse && !state.NeedModel {
		return out.Encode(Event{"opened", current})
	}
	ma, hasModels := client.(modelApplier)
	var before string
	if hasModels {
		var err error
		if before, err = EncodeCatalog(ma.Models(), ma.Efforts()); err != nil {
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
				if werr := out.Encode(Event{"open-failed", reason}); werr != nil {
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
		after, err := EncodeCatalog(ma.Models(), ma.Efforts())
		if err != nil {
			return err
		}
		if after != before || neededModel || state.NeedModel {
			if err := out.Encode(Event{"catalog", after}); err != nil {
				return err
			}
		}
		if state.NeedModel {
			if err := out.Encode(Event{"choose", chooseReason}); err != nil {
				return err
			}
		}
	}
	return out.Encode(Event{"opened", so.SessionID()})
}

// Connect opens a session on c, tells w what it offers and hands c to send.
func Connect(ctx context.Context, c *acp.Client, w io.Writer, state *ModelState, send func(Prompter) error) error {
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
	cm := CurrentChoice(c.Models())
	if !state.catalogSent && c.Capabilities().Audio {
		if err := out.Encode(Event{"caps", "audio"}); err != nil {
			return err
		}
	}
	if err := emitCatalog(out, c); err != nil {
		return err
	}
	state.catalogSent = true
	if chooseReason != "" {
		state.NeedModel = true
		if err := out.Encode(Event{"choose", chooseReason}); err != nil {
			return err
		}
	} else {
		state.NeedModel = false
		if err := out.Encode(Event{"ready", cm}); err != nil {
			return err
		}
	}
	return send(c)
}

type silenceTimer interface {
	Reset(time.Duration) bool
	Stop() bool
}

var afterFunc = func(d time.Duration, f func()) silenceTimer { return time.AfterFunc(d, f) }

// SafeSessionID reports that s can name a CLI session on a command line and in a
// search of file names: the characters of SafeModelValue, beginning with a
// letter or digit, so that it is no option, no path and no pattern.
func SafeSessionID(s string) bool {
	return SafeModelValue(s) && s[0] != '-' && s[0] != '.' && s[0] != '_'
}
