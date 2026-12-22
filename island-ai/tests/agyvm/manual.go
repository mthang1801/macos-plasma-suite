package main

import (
	"bufio"
	"context"
	"encoding/json"
	"io"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
)

const (
	trialLimit      = 5
	trialInput      = 4096
	trialOutput     = 32 << 10
	maxTurnItems    = 5
	workerLineLimit = 32 << 20
)

type trialEvent struct{ Kind, Value string }
type workerMsg struct {
	Kind, Text, Value string
	Items             []acp.Attachment
}
type prompter interface {
	Prompt(context.Context, acp.Turn) error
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
		case "send", "reset", "model", "effort":
			if len(w.queue) >= cap(w.queue) {
				w.fail(acp.ErrDenied)
				return
			}
			q := queuedMsg{msg: msg}
			if msg.Kind == "send" {
				q.cancel = make(chan struct{})
				w.mu.Lock()
				w.queuedCancel = q.cancel
				w.mu.Unlock()
			}
			w.queue <- q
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
	in := newWorkerInput(r)
	out := json.NewEncoder(w)
	for used < trialLimit {
		start := used
		reason := "protocol"
		err := run(ctx, func(client prompter) error {
			err := readTurns(ctx, in, out, client, &used)
			if c, ok := client.(*acp.Client); ok && c.FailureStage() != "" {
				reason = c.FailureStage()
			}
			return err
		})
		if err == nil || ctx.Err() != nil || start == used {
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
	for *used < trialLimit {
		q, ok, err := in.next()
		if err != nil {
			return err
		}
		if !ok {
			return nil
		}
		msg := q.msg
		if ctx.Err() != nil || msg.Kind != "send" || msg.Value != "" || !validTurnInput(msg.Text, msg.Items) {
			return acp.ErrDenied
		}
		*used++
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

// FD 0 belongs to the CLI login terminal. FD 1 is a duplex socketpair
// reserved for the guest UI. Neither descriptor is passed to ACP.
func manualSession(ctx context.Context, c *acp.Client, term io.Writer, send func(prompter) error) error {
	setup, stop := context.WithTimeout(ctx, 35*time.Second)
	defer stop()
	if err := c.Open(setup, ""); err != nil {
		return err
	}
	model, err := c.Select(setup, "")
	if err != nil {
		return err
	}
	if !strings.HasPrefix(model, "gemini-") {
		return acp.ErrChooseModel
	}
	if err := json.NewEncoder(os.Stdout).Encode(trialEvent{"ready", model}); err != nil {
		return err
	}
	io.WriteString(term, "\nReady. Minimize Konsole, click Dynamic Island at the top, then AI. Leave this terminal open.\n")
	return send(c)
}
