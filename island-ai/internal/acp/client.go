// Package acp implements the offline subset of ACP v1. One caller owns one
// transport and serializes requests. A broken or cancelled stream is disposable.
package acp

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"reflect"
	"strconv"
	"sync"
	"sync/atomic"
	"syscall"
	"time"
	"unicode/utf8"
)

var (
	ErrSignIn      = errors.New("sign-in required")
	ErrDenied      = errors.New("permission denied")
	ErrQuota       = errors.New("quota exhausted")
	ErrSuspended   = errors.New("access suspended")
	ErrEntitlement = errors.New("account ineligible")
	ErrSessionGone = errors.New("session unavailable")
	ErrProtocol    = errors.New("invalid ACP exchange")
	ErrCancelled   = errors.New("turn cancelled")
	// ErrStop from Turn.Delta cancels the turn as Turn.Cancel does.
	ErrStop = errors.New("enough of the answer")
	// The CLI ended the turn for a reason of its own; the session goes on.
	ErrLength  = errors.New("the answer reached the model's limit")
	ErrRefused = errors.New("the agent refused to answer")
	// The request was not written whole because nothing reads it any more: the
	// CLI has not got it.
	ErrUnwritten = errors.New("the request did not reach the CLI")
)

const cancelGrace = 5 * time.Second

type Client struct {
	in    io.ReadCloser
	lines *bufio.Scanner // read's alone once it runs
	// read hands call one line at a time: got, then took when it is used up.
	got          chan []byte
	took         chan struct{}
	quit         chan struct{} // closed when nothing will take another line
	reading      sync.Once
	quitting     sync.Once
	turnOver     atomic.Bool // a turn has ended and no request has gone out since
	outMu        sync.Mutex
	writer       io.WriteCloser
	id           int
	auth         bool
	caps         Capabilities
	session      string
	config       settings
	confirmed    bool
	defaultID    string
	failureStage string
	shape        SetupShape
	updates      int
	report       TurnReport

	// Immutable workspace binding set before initialize.
	cwd                   string
	additional            []string
	additionalUnsupported bool
}

func (c *Client) writeFrame(v any) error {
	_, err := c.write(v)
	return err
}

// write sends v as one line and says how many of its bytes did not go.
func (c *Client) write(v any) (missing int, err error) {
	data, err := json.Marshal(v)
	if err != nil {
		return 0, err
	}
	data = append(data, '\n')
	c.outMu.Lock()
	defer c.outMu.Unlock()
	n, err := c.writer.Write(data)
	return len(data) - n, err
}

func New(in io.ReadCloser, out io.WriteCloser) *Client {
	return newClient(in, out, defaultWorkspaceCWD, nil)
}

func newClient(in io.ReadCloser, out io.WriteCloser, cwd string, additional []string) *Client {
	lines := bufio.NewScanner(in)
	lines.Buffer(make([]byte, 4096), 16<<20)
	lines.Split(func(data []byte, atEOF bool) (int, []byte, error) {
		n, line, err := bufio.ScanLines(data, atEOF)
		// A pipe can close mid-frame. Keep complete JSON even without its newline.
		if atEOF && n > 0 && data[n-1] != '\n' && !json.Valid(line) {
			return n, nil, nil
		}
		return n, line, err
	})
	return &Client{
		in:         in,
		lines:      lines,
		got:        make(chan []byte),
		took:       make(chan struct{}),
		quit:       make(chan struct{}),
		writer:     out,
		cwd:        cwd,
		additional: additional,
	}
}

// read takes the CLI's lines as they come, one at a time, until the pipe ends.
// A session update that comes between the end of a turn and the next request
// trails that turn: it is dropped, not left to open the next answer. ACP
// numbers no updates, so one that the CLI sends after it has the next prompt
// cannot be told apart.
func (c *Client) read() {
	defer close(c.got)
	for c.lines.Scan() {
		if c.turnOver.Load() && isUpdate(c.lines.Bytes()) {
			continue
		}
		select {
		case c.got <- c.lines.Bytes():
		case <-c.quit:
			return
		}
		select {
		case <-c.took:
		case <-c.quit:
			return
		}
	}
}

func isUpdate(line []byte) bool {
	var f struct {
		Method string
		ID     json.RawMessage
	}
	return json.Unmarshal(line, &f) == nil && f.ID == nil && f.Method == "session/update"
}

// Capabilities contains only advertised flags, never account or prompt data.
// A supported method does not establish an authenticated session.
type Capabilities struct {
	Image, Audio, Embedded, LoadSession              bool
	Resume, List, Fork, Close, AdditionalDirectories bool
	OAuthPersonal, TerminalLogin                     bool
}

func (c *Client) Capabilities() Capabilities { return c.caps }

// FailureStage returns a fixed diagnostic label, never a server message or payload.
func (c *Client) FailureStage() string { return c.failureStage }

type messageBlock struct{ Type, Text string }

type frame struct {
	Protocol string `json:"jsonrpc"`
	Method   string
	Params   struct {
		SessionID string
		ToolCall  struct{ ToolCallID, Title string }
		Options   []struct{ Kind, OptionID string }
		Update    struct {
			SessionUpdate string
			Kind          string
			Content       messageBlock
		}
	}
	ID     json.RawMessage
	Result json.RawMessage
	Error  *struct {
		Code int
		Data json.RawMessage
	}
}

func (c *Client) call(ctx context.Context, method string, params any, result any) (failure error) {
	c.failureStage = ""
	// A failed exchange cannot authorize a later turn from stale state.
	// A refusal to change model or effort, or to open another session,
	// leaves the session in use intact.
	defer func() {
		if failure != nil {
			c.auth = c.auth && failure == ErrSignIn
			refused := failure == ErrQuota || failure == ErrDenied
			switch method {
			case "session/set_config_option":
				if refused {
					c.confirmed = false
					return
				}
			case "session/new", "session/resume", "session/load":
				if refused || failure == ErrSessionGone {
					return
				}
			}
			c.drop()
			// The exchange itself broke: the pipes are no further use.
			if failure == ErrProtocol || ctx.Err() != nil {
				c.quitting.Do(func() { close(c.quit) })
			}
		}
	}()
	if err := ctx.Err(); err != nil {
		return err
	}
	// A stalled peer may also stop reading stdin. Allow a short window
	// for session/cancel, then interrupt any blocked write.
	done := make(chan struct{})
	stop := context.AfterFunc(ctx, func() {
		_ = c.in.Close()
		select {
		case <-done:
		case <-time.After(250 * time.Millisecond):
			_ = c.writer.Close()
		}
	})
	defer func() { stop(); close(done) }()
	c.id++
	c.reading.Do(func() { go c.read() })
	// held says that read waits for its line to be used up.
	held := false
	release := func() {
		if held {
			held = false
			select {
			case c.took <- struct{}{}:
			case <-c.quit:
			}
		}
	}
	c.turnOver.Store(false)
	// Before read may go on: it must know that the turn is over.
	defer func() {
		c.turnOver.Store(method == "session/prompt")
		release()
	}()
	if missing, err := c.write(map[string]any{"jsonrpc": "2.0", "id": c.id, "method": method, "params": params}); err != nil {
		// Without only its newline the CLI may have the whole request.
		if errors.Is(err, syscall.EPIPE) && missing > 1 {
			return fmt.Errorf("%w: %w", ErrUnwritten, err)
		}
		return err
	}

	turn, isPrompt := params.(prompt)
	var cancelSent atomic.Bool
	cancelled := turn.cancelFlag
	cancelCtx := ctx
	// halt asks the CLI to stop the turn, once, and closes the pipes if it has
	// not done so in cancelGrace.
	var halt func()
	var gaveUp atomic.Bool
	if isPrompt && cancelled != nil {
		var cancelReview context.CancelFunc
		cancelCtx, cancelReview = context.WithCancel(ctx)
		defer cancelReview()
		var grace *time.Timer
		sessionID := turn.SessionID
		halt = sync.OnceFunc(func() {
			cancelled.Store(true)
			cancelReview()
			grace = time.AfterFunc(cancelGrace, func() {
				gaveUp.Store(true)
				_ = c.in.Close()
				_ = c.writer.Close()
			})
			if cancelSent.CompareAndSwap(false, true) {
				_ = c.writeFrame(map[string]any{
					"jsonrpc": "2.0",
					"method":  "session/cancel",
					"params":  map[string]string{"sessionId": sessionID},
				})
			}
		})
		cancelDone := make(chan struct{})
		cancelExited := make(chan struct{})
		go func() {
			defer close(cancelExited)
			select {
			case <-turn.Cancel: // nil: never
				select {
				case <-cancelDone:
				default:
					halt()
				}
			case <-cancelDone:
			}
		}()
		defer func() {
			close(cancelDone)
			<-cancelExited
			halt = nil
			if grace != nil {
				grace.Stop()
			}
		}()
	}

	var f frame
	for ctx.Err() == nil {
		release()
		line, ok := <-c.got
		if held = ok; !ok || ctx.Err() != nil {
			break
		}
		if turn.Alive != nil {
			turn.Alive()
		}
		f = frame{}
		err := json.Unmarshal(line, &f)
		if err != nil || f.Protocol != "2.0" {
			// Text chunks use objects. Tool results use lists. Discard an
			// entire tool notification on this shape mismatch, never use a
			// partially decoded frame for rendering or permission handling.
			if mismatch, ok := err.(*json.UnmarshalTypeError); ok && mismatch.Value == "array" &&
				mismatch.Type == reflect.TypeFor[messageBlock]() && f.Protocol == "2.0" &&
				f.Method == "session/update" && f.ID == nil && f.Error == nil && f.Result == nil {
				switch f.Params.Update.SessionUpdate {
				case "tool_call", "tool_call_update":
					c.count(&f)
					continue
				}
			}
			c.failureStage = "frame"
			return ErrProtocol
		}
		if f.Method == "" {
			if string(f.ID) != strconv.Itoa(c.id) {
				c.failureStage = "response-id"
				return ErrProtocol
			}
			if err := f.decode(result); err != nil {
				c.failureStage = "result"
				if f.Error != nil {
					c.failureStage = "rpc"
					if f.Error.Code == -32603 {
						c.failureStage = "rpc-internal"
					}
				}
				return err
			}
			return ctx.Err()
		}
		if err := c.event(ctx, cancelCtx, turn, &f, cancelled); err == ErrStop && halt != nil {
			halt()
		} else if err != nil {
			c.failureStage = "event"
			return err
		}
	}
	if ctx.Err() == nil {
		c.failureStage = "eof"
		// A peer EOF already read when the timer fires still counts as a death.
		if err := c.lines.Err(); gaveUp.Load() && (errors.Is(err, os.ErrClosed) || errors.Is(err, io.ErrClosedPipe)) {
			c.failureStage = "cancelled"
		}
		return ErrProtocol
	}
	if method == "session/prompt" && cancelSent.CompareAndSwap(false, true) {
		// Best effort. The caller discards the transport after cancellation.
		_ = c.writeFrame(map[string]any{"jsonrpc": "2.0", "method": "session/cancel", "params": map[string]string{"sessionId": turn.SessionID}})
	}
	return ctx.Err()
}

// drop forgets the session: nothing more may be sent to it.
func (c *Client) drop() {
	c.session, c.defaultID, c.confirmed = "", "", false
	c.config = settings{}
}

func (c *Client) event(ctx, cancelCtx context.Context, turn prompt, f *frame, cancelled *atomic.Bool) error {
	if f.Error != nil || f.Result != nil {
		return ErrProtocol
	}
	if f.Method == "session/request_permission" && f.ID != nil {
		c.report.Asked++
		return c.review(ctx, cancelCtx, turn, *f, cancelled)
	}
	if f.Method != "session/update" || f.ID != nil {
		return ErrProtocol
	}
	c.count(f)
	if turn.SessionID != "" && f.Params.SessionID == turn.SessionID {
		update := f.Params.Update
		if update.SessionUpdate == "agent_message_chunk" && update.Content.Type == "text" && turn.Delta != nil && (cancelled == nil || !cancelled.Load()) {
			text := update.Content.Text
			for len(text) > 0 && ctx.Err() == nil && (cancelled == nil || !cancelled.Load()) {
				// Leave room for the IPC envelope and never split a UTF-8 rune.
				n := min(len(text), 31<<10)
				for n < len(text) && !utf8.RuneStart(text[n]) {
					n--
				}
				if err := turn.Delta(text[:n]); err != nil {
					return err
				}
				text = text[n:]
			}
		}
	}
	return nil
}

func (f *frame) decode(result any) error {
	if f.Error != nil && f.Result != nil {
		return ErrProtocol
	}

	if f.Error != nil {
		switch f.Error.Code {
		case 401, -32000:
			return ErrSignIn
		case 403:
			var data struct{ Reason string }
			_ = json.Unmarshal(f.Error.Data, &data)
			switch data.Reason {
			case "TOS_VIOLATION":
				return ErrSuspended
			case "NOT_ENTITLED":
				return ErrEntitlement
			}
			return ErrDenied
		case 429:
			return ErrQuota
		case -32002:
			return ErrSessionGone
		}
		return ErrProtocol
	}
	if len(f.Result) == 0 || f.Result[0] != '{' || json.Unmarshal(f.Result, result) != nil {
		return ErrProtocol
	}
	return nil
}

type agentCapabilities struct {
	LoadSession        bool
	PromptCapabilities struct {
		Image           bool
		Audio           bool
		EmbeddedContext bool `json:"embeddedContext"`
	}
	sessionCapabilities map[string]json.RawMessage
}

func (a *agentCapabilities) UnmarshalJSON(raw []byte) error {
	type plain agentCapabilities
	if err := json.Unmarshal(raw, (*plain)(a)); err != nil {
		return err
	}
	a.sessionCapabilities = nil
	var fields map[string]json.RawMessage
	if err := json.Unmarshal(raw, &fields); err != nil {
		return nil
	}
	// Ignore a malformed sessionCapabilities container so chat can still open.
	var sc map[string]json.RawMessage
	if json.Unmarshal(fields["sessionCapabilities"], &sc) == nil {
		a.sessionCapabilities = sc
	}
	return nil
}

func jsonObject(raw json.RawMessage) bool {
	var obj map[string]json.RawMessage
	return json.Unmarshal(raw, &obj) == nil && obj != nil
}

func (c *Client) Open(ctx context.Context, session string) error {
	if c.additionalUnsupported {
		return ErrAdditionalDirectoriesUnsupported
	}
	if c.id != 0 {
		return ErrProtocol
	}
	var hello struct {
		ProtocolVersion   int
		AgentCapabilities agentCapabilities
		AuthMethods       []struct{ ID string }
	}
	if err := c.call(ctx, "initialize", map[string]any{"protocolVersion": 1, "clientCapabilities": struct{}{}}, &hello); err != nil {
		return err
	}
	if hello.ProtocolVersion != 1 {
		return ErrProtocol
	}
	c.caps.Image = hello.AgentCapabilities.PromptCapabilities.Image
	c.caps.Audio = hello.AgentCapabilities.PromptCapabilities.Audio
	c.caps.Embedded = hello.AgentCapabilities.PromptCapabilities.EmbeddedContext
	c.caps.LoadSession = hello.AgentCapabilities.LoadSession
	sc := hello.AgentCapabilities.sessionCapabilities
	c.caps.Resume = jsonObject(sc["resume"])
	c.caps.List = jsonObject(sc["list"])
	c.caps.Fork = jsonObject(sc["fork"])
	c.caps.Close = jsonObject(sc["close"])
	c.caps.AdditionalDirectories = jsonObject(sc["additionalDirectories"])
	for _, m := range hello.AuthMethods {
		switch m.ID {
		case "oauth-personal":
			c.caps.OAuthPersonal = true
		case "terminal-login":
			c.caps.TerminalLogin = true
		}
	}
	if len(c.additional) > 0 && !c.caps.AdditionalDirectories {
		// Fail closed so additional roots are never silently dropped.
		c.additionalUnsupported = true
		return ErrAdditionalDirectoriesUnsupported
	}
	c.auth = c.caps.OAuthPersonal
	if session == "" {
		return c.openSession(ctx, "session/new", "")
	}
	if !c.caps.LoadSession {
		return ErrSessionGone
	}
	return c.openSession(ctx, "session/load", session)
}

// SessionID is the CLI session that prompts go to, or "" without one.
func (c *Client) SessionID() string { return c.session }

// NewSession replaces the session in use on an open connection. The old one
// stays in the CLI.
func (c *Client) NewSession(ctx context.Context) error {
	if c.additionalUnsupported {
		return ErrAdditionalDirectoriesUnsupported
	}
	if c.id == 0 {
		return ErrProtocol
	}
	return c.openSession(ctx, "session/new", "")
}

// Resume continues an earlier session on an open connection, without its old
// messages where the CLI can.
func (c *Client) Resume(ctx context.Context, session string) error {
	if c.additionalUnsupported {
		return ErrAdditionalDirectoriesUnsupported
	}
	switch {
	case c.id == 0 || session == "":
		return ErrProtocol
	case c.caps.Resume:
		return c.openSession(ctx, "session/resume", session)
	case c.caps.LoadSession:
		// The replayed updates arrive outside a turn and are dropped.
		return c.openSession(ctx, "session/load", session)
	}
	return ErrSessionGone
}

func (c *Client) openSession(ctx context.Context, method, session string) error {
	if len(c.additional) > 0 && !c.caps.AdditionalDirectories {
		c.additionalUnsupported = true
		return ErrAdditionalDirectoriesUnsupported
	}
	var res sessionReply
	cwd := c.cwd
	if cwd == "" {
		cwd = defaultWorkspaceCWD
	}
	params := map[string]any{"cwd": cwd, "mcpServers": []string{}}
	if len(c.additional) > 0 {
		params["additionalDirectories"] = c.additional
	}
	if session != "" {
		params["sessionId"] = session
		res.SessionID = session
	}
	if err := c.call(ctx, method, params, &res); err != nil {
		return err
	}
	if res.SessionID == "" || (session != "" && res.SessionID != session) {
		// Which session the CLI is in now is unknown.
		c.drop()
		c.auth, c.failureStage = false, "result"
		return ErrProtocol
	}
	c.auth = false
	c.session, c.shape, c.confirmed = res.SessionID, res.shape, false
	if len(res.ConfigOptions) == 0 {
		// The CLI did not say what this session uses: keep the choices, but
		// none of them is current until it has been set.
		for i := range c.config.ConfigOptions {
			c.config.ConfigOptions[i].CurrentValue = ""
		}
		c.defaultID = ""
		return nil
	}
	c.config = res.settings
	c.defaultID = c.config.model().CurrentValue
	return nil
}

func (c *Client) SignIn(ctx context.Context) error {
	if c.additionalUnsupported {
		return ErrAdditionalDirectoriesUnsupported
	}
	if !c.auth {
		return ErrSignIn
	}
	c.auth = false
	if err := c.call(ctx, "authenticate", map[string]string{"methodId": "oauth-personal"}, &struct{}{}); err != nil {
		return err
	}
	// A new login must never inherit an earlier user's chat.
	return c.openSession(ctx, "session/new", "")
}

// Close ends a client that is finished with: its pipes are closed and its reader
// ends, also one that holds a line nobody will take. No call may follow.
func (c *Client) Close() {
	c.quitting.Do(func() { close(c.quit) })
	_ = c.in.Close()
	_ = c.writer.Close()
}
