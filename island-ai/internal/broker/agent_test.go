package broker

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
)

// scriptAgent is an in-process ACP agent. Like the CLI, it keeps its sessions
// and their prompts over several connections.
//
//	a := newScriptAgent(t)
//	old := a.addSession()                 // a conversation from earlier
//	w := a.worker(0)                      // the real worker loop, see scriptWorker
//	err := a.run(ctx, in, out, used)      // the same loop on a broker's own pipes
//	c := a.connect()                      // or only a client, not opened yet
//	a.requests(); a.count(method, id)     // what the agent was asked
//	a.prompts(id)                         // the texts a session received
//	a.fail("session/resume", 429)         // answer the next one with this error
//	a.current().SessionID()               // where the worker's next prompt goes
//	arrived, release := a.hang(method)    // hold the next one until release()
//	a.late(id, text)                      // an update for id, before the next reply
type scriptAgent struct {
	t *testing.T

	// Set these before the first connection.
	noResume, noLoad bool
	bare             bool // resume and load answer without configOptions
	audio            bool // it takes clips
	// answer writes one reply. cancelled closes on session/cancel.
	answer func(text string, send func(string), cancelled <-chan struct{})

	mu       sync.Mutex
	models   []string
	sessions map[string]*agentSession
	log      []agentRequest
	fails    map[string][]agentError
	client   *acp.Client // of the latest worker connection
	holds    map[string][]agentHold
	lates    []lateUpdate
	breaks   int // prompts to take and then fail
	pipes    []io.Closer
	wg       sync.WaitGroup
	done     chan struct{}
}

type agentRequest struct{ Method, Session, Value string }

type agentSession struct {
	model   string
	prompts []string
}

type agentError struct {
	code   int
	reason string
}

type agentHold struct{ arrived, release chan struct{} }
type lateUpdate struct{ session, text string }

type agentFrame struct {
	ID     *int
	Method string
	Params struct {
		SessionID, Value string
		Prompt           []struct{ Type, Text string }
	}
}

type agentConn struct {
	a   *scriptAgent
	mu  sync.Mutex
	out *json.Encoder
}

func newScriptAgent(t *testing.T) *scriptAgent {
	a := &scriptAgent{
		t: t,
		// A new session starts on the last one, so the worker has to set its own.
		models:   []string{"gemini-4-hydrogen-medium", "gemini-4-neon-high", "gemini-4-carbon-low"},
		sessions: map[string]*agentSession{},
		fails:    map[string][]agentError{},
		holds:    map[string][]agentHold{},
		done:     make(chan struct{}),
		answer: func(_ string, send func(string), _ <-chan struct{}) {
			send("reply")
		},
	}
	t.Cleanup(func() {
		close(a.done)
		a.mu.Lock()
		for _, p := range a.pipes {
			_ = p.Close()
		}
		a.mu.Unlock()
		a.wg.Wait()
	})
	return a
}

func (a *scriptAgent) connect() *acp.Client {
	clientIn, agentOut := io.Pipe()
	agentIn, clientOut := io.Pipe()
	a.mu.Lock()
	a.pipes = append(a.pipes, clientIn, agentOut, agentIn, clientOut)
	a.mu.Unlock()
	a.wg.Add(1)
	go (&agentConn{a: a, out: json.NewEncoder(agentOut)}).read(agentIn)
	return acp.New(clientIn, clientOut)
}

func (a *scriptAgent) setModels(values ...string) {
	a.mu.Lock()
	defer a.mu.Unlock()
	a.models = values
}

func (a *scriptAgent) addSession() string {
	a.mu.Lock()
	defer a.mu.Unlock()
	return a.newSessionLocked()
}

func (a *scriptAgent) newSessionLocked() string {
	id := fmt.Sprintf("s%d", len(a.sessions)+1)
	a.sessions[id] = &agentSession{model: a.models[len(a.models)-1]}
	return id
}

func (a *scriptAgent) requests() []agentRequest {
	a.mu.Lock()
	defer a.mu.Unlock()
	return slices.Clone(a.log)
}

// count counts the requests for a method, for one session if it is given.
func (a *scriptAgent) count(method, session string) (n int) {
	for _, r := range a.requests() {
		if r.Method == method && (session == "" || r.Session == session) {
			n++
		}
	}
	return n
}

func (a *scriptAgent) prompts(session string) []string {
	a.mu.Lock()
	defer a.mu.Unlock()
	if s := a.sessions[session]; s != nil {
		return slices.Clone(s.prompts)
	}
	return nil
}

func (a *scriptAgent) fail(method string, code int, reason ...string) {
	a.mu.Lock()
	defer a.mu.Unlock()
	a.fails[method] = append(a.fails[method], agentError{code, strings.Join(reason, "")})
}

// breakPrompt makes the next prompt be taken into the session and then answered
// with an error, which breaks the connection.
func (a *scriptAgent) breakPrompt() {
	a.mu.Lock()
	defer a.mu.Unlock()
	a.breaks++
}

func (a *scriptAgent) current() *acp.Client {
	a.mu.Lock()
	defer a.mu.Unlock()
	return a.client
}

func (a *scriptAgent) hang(method string) (arrived <-chan struct{}, release func()) {
	h := agentHold{make(chan struct{}), make(chan struct{})}
	a.mu.Lock()
	defer a.mu.Unlock()
	a.holds[method] = append(a.holds[method], h)
	return h.arrived, sync.OnceFunc(func() { close(h.release) })
}

func (a *scriptAgent) late(session, text string) {
	a.mu.Lock()
	defer a.mu.Unlock()
	a.lates = append(a.lates, lateUpdate{session, text})
}

func (c *agentConn) read(in io.Reader) {
	defer c.a.wg.Done()
	lines := bufio.NewScanner(in)
	lines.Buffer(make([]byte, 4096), workerLineLimit)
	var cancel chan struct{}
	defer func() { // a waiting answer must not outlive its connection
		if cancel != nil {
			close(cancel)
		}
	}()
	for lines.Scan() {
		var f agentFrame
		if json.Unmarshal(lines.Bytes(), &f) != nil {
			return
		}
		if f.ID == nil {
			if f.Method == "session/cancel" {
				c.a.mu.Lock()
				c.a.log = append(c.a.log, agentRequest{Method: f.Method, Session: f.Params.SessionID})
				c.a.mu.Unlock()
				if cancel != nil {
					close(cancel)
					cancel = nil
				}
			}
			continue
		}
		cancel = make(chan struct{})
		c.a.wg.Add(1)
		go c.serve(f, cancel)
	}
}

func (c *agentConn) write(v map[string]any) {
	v["jsonrpc"] = "2.0"
	c.mu.Lock()
	defer c.mu.Unlock()
	_ = c.out.Encode(v)
}

func (c *agentConn) update(session, kind, text string) {
	c.write(map[string]any{"method": "session/update", "params": map[string]any{
		"sessionId": session,
		"update":    map[string]any{"sessionUpdate": kind, "content": map[string]any{"type": "text", "text": text}},
	}})
}

func (a *scriptAgent) configLocked(current string) []map[string]any {
	options := make([]map[string]any, len(a.models))
	for i, m := range a.models {
		options[i] = map[string]any{"value": m}
	}
	return []map[string]any{{"id": "m", "category": "model", "type": "select", "currentValue": current, "options": options}}
}

func (c *agentConn) serve(f agentFrame, cancelled <-chan struct{}) {
	a := c.a
	defer a.wg.Done()
	var text strings.Builder
	for _, block := range f.Params.Prompt {
		text.WriteString(block.Text)
	}
	a.mu.Lock()
	entry := agentRequest{f.Method, f.Params.SessionID, f.Params.Value}
	if f.Method == "session/prompt" {
		entry.Value = text.String()
	}
	a.log = append(a.log, entry)
	var failure agentError
	if queued := a.fails[f.Method]; len(queued) > 0 {
		failure, a.fails[f.Method] = queued[0], queued[1:]
	}
	var hold *agentHold
	if holds := a.holds[f.Method]; len(holds) > 0 {
		hold, a.holds[f.Method] = &holds[0], holds[1:]
	}
	a.mu.Unlock()
	if hold != nil {
		close(hold.arrived)
		select {
		case <-hold.release:
		case <-a.done:
			return
		}
	}
	reply := func(result map[string]any) { c.write(map[string]any{"id": *f.ID, "result": result}) }
	refuse := func(code int, reason ...string) {
		body := map[string]any{"code": code, "message": "scripted"}
		if len(reason) > 0 {
			body["data"] = map[string]any{"reason": reason[0]}
		}
		c.write(map[string]any{"id": *f.ID, "error": body})
	}
	if f.Method != "initialize" {
		a.mu.Lock()
		lates := a.lates
		a.lates = nil
		a.mu.Unlock()
		for _, l := range lates {
			c.update(l.session, "agent_message_chunk", l.text)
		}
	}
	if failure.code != 0 {
		refuse(failure.code, failure.reason)
		return
	}
	a.mu.Lock()
	session := a.sessions[f.Params.SessionID]
	switch f.Method {
	case "initialize":
		caps := map[string]any{"loadSession": !a.noLoad, "promptCapabilities": map[string]any{"image": true, "audio": a.audio}}
		if !a.noResume {
			caps["sessionCapabilities"] = map[string]any{"resume": map[string]any{}, "close": map[string]any{}}
		}
		a.mu.Unlock()
		reply(map[string]any{"protocolVersion": 1, "agentCapabilities": caps, "authMethods": []map[string]any{{"id": "oauth-personal"}}})
		return
	case "session/new":
		id := a.newSessionLocked()
		config := a.configLocked(a.sessions[id].model)
		a.mu.Unlock()
		reply(map[string]any{"sessionId": id, "configOptions": config})
		return
	}
	if session == nil {
		a.mu.Unlock()
		refuse(-32002)
		return
	}
	switch f.Method {
	case "session/resume", "session/load":
		result := map[string]any{}
		if !a.bare {
			result["configOptions"] = a.configLocked(session.model)
		}
		old := slices.Clone(session.prompts)
		a.mu.Unlock()
		if f.Method == "session/load" {
			for _, p := range old {
				c.update(f.Params.SessionID, "user_message_chunk", p)
				c.update(f.Params.SessionID, "agent_message_chunk", "replayed")
			}
		}
		reply(result)
	case "session/set_config_option":
		session.model = f.Params.Value
		config := a.configLocked(session.model)
		a.mu.Unlock()
		reply(map[string]any{"configOptions": config})
	case "session/prompt":
		session.prompts = append(session.prompts, text.String())
		broken := a.breaks > 0
		if broken {
			a.breaks--
		}
		a.mu.Unlock()
		if broken {
			refuse(-32603)
			return
		}
		a.answer(text.String(), func(chunk string) {
			c.update(f.Params.SessionID, "agent_message_chunk", chunk)
		}, cancelled)
		stop := "end_turn"
		select {
		case <-cancelled:
			stop = "cancelled"
		default:
		}
		reply(map[string]any{"stopReason": stop})
	default:
		a.mu.Unlock()
		refuse(-32601)
	}
}

// run is the sandboxed worker with this agent in place of the CLI.
func (a *scriptAgent) run(ctx context.Context, in io.Reader, out io.Writer, used int) error {
	state := &modelState{}
	return dialogWithState(ctx, in, out, used, state, func(ctx context.Context, send func(prompter) error) error {
		c := a.connect()
		defer c.Close()
		a.mu.Lock()
		a.client = c
		a.mu.Unlock()
		return manualSessionIO(ctx, c, out, io.Discard, state, send)
	})
}

// scriptWorker drives run from the broker's side. It has read the events of
// the sign-in already.
type scriptWorker struct {
	t      *testing.T
	in     *io.PipeWriter
	events chan trialEvent
	done   chan struct{}
	err    error // set before done closes
}

func (a *scriptAgent) worker(used int) *scriptWorker {
	t := a.t
	t.Helper()
	inR, inW := io.Pipe()
	outR, outW := io.Pipe()
	ctx, cancel := context.WithCancel(context.Background())
	w := &scriptWorker{t: t, in: inW, events: make(chan trialEvent, 64), done: make(chan struct{})}
	go func() {
		w.err = a.run(ctx, inR, outW, used)
		_ = inR.Close()
		_ = outW.Close()
		close(w.done)
	}()
	go func() {
		defer close(w.events)
		for dec := json.NewDecoder(outR); ; {
			var ev trialEvent
			if dec.Decode(&ev) != nil {
				return
			}
			w.events <- ev
		}
	}()
	t.Cleanup(func() {
		cancel()
		_ = inW.Close()
		_ = outR.Close()
		for range w.events {
		}
		<-w.done
	})
	w.until("ready", "choose")
	return w
}

// rest returns the events left until the worker ends.
func (w *scriptWorker) rest() (seen []trialEvent) {
	w.t.Helper()
	for {
		select {
		case ev, ok := <-w.events:
			if !ok {
				<-w.done
				return seen
			}
			seen = append(seen, ev)
		case <-time.After(5 * time.Second):
			w.t.Fatalf("worker did not end, saw %v", seen)
		}
	}
}

func (w *scriptWorker) post(kind, value string) {
	w.t.Helper()
	msg := workerMsg{Kind: kind, Value: value}
	if kind == "send" {
		msg = workerMsg{Kind: kind, Text: value}
	}
	if err := json.NewEncoder(w.in).Encode(msg); err != nil {
		w.t.Fatalf("post %s: %v", kind, err)
	}
}

// until returns the events up to the first one of the given kinds.
func (w *scriptWorker) until(kinds ...string) (seen []trialEvent) {
	w.t.Helper()
	for {
		select {
		case ev, ok := <-w.events:
			if !ok {
				<-w.done
				w.t.Fatalf("worker ended (%v) before %v, saw %v", w.err, kinds, seen)
			}
			seen = append(seen, ev)
			if slices.Contains(kinds, ev.Kind) {
				return seen
			}
		case <-time.After(5 * time.Second):
			w.t.Fatalf("no %v, saw %v", kinds, seen)
		}
	}
}

// open returns the events of one open. The last one is opened or open-failed.
func (w *scriptWorker) open(id string) []trialEvent {
	w.t.Helper()
	w.post("open", id)
	return w.until("opened", "open-failed")
}

// opened opens and requires success.
func (w *scriptWorker) opened(id string) string {
	w.t.Helper()
	events := w.open(id)
	last := events[len(events)-1]
	if last.Kind != "opened" {
		w.t.Fatalf("open: %v", events)
	}
	return last.Value
}

// turn sends one message and returns the answer.
func (w *scriptWorker) turn(text string) string {
	w.t.Helper()
	w.post("send", text)
	var answer strings.Builder
	for _, ev := range w.until("done", "empty", "cancelled", "interrupted") {
		switch ev.Kind {
		case "delta":
			answer.WriteString(ev.Value)
		case "cancelled", "interrupted":
			w.t.Fatalf("turn ended as %s %s", ev.Kind, ev.Value)
		}
	}
	return answer.String()
}

func (w *scriptWorker) wait() error {
	w.t.Helper()
	select {
	case <-w.done:
		return w.err
	case <-time.After(5 * time.Second):
		w.t.Fatal("worker did not end")
		return nil
	}
}

// model is what a session is set to.
func (a *scriptAgent) model(session string) string {
	a.mu.Lock()
	defer a.mu.Unlock()
	if s := a.sessions[session]; s != nil {
		return s.model
	}
	return ""
}

// forget loses every session, as a removed home of the CLI does.
func (a *scriptAgent) forget() {
	a.mu.Lock()
	defer a.mu.Unlock()
	for id, s := range a.sessions { // under another name, so no ID comes again
		delete(a.sessions, id)
		a.sessions["forgotten-"+id] = s
	}
}
