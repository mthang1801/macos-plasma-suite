package main

import (
	"bufio"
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

func TestFiveManualTurns(t *testing.T) {
	var input, output bytes.Buffer
	for i := 0; i < 6; i++ {
		json.NewEncoder(&input).Encode("Xin chào")
	}
	client := new(textOnly)
	if err := manualTurns(t.Context(), &input, &output, client); err != nil || len(client.inputs) != 5 || strings.Count(output.String(), "reply") != 5 || client.inputs[0] != "Xin chào" {
		t.Fatal("five bounded, text-only turns", err)
	}
}

func TestTrialStopsOnInvalidInputOrQuota(t *testing.T) {
	for _, tc := range []struct {
		text  string
		calls int
	}{{"", 0}, {strings.Repeat("x", 4097), 0}, {"one", 1}} {
		var in bytes.Buffer
		json.NewEncoder(&in).Encode(tc.text)
		json.NewEncoder(&in).Encode("must not send")
		q := new(quotaTrial)
		if manualTurns(t.Context(), &in, io.Discard, q) == nil || q.calls != tc.calls {
			t.Fatal("invalid retry or input")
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
	if err := manualTurns(t.Context(), strings.NewReader("\"text\"\n"), &output, trialReply(reply)); err != nil {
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
	if err := manualTurns(t.Context(), strings.NewReader("\"text\"\n"), io.Discard, trialReply(reply+"!")); err != acp.ErrProtocol {
		t.Fatal("oversized reply accepted")
	}
}

func TestMixedACPUpdatesAndSecondPrompt(t *testing.T) {
	const tool = `{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"load","update":{"sessionUpdate":"tool_call_update","content":[{"type":"content","content":{"type":"text","text":"private-marker"}}]}}}` + "\n"
	const text = `{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"load","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"answer"}}}}` + "\n"
	const first = `{"jsonrpc":"2.0","id":3,"result":{"stopReason":"end_turn"}}` + "\n"
	const second = `{"jsonrpc":"2.0","id":4,"result":{"stopReason":"end_turn"}}` + "\n"
	script := helloFrame + strings.ReplaceAll(sessionFrame, "fixture", "gemini-4-hydrogen-medium") + tool + text + first + text + second
	var output, wire bytes.Buffer
	c := acp.New(io.NopCloser(strings.NewReader(script)), nopSink{&wire})
	if err := c.Open(t.Context(), ""); err != nil {
		t.Fatal(err)
	}
	if _, err := c.Select(t.Context(), ""); err != nil {
		t.Fatal(err)
	}
	if err := manualTurns(t.Context(), strings.NewReader("\"one\"\n\"two\"\n"), &output, c); err != nil {
		t.Fatal(err)
	}
	if strings.Count(output.String(), "answer") != 2 || strings.Contains(output.String(), "private-marker") || strings.Count(wire.String(), "session/prompt") != 2 {
		t.Fatal("wrong message isolation or turn count")
	}
}

func TestManualRestartDoesNotReplayOrResetBudget(t *testing.T) {
	var out bytes.Buffer
	input := strings.NewReader("\"one\"\nnull\n\"two\"\n\"three\"\n\"four\"\n\"five\"\n")
	live := new(textOnly)
	starts := 0
	run := func(ctx context.Context, send func(prompter) error) error {
		starts++
		if starts == 1 {
			return send(brokenReply{})
		}
		return send(live)
	}
	if err := dialog(t.Context(), input, &out, 1, run); err != nil {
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
	return readTurns(ctx, bufio.NewScanner(r), json.NewEncoder(w), client, new(int))
}
