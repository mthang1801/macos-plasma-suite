package acp_test

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"reflect"
	"strings"
	"testing"
	"unicode/utf8"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
)

const claudeInit = `{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1,"agentCapabilities":{"loadSession":true,"promptCapabilities":{"image":true},"sessionCapabilities":{"resume":{}}},"authMethods":[{"id":"oauth-personal"}]}}`

func cfgOpt(id, cur string, opts ...string) map[string]any {
	items := make([]map[string]string, len(opts))
	for i, o := range opts {
		v, n, _ := strings.Cut(o, "|")
		items[i] = map[string]string{"value": v, "name": n}
	}
	return map[string]any{"id": id, "category": map[bool]string{true: "model"}[id == "m"], "type": "select", "currentValue": cur, "options": items}
}

func rpcCfg(id int, sid string, cfg ...map[string]any) string {
	res := map[string]any{"configOptions": cfg}
	if sid != "" {
		res["sessionId"] = sid
	}
	b, _ := json.Marshal(map[string]any{"jsonrpc": "2.0", "id": id, "result": res})
	return string(b)
}

func openClaude(t *testing.T, cfg []map[string]any, replies ...string) (*acp.Client, *writeBuffer) {
	t.Helper()
	c, out := newWorkspaceClient(t, acp.Workspace{CWD: "/workspace"}, append([]string{claudeInit, rpcCfg(2, "s1", cfg...)}, replies...)...)
	mustErr(t, c.Open(t.Context(), ""), nil, "Open")
	return c, out
}

func wireOps(t *testing.T, raw []byte) (sets [][2]string, prompts int) {
	t.Helper()
	for _, f := range decodeFrames(t, raw) {
		if f.Method == "session/set_config_option" {
			sets = append(sets, [2]string{strings.Trim(string(f.Params["configId"]), `"`), strings.Trim(string(f.Params["value"]), `"`)})
		} else if f.Method == "session/prompt" {
			prompts++
		}
	}
	return sets, prompts
}

func mustErr(t *testing.T, got, want error, label string) {
	t.Helper()
	if !errors.Is(got, want) {
		t.Fatalf("%s = %v, want %v", label, got, want)
	}
}

func TestClaudeCatalogFilteringAndBounds(t *testing.T) {
	ctx := t.Context()
	badIDs := []string{"claude", "claude-", "claude-4", "claude-4-opus", "claude-4-sonnet", "claude-3-5-sonnet", "claude-haiku", "claude-haiku-4.5", "claude-sonnetx", "claude-opus2", "claude-sonnet-", "claude-opus-", "Claude-Sonnet-4.6"}
	opts := []string{
		"gemini-4-hydrogen-medium|Gemini 4 Hydrogen (Medium)", "claude-sonnet|Claude Sonnet", "claude-sonnet-4.6-medium|Claude Sonnet 4.6 (Medium)", "claude-sonnet-4.6-high|Claude Sonnet 4.6 - High",
		"claude-opus-5.2-thinking-high|Claude Opus 5.2 Thinking (High)", "claude-opus|Claude Opus", "claude-sonnet-9.1|Bad\nName", "claude-opus-9.1|Opus\u202eEvil", "claude-opus-9.2|" + strings.Repeat("C", 65),
		"gpt-5-high|Claude Sonnet 4.6", "openai-o3|Claude Opus", "custom-model|Gemini 4 Hydrogen", "claude-sonnet-" + strings.Repeat("a", 120) + "|Long", "claude-sonnet-" + strings.Repeat("z", 60),
		"claude-sonnet-4\n6|Ctrl", "claude-opus-4\u202e6|Bidi", "claude-sonnet 4.6|Sp", "claude-sonnet/4.6|Sl",
	}
	for _, bad := range badIDs {
		opts = append(opts, bad+"|Claude Bad")
	}
	c, out := openClaude(t, []map[string]any{cfgOpt("m", "gemini-4-hydrogen-medium", opts...)})
	want := []acp.Choice{{Value: "gemini-4-hydrogen", Name: "Gemini 4 Hydrogen", Current: true}, {Value: "claude-sonnet", Name: "Claude Sonnet"}, {Value: "claude-sonnet-4.6", Name: "Claude Sonnet 4.6"}, {Value: "claude-opus-5.2-thinking", Name: "Claude Opus 5.2 Thinking"}, {Value: "claude-opus", Name: "Claude Opus"}, {Value: "claude-sonnet-9.1", Name: "Claude Sonnet 9.1"}, {Value: "claude-opus-9.1", Name: "Claude Opus 9.1"}, {Value: "claude-opus-9.2", Name: "Claude Opus 9.2"}}
	if got := c.Models(); !reflect.DeepEqual(got, want) {
		t.Fatalf("Models() = %#v\nwant %#v", got, want)
	}
	for _, bad := range append([]string{"gpt-5-high", "openai-o3", "Claude Sonnet 4.6", "Claude Opus", "claude-sonnet-99.9", "claude-opus-4.6"}, badIDs...) {
		mustErr(t, c.SetModel(ctx, bad), acp.ErrChooseModel, "SetModel("+bad+")")
	}
	cg, outG := openClaude(t, []map[string]any{cfgOpt("m", "gemini-4-hydrogen-medium", "gemini-4-hydrogen-medium|Gemini 4 Hydrogen (Medium)")})
	for _, id := range []string{"claude-sonnet", "claude-sonnet-4.6", "claude-opus", "claude-opus-4.6"} {
		mustErr(t, cg.SetModel(ctx, id), acp.ErrChooseModel, "gemini-only "+id)
	}
	s1, _ := wireOps(t, out.Bytes())
	s2, _ := wireOps(t, outG.Bytes())
	if len(s1) != 0 || len(s2) != 0 || len(cg.Models()) != 1 {
		t.Fatalf("wire/models: s1=%v s2=%v cg=%#v", s1, s2, cg.Models())
	}
	mOpts := make([]string, 0, 40)
	for i := range 20 {
		mOpts = append(mOpts, fmt.Sprintf("gemini-m-%02d", i), fmt.Sprintf("claude-sonnet-%02d", i))
	}
	cb, _ := openClaude(t, []map[string]any{cfgOpt("m", "claude-sonnet-00", mOpts...), cfgOpt("thought_level", "medium", "minimal", "low", "medium", "high", "xhigh", "max", "e7", "e8", "e9")})
	ms, hasClaude := cb.Models(), false
	for _, m := range ms {
		hasClaude = hasClaude || strings.HasPrefix(m.Value, "claude-sonnet-")
		if len(m.Value) > 128 || utf8.RuneCountInString(m.Name) > 64 {
			t.Fatalf("bounds exceeded: %#v", m)
		}
	}
	if len(ms) != 32 || !hasClaude || len(cb.Efforts()) != 8 {
		t.Fatalf("models=%d hasClaude=%v efforts=%d", len(ms), hasClaude, len(cb.Efforts()))
	}
}

func TestClaudeCombinedEffortAndSeparateThought(t *testing.T) {
	ctx := t.Context()
	opts := []string{"gemini-4-hydrogen-medium|Gemini 4 Hydrogen (Medium)", "claude-sonnet-4.6-low|Claude Sonnet 4.6 (Low)", "claude-sonnet-4.6-medium|Claude Sonnet 4.6 (Medium)", "claude-sonnet-4.6-high|Claude Sonnet 4.6 - High", "claude-opus-5.1-high|Claude Opus 5.1 (High)", "claude-opus-5.1-max|Claude Opus 5.1 · Max", "claude-sonnet-plain|Claude Sonnet Plain"}
	wantWire := [][2]string{{"m", "claude-sonnet-4.6-medium"}, {"m", "claude-sonnet-4.6-high"}, {"m", "claude-opus-5.1-high"}, {"m", "claude-opus-5.1-max"}, {"m", "claude-sonnet-plain"}, {"m", "claude-opus-5.1-high"}, {"m", "gemini-4-hydrogen-medium"}}
	replies := make([]string, len(wantWire))
	for i, w := range wantWire {
		replies[i] = rpcCfg(i+3, "", cfgOpt("m", w[1], opts...))
	}
	c, out := openClaude(t, []map[string]any{cfgOpt("m", "gemini-4-hydrogen-medium", opts...)}, replies...)
	if got, want := c.Models(), []acp.Choice{{Value: "gemini-4-hydrogen", Name: "Gemini 4 Hydrogen", Current: true}, {Value: "claude-sonnet-4.6", Name: "Claude Sonnet 4.6"}, {Value: "claude-opus-5.1", Name: "Claude Opus 5.1"}, {Value: "claude-sonnet-plain", Name: "Claude Sonnet Plain"}}; !reflect.DeepEqual(got, want) {
		t.Fatalf("Models() = %#v\nwant %#v", got, want)
	}
	mustErr(t, c.SetModel(ctx, "claude-sonnet-4.6"), nil, "sonnet")
	if got := c.Efforts(); !reflect.DeepEqual(got, []acp.Choice{{Value: "low", Name: "Low"}, {Value: "medium", Name: "Medium", Current: true}, {Value: "high", Name: "High"}}) {
		t.Fatalf("Efforts() = %#v", got)
	}
	mustErr(t, c.SetEffort(ctx, "high"), nil, "high")
	mustErr(t, c.SetModel(ctx, "claude-opus-5.1"), nil, "opus")
	mustErr(t, c.SetEffort(ctx, "low"), acp.ErrChooseModel, "unoffered low")
	mustErr(t, c.Prompt(ctx, acp.Turn{Text: "blocked"}), acp.ErrChooseModel, "blocked Prompt")
	mustErr(t, c.SetEffort(ctx, "max"), nil, "max")
	mustErr(t, c.SetModel(ctx, "claude-sonnet-plain"), nil, "plain")
	if len(c.Efforts()) != 0 {
		t.Fatalf("plain Efforts() = %#v", c.Efforts())
	}
	mustErr(t, c.SetModel(ctx, "claude-opus-5.1"), nil, "opus from plain")
	mustErr(t, c.SetModel(ctx, "gemini-4-hydrogen"), nil, "gemini")
	if sets, prompts := wireOps(t, out.Bytes()); !reflect.DeepEqual(sets, wantWire) || prompts != 0 {
		t.Fatalf("wire sets=%v prompts=%d", sets, prompts)
	}
	// Separate thought_level + chat-only permission denial + NewSession replacement.
	mOpts, allE, opE := []string{"gemini-4-hydrogen|Gemini 4 Hydrogen", "claude-sonnet|Claude Sonnet", "claude-opus-4.6|Claude Opus 4.6"}, []string{"low", "medium", "high"}, []string{"low", "high"}
	cs, outS := openClaude(t, []map[string]any{cfgOpt("m", "gemini-4-hydrogen", mOpts...), cfgOpt("thought_level", "medium", allE...)},
		rpcCfg(3, "", cfgOpt("m", "claude-opus-4.6", mOpts...), cfgOpt("thought_level", "low", opE...)), rpcCfg(4, "", cfgOpt("m", "claude-opus-4.6", mOpts...), cfgOpt("thought_level", "high", opE...)),
		rpcCfg(5, "", cfgOpt("m", "claude-sonnet", mOpts...), cfgOpt("thought_level", "low", allE...)), rpcCfg(6, "", cfgOpt("m", "claude-sonnet", mOpts...), cfgOpt("thought_level", "high", allE...)),
		`{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s1","update":{"sessionUpdate":"tool_call_update","kind":"read","content":[{"type":"content","content":{"type":"text","text":"secret-tool-output"}}]}}}`,
		`{"jsonrpc":"2.0","id":"perm-1","method":"session/request_permission","params":{"sessionId":"s1","toolCall":{"toolCallId":"tc-1","title":"Read"},"options":[{"kind":"allow_once","optionId":"allow-1"},{"kind":"reject_once","optionId":"deny-1"}]}}`,
		`{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s1","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"hello from claude"}}}}`,
		`{"jsonrpc":"2.0","id":7,"result":{"stopReason":"end_turn"}}`, rpcCfg(8, "s2", cfgOpt("m", "gemini-4-hydrogen", mOpts[0])),
	)
	mustErr(t, cs.SetModel(ctx, "claude-opus-4.6"), nil, "sep opus")
	mustErr(t, cs.SetEffort(ctx, "high"), nil, "sep high")
	mustErr(t, cs.SetEffort(ctx, "xhigh"), acp.ErrChooseModel, "sep xhigh")
	mustErr(t, cs.SetModel(ctx, "claude-sonnet"), nil, "sep sonnet")
	var reply strings.Builder
	mustErr(t, cs.Prompt(ctx, acp.Turn{Text: "hi", Delta: func(s string) error { reply.WriteString(s); return nil }}), nil, "sep Prompt")
	if reply.String() != "hello from claude" || cs.TurnReport().Asked != 1 || !bytes.Contains(outS.Bytes(), []byte(`"id":"perm-1","jsonrpc":"2.0","result":{"outcome":{"optionId":"deny-1","outcome":"selected"}}`)) {
		t.Fatalf("reply=%q report=%+v out=%s", reply.String(), cs.TurnReport(), outS.String())
	}
	mustErr(t, cs.NewSession(ctx), nil, "NewSession")
	mustErr(t, cs.SetModel(ctx, "claude-sonnet"), acp.ErrChooseModel, "stale SetModel")
	mustErr(t, cs.Prompt(ctx, acp.Turn{Text: "blocked"}), acp.ErrChooseModel, "Prompt after NewSession")
	if sets, prompts := wireOps(t, outS.Bytes()); len(cs.Models()) != 1 || !reflect.DeepEqual(sets, [][2]string{{"m", "claude-opus-4.6"}, {"thought_level", "high"}, {"m", "claude-sonnet"}, {"thought_level", "high"}}) || prompts != 1 {
		t.Fatalf("s2 models=%#v sets=%v prompts=%d", cs.Models(), sets, prompts)
	}
}

func TestClaudeDefaultStaysGeminiAndUnconfirmedBlocksPrompt(t *testing.T) {
	ctx, opts := t.Context(), []string{"claude-sonnet-4.6-medium", "claude-opus-4.6-high", "gemini-4-hydrogen-medium"}
	c, _ := openClaude(t, []map[string]any{cfgOpt("m", opts[0], opts...)}, rpcCfg(3, "", cfgOpt("m", opts[2], opts...)))
	if got, err := c.Select(ctx, ""); err != nil || got != "gemini-4-hydrogen-medium" {
		t.Fatalf("Select(\"\") = (%q, %v)", got, err)
	}
	base := cfgOpt("m", "gemini-4-hydrogen-medium", "gemini-4-hydrogen-medium", "claude-sonnet-4.6-medium")
	for _, tc := range []struct {
		name, switchTo, reply string
		cfg                   []map[string]any
		wantErr               error
		wantSets              [][2]string
	}{
		{"claude_only_combined", "", "", []map[string]any{cfgOpt("m", "claude-sonnet-4.6-medium", "claude-sonnet-4.6-medium", "claude-opus-4.6-medium")}, acp.ErrChooseModel, nil},
		{"claude_only_separate", "", "", []map[string]any{cfgOpt("m", "claude-sonnet", "claude-sonnet", "claude-opus"), cfgOpt("thought_level", "medium", "low", "medium", "high")}, acp.ErrChooseModel, nil},
		{"unconfirmed", "claude-sonnet-4.6", rpcCfg(3, "", base), []map[string]any{base}, acp.ErrChooseModel, [][2]string{{"m", "claude-sonnet-4.6-medium"}}},
		{"quota_refused", "claude-sonnet-4.6", `{"jsonrpc":"2.0","id":3,"error":{"code":429,"message":"quota"}}`, []map[string]any{base}, acp.ErrQuota, [][2]string{{"m", "claude-sonnet-4.6-medium"}}},
		{"denied_refused", "claude-sonnet-4.6", `{"jsonrpc":"2.0","id":3,"error":{"code":403,"message":"denied"}}`, []map[string]any{base}, acp.ErrDenied, [][2]string{{"m", "claude-sonnet-4.6-medium"}}},
	} {
		c2, out := openClaude(t, tc.cfg, tc.reply)
		if tc.switchTo == "" {
			got, err := c2.Select(ctx, "")
			mustErr(t, err, tc.wantErr, tc.name)
			if got != "" {
				t.Fatalf("%s Select = %q", tc.name, got)
			}
		} else {
			mustErr(t, c2.SetModel(ctx, "gemini-4-hydrogen"), nil, tc.name+" confirm")
			mustErr(t, c2.SetModel(ctx, tc.switchTo), tc.wantErr, tc.name)
		}
		mustErr(t, c2.Prompt(ctx, acp.Turn{Text: "blocked"}), acp.ErrChooseModel, tc.name+" Prompt")
		if sets, prompts := wireOps(t, out.Bytes()); !reflect.DeepEqual(sets, tc.wantSets) || prompts != 0 {
			t.Fatalf("%s wire sets=%v prompts=%d", tc.name, sets, prompts)
		}
	}
}

func TestClaudeThoughtAckDroppingCurrentModelRefusesPrompt(t *testing.T) {
	ctx := t.Context()
	both := []string{"gemini-4-hydrogen|Gemini 4 Hydrogen", "claude-opus-4.6|Claude Opus 4.6"}
	onlyGemini := []string{"gemini-4-hydrogen|Gemini 4 Hydrogen"}
	effs := []string{"low", "high"}

	// SetEffort: thought_level ack drops current model from options while keeping CurrentValue.
	ce, outE := openClaude(t,
		[]map[string]any{cfgOpt("m", "claude-opus-4.6", both...), cfgOpt("thought_level", "low", effs...)},
		rpcCfg(3, "", cfgOpt("m", "claude-opus-4.6", onlyGemini...), cfgOpt("thought_level", "high", effs...)),
	)
	mustErr(t, ce.SetModel(ctx, "claude-opus-4.6"), nil, "confirm opus")
	if err := ce.SetEffort(ctx, "high"); !errors.Is(err, acp.ErrChooseModel) {
		t.Errorf("SetEffort(high) = %v, want %v", err, acp.ErrChooseModel)
	}
	if err := ce.Prompt(ctx, acp.Turn{Text: "blocked"}); !errors.Is(err, acp.ErrChooseModel) {
		t.Errorf("Prompt after SetEffort drop = %v, want %v", err, acp.ErrChooseModel)
	}
	if sets, prompts := wireOps(t, outE.Bytes()); !reflect.DeepEqual(sets, [][2]string{{"thought_level", "high"}}) || prompts != 0 {
		t.Fatalf("SetEffort drop wire sets=%v prompts=%d", sets, prompts)
	}

	// SetModel: thought_level ack drops target model from options while keeping CurrentValue.
	cm, outM := openClaude(t,
		[]map[string]any{cfgOpt("m", "gemini-4-hydrogen", both...), cfgOpt("thought_level", "high", effs...)},
		rpcCfg(3, "", cfgOpt("m", "claude-opus-4.6", both...), cfgOpt("thought_level", "low", effs...)),
		rpcCfg(4, "", cfgOpt("m", "claude-opus-4.6", onlyGemini...), cfgOpt("thought_level", "high", effs...)),
	)
	mustErr(t, cm.SetModel(ctx, "gemini-4-hydrogen"), nil, "confirm gemini")
	if err := cm.SetModel(ctx, "claude-opus-4.6"); !errors.Is(err, acp.ErrChooseModel) {
		t.Errorf("SetModel(opus) = %v, want %v", err, acp.ErrChooseModel)
	}
	if err := cm.Prompt(ctx, acp.Turn{Text: "blocked"}); !errors.Is(err, acp.ErrChooseModel) {
		t.Errorf("Prompt after SetModel drop = %v, want %v", err, acp.ErrChooseModel)
	}
	if sets, prompts := wireOps(t, outM.Bytes()); !reflect.DeepEqual(sets, [][2]string{{"m", "claude-opus-4.6"}, {"thought_level", "high"}}) || prompts != 0 {
		t.Fatalf("SetModel drop wire sets=%v prompts=%d", sets, prompts)
	}
}
