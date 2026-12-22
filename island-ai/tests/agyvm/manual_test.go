package main

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"strings"
	"testing"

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
