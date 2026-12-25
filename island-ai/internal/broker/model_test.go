package broker

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"time"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/pref"
)

func sampleCatalogJSON(currentModel, currentEffort string) string {
	ms := []acp.Choice{
		{Value: "gemini-4-hydrogen", Name: "Gemini 4 Hydrogen", Current: currentModel == "gemini-4-hydrogen"},
		{Value: "gemini-4-neon", Name: "Gemini 4 Neon", Current: currentModel == "gemini-4-neon"},
	}
	es := []acp.Choice{}
	if currentModel != "" {
		es = []acp.Choice{
			{Value: "low", Name: "Low", Current: currentEffort == "low"},
			{Value: "medium", Name: "Medium", Current: currentEffort == "medium"},
			{Value: "high", Name: "High", Current: currentEffort == "high"},
		}
	}
	b, _ := json.Marshal(struct {
		Models, Efforts []acp.Choice
	}{Models: ms, Efforts: es})
	return string(b)
}

type fakeModelPrompter struct {
	models    []acp.Choice
	efforts   []acp.Choice
	curModel  string
	curEffort string
	setErr    error
	turns     []acp.Turn
	started   chan struct{}
	release   chan struct{}
	switched  int
}

func (f *fakeModelPrompter) Models() []acp.Choice {
	out := make([]acp.Choice, len(f.models))
	for i, m := range f.models {
		m.Current = m.Value == f.curModel
		out[i] = m
	}
	return out
}

func (f *fakeModelPrompter) Efforts() []acp.Choice {
	if f.curModel == "" {
		return []acp.Choice{}
	}
	out := make([]acp.Choice, len(f.efforts))
	for i, e := range f.efforts {
		e.Current = e.Value == f.curEffort
		out[i] = e
	}
	return out
}

func (f *fakeModelPrompter) SetModel(_ context.Context, value string) error {
	f.switched++
	if f.setErr != nil {
		return f.setErr
	}
	for _, m := range f.models {
		if m.Value == value {
			f.curModel = value
			if f.curEffort == "" && len(f.efforts) > 0 {
				f.curEffort = "medium"
			}
			return nil
		}
	}
	return acp.ErrChooseModel
}

func (f *fakeModelPrompter) SetEffort(_ context.Context, value string) error {
	f.switched++
	if f.setErr != nil {
		return f.setErr
	}
	for _, e := range f.efforts {
		if e.Value == value {
			f.curEffort = value
			return nil
		}
	}
	return acp.ErrChooseModel
}

func (f *fakeModelPrompter) Prompt(_ context.Context, turn acp.Turn) error {
	f.turns = append(f.turns, turn)
	if f.started != nil {
		select {
		case f.started <- struct{}{}:
		default:
		}
	}
	if f.release != nil {
		select {
		case <-turn.Cancel:
			return acp.ErrCancelled
		case <-f.release:
		}
	}
	return turn.Delta("ok")
}

func newModelHarness(t *testing.T, state string, used int, catJSON string) *composeHarness {
	t.Helper()
	h := newComposeHarness(t, "login", used)
	if !h.tr.event(trialEvent{Kind: "catalog", Value: catJSON}) {
		t.Fatal("initial catalog rejected")
	}
	switch state {
	case "ready":
		var parsed struct{ Models []acp.Choice }
		_ = json.Unmarshal([]byte(catJSON), &parsed)
		cm := ""
		for _, m := range parsed.Models {
			if m.Current {
				cm = m.Value
			}
		}
		if !h.tr.event(trialEvent{Kind: "ready", Value: cm}) {
			t.Fatal("ready rejected")
		}
	case "choose":
		if !h.tr.event(trialEvent{Kind: "choose", Value: "missing"}) {
			t.Fatal("choose rejected")
		}
	default:
		h.tr.mu.Lock()
		h.tr.view.State = state
		h.tr.mu.Unlock()
	}
	return h
}

func TestRememberedModel(t *testing.T) {
	t.Run("broker saves only after chosen and keeps pref on failure or missing", func(t *testing.T) {
		h := newModelHarness(t, "ready", 0, sampleCatalogJSON("gemini-4-hydrogen", "medium"))
		// Startup ready must not save pref.
		p, err := pref.Load(h.prefDir)
		if err != nil || p.Model != "" || p.Effort != "" {
			t.Fatalf("pref saved before chosen: %+v (%v)", p, err)
		}
		// Switch to neon.
		raw := h.mustCall(t, "model:gemini-4-neon")
		var tv trialView
		_ = json.Unmarshal([]byte(raw), &tv)
		if tv.State != "connecting" || tv.Used != 0 {
			t.Fatalf("pending switch view = %+v", tv)
		}
		if msg := readWorkerMsg(t, h.pr); msg.Kind != "model" || msg.Value != "gemini-4-neon" || msg.Text != "" || len(msg.Items) != 0 {
			t.Fatalf("workerMsg = %+v", msg)
		}
		// Confirm switch.
		if !h.tr.event(trialEvent{Kind: "catalog", Value: sampleCatalogJSON("gemini-4-neon", "medium")}) {
			t.Fatal("catalog rejected")
		}
		if !h.tr.event(trialEvent{Kind: "chosen", Value: "gemini-4-neon"}) {
			t.Fatal("chosen rejected")
		}
		p, err = pref.Load(h.prefDir)
		if err != nil || p.Model != "gemini-4-neon" || p.Effort != "medium" {
			t.Fatalf("pref after chosen = %+v (%v)", p, err)
		}
		// Failed effort change must not overwrite pref.
		h.mustCall(t, "effort:high")
		_ = readWorkerMsg(t, h.pr)
		if !h.tr.event(trialEvent{Kind: "catalog", Value: sampleCatalogJSON("gemini-4-neon", "medium")}) {
			t.Fatal("catalog rejected")
		}
		if !h.tr.event(trialEvent{Kind: "choose", Value: "failed"}) {
			t.Fatal("choose failed rejected")
		}
		p, err = pref.Load(h.prefDir)
		if err != nil || p.Model != "gemini-4-neon" || p.Effort != "medium" {
			t.Fatalf("pref changed after failed switch: %+v (%v)", p, err)
		}
		// New broker loads saved pref and passes it to worker env; missing keeps pref.
		h2 := newComposeHarness(t, "login", 0)
		// Reuse same prefDir by writing directly.
		if err := p.Save(h2.prefDir); err != nil {
			t.Fatal(err)
		}
		loaded, err := pref.Load(h2.prefDir)
		if err != nil {
			t.Fatal(err)
		}
		h2.tr.mu.Lock()
		h2.tr.pref = loaded
		h2.tr.mu.Unlock()
		if m, e := h2.tr.savedModelPref(); m != "gemini-4-neon" || e != "medium" {
			t.Fatalf("savedModelPref = (%q, %q)", m, e)
		}
		if !h2.tr.event(trialEvent{Kind: "catalog", Value: sampleCatalogJSON("", "")}) {
			t.Fatal("missing catalog rejected")
		}
		if !h2.tr.event(trialEvent{Kind: "choose", Value: "missing"}) {
			t.Fatal("choose missing rejected")
		}
		p2, err := pref.Load(h2.prefDir)
		if err != nil || p2.Model != "gemini-4-neon" || p2.Effort != "medium" {
			t.Fatalf("missing model wiped pref: %+v (%v)", p2, err)
		}
		// Tampered pref on disk is ignored by savedModelPref.
		h2.tr.mu.Lock()
		h2.tr.pref.Model = "claude-4-opus"
		h2.tr.mu.Unlock()
		if m, e := h2.tr.savedModelPref(); m != "" || e != "" {
			t.Fatalf("non-gemini pref leaked: (%q, %q)", m, e)
		}
	})

	t.Run("worker uses saved model across reset and chooses missing without turn", func(t *testing.T) {
		init := `{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1,"agentCapabilities":{"loadSession":true,"promptCapabilities":{"image":true}},"authMethods":[{"id":"oauth-personal"}]}}` + "\n"
		sess := func(id, cur string, opts []string) string {
			arr := make([]string, len(opts))
			for i, o := range opts {
				arr[i] = fmt.Sprintf(`{"value":%q}`, o)
			}
			return fmt.Sprintf(`{"jsonrpc":"2.0","id":%s,"result":{"sessionId":"chat","configOptions":[{"id":"m","category":"model","type":"select","currentValue":%q,"options":[%s]}]}}`+"\n", id, cur, strings.Join(arr, ","))
		}
		// Saved model missing: emits catalog + choose:missing, never sends a turn, keeps state.
		var out bytes.Buffer
		inR, inW := io.Pipe()
		state := modelState{Model: "gemini-4-gone", Effort: "high"}
		errCh := make(chan error, 1)
		go func() {
			errCh <- dialogWithState(t.Context(), inR, &out, 0, &state, func(ctx context.Context, send func(prompter) error) error {
				var wire bytes.Buffer
				c := acp.New(io.NopCloser(strings.NewReader(init+sess("2", "gemini-4-hydrogen-medium", []string{"gemini-4-hydrogen-medium"}))), nopSink{&wire})
				return manualSessionIO(ctx, c, &out, io.Discard, &state, send)
			})
		}()
		_ = json.NewEncoder(inW).Encode(workerMsg{Kind: "send", Text: "must not send"})
		_ = inW.Close()
		if err := <-errCh; err != acp.ErrChooseModel {
			t.Fatalf("send while missing: got %v, want ErrChooseModel", err)
		}
		if !strings.Contains(out.String(), `"Kind":"catalog"`) || !strings.Contains(out.String(), `"Kind":"choose","Value":"missing"`) {
			t.Fatalf("missing events = %s", out.String())
		}
		if state.Model != "gemini-4-gone" || state.Effort != "high" {
			t.Fatalf("missing model overwrote pref state: %+v", state)
		}

		// Switch to neon, interrupt turn 1, reset: session 2 remembers neon.
		inR2, inW2 := io.Pipe()
		outR2, outW2 := io.Pipe()
		var out2 bytes.Buffer
		state2 := modelState{}
		var seenModels []string
		runCount := 0
		errCh2 := make(chan error, 1)
		go func() {
			errCh2 <- dialogWithState(t.Context(), inR2, outW2, 0, &state2, func(ctx context.Context, send func(prompter) error) error {
				runCount++
				seenModels = append(seenModels, state2.Model+":"+state2.Effort)
				fp := &fakeModelPrompter{
					models:    []acp.Choice{{Value: "gemini-4-hydrogen", Name: "Gemini 4 Hydrogen"}, {Value: "gemini-4-neon", Name: "Gemini 4 Neon"}},
					efforts:   []acp.Choice{{Value: "low", Name: "Low"}, {Value: "medium", Name: "Medium"}, {Value: "high", Name: "High"}},
					curModel:  "gemini-4-hydrogen",
					curEffort: "medium",
				}
				if runCount == 1 {
					if err := emitCatalog(json.NewEncoder(outW2), fp); err != nil {
						return err
					}
					if err := json.NewEncoder(outW2).Encode(trialEvent{Kind: "ready", Value: "gemini-4-hydrogen"}); err != nil {
						return err
					}
					return send(&interruptingModelPrompter{fp})
				}
				if err := fp.SetModel(ctx, state2.Model); err != nil {
					return err
				}
				if state2.Effort != "" {
					if err := fp.SetEffort(ctx, state2.Effort); err != nil {
						return err
					}
				}
				if err := emitCatalog(json.NewEncoder(outW2), fp); err != nil {
					return err
				}
				if err := json.NewEncoder(outW2).Encode(trialEvent{Kind: "ready", Value: fp.curModel}); err != nil {
					return err
				}
				return send(fp)
			})
			_ = outW2.Close()
		}()
		msgs := []workerMsg{
			{Kind: "model", Value: "gemini-4-neon"},
			{Kind: "effort", Value: "high"},
			{Kind: "send", Text: "boom"},
			{Kind: "reset"},
			{Kind: "send", Text: "after"},
		}
		idx := 0
		dec := json.NewDecoder(outR2)
		for {
			var ev trialEvent
			if err := dec.Decode(&ev); err != nil {
				break
			}
			_ = json.NewEncoder(&out2).Encode(ev)
			if ev.Kind == "ready" || ev.Kind == "chosen" || ev.Kind == "interrupted" || ev.Kind == "done" {
				if idx < len(msgs) {
					_ = json.NewEncoder(inW2).Encode(msgs[idx])
					idx++
				} else {
					_ = inW2.Close()
				}
			}
		}
		_ = inW2.Close()
		_ = outR2.Close()
		if err := <-errCh2; err != nil {
			t.Fatalf("reset dialog failed: %v", err)
		}
		if runCount != 2 || seenModels[0] != ":" || seenModels[1] != "gemini-4-neon:high" {
			t.Fatalf("seenModels = %v, out = %s", seenModels, out2.String())
		}

		// Refusal by agent emits choose:failed and keeps session alive for a later switch.
		inR3, inW3 := io.Pipe()
		outR3, outW3 := io.Pipe()
		state3 := modelState{}
		fp3 := &fakeModelPrompter{
			models:    []acp.Choice{{Value: "gemini-4-hydrogen", Name: "Gemini 4 Hydrogen"}, {Value: "gemini-4-neon", Name: "Gemini 4 Neon"}},
			efforts:   []acp.Choice{{Value: "medium", Name: "Medium"}, {Value: "high", Name: "High"}},
			curModel:  "gemini-4-hydrogen",
			curEffort: "medium",
			setErr:    acp.ErrQuota,
		}
		errCh3 := make(chan error, 1)
		go func() {
			errCh3 <- dialogWithState(t.Context(), inR3, outW3, 0, &state3, func(ctx context.Context, send func(prompter) error) error {
				_ = emitCatalog(json.NewEncoder(outW3), fp3)
				_ = json.NewEncoder(outW3).Encode(trialEvent{Kind: "ready", Value: "gemini-4-hydrogen"})
				return send(fp3)
			})
			_ = outW3.Close()
		}()
		var events3 []trialEvent
		dec3 := json.NewDecoder(outR3)
		step3 := 0
		for {
			var ev trialEvent
			if err := dec3.Decode(&ev); err != nil {
				break
			}
			events3 = append(events3, ev)
			switch {
			case step3 == 0 && ev.Kind == "ready":
				step3++
				_ = json.NewEncoder(inW3).Encode(workerMsg{Kind: "model", Value: "gemini-4-neon"})
			case step3 == 1 && ev.Kind == "choose":
				if ev.Value != "failed" {
					t.Fatalf("expected choose=failed, got %+v", ev)
				}
				step3++
				fp3.setErr = nil
				_ = json.NewEncoder(inW3).Encode(workerMsg{Kind: "model", Value: "default"})
			case step3 == 2 && ev.Kind == "chosen":
				if ev.Value != "gemini-4-hydrogen" {
					t.Fatalf("expected default chosen hydrogen, got %+v", ev)
				}
				step3++
				_ = inW3.Close()
			}
		}
		_ = outR3.Close()
		if err := <-errCh3; err != nil || step3 != 3 {
			t.Fatalf("refusal recovery failed: err=%v step=%d events=%+v", err, step3, events3)
		}
	})
}

func TestNoSwitchWhileStreaming(t *testing.T) {
	t.Run("broker rejects model and effort while streaming", func(t *testing.T) {
		h := newModelHarness(t, "ready", 0, sampleCatalogJSON("gemini-4-hydrogen", "medium"))
		h.mustCall(t, "send:hello")
		_ = readWorkerMsg(t, h.pr)
		for _, verb := range []string{"model:gemini-4-neon", "effort:high", "model:default"} {
			if _, derr := h.call(t, verb); derr == nil || derr.Name != "com.macosglass.IslandAI1.Error.InvalidAction" {
				t.Fatalf("%s while streaming: got %v, want InvalidAction", verb, derr)
			}
		}
		// Ensure nothing extra was written to the worker pipe.
		_ = h.pr.SetReadDeadline(time.Now().Add(50 * time.Millisecond))
		var buf [16]byte
		if n, _ := h.pr.Read(buf[:]); n > 0 {
			t.Fatalf("unexpected worker write while streaming: %q", buf[:n])
		}
	})

	t.Run("worker rejects model while prompt is running", func(t *testing.T) {
		r, w, err := os.Pipe()
		if err != nil {
			t.Fatal(err)
		}
		defer r.Close()
		defer w.Close()
		fp := &fakeModelPrompter{
			models:    []acp.Choice{{Value: "gemini-4-hydrogen", Name: "Gemini 4 Hydrogen"}, {Value: "gemini-4-neon", Name: "Gemini 4 Neon"}},
			efforts:   []acp.Choice{{Value: "medium", Name: "Medium"}, {Value: "high", Name: "High"}},
			curModel:  "gemini-4-hydrogen",
			curEffort: "medium",
			started:   make(chan struct{}, 1),
			release:   make(chan struct{}),
		}
		errCh := make(chan error, 1)
		go func() {
			errCh <- dialogWithState(t.Context(), r, io.Discard, 0, &modelState{}, func(ctx context.Context, send func(prompter) error) error {
				return send(fp)
			})
		}()
		_ = json.NewEncoder(w).Encode(workerMsg{Kind: "send", Text: "slow"})
		<-fp.started
		_ = json.NewEncoder(w).Encode(workerMsg{Kind: "model", Value: "gemini-4-neon"})
		if err := <-errCh; err != acp.ErrDenied {
			t.Fatalf("worker switch during turn: got %v, want ErrDenied", err)
		}
		if fp.switched != 0 {
			t.Fatalf("SetModel called %d times during turn", fp.switched)
		}
	})
}

func TestBrokerCatalogValidation(t *testing.T) {
	many33 := make([]acp.Choice, 33)
	for i := range many33 {
		many33[i] = acp.Choice{Value: fmt.Sprintf("gemini-m-%02d", i), Name: fmt.Sprintf("Gemini %d", i)}
	}
	eff9 := make([]acp.Choice, 9)
	for i := range eff9 {
		eff9[i] = acp.Choice{Value: fmt.Sprintf("e%d", i), Name: fmt.Sprintf("E%d", i)}
	}
	mustJSON := func(v any) string {
		b, _ := json.Marshal(v)
		return string(b)
	}
	badPayloads := []struct {
		name, raw string
	}{
		{"invalid json", "{bad"},
		{"null models", `{"Models":null,"Efforts":[]}`},
		{"unknown field", `{"Models":[],"Efforts":[],"Extra":1}`},
		{"trailing token", `{"Models":[],"Efforts":[]} {}`},
		{"non-gemini model", mustJSON(map[string]any{"Models": []acp.Choice{{Value: "claude-4", Name: "Claude"}}, "Efforts": []acp.Choice{}})},
		{"33 models", mustJSON(map[string]any{"Models": many33, "Efforts": []acp.Choice{}})},
		{"9 efforts", mustJSON(map[string]any{"Models": []acp.Choice{{Value: "gemini-4-h", Name: "H", Current: true}}, "Efforts": eff9})},
		{"value > 128 bytes", mustJSON(map[string]any{"Models": []acp.Choice{{Value: "gemini-" + strings.Repeat("a", 122), Name: "H"}}, "Efforts": []acp.Choice{}})},
		{"name > 64 runes", mustJSON(map[string]any{"Models": []acp.Choice{{Value: "gemini-4-h", Name: strings.Repeat("N", 65)}}, "Efforts": []acp.Choice{}})},
		{"control in name", mustJSON(map[string]any{"Models": []acp.Choice{{Value: "gemini-4-h", Name: "H\nX"}}, "Efforts": []acp.Choice{}})},
		{"bidi in name", mustJSON(map[string]any{"Models": []acp.Choice{{Value: "gemini-4-h", Name: "H\u202eX"}}, "Efforts": []acp.Choice{}})},
		{"empty name", mustJSON(map[string]any{"Models": []acp.Choice{{Value: "gemini-4-h", Name: ""}}, "Efforts": []acp.Choice{}})},
		{"duplicate model", mustJSON(map[string]any{"Models": []acp.Choice{{Value: "gemini-4-h", Name: "H"}, {Value: "gemini-4-h", Name: "H2"}}, "Efforts": []acp.Choice{}})},
		{"two current models", mustJSON(map[string]any{"Models": []acp.Choice{{Value: "gemini-4-a", Name: "A", Current: true}, {Value: "gemini-4-b", Name: "B", Current: true}}, "Efforts": []acp.Choice{}})},
		{"efforts without current model", mustJSON(map[string]any{"Models": []acp.Choice{{Value: "gemini-4-a", Name: "A"}}, "Efforts": []acp.Choice{{Value: "low", Name: "Low"}}})},
	}
	for _, tc := range badPayloads {
		t.Run(tc.name, func(t *testing.T) {
			h := newComposeHarness(t, "login", 0)
			if h.tr.event(trialEvent{Kind: "catalog", Value: tc.raw}) {
				t.Fatalf("accepted bad catalog %s: %s", tc.name, tc.raw)
			}
		})
	}
}

func TestChooseStateVerbsAndModelDefault(t *testing.T) {
	h := newModelHarness(t, "choose", 0, sampleCatalogJSON("", ""))
	src := mustWriteFile(t, t.TempDir(), "a.txt", []byte("hi"))
	// Stage item while ready first so we can verify detach works in choose.
	hr := newModelHarness(t, "ready", 0, sampleCatalogJSON("gemini-4-hydrogen", "medium"))
	rep := mustAttach(t, hr, src)
	if !hr.tr.event(trialEvent{Kind: "catalog", Value: sampleCatalogJSON("", "")}) {
		t.Fatal("catalog rejected")
	}
	hr.tr.mu.Lock()
	hr.tr.view.State = "choose"
	hr.tr.view.ModelNotice = "missing"
	hr.tr.mu.Unlock()

	// turn and send refused with InvalidTurn.
	for _, req := range []string{"send:hi", mustTurnJSON("hi", []string{rep.Items[0].ID}, false)} {
		if _, derr := hr.call(t, req); derr == nil || derr.Name != "com.macosglass.IslandAI1.Error.InvalidTurn" {
			t.Errorf("%s in choose: got %v, want InvalidTurn", req, derr)
		}
	}
	// attach, mention, paste, find refused with InvalidAction.
	b, _ := json.Marshal([]string{fileURL(src)})
	for _, req := range []string{"attach:" + string(b), `mention:{"Folder":"x","Rel":"a.txt"}`, "paste", "find:a"} {
		if _, derr := hr.call(t, req); derr == nil || derr.Name != "com.macosglass.IslandAI1.Error.InvalidAction" {
			t.Errorf("%s in choose: got %v, want InvalidAction", req, derr)
		}
	}
	// detach works in choose.
	var tv trialView
	_ = json.Unmarshal([]byte(hr.mustCall(t, "detach:"+rep.Items[0].ID)), &tv)
	if len(tv.Items) != 0 {
		t.Fatalf("detach in choose left %d items", len(tv.Items))
	}
	// cancel is no-op in choose.
	_ = json.Unmarshal([]byte(hr.mustCall(t, "cancel")), &tv)
	if tv.State != "choose" {
		t.Fatalf("cancel changed state to %s", tv.State)
	}
	// Unlisted value returns InvalidAction without writing to worker.
	if _, derr := h.call(t, "model:claude-4-opus"); derr == nil || derr.Name != "com.macosglass.IslandAI1.Error.InvalidAction" {
		t.Fatalf("unlisted model: %v", derr)
	}
	if _, derr := h.call(t, "effort:ultra"); derr == nil || derr.Name != "com.macosglass.IslandAI1.Error.InvalidAction" {
		t.Fatalf("unlisted effort: %v", derr)
	}
	// model:default selects Hydrogen + medium.
	raw := h.mustCall(t, "model:default")
	var dv trialView
	_ = json.Unmarshal([]byte(raw), &dv)
	if dv.State != "connecting" || len(dv.Models) != 2 {
		t.Fatalf("model:default view = %+v", dv)
	}
	if msg := readWorkerMsg(t, h.pr); msg.Kind != "model" || msg.Value != "default" {
		t.Fatalf("model:default workerMsg = %+v", msg)
	}
	// model:default refused when gemini-4-hydrogen is absent.
	noHydro := `{"Models":[{"Value":"gemini-4-neon","Name":"Gemini 4 Neon","Current":true}],"Efforts":[]}`
	hn := newModelHarness(t, "ready", 0, noHydro)
	if _, derr := hn.call(t, "model:default"); derr == nil || derr.Name != "com.macosglass.IslandAI1.Error.InvalidAction" {
		t.Fatalf("model:default without hydrogen: %v", derr)
	}
	// logout works in choose.
	_ = json.Unmarshal([]byte(hr.mustCall(t, "logout")), &tv)
	if tv.State != "closed" {
		t.Fatalf("logout in choose = %s", tv.State)
	}
}

func TestCatalogPageWireBudgetAndUnchangedVsEmpty(t *testing.T) {
	h := newModelHarness(t, "ready", 0, sampleCatalogJSON("gemini-4-hydrogen", "medium"))
	// poll:0:0 includes Models and Efforts.
	raw0 := h.mustCall(t, "poll:0:0")
	var m0 map[string]json.RawMessage
	if err := json.Unmarshal([]byte(raw0), &m0); err != nil {
		t.Fatal(err)
	}
	if m0["Models"] == nil || m0["Efforts"] == nil {
		t.Fatalf("poll:0:0 missing catalog: %s", raw0)
	}
	// Add a block so we can poll at non-zero cursor.
	h.mustCall(t, "send:hi")
	_ = readWorkerMsg(t, h.pr)
	h.tr.event(trialEvent{Kind: "delta", Value: "answer"})
	h.tr.event(trialEvent{Kind: "done"})
	raw1 := h.mustCall(t, "poll:1:0")
	var m1 map[string]json.RawMessage
	_ = json.Unmarshal([]byte(raw1), &m1)
	if _, has := m1["Models"]; has {
		t.Fatalf("unchanged poll:1:0 unexpectedly included Models: %s", raw1)
	}
	if _, has := m1["Efforts"]; has {
		t.Fatalf("unchanged poll:1:0 unexpectedly included Efforts: %s", raw1)
	}
	// After a catalog change to empty lists, first poll:n:k sends explicit [] arrays.
	if !h.tr.event(trialEvent{Kind: "catalog", Value: `{"Models":[],"Efforts":[]}`}) {
		t.Fatal("empty catalog rejected")
	}
	raw2 := h.mustCall(t, "poll:2:0")
	var m2 map[string]json.RawMessage
	_ = json.Unmarshal([]byte(raw2), &m2)
	if string(m2["Models"]) != "[]" || string(m2["Efforts"]) != "[]" {
		t.Fatalf("first poll after empty catalog should send []: %s", raw2)
	}
	// Next poll omits them again (unchanged).
	raw3 := h.mustCall(t, "poll:2:0")
	var m3 map[string]json.RawMessage
	_ = json.Unmarshal([]byte(raw3), &m3)
	if _, has := m3["Models"]; has {
		t.Fatalf("second poll after catalog unexpectedly included Models: %s", raw3)
	}

	// Worst-case 32 models + 8 efforts + 5 items + blocks stays <= 32 KiB.
	ms := make([]acp.Choice, 32)
	for i := range ms {
		ms[i] = acp.Choice{Value: fmt.Sprintf("gemini-%02d-%s", i, strings.Repeat("x", 118)), Name: strings.Repeat("ệ", 64), Current: i == 0}
	}
	es := make([]acp.Choice, 8)
	for i := range es {
		es[i] = acp.Choice{Value: fmt.Sprintf("e-%d-%s", i, strings.Repeat("y", 124)), Name: strings.Repeat("ệ", 64), Current: i == 0}
	}
	bigCat, _ := json.Marshal(struct{ Models, Efforts []acp.Choice }{ms, es})
	hb := newModelHarness(t, "ready", 0, string(bigCat))
	dir := t.TempDir()
	var paths []string
	for i := range 5 {
		paths = append(paths, mustWriteFile(t, dir, strings.Repeat("<", 250)+string(rune('a'+i))+".txt", []byte("ok")))
	}
	mustAttach(t, hb, paths...)
	hb.tr.mu.Lock()
	for range 5 {
		hb.tr.panel.appendMessage("assistant", "text", strings.Repeat("\"", 4096), "")
	}
	hb.tr.mu.Unlock()
	cur := "0:0"
	for pages := 0; pages < 64; pages++ {
		raw := hb.mustCall(t, "poll:"+cur)
		if len(raw) > 32<<10 {
			t.Fatalf("page %d exceeds 32 KiB: %d bytes", pages, len(raw))
		}
		var p struct {
			Next string
			More bool
		}
		_ = json.Unmarshal([]byte(raw), &p)
		if !p.More {
			return
		}
		if p.Next == cur {
			t.Fatalf("cursor stalled at %q", cur)
		}
		cur = p.Next
	}
	t.Fatal("pagination did not terminate")
}

func TestSmokeModeHasNoCatalog(t *testing.T) {
	h := newComposeHarness(t, "login", 0)
	if !h.tr.event(trialEvent{Kind: "ready", Value: "fixture"}) {
		t.Fatal("fixture ready rejected")
	}
	if h.tr.event(trialEvent{Kind: "catalog", Value: sampleCatalogJSON("gemini-4-hydrogen", "medium")}) {
		t.Fatal("smoke mode must reject catalog")
	}
	raw := h.mustCall(t, "poll:0:0")
	var m map[string]json.RawMessage
	_ = json.Unmarshal([]byte(raw), &m)
	for _, key := range []string{"Models", "Efforts", "ModelNotice"} {
		if _, has := m[key]; has {
			t.Fatalf("smoke mode leaked %s: %s", key, raw)
		}
	}
	for _, verb := range []string{"model:default", "model:gemini-4-hydrogen", "effort:medium"} {
		if _, derr := h.call(t, verb); derr == nil || derr.Name != "com.macosglass.IslandAI1.Error.InvalidAction" {
			t.Fatalf("smoke mode %s: got %v, want InvalidAction", verb, derr)
		}
	}
	if want := (trialView{State: "ready", Model: "fixture", Items: []stagedItem{}}); !reflect.DeepEqual(h.tr.snapshotView(), want) {
		t.Fatalf("smoke view = %+v, want %+v", h.tr.snapshotView(), want)
	}
}

type interruptingModelPrompter struct{ *fakeModelPrompter }

func (p *interruptingModelPrompter) Prompt(_ context.Context, _ acp.Turn) error {
	return acp.ErrProtocol
}

// A switch can break the connection instead of being refused. The user keeps
// the conversation, the attachments and the sign-in, and is told what happened.
func TestBrokenSwitchKeepsConversation(t *testing.T) {
	for _, before := range []int{0, 1} {
		h := newModelHarness(t, "ready", 0, sampleCatalogJSON("gemini-4-hydrogen", "medium"))
		if before == 1 {
			h.mustCall(t, "send:hi")
			if !h.tr.event(trialEvent{Kind: "delta", Value: "ok"}) || !h.tr.event(trialEvent{Kind: "done", Value: ""}) {
				t.Fatal("first turn")
			}
		}
		note := filepath.Join(t.TempDir(), "note.txt")
		if err := os.WriteFile(note, []byte("ghi chú"), 0o600); err != nil {
			t.Fatal(err)
		}
		mustAttach(t, h, note)
		h.mustCall(t, "model:gemini-4-neon")
		if !h.tr.event(trialEvent{Kind: "interrupted", Value: "rpc"}) {
			t.Fatal("broker ended the session")
		}
		v := h.tr.snapshotView()
		if v.State != "interrupted" || v.Used != before || len(v.Items) != 1 {
			t.Fatalf("view = %+v", v)
		}
		page := h.mustCall(t, "poll:0:0")
		if !strings.Contains(page, textModelNotChanged) || strings.Contains(page, "vẫn được tính") {
			t.Fatalf("notice missing or wrong: %s", page)
		}
		h.mustCall(t, "reset")
		if !h.tr.event(trialEvent{Kind: "catalog", Value: sampleCatalogJSON("gemini-4-hydrogen", "medium")}) ||
			!h.tr.event(trialEvent{Kind: "ready", Value: "gemini-4-hydrogen"}) {
			t.Fatal("no new conversation")
		}
		if v := h.tr.snapshotView(); v.State != "ready" || len(v.Items) != 1 {
			t.Fatalf("after reset = %+v", v)
		}
	}
	// Without a pending switch this event still means a broken worker.
	h := newModelHarness(t, "ready", 0, sampleCatalogJSON("gemini-4-hydrogen", "medium"))
	if h.tr.event(trialEvent{Kind: "interrupted", Value: "rpc"}) {
		t.Fatal("accepted while ready")
	}
}

func TestWorkerSurvivesBrokenSwitch(t *testing.T) {
	for _, broken := range []error{acp.ErrProtocol, context.DeadlineExceeded} {
		inR, inW := io.Pipe()
		outR, outW := io.Pipe()
		state := modelState{Model: "gemini-4-hydrogen", Effort: "medium"}
		runs, done := 0, make(chan error, 1)
		go func() {
			done <- dialogWithState(t.Context(), inR, outW, 0, &state, func(_ context.Context, send func(prompter) error) error {
				runs++
				fp := &fakeModelPrompter{curModel: state.Model, curEffort: state.Effort,
					models: []acp.Choice{{Value: "gemini-4-hydrogen", Name: "Hydrogen"}, {Value: "gemini-4-neon", Name: "Neon"}}}
				if runs == 1 {
					fp.setErr = broken
				}
				_ = json.NewEncoder(outW).Encode(trialEvent{Kind: "ready", Value: state.Model})
				return send(fp)
			})
			_ = outW.Close()
		}()
		var seen []string
		for dec := json.NewDecoder(outR); ; {
			var ev trialEvent
			if dec.Decode(&ev) != nil {
				break
			}
			seen = append(seen, ev.Kind)
			switch {
			case ev.Kind == "ready" && runs == 1:
				_ = json.NewEncoder(inW).Encode(workerMsg{Kind: "model", Value: "gemini-4-neon"})
			case ev.Kind == "interrupted":
				_ = json.NewEncoder(inW).Encode(workerMsg{Kind: "reset"})
			case ev.Kind == "ready":
				_ = inW.Close()
			}
		}
		if err := <-done; err != nil || strings.Join(seen, " ") != "ready interrupted ready" || state.Model != "gemini-4-hydrogen" {
			t.Errorf("%v: err=%v events=%v model=%s", broken, err, seen, state.Model)
		}
	}
}

// A page too full for the model list must not lose it: a new tab has no other.
func TestCatalogFollowsAFullFirstPage(t *testing.T) {
	ms := make([]acp.Choice, 32)
	for i := range ms {
		ms[i] = acp.Choice{Value: fmt.Sprintf("gemini-%s%02d", strings.Repeat("v", maxModelValueBytes-9), i), Name: strings.Repeat("ề", maxModelNameRunes), Current: i == 0}
	}
	raw, _ := json.Marshal(struct{ Models, Efforts []acp.Choice }{ms, []acp.Choice{}})
	h := newModelHarness(t, "ready", 0, string(raw))
	// The message is larger than a pipe may be: a user with many pipes open gets
	// small ones. The CLI's end is read, as a CLI would.
	go func() { _, _ = io.Copy(io.Discard, h.pr) }() // until the harness closes it
	h.mustCall(t, "poll:0:0")
	h.mustCall(t, "send:"+strings.Repeat("\x01", 4000)) // 24 KB as JSON
	for _, state := range []string{"streaming", "choose"} {
		h.tr.mu.Lock()
		h.tr.view.State = state
		h.tr.mu.Unlock()
		cur, got := "0:0", 0
		for range 5 {
			page := h.mustCall(t, "poll:"+cur)
			var p struct {
				Next   string
				More   bool
				Models []acp.Choice
			}
			if err := json.Unmarshal([]byte(page), &p); err != nil || len(page) > replyLimit {
				t.Fatalf("page of %d bytes: %v", len(page), err)
			}
			got += len(p.Models)
			cur = p.Next
			if !p.More {
				break
			}
		}
		if got != 32 {
			t.Errorf("%s: a new tab got %d models, want 32", state, got)
		}
	}
}
