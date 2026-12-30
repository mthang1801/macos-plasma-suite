package broker

import (
	"encoding/json"
	"fmt"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/pref"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/worker"
)

func catJSON(ms, es []acp.Choice) string {
	if es == nil {
		es = []acp.Choice{}
	}
	b, _ := json.Marshal(struct{ Models, Efforts []acp.Choice }{ms, es})
	return string(b)
}

func claudeCatJSON(curM, curE string) string {
	ms := []acp.Choice{{Value: "gemini-4-hydrogen", Name: "Gemini 4 Hydrogen", Current: curM == "gemini-4-hydrogen"}, {Value: "claude-sonnet-4.6", Name: "Claude Sonnet 4.6", Current: curM == "claude-sonnet-4.6"}, {Value: "claude-opus-5.1", Name: "Claude Opus 5.1", Current: curM == "claude-opus-5.1"}}
	var es []acp.Choice
	if curM != "" {
		es = []acp.Choice{{Value: "low", Name: "Low", Current: curE == "low"}, {Value: "medium", Name: "Medium", Current: curE == "medium"}, {Value: "high", Name: "High", Current: curE == "high"}}
	}
	return catJSON(ms, es)
}

func wantPref(t *testing.T, dir, model, effort string) {
	t.Helper()
	if p, err := pref.Load(dir); err != nil || p.Model != model || p.Effort != effort {
		t.Fatalf("pref = %+v (%v), want (%q, %q)", p, err, model, effort)
	}
}

func TestBrokerCatalogValidationClaude(t *testing.T) {
	c := func(v, n string, cur bool) acp.Choice { return acp.Choice{Value: v, Name: n, Current: cur} }
	sendCat := func(raw string) bool {
		return newComposeHarness(t, "login", 0).tr.event(trialEvent{Kind: "catalog", Value: raw})
	}
	for _, tc := range []struct{ name, raw string }{
		{"mixed_gemini", catJSON([]acp.Choice{c("gemini-4-hydrogen", "Gemini 4 Hydrogen", true), c("claude-sonnet", "Claude Sonnet", false), c("claude-sonnet-4.6", "Claude Sonnet 4.6", false), c("claude-opus", "Claude Opus", false), c("claude-opus-5.2-thinking", "Claude Opus 5.2 Thinking", false)}, []acp.Choice{c("medium", "Medium", true)})},
		{"mixed_claude", claudeCatJSON("claude-sonnet-4.6", "high")},
		{"claude_only_cur", catJSON([]acp.Choice{c("claude-opus-5.1", "Claude Opus 5.1", true)}, []acp.Choice{c("high", "High", true), c("max", "Max", false)})},
		{"claude_only_nocur", catJSON([]acp.Choice{c("claude-sonnet-4.6", "Claude Sonnet 4.6", false)}, nil)},
	} {
		if !sendCat(tc.raw) {
			t.Errorf("rejected valid Claude catalog %s", tc.name)
		}
	}
	many33 := make([]acp.Choice, 33)
	for i := range many33 {
		p := "gemini-m"
		if i%2 == 1 {
			p = "claude-sonnet"
		}
		many33[i] = c(fmt.Sprintf("%s-%02d", p, i), "M", false)
	}
	for _, tc := range []struct{ name, raw string }{
		{"dup", catJSON([]acp.Choice{c("claude-sonnet-4.6", "A", false), c("claude-sonnet-4.6", "B", false)}, nil)},
		{"two_cur", catJSON([]acp.Choice{c("gemini-4-hydrogen", "G", true), c("claude-sonnet-4.6", "C", true)}, nil)},
		{"eff_nocur", catJSON([]acp.Choice{c("claude-sonnet-4.6", "C", false)}, []acp.Choice{c("high", "High", false)})},
		{"33_mixed", catJSON(many33, nil)},
	} {
		if sendCat(tc.raw) {
			t.Errorf("accepted bad catalog %s", tc.name)
		}
	}
	for _, s := range [][3]string{
		{"bare_claude", "claude", "Claude"}, {"claude_dash", "claude-", "Claude"}, {"claude-4", "claude-4", "Claude 4"}, {"claude-4-opus", "claude-4-opus", "Claude 4 Opus"},
		{"claude-4-sonnet", "claude-4-sonnet", "Claude 4 Sonnet"}, {"claude-3-5-sonnet", "claude-3-5-sonnet", "Claude 3.5 Sonnet"}, {"claude-haiku", "claude-haiku-4.5", "Claude Haiku"},
		{"glue_sonnetx", "claude-sonnetx", "Claude Sonnet"}, {"glue_opus2", "claude-opus2", "Claude Opus"}, {"trailing_sonnet", "claude-sonnet-", "Claude Sonnet"}, {"trailing_opus", "claude-opus-", "Claude Opus"},
		{"wrong_case", "Claude-Sonnet-4.6", "Claude Sonnet 4.6"}, {"spoof_gpt", "gpt-5-high", "Claude Sonnet 4.6"}, {"spoof_openai", "openai-o3", "Claude Opus"}, {"spoof_haiku", "claude-haiku-4.5", "Claude Sonnet"},
		{"val_129B", "claude-sonnet-" + strings.Repeat("a", 120), "Claude"}, {"slash", "claude-sonnet/4.6", "Claude"}, {"space", "claude-sonnet 4.6", "Claude"},
		{"ctrl_name", "claude-sonnet-4.6", "Claude\nX"}, {"bidi_name", "claude-opus-5.1", "Claude\u202eX"}, {"lsep_name", "claude-sonnet-4.6", "Claude\u2028X"}, {"name_65", "claude-sonnet-4.6", strings.Repeat("C", 65)}, {"empty_name", "claude-sonnet-4.6", ""},
	} {
		if sendCat(catJSON([]acp.Choice{c(s[1], s[2], false)}, nil)) {
			t.Errorf("accepted bad catalog %s", s[0])
		}
	}
}

func TestClaudeBrokerDispatchPrefsAndSupervisorReady(t *testing.T) {
	wantErr := func(h *composeHarness, verb, suffix string) {
		t.Helper()
		if _, derr := h.call(t, verb); derr == nil || derr.Name != "com.macosglass.IslandAI1.Error."+suffix {
			t.Fatalf("%s = %v, want %s", verb, derr, suffix)
		}
	}
	h := newModelHarness(t, "ready", 0, claudeCatJSON("gemini-4-hydrogen", "medium"))
	for _, s := range [][4]string{{"model:claude-sonnet-4.6", "model", "claude-sonnet-4.6", "medium"}, {"effort:high", "effort", "high", "high"}} {
		var tv trialView
		_ = json.Unmarshal([]byte(h.mustCall(t, s[0])), &tv)
		if msg := readWorkerMsg(t, h.pr); tv.State != "connecting" || msg.Kind != s[1] || msg.Value != s[2] {
			t.Fatalf("%s view=%+v msg=%+v", s[0], tv, msg)
		}
		if !h.tr.event(trialEvent{Kind: "catalog", Value: claudeCatJSON("claude-sonnet-4.6", s[3])}) || !h.tr.event(trialEvent{Kind: "chosen", Value: "claude-sonnet-4.6"}) {
			t.Fatalf("confirm failed after %s", s[0])
		}
		wantPref(t, h.prefDir, "claude-sonnet-4.6", s[3])
	}
	h2 := newComposeHarness(t, "login", 0)
	h2.tr.mu.Lock()
	h2.tr.pref, _ = pref.Load(h.prefDir)
	h2.tr.mu.Unlock()
	if m, e := h2.tr.savedModelPref(); m != "claude-sonnet-4.6" || e != "high" || !h2.tr.event(trialEvent{Kind: "catalog", Value: claudeCatJSON("claude-sonnet-4.6", "high")}) || !h2.tr.event(trialEvent{Kind: "ready", Value: "claude-sonnet-4.6"}) {
		t.Fatalf("reload/login ready failed: (%q,%q)", m, e)
	}
	h3 := newComposeHarness(t, "idle", 0)
	h3.tr.mu.Lock()
	h3.tr.sup = newSupervisor(ReleaseAfter)
	h3.tr.sup.after, h3.tr.sup.state = func(time.Duration, func()) func() { return func() {} }, runStarting
	h3.tr.mu.Unlock()
	if !h3.tr.event(trialEvent{Kind: "catalog", Value: claudeCatJSON("claude-opus-5.1", "high")}) || !h3.tr.event(trialEvent{Kind: "ready", Value: "claude-opus-5.1"}) || h3.tr.snapshotView().Model != "claude-opus-5.1" {
		t.Fatalf("supervisor ready failed: %+v", h3.tr.snapshotView())
	}
	h.mustCall(t, "model:claude-opus-5.1")
	_ = readWorkerMsg(t, h.pr)
	if !h.tr.event(trialEvent{Kind: "catalog", Value: claudeCatJSON("claude-sonnet-4.6", "high")}) || !h.tr.event(trialEvent{Kind: "choose", Value: "failed"}) {
		t.Fatal("choose:failed rejected")
	}
	wantErr(h, "send:blocked", "InvalidTurn")
	wantPref(t, h.prefDir, "claude-sonnet-4.6", "high")
	h.mustCall(t, "model:default")
	if msg := readWorkerMsg(t, h.pr); msg.Kind != "model" || msg.Value != "default" {
		t.Fatalf("model:default msg = %+v", msg)
	}
	hg := newModelHarness(t, "ready", 0, sampleCatalogJSON("gemini-4-hydrogen", "medium"))
	for _, v := range []string{"model:claude-sonnet-4.6", "model:claude-opus-5.1", "model:claude-4-opus", "model:claude-4", "model:claude-haiku-4.5", "model:claude-sonnetx", "model:claude-sonnet-", "model:Claude Sonnet 4.6", "model:gpt-5-high", "effort:ultra"} {
		wantErr(hg, v, "InvalidAction")
	}
	_ = hg.pr.SetReadDeadline(time.Now().Add(50 * time.Millisecond))
	var buf [16]byte
	if n, _ := hg.pr.Read(buf[:]); n > 0 {
		t.Fatalf("rejected verbs wrote to worker pipe: %q", buf[:n])
	}
	for _, bad := range []string{"claude-4-opus", "claude-4", "claude-haiku-4.5", "claude-sonnetx", "claude-sonnet-", "gpt-5"} {
		hg.tr.mu.Lock()
		hg.tr.pref.Model, hg.tr.pref.Effort = bad, "high"
		hg.tr.mu.Unlock()
		if m, e := hg.tr.savedModelPref(); m != "" || e != "" {
			t.Errorf("savedModelPref leaked %q -> (%q, %q)", bad, m, e)
		}
	}
	if hm := newComposeHarness(t, "login", 0); !hm.tr.event(trialEvent{Kind: "catalog", Value: sampleCatalogJSON("gemini-4-hydrogen", "medium")}) || hm.tr.event(trialEvent{Kind: "ready", Value: "claude-sonnet-4.6"}) {
		t.Fatal("accepted ready for unlisted claude")
	}
	claudeOnly := catJSON([]acp.Choice{{Value: "claude-sonnet-4.6", Name: "Claude Sonnet 4.6", Current: true}}, []acp.Choice{{Value: "medium", Name: "Medium", Current: true}})
	wantErr(newModelHarness(t, "ready", 0, claudeOnly), "model:default", "InvalidAction")
}

func TestClaudeEndToEndBrokerWorkerCatalogFlow(t *testing.T) {
	isModel := func(m string) func(chatReply) bool {
		return func(c chatReply) bool { return c.State == "ready" && c.Model == m }
	}
	pickSonnetHigh := func(tr *trial, must func(string) chatReply, until func(string, func(chatReply) bool) chatReply) {
		must("model:claude-sonnet-4.6")
		until("sonnet", isModel("claude-sonnet-4.6"))
		must("effort:high")
		until("high", func(c chatReply) bool {
			m, e := tr.savedModelPref()
			return c.State == "ready" && m == "claude-sonnet-4.6" && e == "high"
		})
	}
	// Chat rig: Gemini default, catalog exposes Claude, chat-new/opus wire, 429 refusal blocks sends.
	a := newScriptAgent(t)
	a.setModels("gemini-4-hydrogen-medium", "claude-sonnet-4.6-medium", "claude-sonnet-4.6-high", "claude-opus-5.1-high")
	r := newChatRig(t, a)
	if st := r.state(); st.Model != "gemini-4-hydrogen" || !worker.HasChoice(st.Models, "claude-sonnet-4.6") || !worker.HasChoice(st.Models, "claude-opus-5.1") {
		t.Fatalf("initial = %q models = %+v", st.Model, st.Models)
	}
	for _, bad := range []string{"model:claude-sonnet-9.9", "model:claude-4-opus", "model:claude-haiku-4.5"} {
		if _, errName := r.call(bad); errName != "InvalidAction" {
			t.Fatalf("%s = %q", bad, errName)
		}
	}
	pickSonnetHigh(r.tr, r.must, r.until)
	r.must("chat-new")
	r.answered("chat mới claude")
	wantPref(t, r.tr.prefDir, "claude-sonnet-4.6", "high")
	if got := a.model(a.current().SessionID()); got != "claude-sonnet-4.6-high" {
		t.Fatalf("new-chat wire = %q", got)
	}
	r.must("model:claude-opus-5.1")
	r.until("opus", isModel("claude-opus-5.1"))
	r.answered("chào opus")
	if got := a.model(a.current().SessionID()); got != "claude-opus-5.1-high" {
		t.Fatalf("opus wire = %q", got)
	}
	a.fail("session/set_config_option", 429)
	r.must("model:claude-sonnet-4.6")
	r.until("choose failed", func(c chatReply) bool { return c.State == "choose" && c.ModelNotice == "failed" })
	if _, errName := r.call("send:blocked"); errName != "InvalidTurn" || slices.Contains(a.allPrompts(), "blocked") {
		t.Fatalf("send in choose = %q prompts=%v", errName, a.allPrompts())
	}
	// Supervisor rig: reconnect remembers Claude, missing Claude refuses without fallback, model:default recovers.
	a2 := newScriptAgent(t)
	a2.setModels("gemini-4-hydrogen-medium", "claude-sonnet-4.6-medium", "claude-sonnet-4.6-high")
	r2 := newCLIRig(t, a2, "")
	r2.answer("một")
	if got := r2.state_().Model; got != "gemini-4-hydrogen" {
		t.Fatalf("initial = %q", got)
	}
	pickSonnetHigh(r2.tr, r2.must, r2.until)
	r2.release()
	r2.answer("hai")
	lastSess := ""
	for _, req := range a2.requests() {
		if req.Method == "session/prompt" {
			lastSess = req.Session
		}
	}
	if run := r2.lastRun(); r2.started() != 2 || run.model != "claude-sonnet-4.6" || run.effort != "high" || a2.model(lastSess) != "claude-sonnet-4.6-high" {
		t.Fatalf("reconnect starts=%d run=%+v wire=%q", r2.started(), run, a2.model(lastSess))
	}
	r2.release()
	a2.setModels("gemini-4-hydrogen-medium", "gemini-4-neon-high")
	_, token := r2.send("ba")
	if got := r2.until("choose missing", func(c chatReply) bool { return c.State == "choose" }); got.Turn.Token != token || got.Turn.State != "refused" || got.Turn.Reason != "start" || slices.Contains(a2.allPrompts(), "ba") {
		t.Fatalf("missing turn=%+v prompts=%v", got.Turn, a2.allPrompts())
	}
	wantPref(t, r2.state, "claude-sonnet-4.6", "high")
	r2.must("model:default")
	r2.until("gemini", isModel("gemini-4-hydrogen"))
	r2.answer("ba")
	// Claude-only catalog requires explicit choice before accepting sends.
	a3 := newScriptAgent(t)
	a3.setModels("claude-sonnet-4.6-medium", "claude-opus-5.1-high")
	r3 := newCLIRig(t, a3, "")
	r3.must("models")
	if got := r3.until("choose", func(c chatReply) bool { return c.State == "choose" }); !worker.HasChoice(got.Models, "claude-sonnet-4.6") || !worker.HasChoice(got.Models, "claude-opus-5.1") {
		t.Fatalf("claude-only catalog = %+v", got.Models)
	}
	if _, errName := r3.call("send:implicit"); errName != "InvalidTurn" {
		t.Fatalf("send without choice = %q, want InvalidTurn", errName)
	}
	r3.must("model:claude-sonnet-4.6")
	r3.until("sonnet", isModel("claude-sonnet-4.6"))
	r3.answer("explicit")
}
