package main

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"reflect"
	"slices"
	"strings"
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
	reply := strings.Repeat("ệ", 10922) + "ok"
	var output bytes.Buffer
	if err := manualTurns(t.Context(), strings.NewReader(encodeSend("text")), &output, trialReply(reply)); err != nil {
		t.Fatal(err)
	}
	decoder := json.NewDecoder(&output)
	var received strings.Builder
	for {
		var event trialEvent
		if err := decoder.Decode(&event); err != nil {
			t.Fatal(err)
		}
		if event.Kind == "done" {
			break
		}
		if event.Kind != "delta" || len(event.Value) > 4096 {
			t.Fatal("unexpected event")
		}
		received.WriteString(event.Value)
	}
	if received.String() != reply {
		t.Fatal("lost UTF-8 across chunks")
	}
	if err := manualTurns(t.Context(), strings.NewReader(encodeSend("text")), io.Discard, trialReply(reply+"!")); err != acp.ErrProtocol {
		t.Fatal("oversized reply accepted")
	}
}

func TestMixedACPUpdatesAndSecondPrompt(t *testing.T) {
	const tool = `{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"load","update":{"sessionUpdate":"tool_call_update","content":[{"type":"content","content":{"type":"text","text":"private-marker"}}]}}}` + "\n"
	const text = `{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"load","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"answer"}}}}` + "\n"
	const first = `{"jsonrpc":"2.0","id":3,"result":{"stopReason":"end_turn"}}` + "\n"
	const second = `{"jsonrpc":"2.0","id":4,"result":{"stopReason":"end_turn"}}` + "\n"
	script := helloFrame + strings.ReplaceAll(sessionFrame, "fixture", "gemini-4-hydrogen-medium") + tool + text + first + text + second
	var wire bytes.Buffer
	c := acp.New(io.NopCloser(strings.NewReader(script)), nopSink{&wire})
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
	return readTurns(ctx, newWorkerInput(r), json.NewEncoder(w), client, new(int))
}

func TestWorkerOpensThenSends(t *testing.T) {
	a := newScriptAgent(t)
	w := a.worker(0)
	first := w.opened("") // the session of the sign-in
	w.turn("one")
	second := w.opened("")
	w.turn("two")
	if first == second || a.count("session/new", "") != 2 {
		t.Fatal("expected one new session besides the one of the sign-in", a.requests())
	}
	if got := w.opened(first); got != first {
		t.Fatal("opened another session")
	}
	if a.count("session/resume", first) != 1 {
		t.Fatal("no resume", a.requests())
	}
	w.turn("three")
	if !slices.Equal(a.prompts(first), []string{"one", "three"}) || !slices.Equal(a.prompts(second), []string{"two"}) {
		t.Fatal("a prompt reached the wrong session", a.requests())
	}
	asked := len(a.requests())
	if events := w.open(first); len(events) != 1 || events[0] != (trialEvent{"opened", first}) || len(a.requests()) != asked {
		t.Fatal("the active session was asked for again", events)
	}
}

func TestOpenDoesNotCountATurn(t *testing.T) {
	a := newScriptAgent(t)
	old := a.addSession()
	w := a.worker(trialLimit - 1)
	signIn := w.opened("")
	if w.opened("") != signIn || a.count("session/new", "") != 1 {
		t.Fatal("unused session not reused", a.requests())
	}
	w.opened(old)
	w.opened("")
	w.opened(old)
	if w.turn("one") != "reply" || !slices.Equal(a.prompts(old), []string{"one"}) {
		t.Fatal("last turn lost")
	}
	if err := w.wait(); err != nil {
		t.Fatal(err)
	}
}

func TestFailedOpenKeepsTheWorkerAlive(t *testing.T) {
	for _, tc := range []struct {
		want string
		code int
	}{{"gone", 0}, {"quota", 429}, {"denied", 403}} {
		t.Run(tc.want, func(t *testing.T) {
			a := newScriptAgent(t)
			old := a.addSession()
			w := a.worker(0)
			target := "missing"
			if tc.code != 0 {
				target = old
				a.fail("session/resume", tc.code)
			}
			if events := w.open(target); len(events) != 1 || events[0] != (trialEvent{"open-failed", tc.want}) {
				t.Fatal(events)
			}
			if a.count("session/prompt", "") != 0 {
				t.Fatal("a failed open sent a prompt")
			}
			w.opened(old)
			if w.turn("one") != "reply" || !slices.Equal(a.prompts(old), []string{"one"}) {
				t.Fatal("worker unusable after a failed open", a.requests())
			}
		})
	}
	t.Run("the session in use stays", func(t *testing.T) {
		a := newScriptAgent(t)
		w := a.worker(0)
		signIn := w.opened("")
		w.open("missing")
		if w.turn("one") != "reply" || !slices.Equal(a.prompts(signIn), []string{"one"}) {
			t.Fatal(a.requests())
		}
	})
}

func TestOpenKeepsTheWantedModel(t *testing.T) {
	for _, bare := range []bool{false, true} {
		a := newScriptAgent(t)
		a.bare = bare
		old := a.addSession()
		w := a.worker(0)
		w.post("model", "gemini-4-neon")
		w.until("chosen")
		events := w.open(old)
		if len(events) != 1 || events[0].Kind != "opened" {
			t.Fatal("unchanged catalogue sent again", bare, events)
		}
		if !slices.Contains(a.requests(), agentRequest{"session/set_config_option", old, "gemini-4-neon-high"}) {
			t.Fatal("wanted model not set", bare, a.requests())
		}
		if w.turn("one") != "reply" {
			t.Fatal("no answer", bare)
		}
	}
}

func TestOpenSendsTheCatalogueBeforeOpened(t *testing.T) {
	a := newScriptAgent(t)
	old := a.addSession()
	w := a.worker(0)
	w.post("model", "gemini-4-neon")
	w.until("chosen")

	a.setModels("gemini-4-hydrogen-medium")
	events := w.open(old)
	if len(events) != 3 || events[0].Kind != "catalog" || events[1] != (trialEvent{"choose", "missing"}) || events[2] != (trialEvent{"opened", old}) {
		t.Fatal("a model that cannot be set must not fail the open", events)
	}
	models, _, ok := validateCatalog(events[0].Value)
	if !ok || len(models) != 1 {
		t.Fatal("stale catalogue", events[0].Value)
	}
	w.post("model", "gemini-4-hydrogen")
	w.until("chosen")
	if w.turn("one") != "reply" {
		t.Fatal("no answer after choosing")
	}
}

func TestLateUpdatesNeverReachTheNewConversation(t *testing.T) {
	a := newScriptAgent(t)
	w := a.worker(0)
	first := w.opened("")
	w.turn("one")
	w.opened("")
	a.late(first, "late")
	if got := w.turn("two"); got != "reply" {
		t.Fatalf("answer = %q", got)
	}
}

func TestOpenIsRefusedWhileATurnRuns(t *testing.T) {
	a := newScriptAgent(t)
	old := a.addSession()
	started := make(chan struct{})
	a.answer = func(_ string, _ func(string), cancelled <-chan struct{}) {
		close(started)
		<-cancelled
	}
	w := a.worker(0)
	w.post("send", "one")
	<-started
	w.post("open", old)
	if err := w.wait(); err != acp.ErrDenied || a.count("session/resume", "") != 0 {
		t.Fatalf("got %v", err)
	}
}

func TestCancelWhileOpeningLetsTheOpenFinish(t *testing.T) {
	a := newScriptAgent(t)
	old := a.addSession()
	w := a.worker(0)
	arrived, release := a.hang("session/resume")
	w.post("open", old)
	select {
	case <-arrived:
	case <-time.After(5 * time.Second):
		t.Fatal("no resume")
	}
	w.post("cancel", "")
	release()
	if events := w.until("opened", "open-failed"); events[len(events)-1] != (trialEvent{"opened", old}) {
		t.Fatal(events)
	}
	if w.turn("one") != "reply" {
		t.Fatal("the cancel outlived the open")
	}
}

func TestBrokenOpenWaitsForReset(t *testing.T) {
	a := newScriptAgent(t)
	old := a.addSession()
	w := a.worker(0)
	a.fail("session/resume", -32603)
	w.post("open", old)
	if events := w.until("interrupted", "open-failed", "opened"); len(events) != 1 || events[0] != (trialEvent{"interrupted", "rpc-internal"}) {
		t.Fatal(events)
	}
	w.post("reset", "")
	w.until("ready")
	w.opened(old)
	if w.turn("one") != "reply" {
		t.Fatal("no answer after reset")
	}
}

func TestSmokeSessionAnswersOpen(t *testing.T) {
	inR, inW := io.Pipe()
	outR, outW := io.Pipe()
	done := make(chan error, 1)
	go func() {
		done <- manualTurns(t.Context(), inR, outW, smokeEcho{})
		_ = outW.Close()
	}()
	// The worker takes one waiting message, so each open waits for its answer.
	dec := json.NewDecoder(outR)
	for _, value := range []string{"earlier", ""} {
		_ = json.NewEncoder(inW).Encode(workerMsg{Kind: "open", Value: value})
		var ev trialEvent
		if err := dec.Decode(&ev); err != nil || ev != (trialEvent{"opened", "fixture"}) {
			t.Fatal(err, ev)
		}
	}
	_ = inW.Close()
	if err := <-done; err != nil {
		t.Fatal(err)
	}
}

func TestBrokerIgnoresSessionEvents(t *testing.T) {
	h := newComposeHarness(t, "ready", 0)
	before := h.tr.snapshotView()
	for _, ev := range []trialEvent{{"opened", "s1"}, {"open-failed", "gone"}} {
		if !h.tr.event(ev) {
			t.Fatal("broker ended the session on", ev.Kind)
		}
	}
	if !reflect.DeepEqual(h.tr.snapshotView(), before) {
		t.Fatal("view changed")
	}
}

func eventKinds(events []trialEvent) string {
	kinds := make([]string, len(events))
	for i, ev := range events {
		kinds[i] = ev.Kind
	}
	return strings.Join(kinds, " ")
}

func TestRefusedAccountFoundByOpenEndsTheWorker(t *testing.T) {
	for reason, want := range map[string]error{"TOS_VIOLATION": acp.ErrSuspended, "NOT_ENTITLED": acp.ErrEntitlement} {
		for _, method := range []string{"session/new", "session/resume", "session/set_config_option"} {
			for _, turnFirst := range []bool{false, true} {
				t.Run(fmt.Sprint(reason, " ", method, " ", turnFirst), func(t *testing.T) {
					a := newScriptAgent(t)
					old := a.addSession()
					w := a.worker(0)
					if turnFirst {
						w.turn("one")
					}
					target := old
					if method == "session/new" {
						if !turnFirst {
							w.opened(old)
						}
						target = ""
					}
					a.fail(method, 403, reason)
					w.post("open", target)
					if events := w.rest(); len(events) != 0 || w.err != want {
						t.Fatalf("worker ended with %v, events %v", w.err, events)
					}
					if a.count("initialize", "") != 1 || a.current().SessionID() != "" {
						t.Fatal("asked again, or kept the session", a.requests())
					}
				})
			}
		}
	}
}

func TestSignInLossDuringOpenWaitsForReset(t *testing.T) {
	for _, method := range []string{"session/resume", "session/new"} {
		for _, next := range []string{"reset", "send", "open", "model"} {
			t.Run(method+" "+next, func(t *testing.T) {
				a := newScriptAgent(t)
				old := a.addSession()
				w := a.worker(0)
				target := old
				if method == "session/new" {
					w.turn("one")
					target = ""
				}
				prompts := a.count("session/prompt", "")
				a.fail(method, 401)
				if events := w.open(target); len(events) != 1 || events[0] != (trialEvent{"open-failed", "sign-in"}) {
					t.Fatal(events)
				}
				if next == "reset" {
					w.post("reset", "")
					if events := w.until("ready", "interrupted"); strings.Contains(eventKinds(events), "interrupted") {
						t.Fatal(events)
					}
					w.opened(old)
					if w.turn("two") != "reply" || a.count("initialize", "") != 2 {
						t.Fatal("no new connection", a.requests())
					}
					return
				}
				value := map[string]string{"send": "two", "open": old, "model": "gemini-4-neon"}[next]
				w.post(next, value)
				if events := w.rest(); len(events) != 0 || w.err != acp.ErrDenied || a.count("session/prompt", "") != prompts {
					t.Fatalf("worker ended with %v, events %v", w.err, events)
				}
			})
		}
	}
}

func TestFailureInTheModelStepIsABrokenConnection(t *testing.T) {
	for code, reason := range map[int]string{-32002: "session", 401: "rpc"} {
		t.Run(reason, func(t *testing.T) {
			a := newScriptAgent(t)
			old := a.addSession()
			w := a.worker(0)
			a.fail("session/set_config_option", code)
			w.post("open", old)
			if events := w.until("interrupted", "open-failed", "opened"); len(events) != 1 || events[0] != (trialEvent{"interrupted", reason}) {
				t.Fatal(events)
			}
			w.post("reset", "")
			w.until("ready")
			w.opened(old)
			if w.turn("one") != "reply" {
				t.Fatal("no answer after reset")
			}
		})
	}
}

func TestOpenAsksAgainWhileAModelIsNeeded(t *testing.T) {
	t.Run("missing since sign-in", func(t *testing.T) {
		a := newScriptAgent(t)
		a.setModels("gemini-4-neon-high")
		w := a.worker(0)
		signIn := a.current().SessionID()
		for _, id := range []string{"", signIn} {
			events := w.open(id)
			if eventKinds(events) != "catalog choose opened" || events[1].Value != "missing" || events[2].Value != signIn {
				t.Fatal(events)
			}
		}
		if a.count("session/new", "") != 1 || a.count("session/resume", "") != 0 {
			t.Fatal("asked for the session in use again", a.requests())
		}
		w.post("model", "gemini-4-neon")
		w.until("chosen")
		if w.turn("one") != "reply" {
			t.Fatal("no answer")
		}
	})
	t.Run("after a refused switch", func(t *testing.T) {
		a := newScriptAgent(t)
		w := a.worker(0)
		a.fail("session/set_config_option", 429)
		w.post("model", "gemini-4-neon")
		w.until("choose")
		if events := w.open(""); eventKinds(events) != "catalog opened" {
			t.Fatal(events)
		}
		if w.turn("one") != "reply" {
			t.Fatal("no answer")
		}
	})
}

func TestBareResumeOffersNoCurrentModel(t *testing.T) {
	a := newScriptAgent(t)
	a.bare = true
	a.setModels("gemini-4-neon-medium", "gemini-4-neon-high")
	old := a.addSession()
	w := a.worker(0)
	w.post("model", "gemini-4-neon")
	w.until("chosen")
	a.fail("session/set_config_option", 429)
	events := w.open(old)
	if eventKinds(events) != "catalog choose opened" || events[1].Value != "failed" {
		t.Fatal(events)
	}
	models, efforts, ok := validateCatalog(events[0].Value)
	if !ok || len(models) != 1 || currentChoice(models) != "" || len(efforts) != 0 {
		t.Fatal("a model of the previous session is shown as current", events[0].Value)
	}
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
func (c *deadlineClient) SessionID() string                { return "s1" }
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

// Which conversation a prompt would reach, after every step of a mixed run.
func TestWhereAPromptWouldGo(t *testing.T) {
	a := newScriptAgent(t)
	b := a.addSession()
	w := a.worker(0)
	at := func(step, session string) {
		t.Helper()
		if got := a.current().SessionID(); got != session {
			t.Fatalf("%s: a prompt would reach %s, not %s", step, got, session)
		}
	}
	send := func(step, session, text string, sent ...string) {
		t.Helper()
		if got := w.turn(text); got != "reply" {
			t.Fatalf("%s: answer %q", step, got)
		}
		at(step, session)
		if got := a.prompts(session); !slices.Equal(got, sent) {
			t.Fatalf("%s: %s received %v", step, session, got)
		}
	}
	first := w.opened("")
	at("A in use", first)

	a.fail("session/resume", -32002)
	if events := w.open(b); len(events) != 1 || events[0] != (trialEvent{"open-failed", "gone"}) {
		t.Fatal(events)
	}
	at("B gone", first)
	send("send after B gone", first, "a1", "a1")

	a.fail("session/set_config_option", 429)
	events := w.open(b)
	if eventKinds(events) != "catalog choose opened" || events[1].Value != "failed" || events[2].Value != b {
		t.Fatal(events)
	}
	at("B opened, model refused", b)

	w.post("model", "gemini-4-hydrogen")
	w.until("chosen")
	at("model chosen", b)
	a.late(first, "late")
	send("send in B", b, "b1", "b1")

	a.late(first, "late")
	if w.opened(first) != first {
		t.Fatal("another session")
	}
	at("back to A", first)
	send("send back in A", first, "a2", "a1", "a2")
	if !slices.Equal(a.prompts(b), []string{"b1"}) {
		t.Fatal("B received", a.prompts(b))
	}
}
