package worker

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"os"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
)

type textOnly struct{ inputs []string }

func (s *textOnly) Prompt(ctx context.Context, t acp.Turn) error {
	if len(t.Attachments) != 0 || t.Share || t.Review != nil {
		return acp.ErrDenied
	}
	s.inputs = append(s.inputs, t.Text)
	return t.Delta("reply")
}

func encodeSend(text string) string {
	b, _ := json.Marshal(workerMsg{Kind: "send", Text: text})
	return string(b) + "\n"
}

func runSyncDialog(t *testing.T, used int, msgs []workerMsg, run func(context.Context, func(prompter) error) error) (string, error) {
	t.Helper()
	inR, inW := io.Pipe()
	outR, outW := io.Pipe()
	errCh := make(chan error, 1)
	go func() {
		err := dialog(t.Context(), inR, outW, used, run)
		_ = outW.Close()
		errCh <- err
	}()
	var out bytes.Buffer
	sendNext := func(i int) bool {
		if i >= len(msgs) {
			_ = inW.Close()
			return false
		}
		if err := json.NewEncoder(inW).Encode(msgs[i]); err != nil {
			_ = inW.Close()
			return false
		}
		return true
	}
	idx := 0
	sendNext(idx)
	idx++
	dec := json.NewDecoder(outR)
	for {
		var ev trialEvent
		if err := dec.Decode(&ev); err != nil {
			break
		}
		_ = json.NewEncoder(&out).Encode(ev)
		if ev.Kind == "ready" || ev.Kind == "done" || ev.Kind == "empty" || ev.Kind == "interrupted" || ev.Kind == "cancelled" {
			sendNext(idx)
			idx++
		}
	}
	_ = inW.Close()
	_ = outR.Close()
	return out.String(), <-errCh
}

func TestFiveManualTurns(t *testing.T) {
	msgs := make([]workerMsg, 6)
	for i := range msgs {
		msgs[i] = workerMsg{Kind: "send", Text: "Xin chào"}
	}
	client := new(textOnly)
	out, err := runSyncDialog(t, 0, msgs, func(_ context.Context, send func(prompter) error) error {
		return send(client)
	})
	if err != nil || len(client.inputs) != 5 || strings.Count(out, "reply") != 5 || client.inputs[0] != "Xin chào" {
		t.Fatal("five bounded, text-only turns", err, len(client.inputs))
	}
}

func TestTrialStopsOnInvalidInputOrQuota(t *testing.T) {
	for _, tc := range []struct {
		text  string
		calls int
	}{{"", 0}, {strings.Repeat("x", 4097), 0}, {"one", 1}} {
		msgs := []workerMsg{{Kind: "send", Text: tc.text}, {Kind: "send", Text: "must not send"}}
		q := new(quotaTrial)
		_, err := runSyncDialog(t, 0, msgs, func(_ context.Context, send func(prompter) error) error {
			return send(q)
		})
		if err == nil || q.calls != tc.calls {
			t.Fatalf("text=%d calls=%d want=%d err=%v", len(tc.text), q.calls, tc.calls, err)
		}
	}
}

type quotaTrial struct{ calls int }

func (q *quotaTrial) Prompt(context.Context, acp.Turn) error { q.calls++; return acp.ErrQuota }

type trialReply string

func (r trialReply) Prompt(_ context.Context, turn acp.Turn) error {
	return turn.Delta(string(r))
}

func TestTrialBoundedVietnameseStream(t *testing.T) {
	reply := strings.Repeat("ệ", AnswerLimit/3) + strings.Repeat("o", AnswerLimit%3)
	// One byte over the limit is cut off and the turn says so; up to it, "done".
	for _, c := range []struct{ said, end string }{{reply, "done"}, {reply + "!", "limit"}} {
		var output bytes.Buffer
		if err := manualTurns(t.Context(), strings.NewReader(encodeSend("text")), &output, trialReply(c.said)); err != nil {
			t.Fatal(err)
		}
		decoder := json.NewDecoder(&output)
		var received strings.Builder
		for {
			var event trialEvent
			if err := decoder.Decode(&event); err != nil {
				t.Fatal(err)
			}
			if event.Kind == c.end {
				break
			}
			if event.Kind != "delta" || len(event.Value) > 4096 {
				t.Fatal("unexpected event", event.Kind)
			}
			received.WriteString(event.Value)
		}
		if received.String() != reply {
			t.Fatal("lost UTF-8 across chunks", received.Len())
		}
	}
}

func TestMixedACPUpdatesAndSecondPrompt(t *testing.T) {
	const tool = `{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"load","update":{"sessionUpdate":"tool_call_update","content":[{"type":"content","content":{"type":"text","text":"private-marker"}}]}}}` + "\n"
	const text = `{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"load","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"answer"}}}}` + "\n"
	const first = `{"jsonrpc":"2.0","id":3,"result":{"stopReason":"end_turn"}}` + "\n"
	const second = `{"jsonrpc":"2.0","id":4,"result":{"stopReason":"end_turn"}}` + "\n"
	script := helloFrame + strings.ReplaceAll(sessionFrame, "fixture", "gemini-4-hydrogen-medium") + tool + text + first
	// The CLI answers the second prompt once it has it.
	in, cli := io.Pipe()
	wire := &askedTwice{then: func() { _, _ = io.WriteString(cli, text+second); cli.Close() }}
	go func() { _, _ = io.WriteString(cli, script) }()
	c := acp.New(in, nopSink{wire})
	if err := c.Open(t.Context(), ""); err != nil {
		t.Fatal(err)
	}
	if _, err := c.Select(t.Context(), ""); err != nil {
		t.Fatal(err)
	}
	msgs := []workerMsg{{Kind: "send", Text: "one"}, {Kind: "send", Text: "two"}}
	out, err := runSyncDialog(t, 0, msgs, func(_ context.Context, send func(prompter) error) error {
		return send(c)
	})
	if err != nil {
		t.Fatal(err)
	}
	if strings.Count(out, "answer") != 2 || strings.Contains(out, "private-marker") || strings.Count(wire.String(), "session/prompt") != 2 {
		t.Fatal("wrong message isolation or turn count")
	}
}

// askedTwice runs then, aside, when the second prompt is written.
type askedTwice struct {
	bytes.Buffer
	prompts int
	then    func()
}

func (a *askedTwice) Write(p []byte) (int, error) {
	if bytes.Contains(p, []byte("session/prompt")) {
		if a.prompts++; a.prompts == 2 {
			go a.then()
		}
	}
	return a.Buffer.Write(p)
}

func TestManualRestartDoesNotReplayOrResetBudget(t *testing.T) {
	msgs := []workerMsg{
		{Kind: "send", Text: "one"},
		{Kind: "reset"},
		{Kind: "send", Text: "two"},
		{Kind: "send", Text: "three"},
		{Kind: "send", Text: "four"},
		{Kind: "send", Text: "five"},
	}
	inR, inW := io.Pipe()
	outR, outW := io.Pipe()
	errCh := make(chan error, 1)
	live := new(textOnly)
	starts := 0
	run := func(ctx context.Context, send func(prompter) error) error {
		starts++
		if starts == 1 {
			return send(brokenReply{})
		}
		if err := json.NewEncoder(outW).Encode(trialEvent{"ready", "fixture"}); err != nil {
			return err
		}
		return send(live)
	}
	go func() {
		err := dialog(t.Context(), inR, outW, 1, run)
		_ = outW.Close()
		errCh <- err
	}()
	var out bytes.Buffer
	sendNext := func(i int) bool {
		if i >= len(msgs) {
			_ = inW.Close()
			return false
		}
		if err := json.NewEncoder(inW).Encode(msgs[i]); err != nil {
			_ = inW.Close()
			return false
		}
		return true
	}
	idx := 0
	sendNext(idx)
	idx++
	dec := json.NewDecoder(outR)
	for {
		var ev trialEvent
		if err := dec.Decode(&ev); err != nil {
			break
		}
		_ = json.NewEncoder(&out).Encode(ev)
		if ev.Kind == "ready" || ev.Kind == "done" || ev.Kind == "empty" || ev.Kind == "interrupted" || ev.Kind == "cancelled" {
			sendNext(idx)
			idx++
		}
	}
	_ = inW.Close()
	_ = outR.Close()
	err := <-errCh
	if err != nil {
		t.Fatal(err)
	}
	if starts != 2 || strings.Join(live.inputs, ",") != "two,three,four" || !strings.Contains(out.String(), "partial") || !strings.Contains(out.String(), "interrupted") {
		t.Fatal("lost reply or wrong remaining budget", out.String())
	}
}

type brokenReply struct{}

func (brokenReply) Prompt(_ context.Context, turn acp.Turn) error {
	if err := turn.Delta("partial"); err != nil {
		return err
	}
	return acp.ErrProtocol
}

func manualTurns(ctx context.Context, r io.Reader, w io.Writer, client prompter) error {
	return readTurns(ctx, newWorkerInput(r), json.NewEncoder(w), client, &Budget{Limit: trialLimit})
}

func TestOpenIsRefusedWhileASendIsInHand(t *testing.T) {
	start := func() (*workerInput, *json.Encoder, *io.PipeWriter) {
		r, w := io.Pipe()
		in := newWorkerInput(r)
		enc := json.NewEncoder(w)
		_ = enc.Encode(workerMsg{Kind: "send", Text: "one"})
		return in, enc, w
	}
	refused := func(t *testing.T, in *workerInput, w *io.PipeWriter) {
		t.Helper()
		_ = w.Close()
		for range in.queue {
			t.Error("open accepted during a turn")
		}
		if in.loadErr() != acp.ErrDenied {
			t.Fatal(in.loadErr())
		}
	}
	t.Run("taken from the queue, not yet started", func(t *testing.T) {
		in, enc, w := start()
		<-in.queue // next() between its receive and its lock
		_ = enc.Encode(workerMsg{Kind: "open"})
		refused(t, in, w)
	})
	t.Run("cancelled but not finished", func(t *testing.T) {
		in, enc, w := start()
		if _, ok, err := in.next(); !ok || err != nil {
			t.Fatal(err)
		}
		_ = enc.Encode(workerMsg{Kind: "cancel"})
		_ = enc.Encode(workerMsg{Kind: "open"})
		refused(t, in, w)
	})
	t.Run("model after cancel is still taken, open after the turn too", func(t *testing.T) {
		in, enc, w := start()
		defer w.Close()
		q, _, _ := in.next()
		_ = enc.Encode(workerMsg{Kind: "cancel"})
		_ = enc.Encode(workerMsg{Kind: "model", Value: "gemini-4-neon"})
		if m, ok, err := in.next(); !ok || err != nil || m.msg.Kind != "model" {
			t.Fatal(err)
		}
		in.finishTurn(q.cancel)
		_ = enc.Encode(workerMsg{Kind: "open"})
		if m, ok, err := in.next(); !ok || err != nil || m.msg.Kind != "open" {
			t.Fatal(err)
		}
	})
}

type deadlineClient struct {
	*fakeModelPrompter
	openBy, modelBy time.Time
}

func (c *deadlineClient) NewSession(context.Context) error { return nil }

func (c *deadlineClient) SessionID() string { return "s1" }

func (c *deadlineClient) Resume(ctx context.Context, _ string) error {
	c.openBy, _ = ctx.Deadline()
	time.Sleep(5 * time.Millisecond)
	return nil
}

func (c *deadlineClient) Select(ctx context.Context, _ string) (string, error) {
	c.modelBy, _ = ctx.Deadline()
	return "", acp.ErrChooseModel
}

func TestModelStepHasItsOwnTimeLimit(t *testing.T) {
	c := &deadlineClient{fakeModelPrompter: &fakeModelPrompter{}}
	if err := handleOpen(t.Context(), json.NewEncoder(io.Discard), c, "s2", &modelState{}); err != nil {
		t.Fatal(err)
	}
	if c.openBy.IsZero() || !c.modelBy.After(c.openBy) {
		t.Fatal("the model step got what was left of the open", c.openBy, c.modelBy)
	}
}

func TestResetForgetsTheUnusedSession(t *testing.T) {
	inR, inW := io.Pipe()
	outR, outW := io.Pipe()
	done := make(chan error, 1)
	var state modelState
	var seen []string
	go func() {
		done <- dialogWithState(t.Context(), inR, outW, 0, &state, func(_ context.Context, send func(prompter) error) error {
			seen = append(seen, state.untouched)
			if len(seen) == 1 {
				state.untouched = "earlier"
				return send(brokenReply{})
			}
			_ = json.NewEncoder(outW).Encode(trialEvent{"ready", "fixture"})
			return send(new(textOnly))
		})
		_ = outW.Close()
	}()
	_ = json.NewEncoder(inW).Encode(workerMsg{Kind: "send", Text: "one"})
	for dec := json.NewDecoder(outR); ; {
		var ev trialEvent
		if dec.Decode(&ev) != nil {
			break
		}
		switch ev.Kind {
		case "interrupted":
			_ = json.NewEncoder(inW).Encode(workerMsg{Kind: "reset"})
		case "ready":
			_ = inW.Close()
		}
	}
	if err := <-done; err != nil || len(seen) != 2 || seen[1] != "" {
		t.Fatal(err, seen)
	}
}

type capturePrompter struct {
	mu       sync.Mutex
	turns    []acp.Turn
	started  chan struct{}
	release  chan struct{}
	canceled atomic.Bool
}

func (p *capturePrompter) Prompt(_ context.Context, turn acp.Turn) error {
	p.mu.Lock()
	p.turns = append(p.turns, turn)
	p.mu.Unlock()
	if p.started != nil {
		select {
		case p.started <- struct{}{}:
		default:
		}
	}
	if turn.Cancel != nil && p.release != nil {
		select {
		case <-turn.Cancel:
			p.canceled.Store(true)
			return acp.ErrCancelled
		case <-p.release:
		}
	}
	if turn.Delta != nil {
		return turn.Delta("ok")
	}
	return nil
}

func TestWorkerReadsLargeTurn(t *testing.T) {
	// 20 MiB raw across two 10 MiB PDFs base64-encodes to ~26.7 MiB JSON line.
	pdf1 := make([]byte, 10<<20)
	pdf2 := make([]byte, 10<<20)
	copy(pdf1, "%PDF-1.4\n")
	copy(pdf2, "%PDF-1.4\n")
	pdf1[len(pdf1)-1] = 0x5A
	pdf2[len(pdf2)-1] = 0xA5

	pr, pw, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	defer pr.Close()

	capClient := &capturePrompter{}
	var out bytes.Buffer
	done := make(chan error, 1)
	go func() {
		done <- dialog(t.Context(), pr, &out, 0, func(ctx context.Context, send func(prompter) error) error {
			return send(capClient)
		})
	}()

	msg := workerMsg{
		Kind: "send",
		Text: "large",
		Items: []acp.Attachment{
			{Kind: "pdf", Name: "a.pdf", MIME: "application/pdf", Data: pdf1},
			{Kind: "pdf", Name: "b.pdf", MIME: "application/pdf", Data: pdf2},
		},
	}
	if err := json.NewEncoder(pw).Encode(msg); err != nil {
		t.Fatalf("encode large workerMsg: %v", err)
	}
	_ = pw.Close()

	if err := <-done; err != nil {
		t.Fatalf("dialog failed on 20 MiB turn: %v", err)
	}
	capClient.mu.Lock()
	defer capClient.mu.Unlock()
	if len(capClient.turns) != 1 || !capClient.turns[0].Share || len(capClient.turns[0].Attachments) != 2 {
		t.Fatalf("unexpected turns: %d", len(capClient.turns))
	}
	if !bytes.Equal(capClient.turns[0].Attachments[0].Data, pdf1) || !bytes.Equal(capClient.turns[0].Attachments[1].Data, pdf2) {
		t.Fatal("20 MiB attachment bytes corrupted across pipe")
	}

	// Verify control reader sees cancel while Prompt runs and rejects >1 queued message.
	t.Run("cancel while running and queue bound", func(t *testing.T) {
		r, w, err := os.Pipe()
		if err != nil {
			t.Fatal(err)
		}
		defer r.Close()
		defer w.Close()
		p := &capturePrompter{started: make(chan struct{}, 1), release: make(chan struct{})}
		var ev bytes.Buffer
		ch := make(chan error, 1)
		go func() {
			ch <- dialog(t.Context(), r, &ev, 0, func(ctx context.Context, send func(prompter) error) error {
				return send(p)
			})
		}()
		if err := json.NewEncoder(w).Encode(workerMsg{Kind: "send", Text: "slow"}); err != nil {
			t.Fatal(err)
		}
		<-p.started
		if err := json.NewEncoder(w).Encode(workerMsg{Kind: "cancel"}); err != nil {
			t.Fatal(err)
		}
		// Queue overflow: two non-cancel messages while Prompt runs.
		p2 := &capturePrompter{started: make(chan struct{}, 1), release: make(chan struct{})}
		r2, w2, err := os.Pipe()
		if err != nil {
			t.Fatal(err)
		}
		defer r2.Close()
		ch2 := make(chan error, 1)
		go func() {
			ch2 <- dialog(t.Context(), r2, io.Discard, 0, func(ctx context.Context, send func(prompter) error) error {
				return send(p2)
			})
		}()
		_ = json.NewEncoder(w2).Encode(workerMsg{Kind: "send", Text: "one"})
		<-p2.started
		_ = json.NewEncoder(w2).Encode(workerMsg{Kind: "send", Text: "two"})
		_ = json.NewEncoder(w2).Encode(workerMsg{Kind: "send", Text: "three"})
		_ = w2.Close()
		if err := <-ch2; err != acp.ErrDenied {
			t.Fatalf("queue overflow: got %v, want ErrDenied", err)
		}
		_ = w.Close()
		if err := <-ch; err != nil {
			t.Fatalf("cancel dialog: %v", err)
		}
		if !p.canceled.Load() || !strings.Contains(ev.String(), `"cancelled"`) {
			t.Fatalf("cancel event missing: canceled=%t out=%q", p.canceled.Load(), ev.String())
		}
	})
}

func TestVoiceCapabilities(t *testing.T) {
	for _, audio := range []bool{false, true} {
		state := modelState{}
		for attempt := range 2 {
			init := `{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1,"agentCapabilities":{"loadSession":true,"promptCapabilities":{"image":true,"audio":` + strconv.FormatBool(audio) + `}},"authMethods":[{"id":"oauth-personal"}]}}` + "\n"
			sess := `{"jsonrpc":"2.0","id":2,"result":{"sessionId":"chat","configOptions":[{"id":"m","category":"model","type":"select","currentValue":"gemini-4-hydrogen-medium","options":[{"value":"gemini-4-hydrogen-medium"}]}]}}` + "\n"
			var wire, out bytes.Buffer
			c := acp.New(io.NopCloser(strings.NewReader(init+sess)), nopSink{&wire})
			if err := manualSessionIO(t.Context(), c, &out, io.Discard, &state, func(prompter) error { return nil }); err != nil {
				t.Fatal(err)
			}
			var events []trialEvent
			dec := json.NewDecoder(&out)
			for dec.More() {
				var ev trialEvent
				if err := dec.Decode(&ev); err != nil {
					t.Fatal(err)
				}
				events = append(events, ev)
			}
			if audio && attempt == 0 {
				if len(events) == 0 || events[0] != (trialEvent{"caps", "audio"}) {
					t.Fatal("missing initial caps")
				}
				events = events[1:]
			}
			if len(events) != 2 || events[0].Kind != "catalog" {
				t.Fatalf("unexpected events after caps, audio=%v attempt=%d: %v", audio, attempt, events)
			}
		}
	}
}
