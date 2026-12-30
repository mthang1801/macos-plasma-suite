package worker

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"reflect"
	"strings"
	"sync"
	"testing"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
)

func wCfg(id int, sid, cur string, vals ...string) string {
	if sid != "" {
		sid = `"sessionId":"` + sid + `",`
	}
	return fmt.Sprintf(`{"jsonrpc":"2.0","id":%d,"result":{%s"configOptions":[{"id":"m","category":"model","type":"select","currentValue":%q,"options":[{"value":"%s"}]}]}}`, id, sid, cur, strings.Join(vals, `"},{"value":"`))
}

func cannedACP(t *testing.T, replies ...string) (*acp.Client, *bytes.Buffer) {
	t.Helper()
	var wire bytes.Buffer
	c := acp.New(io.NopCloser(strings.NewReader(helloFrame+strings.Join(replies, "\n")+"\n")), nopSink{&wire})
	t.Cleanup(c.Close)
	return c, &wire
}

func wireLog(t *testing.T, raw []byte) (log []string) {
	t.Helper()
	for dec := json.NewDecoder(bytes.NewReader(raw)); dec.More(); {
		var f struct {
			Method string
			Params struct{ ConfigID, Value string }
		}
		if err := dec.Decode(&f); err != nil {
			t.Fatal(err)
		}
		if f.Method == "session/set_config_option" {
			log = append(log, f.Params.ConfigID+"="+f.Params.Value)
		} else if f.Method == "session/prompt" {
			log = append(log, "prompt")
		}
	}
	return log
}

func driveWorker(t *testing.T, state *modelState, clients []*acp.Client, onEvent func(trialEvent, *json.Encoder, func())) ([]trialEvent, int, error) {
	t.Helper()
	ctx, cancel := context.WithCancel(t.Context())
	inR, inW := io.Pipe()
	outR, outW := io.Pipe()
	done := make(chan struct{})
	var runs int
	var runErr error
	go func() {
		defer close(done)
		defer outW.Close()
		defer inR.Close()
		runErr = dialogWithState(ctx, inR, outW, 0, state, func(ctx context.Context, send func(prompter) error) error {
			idx := runs
			if idx >= len(clients) {
				return fmt.Errorf("unexpected worker run %d", idx+1)
			}
			runs++
			return manualSessionIO(ctx, clients[idx], outW, io.Discard, state, send)
		})
	}()
	var finishOnce sync.Once
	finish := func() {
		finishOnce.Do(func() {
			cancel()
			_ = inW.Close()
			_ = outR.Close()
			<-done
		})
	}
	defer finish()
	var evs []trialEvent
	for enc, dec := json.NewEncoder(inW), json.NewDecoder(outR); ; {
		var ev trialEvent
		if dec.Decode(&ev) != nil {
			finish()
			return evs, runs, runErr
		}
		evs = append(evs, ev)
		onEvent(ev, enc, func() { _ = inW.Close() })
	}
}

func TestClaudePreferredModelFilter(t *testing.T) {
	for _, tc := range [][4]string{
		{"gemini-4-neon", "high", "gemini-4-neon", "high"}, {"claude-sonnet", "medium", "claude-sonnet", "medium"},
		{"claude-sonnet-4.6", "high", "claude-sonnet-4.6", "high"}, {"claude-opus", "low", "claude-opus", "low"},
		{"claude-opus-5.2-thinking", "max", "claude-opus-5.2-thinking", "max"}, {"claude-sonnet-4.6", "bad\neffort", "claude-sonnet-4.6", ""},
	} {
		if got := Preferred(tc[0], tc[1]); got != (ModelState{Model: tc[2], Effort: tc[3]}) {
			t.Errorf("Preferred(%q, %q) = %+v", tc[0], tc[1], got)
		}
	}
	for _, bad := range []string{"", "claude", "claude-", "claude-4", "claude-4-opus", "claude-4-sonnet", "claude-3-5-sonnet", "claude-haiku", "claude-haiku-4.5", "claude-sonnetx", "claude-opus2", "claude-sonnet-", "claude-opus-", "Claude-Sonnet-4.6", "gpt-5-high", "claude-sonnet-bad\n", "claude-sonnet-" + strings.Repeat("a", 120)} {
		if got := Preferred(bad, "high"); got != (ModelState{}) {
			t.Errorf("Preferred(%q, high) = %+v, want zero", bad, got)
		}
	}
}

func TestClaudeConnectAndDefaultBehavior(t *testing.T) {
	mixed, comb := []string{"claude-sonnet-4.6-medium", "claude-opus-5.1-high", "gemini-4-hydrogen-medium"}, []string{"gemini-4-hydrogen-medium", "claude-sonnet-4.6-medium", "claude-sonnet-4.6-high"}
	const sepFmt = `{"jsonrpc":"2.0","id":%d,"result":{%s"configOptions":[{"id":"m","category":"model","type":"select","currentValue":%q,"options":[{"value":"gemini-4-hydrogen"},{"value":"claude-opus-4.6"}]},{"id":"thought_level","type":"select","currentValue":%q,"options":[{"value":"low"},{"value":"medium"},{"value":"high"}]}]}}`
	for _, tc := range []struct {
		name, prefM, prefE, curM, curE string
		replies, wantWire, wantModels  []string
		wantEv                         trialEvent
		wantNeed, sendTry              bool
	}{
		{"no_pref_keeps_gemini", "", "", "gemini-4-hydrogen", "medium", []string{wCfg(2, "chat", mixed[0], mixed...), wCfg(3, "", mixed[2], mixed...)}, []string{"m=gemini-4-hydrogen-medium"}, []string{"claude-sonnet-4.6", "claude-opus-5.1", "gemini-4-hydrogen"}, trialEvent{"ready", "gemini-4-hydrogen"}, false, false},
		{"claude_only_no_implicit", "", "", "", "", []string{wCfg(2, "chat", "claude-sonnet-4.6-medium", "claude-sonnet-4.6-medium", "claude-opus-5.1-medium")}, nil, []string{"claude-sonnet-4.6", "claude-opus-5.1"}, trialEvent{"choose", "missing"}, true, true},
		{"remembered_combined", "claude-sonnet-4.6", "high", "claude-sonnet-4.6", "high", []string{wCfg(2, "chat", comb[0], comb...), wCfg(3, "", comb[1], comb...), wCfg(4, "", comb[2], comb...)}, []string{"m=claude-sonnet-4.6-medium", "m=claude-sonnet-4.6-high"}, nil, trialEvent{"ready", "claude-sonnet-4.6"}, false, false},
		{"remembered_separate", "claude-opus-4.6", "high", "claude-opus-4.6", "high", []string{fmt.Sprintf(sepFmt, 2, `"sessionId":"chat",`, "gemini-4-hydrogen", "medium"), fmt.Sprintf(sepFmt, 3, "", "claude-opus-4.6", "medium"), fmt.Sprintf(sepFmt, 4, "", "claude-opus-4.6", "high")}, []string{"m=claude-opus-4.6", "thought_level=high"}, nil, trialEvent{"ready", "claude-opus-4.6"}, false, false},
		{"remembered_missing", "claude-sonnet-4.6", "high", "", "", []string{wCfg(2, "chat", "gemini-4-hydrogen-medium", "gemini-4-hydrogen-medium")}, nil, nil, trialEvent{"choose", "missing"}, true, true},
		{"remembered_refused", "claude-sonnet-4.6", "high", "", "", []string{wCfg(2, "chat", "gemini-4-hydrogen-medium", "gemini-4-hydrogen-medium", "claude-sonnet-4.6-high"), `{"jsonrpc":"2.0","id":3,"error":{"code":429,"message":"quota"}}`}, []string{"m=claude-sonnet-4.6-high"}, nil, trialEvent{"choose", "failed"}, true, true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			c, wire := cannedACP(t, tc.replies...)
			var out bytes.Buffer
			state, input, wantErr := Preferred(tc.prefM, tc.prefE), "", error(nil)
			if tc.sendTry {
				input, wantErr = encodeSend("blocked"), acp.ErrChooseModel
			}
			if err := dialogWithState(t.Context(), strings.NewReader(input), &out, 0, &state, func(ctx context.Context, send func(prompter) error) error {
				return manualSessionIO(ctx, c, &out, io.Discard, &state, send)
			}); err != wantErr {
				t.Fatalf("dialog = %v, want %v", err, wantErr)
			}
			var evs []trialEvent
			for dec := json.NewDecoder(&out); dec.More(); {
				var ev trialEvent
				_ = dec.Decode(&ev)
				evs = append(evs, ev)
			}
			if len(evs) != 2 || evs[0].Kind != "catalog" || evs[1] != tc.wantEv {
				t.Fatalf("events = %+v, want [catalog %+v]", evs, tc.wantEv)
			}
			var cat Catalog
			_ = json.Unmarshal([]byte(evs[0].Value), &cat)
			for _, m := range tc.wantModels {
				if !HasChoice(cat.Models, m) {
					t.Fatalf("catalog missing %q: %+v", m, cat.Models)
				}
			}
			if (tc.curM != "" && (CurrentChoice(cat.Models) != tc.curM || CurrentChoice(cat.Efforts) != tc.curE)) ||
				state.NeedModel != tc.wantNeed || (tc.sendTry && tc.prefM != "" && (state.Model != tc.prefM || state.Effort != tc.prefE)) || !reflect.DeepEqual(wireLog(t, wire.Bytes()), tc.wantWire) {
				t.Fatalf("cat=(%s,%s) state=%+v wire=%v", CurrentChoice(cat.Models), CurrentChoice(cat.Efforts), state, wireLog(t, wire.Bytes()))
			}
		})
	}
}

func TestClaudeSwitchReconnectAndDefaultReset(t *testing.T) {
	opts := []string{"gemini-4-hydrogen-medium", "claude-sonnet-4.6-medium", "claude-sonnet-4.6-high", "claude-opus-5.1-high"}
	c1, w1 := cannedACP(t, wCfg(2, "s1", opts[0], opts...), wCfg(3, "", opts[1], opts...), wCfg(4, "", opts[2], opts...), `{"jsonrpc":"2.0","id":5,"error":{"code":-32603,"message":"broken"}}`)
	c2, w2 := cannedACP(t, wCfg(2, "s2", opts[0], opts...), wCfg(3, "", opts[1], opts...), wCfg(4, "", opts[2], opts...),
		`{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s2","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"ok"}}}}`,
		`{"jsonrpc":"2.0","id":5,"result":{"stopReason":"end_turn"}}`, wCfg(6, "", opts[0], opts...))
	steps := [][4]string{
		{"ready", "gemini-4-hydrogen", "model", "claude-sonnet-4.6"}, {"chosen", "claude-sonnet-4.6", "effort", "high"},
		{"chosen", "claude-sonnet-4.6", "send", "boom"}, {"interrupted", "rpc-internal", "reset", ""},
		{"ready", "claude-sonnet-4.6", "send", "after-reset"}, {"done", "", "model", "default"},
		{"chosen", "gemini-4-hydrogen", "model", "claude-4-opus"}, {"choose", "failed", "", ""},
	}
	step, state := 0, modelState{}
	_, runs, err := driveWorker(t, &state, []*acp.Client{c1, c2}, func(ev trialEvent, enc *json.Encoder, stop func()) {
		if ev.Kind == "catalog" || ev.Kind == "delta" {
			return
		}
		if step >= len(steps) || ev != (trialEvent{steps[step][0], steps[step][1]}) {
			t.Fatalf("step %d got %+v, want %v", step, ev, steps[min(step, len(steps)-1)][:2])
		}
		k, v := steps[step][2], steps[step][3]
		step++
		if k == "" {
			stop()
		} else if k == "send" {
			_ = enc.Encode(workerMsg{Kind: k, Text: v})
		} else {
			_ = enc.Encode(workerMsg{Kind: k, Value: v})
		}
	})
	if err != nil || runs != 2 || step != len(steps) || !reflect.DeepEqual(wireLog(t, w1.Bytes()), []string{"m=claude-sonnet-4.6-medium", "m=claude-sonnet-4.6-high", "prompt"}) || !reflect.DeepEqual(wireLog(t, w2.Bytes()), []string{"m=claude-sonnet-4.6-medium", "m=claude-sonnet-4.6-high", "prompt", "m=gemini-4-hydrogen-medium"}) {
		t.Fatalf("err=%v runs=%d step=%d w1=%v w2=%v", err, runs, step, wireLog(t, w1.Bytes()), wireLog(t, w2.Bytes()))
	}
}

func TestClaudeSettingsStrictNoCreditsAndChatOnly(t *testing.T) {
	TestWorkerSettingsDenyDirectToolAccess(t)
	var raw map[string]json.RawMessage
	if err := json.Unmarshal([]byte(Settings), &raw); err != nil {
		t.Fatalf("unmarshal Settings: %v", err)
	}
	var useG1Credits *bool
	if val, ok := raw["useG1Credits"]; !ok || json.Unmarshal(val, &useG1Credits) != nil || useG1Credits == nil || *useG1Credits {
		t.Fatalf("Settings must explicitly set useG1Credits:false, got %s", Settings)
	}
	c, wire := cannedACP(t, wCfg(2, "chat", "claude-sonnet-4.6-medium", "gemini-4-hydrogen-medium", "claude-sonnet-4.6-medium"),
		`{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"chat","update":{"sessionUpdate":"tool_call_update","kind":"execute","content":[{"type":"content","content":{"type":"text","text":"private-tool-marker"}}]}}}`,
		`{"jsonrpc":"2.0","id":"perm-w1","method":"session/request_permission","params":{"sessionId":"chat","toolCall":{"toolCallId":"tc-w1","title":"Run shell"},"options":[{"kind":"allow_once","optionId":"allow-w1"},{"kind":"reject_once","optionId":"deny-w1"}]}}`,
		`{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"chat","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"ok"}}}}`,
		`{"jsonrpc":"2.0","id":3,"result":{"stopReason":"end_turn"}}`,
	)
	state := Preferred("claude-sonnet-4.6", "medium")
	evs, _, err := driveWorker(t, &state, []*acp.Client{c}, func(ev trialEvent, enc *json.Encoder, stop func()) {
		if ev.Kind == "ready" {
			_ = enc.Encode(workerMsg{Kind: "send", Text: "no tools please"})
		} else if ev.Kind == "done" || ev.Kind == "choose" {
			stop()
		}
	})
	if err != nil || len(evs) != 4 || evs[0].Kind != "catalog" || !reflect.DeepEqual(evs[1:], []trialEvent{{"ready", "claude-sonnet-4.6"}, {"delta", "ok"}, {"done", ""}}) || !bytes.Contains(wire.Bytes(), []byte(`"id":"perm-w1","jsonrpc":"2.0","result":{"outcome":{"optionId":"deny-w1","outcome":"selected"}}`)) {
		t.Fatalf("err=%v evs=%+v wire=%s", err, evs, wire.String())
	}
}
