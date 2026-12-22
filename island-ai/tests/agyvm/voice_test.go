package main

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/voice"
)

const voiceHold = "\nexec /bin/sleep 10"
const halfSecond = "head -c 15998 /dev/zero; printf '\\000\\100'"

func fakeVoice(t *testing.T, body string) []string {
	t.Helper()
	path := filepath.Join(t.TempDir(), "fake")
	if err := os.WriteFile(path, []byte("#!/bin/sh\nset -e\n"+body+"\n"), 0700); err != nil {
		t.Fatal(err)
	}
	return []string{path}
}

func eventuallyVoice(t *testing.T, cond func() bool) {
	t.Helper()
	for deadline := time.Now().Add(2 * time.Second); !cond(); time.Sleep(time.Millisecond) {
		if time.Now().After(deadline) {
			t.Fatal("voice condition timed out")
		}
	}
}

func captureVoiceOutput(t *testing.T, fn func()) string {
	t.Helper()
	before := os.Stdout
	r, w, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	defer r.Close()
	defer w.Close()
	defer func() { os.Stdout = before }()
	os.Stdout = w
	fn()
	w.Close()
	raw, err := io.ReadAll(r)
	if err != nil {
		t.Fatal(err)
	}
	return string(raw)
}

func voiceLogin(t *testing.T) *composeHarness {
	t.Helper()
	h := newComposeHarness(t, "login", 0)
	h.tr.lockSubscribed = true
	h.tr.microphoneCmd = func(context.Context, []string) string { return "mic" }
	h.tr.recorder = voice.New(nil, nil)
	if !h.tr.event(trialEvent{"caps", "audio"}) || !h.tr.event(trialEvent{"catalog", sampleCatalogJSON(defaultModelID, "medium")}) {
		t.Fatal("voice login")
	}
	return h
}

func voiceReady(t *testing.T, body string) *composeHarness {
	t.Helper()
	h := voiceLogin(t)
	h.tr.recorder = voice.New(fakeVoice(t, body), fakeVoice(t, voiceHold))
	if !h.tr.event(trialEvent{"ready", defaultModelID}) {
		t.Fatal("ready rejected")
	}
	return h
}

func voiceView(t *testing.T, h *composeHarness, verb string) trialView {
	t.Helper()
	var v trialView
	if err := json.Unmarshal([]byte(h.mustCall(t, verb)), &v); err != nil {
		t.Fatal(err)
	}
	return v
}

func voiceStart(t *testing.T, h *composeHarness, seconds float64) {
	t.Helper()
	if v := voiceView(t, h, "rec-start"); v.Recording == nil || v.Playing != "" || v.VoiceNotice != "" {
		t.Fatalf("start %+v", v)
	}
	eventuallyVoice(t, func() bool { return h.tr.recorder.Status().Seconds >= seconds })
}

func voiceReject(t *testing.T, h *composeHarness, verb, why string) {
	t.Helper()
	if _, e := h.call(t, verb); e == nil || e.Name != "org.example."+why {
		t.Errorf("%q got %v want %s", verb, e, why)
	}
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

func TestVoiceInvalidCaps(t *testing.T) {
	caps := trialEvent{"caps", "audio"}
	for _, st := range []string{"connecting", "ready", "choose", "streaming", "interrupted", "limit", "failed", "closed"} {
		if newComposeHarness(t, st, 0).tr.event(caps) {
			t.Error("accepted caps in", st)
		}
	}
	for _, value := range []string{"", "video", "Audio", "audio "} {
		if newComposeHarness(t, "login", 0).tr.event(trialEvent{"caps", value}) {
			t.Error("accepted", value)
		}
	}
	h := newComposeHarness(t, "login", 0)
	if !h.tr.event(caps) || h.tr.event(caps) {
		t.Error("caps must be single-use")
	}
	if h.tr.event(trialEvent{"ready", "fixture"}) {
		t.Error("caps accepted for fixture")
	}
	if newModelHarness(t, "login", 0, sampleCatalogJSON(defaultModelID, "medium")).tr.event(caps) {
		t.Error("late caps")
	}
}

func TestVoiceMissingCapabilityAndSmoke(t *testing.T) {
	for _, fixture := range []bool{false, true} {
		h := newComposeHarness(t, "login", 0)
		h.tr.lockSubscribed = true
		h.tr.microphoneCmd = func(context.Context, []string) string { t.Error("unexpected device check"); return "mic" }
		model := "fixture"
		if !fixture {
			model = defaultModelID
			h.tr.event(trialEvent{"catalog", sampleCatalogJSON(model, "medium")})
		}
		out := captureVoiceOutput(t, func() {
			if !h.tr.event(trialEvent{"ready", model}) {
				t.Fatal("ready")
			}
			voiceReject(t, h, "rec-check", "InvalidAction")
			for _, verb := range []string{"poll:0:0", "cancel"} {
				raw := h.mustCall(t, verb)
				for _, field := range []string{"Audio", "CanRecord", "Playing", "Recording", "VoiceNotice"} {
					if strings.Contains(raw, field) {
						t.Error("leaked", field)
					}
				}
			}
		})
		if fixture && out != "ISLAND_TRIAL ready\n" {
			t.Error("smoke output changed", out)
		}
	}
}

func TestVoiceFirstReady(t *testing.T) {
	for _, choose := range []bool{false, true} {
		h := voiceLogin(t)
		calls := 0
		h.tr.microphoneCmd = func(context.Context, []string) string {
			calls++
			if calls == 1 && h.tr.snapshotView().State == "ready" {
				t.Error("already ready")
			}
			return "mic"
		}
		voiceReject(t, h, "rec-check", "InvalidAction")
		if v := voiceView(t, h, "poll:0:0"); calls != 0 || !v.Audio {
			t.Fatal("login probe")
		}
		event := "ready"
		if choose {
			if !h.tr.event(trialEvent{"choose", "missing"}) {
				t.Fatal("choose")
			}
			h.mustCall(t, "model:default")
			event = "chosen"
		}
		out := captureVoiceOutput(t, func() {
			if !h.tr.event(trialEvent{event, defaultModelID}) || calls != 1 || !h.tr.snapshotView().CanRecord {
				t.Fatalf("%s missed first check", event)
			}
			h.tr.panel.appendMessage("user", "text", "hi", "")
			h.mustCall(t, "poll:0:0")
			h.mustCall(t, "poll:1:0")
			h.mustCall(t, "folders")
			if calls != 1 {
				t.Fatal("extra probe")
			}
			if v := voiceView(t, h, "rec-check"); !v.CanRecord || !v.Audio || calls != 2 {
				t.Fatal("missing requested check")
			}
		})
		if !strings.HasPrefix(out, "ISLAND_TRIAL voice=ok\n") || strings.Count(out, "voice=") != 1 {
			t.Error(out)
		}
	}
}

func TestVoiceNeedsLockSubscription(t *testing.T) {
	h := voiceLogin(t)
	h.tr.lockSubscribed = false
	out := captureVoiceOutput(t, func() {
		if !h.tr.event(trialEvent{"ready", defaultModelID}) || voiceView(t, h, "rec-check").CanRecord {
			t.Fatal("recording available without subscription")
		}
	})
	if strings.Count(out, "ISLAND_TRIAL voice=none") != 1 {
		t.Fatal(out)
	}
}

func voiceAsync(h *composeHarness, verb string) <-chan string {
	ch := make(chan string, 1)
	go func() {
		s, e := h.tr.Dispatch(":1.ui", verb)
		if e != nil {
			s = e.Name
		}
		ch <- s
	}()
	return ch
}

func TestVoiceHangingDump(t *testing.T) {
	h := voiceReady(t, voiceHold)
	dir := t.TempDir()
	t.Setenv("PATH", dir)
	for _, name := range []string{"pw-record", "pw-play"} {
		if err := os.WriteFile(filepath.Join(dir, name), []byte("#!/bin/sh\nexit 99\n"), 0700); err != nil {
			t.Fatal(err)
		}
	}
	marker := dir + "/calls"
	h.tr.dumpCmd = fakeVoice(t, "echo called >> "+marker+voiceHold)
	h.tr.microphoneCmd = nil
	h.tr.panel.appendMessage("user", "text", "hi", "")
	start := time.Now()
	first := voiceAsync(h, "rec-check")
	eventuallyVoice(t, func() bool { b, _ := os.ReadFile(marker); return len(b) > 0 })
	second := voiceAsync(h, "rec-check")
	before := time.Now()
	h.mustCall(t, "poll:0:0")
	h.mustCall(t, "folders")
	if time.Since(before) > 300*time.Millisecond {
		t.Fatal("other calls blocked")
	}
	for _, ch := range []<-chan string{first, second} {
		var v trialView
		if json.Unmarshal([]byte(<-ch), &v) != nil || v.CanRecord || time.Since(start) < 900*time.Millisecond || time.Since(start) > 1500*time.Millisecond {
			t.Error("bad shared probe", time.Since(start), v.CanRecord)
		}
	}
	if raw, _ := os.ReadFile(marker); string(raw) != "called\n" {
		t.Error("overlapping probes")
	}
}

func TestVoiceProbeLogout(t *testing.T) {
	h := voiceReady(t, voiceHold)
	entered, release := make(chan struct{}), make(chan struct{})
	h.tr.microphoneCmd = func(context.Context, []string) string { close(entered); <-release; return "mic" }
	check := voiceAsync(h, "rec-check")
	<-entered
	h.mustCall(t, "logout")
	close(release)
	<-check
	if v := h.tr.snapshotView(); v.State != "closed" || v.CanRecord || v.Audio {
		t.Fatal("stale probe result")
	}
}

func TestVoiceVerbs(t *testing.T) {
	h := voiceReady(t, halfSecond+voiceHold)
	for _, verb := range []string{"rec-start:x", "rec-stop:x", "rec-cancel:x", "rec-play-stop:x", "rec-check:x", "rec-play:", "rec-play:unknown"} {
		voiceReject(t, h, verb, "InvalidAction")
	}
	h.tr.view.CanRecord = false
	voiceReject(t, h, "rec-start", "InvalidAction")
	h.tr.view.CanRecord = true
	h.tr.view.State = "interrupted"
	voiceReject(t, h, "rec-start", "InvalidAction")
	h.tr.view.State = "ready"
	txt := mustWriteFile(t, t.TempDir(), "note", []byte("ok"))
	id := mustAttach(t, h, txt).Items[0].ID
	voiceReject(t, h, "rec-play:"+id, "InvalidAction")
	h.tr.pasteCmd = func(context.Context) ([]byte, error) { t.Error("read clipboard"); return nil, io.EOF }
	voiceStart(t, h, .5)
	for _, verb := range []string{`attach:["file:///missing"]`, `mention:{"Folder":"x","Rel":"a"}`, "paste", "find:a", "model:default", "effort:high", "reset", "rec-start", "rec-check"} {
		voiceReject(t, h, verb, "InvalidAction")
	}
	h.tr.view.State = "interrupted"
	voiceReject(t, h, "reset", "InvalidAction")
	h.tr.view.State = "ready"
	voiceReject(t, h, "send:hi", "InvalidTurn")
	voiceReject(t, h, mustTurnJSON("hi", nil, false), "InvalidTurn")
	if v := voiceView(t, h, "detach:"+id); len(v.Items) != 0 || v.Recording == nil {
		t.Fatal("detach while recording")
	}
	h.tr.microphoneCmd = func(context.Context, []string) string { t.Error("heartbeat looked for devices"); return "" }
	if v := voiceView(t, h, "poll:0:0"); !v.CanRecord || v.Recording == nil || v.Recording.Seconds != .5 || v.Recording.Level <= 0 || v.Recording.Level > 1 {
		t.Fatalf("poll %+v", v)
	}
	if v := voiceView(t, h, "rec-cancel"); v.Recording != nil || len(v.Items) != 0 || v.VoiceNotice != "" {
		t.Fatal("cancel retained clip")
	}
}

func TestVoiceNamingAndNotices(t *testing.T) {
	h := voiceReady(t, halfSecond+voiceHold)
	voiceStart(t, h, .5)
	h.mustCall(t, "rec-cancel")
	h.tr.recorder = voice.New(fakeVoice(t, "head -c 8000 /dev/zero"+voiceHold), nil)
	voiceStart(t, h, .25)
	for _, verb := range []string{"rec-stop", "poll:0:0", "rec-cancel", "rec-stop"} {
		if v := voiceView(t, h, verb); v.VoiceNotice != "short" || len(v.Items) != 0 || v.Recording != nil {
			t.Fatalf("%s %+v", verb, v)
		}
	}
	h.tr.recorder = voice.New(fakeVoice(t, "head -c 16000 /dev/zero"+voiceHold), nil)
	voiceStart(t, h, .5)
	v := voiceView(t, h, "rec-stop")
	if v.Recording != nil || len(v.Items) != 1 || v.Items[0].Name != "Ghi âm 1.wav" || v.Items[0].Warn != "silent" || v.Items[0].Kind != "audio" || v.Items[0].Seconds != .5 || v.Items[0].Bytes != 16044 {
		t.Fatalf("stop %+v", v)
	}
	h.mustCall(t, "detach:"+v.Items[0].ID)
	h.tr.recorder = voice.New(fakeVoice(t, halfSecond), nil)
	h.mustCall(t, "rec-start")
	eventuallyVoice(t, func() bool { return h.tr.snapshotView().Recording == nil })
	v = voiceView(t, h, "poll:0:0")
	if len(v.Items) != 1 || v.Items[0].Warn != "" || v.Items[0].Name != "Ghi âm 2.wav" || v.VoiceNotice != "microphone" || v.Used != 0 || v.CanRecord {
		t.Fatalf("lost mic %+v", v)
	}
	voiceReject(t, h, "rec-start", "InvalidAction")
	if !voiceView(t, h, "rec-check").CanRecord {
		t.Fatal("check did not bring the microphone back")
	}
	if voiceView(t, h, "detach:"+v.Items[0].ID).VoiceNotice != "" {
		t.Error("detach notice")
	}
	h.tr.recorder = voice.New(fakeVoice(t, voiceHold), nil)
	h.mustCall(t, "rec-start")
	if v := voiceView(t, h, "rec-stop"); len(v.Items) != 0 || v.VoiceNotice != "short" {
		t.Fatalf("stopped before the first sample %+v", v)
	}
	h.tr.recorder = voice.New(fakeVoice(t, "head -c 8000 /dev/zero"), nil)
	h.mustCall(t, "rec-start")
	eventuallyVoice(t, func() bool { return h.tr.snapshotView().Recording == nil })
	if v := voiceView(t, h, "poll:0:0"); len(v.Items) != 0 || v.VoiceNotice != "microphone" {
		t.Fatalf("microphone lost in a short clip %+v", v)
	}
	h.mustCall(t, "rec-check")
	h.tr.recorder = voice.New([]string{"/nonexistent"}, nil)
	if v := voiceView(t, h, "rec-start"); v.Recording != nil || v.VoiceNotice != "microphone" || v.CanRecord {
		t.Fatalf("start failed %+v", v)
	}
	h.mustCall(t, "rec-check")
	h.tr.recorder = voice.New(fakeVoice(t, "exit 1"), nil)
	h.mustCall(t, "rec-start")
	eventuallyVoice(t, func() bool { return h.tr.snapshotView().VoiceNotice == "microphone" })
	if v := voiceView(t, h, "rec-stop"); len(v.Items) != 0 || v.VoiceNotice != "microphone" {
		t.Fatal("missing microphone")
	}
	h.tr.pasteCmd = func(context.Context) ([]byte, error) { return nil, io.EOF }
	for _, verb := range []string{"rec-play-stop", "paste", `attach:["bad"]`, `mention:{"Folder":"x","Rel":"a"}`, mustTurnJSON("hi", nil, false)} {
		h.tr.view.VoiceNotice = "microphone"
		if voiceView(t, h, verb).VoiceNotice != "" {
			t.Error("stale notice", verb)
		}
	}
}

func TestVoicePollHeartbeat(t *testing.T) {
	h := voiceReady(t, halfSecond+voiceHold)
	h.tr.recorder.HeartbeatTimeout = 160 * time.Millisecond
	h.tr.panel.appendMessage("user", "text", "hi", "")
	voiceStart(t, h, .5)
	for _, verb := range []string{"poll:1:0", "poll:0:0"} {
		for range 4 {
			time.Sleep(50 * time.Millisecond)
			if voiceView(t, h, verb).Recording == nil {
				t.Fatal("missed heartbeat", verb)
			}
		}
	}
	eventuallyVoice(t, func() bool { return h.tr.snapshotView().Recording == nil })
	if v := voiceView(t, h, "poll:1:0"); len(v.Items) != 1 || v.VoiceNotice != "" {
		t.Fatal("lost UI", v)
	}
}

func TestVoiceReservation(t *testing.T) {
	for _, reason := range []string{"count", "total"} {
		h := voiceReady(t, halfSecond+voiceHold)
		path := mustWriteFile(t, t.TempDir(), "a.txt", []byte("late"))
		if reason == "count" {
			r := mustAttach(t, h, path, path, path, path, path)
			voiceReject(t, h, "rec-start", "InvalidAction")
			h.mustCall(t, "detach:"+r.Items[0].ID)
		} else {
			mustAttach(t, h, path)
			n := maxTurnBytes - 3840044
			h.tr.staged[0].att.Data = make([]byte, n+1)
			voiceReject(t, h, "rec-start", "NoRoom")
			h.tr.staged[0].att.Data = h.tr.staged[0].att.Data[:n]
		}
		// Block the actual file read after handleAttach has passed the state check.
		h.tr.view.VoiceNotice = "short"
		imageDecodeMu.Lock()
		unlock := sync.OnceFunc(imageDecodeMu.Unlock)
		t.Cleanup(unlock)
		result := voiceAsync(h, `attach:["`+fileURL(path)+`"]`)
		eventuallyVoice(t, func() bool { return h.tr.snapshotView().VoiceNotice == "" })
		voiceStart(t, h, .5)
		unlock()
		var rep attachReply
		if json.Unmarshal([]byte(<-result), &rep) != nil || len(rep.Rejected) != 1 || rep.Rejected[0].Reason != reason {
			t.Fatalf("reservation %s: %+v", reason, rep)
		}
		v := voiceView(t, h, "rec-stop")
		if len(v.Items) != len(rep.Items)+1 || v.Items[len(v.Items)-1].Kind != "audio" {
			t.Fatal("lost reserved clip")
		}
	}
}

func TestVoiceLimitRace(t *testing.T) {
	for _, verb := range []string{"rec-stop", "rec-cancel", "logout"} {
		t.Run(verb, func(t *testing.T) {
			// The last sample has arrived and the recorder is waiting for the
			// process to exit. Hold it here so the verb really races the limit.
			marker := filepath.Join(t.TempDir(), "interrupt")
			h := voiceReady(t, "trap 'echo stopping > "+marker+"' INT\nhead -c 3840000 /dev/zero\nwhile :; do :; done")
			h.tr.recorder.KillTimeout = 200 * time.Millisecond
			h.mustCall(t, "rec-start")
			eventuallyVoice(t, func() bool { _, err := os.Stat(marker); return err == nil })
			if !h.tr.recorder.Status().Active {
				t.Fatal("missed race")
			}
			first := voiceAsync(h, verb)
			second := voiceAsync(h, verb)
			for _, ch := range []<-chan string{first, second} {
				var v trialView
				if json.Unmarshal([]byte(<-ch), &v) != nil || v.Recording != nil || h.tr.recorder.Status().Active {
					t.Error("returned before shutdown")
				}
				if verb == "rec-stop" {
					if len(v.Items) != 1 || v.Items[0].Seconds != 120 || v.Items[0].Bytes != 3840044 {
						t.Errorf("limit %+v", v)
					}
				} else if len(v.Items) != 0 || v.VoiceNotice != "" {
					t.Error("cancelled clip retained")
				}
			}
		})
	}
}

func stagedVoice(t *testing.T) *composeHarness {
	t.Helper()
	h := voiceReady(t, halfSecond+voiceHold)
	voiceStart(t, h, .5)
	if len(voiceView(t, h, "rec-stop").Items) != 1 {
		t.Fatal("missing clip")
	}
	return h
}

func TestVoicePlayback(t *testing.T) {
	h := stagedVoice(t)
	id := h.tr.snapshotView().Items[0].ID
	play := "rec-play:" + id
	voiceReject(t, h, play+":other", "InvalidAction")
	h.tr.view.State = "connecting"
	voiceReject(t, h, play, "InvalidAction")
	for _, state := range []string{"choose", "streaming", "interrupted", "ready"} {
		h.tr.view.State = state
		if voiceView(t, h, play).Playing != id || voiceView(t, h, "poll:0:0").Playing != id || !h.tr.recorder.Playing() {
			t.Fatal("play in", state)
		}
	}
	voiceStart(t, h, .5)
	if h.tr.recorder.Playing() {
		t.Error("rec-start left player running")
	}
	voiceReject(t, h, play, "InvalidAction")
	h.mustCall(t, "rec-cancel")
	h.mustCall(t, play)
	h.mustCall(t, "rec-play-stop")
	h.mustCall(t, "rec-play-stop")
	if h.tr.recorder.Playing() {
		t.Error("play-stop")
	}
	h.mustCall(t, play)
	if voiceView(t, h, "detach:"+id).Playing != "" || h.tr.recorder.Playing() {
		t.Error("detach")
	}
	voiceReject(t, h, play, "InvalidAction")
}

func TestVoiceTurn(t *testing.T) {
	h := stagedVoice(t)
	id := h.tr.snapshotView().Items[0].ID
	h.mustCall(t, "share-accept")
	out := captureVoiceOutput(t, func() {
		h.mustCall(t, "rec-play:"+id)
		done := voiceAsync(h, mustTurnJSON("", []string{id}, false))
		msg := readWorkerMsg(t, h.pr)
		if len(msg.Items) != 1 || msg.Items[0].Name != "Ghi âm 1.wav" || msg.Items[0].MIME != "audio/wav" || len(msg.Items[0].Data) != 16044 {
			t.Fatal("worker received wrong clip")
		}
		if !strings.Contains(<-done, "streaming") || h.tr.recorder.Playing() {
			t.Fatal("turn left playback active")
		}
	})
	if out != "ISLAND_TRIAL reserved=1\n" {
		t.Error("unexpected output")
	}
}

func TestVoiceSessionEnd(t *testing.T) {
	for _, mode := range []string{"record", "play"} {
		for _, end := range []string{"stop", "logout", "failed", "cleanup", "limit"} {
			t.Run(mode+"/"+end, func(t *testing.T) {
				h := stagedVoice(t)
				if mode == "record" {
					voiceStart(t, h, .5)
				} else {
					h.mustCall(t, "rec-play:"+h.tr.snapshotView().Items[0].ID)
				}
				switch end {
				case "failed":
					h.tr.failSession("transport")
				case "cleanup":
					h.tr.cleanupStaging()
				case "limit":
					h.tr.mu.Lock()
					h.tr.view.State, h.tr.view.Used = "streaming", trialLimit
					h.tr.mu.Unlock()
					if !h.tr.event(trialEvent{"done", ""}) {
						t.Fatal("limit")
					}
				default:
					h.mustCall(t, end)
				}
				v := h.tr.snapshotView()
				if h.tr.recorder.Playing() || h.tr.recorder.Status().Active || len(v.Items) != 0 || v.Playing != "" || v.Recording != nil || v.CanRecord {
					t.Errorf("session end %+v playing=%v", v, h.tr.recorder.Playing())
				}
			})
		}
	}
}

func TestLockStopsRecording(t *testing.T) {
	h := voiceReady(t, halfSecond+voiceHold)
	voiceStart(t, h, .5)
	h.tr.handleScreenLock(false)
	if !h.tr.recorder.Status().Active {
		t.Fatal("unlock stopped recording")
	}
	h.tr.handleScreenLock(true)
	v := h.tr.snapshotView()
	if len(v.Items) != 1 || v.Recording != nil {
		t.Fatal("lock did not keep clip")
	}
	h.mustCall(t, "rec-play:"+v.Items[0].ID)
	h.tr.handleScreenLock(true)
	if h.tr.recorder.Playing() || h.tr.snapshotView().Playing != "" {
		t.Fatal("lock left player running")
	}
}

func TestVoiceCancelDuringStop(t *testing.T) {
	marker := filepath.Join(t.TempDir(), "interrupt")
	h := voiceReady(t, "trap 'echo stopping > "+marker+"' INT\n"+halfSecond+"\nwhile :; do :; done")
	h.tr.recorder.KillTimeout = 200 * time.Millisecond
	voiceStart(t, h, .5)
	stop := voiceAsync(h, "rec-stop")
	eventuallyVoice(t, func() bool { _, err := os.Stat(marker); return err == nil })
	if v := voiceView(t, h, "poll:0:0"); v.Recording == nil || !h.tr.recorder.Status().Active {
		t.Fatal("poll blocked until shutdown")
	}
	cancel := voiceView(t, h, "rec-cancel")
	var stopped trialView
	if json.Unmarshal([]byte(<-stop), &stopped) != nil || len(stopped.Items) != 0 || len(cancel.Items) != 0 || cancel.Recording != nil {
		t.Fatal("cancel lost during shutdown")
	}
}

func TestVoicePlaybackReplacement(t *testing.T) {
	h := stagedVoice(t)
	first := h.tr.snapshotView().Items[0].ID
	voiceStart(t, h, .5)
	second := voiceView(t, h, "rec-stop").Items[1].ID
	log := filepath.Join(t.TempDir(), "plays")
	h.tr.recorder = voice.New(nil, fakeVoice(t, "echo x >> "+log+"; cat >/dev/null"+voiceHold))
	for n, id := range []string{first, second} {
		if voiceView(t, h, "rec-play:"+id).Playing != id {
			t.Fatal("wrong playing item")
		}
		eventuallyVoice(t, func() bool { b, _ := os.ReadFile(log); return len(b) == 2*(n+1) })
	}
	if voiceView(t, h, "detach:"+first).Playing != second {
		t.Fatal("unrelated detach stopped player")
	}
	h.mustCall(t, "rec-play-stop")
	h.tr.recorder = voice.New(nil, fakeVoice(t, "exec cat >/dev/null"))
	h.mustCall(t, "rec-play:"+second)
	eventuallyVoice(t, func() bool { return !h.tr.recorder.Playing() })
	if voiceView(t, h, "poll:0:0").Playing != "" {
		t.Error("natural end still visible")
	}
}

func TestVoiceEndedAtPoll(t *testing.T) {
	release := filepath.Join(t.TempDir(), "release")
	h := voiceReady(t, "until [ -e "+release+" ]; do /bin/sleep 0.01; done\nexec head -c 3840000 /dev/zero")
	h.mustCall(t, "rec-start")
	done := h.tr.recorder.Done()
	if done == nil {
		t.Fatal("recording ended early")
	}
	// Park the poll on the broker lock before the process may finish, so it
	// runs before the collector. It must not see a zeroed meter.
	h.tr.mu.Lock()
	poll := voiceAsync(h, "poll:0:0")
	time.Sleep(50 * time.Millisecond)
	if err := os.WriteFile(release, nil, 0600); err != nil {
		t.Fatal(err)
	}
	<-done
	h.tr.mu.Unlock()
	var v trialView
	if err := json.Unmarshal([]byte(<-poll), &v); err != nil {
		t.Fatal(err)
	}
	if v.Recording != nil || len(v.Items) != 1 || v.Items[0].Seconds != 120 {
		t.Fatal("unfinished poll", v)
	}
}

func TestVoiceStaleGeneration(t *testing.T) {
	h := voiceReady(t, halfSecond+voiceHold)
	voiceStart(t, h, .5)
	h.tr.mu.Lock()
	h.tr.gen++
	h.tr.view.Recording = nil
	h.tr.mu.Unlock()
	if v := voiceView(t, h, "rec-stop"); len(v.Items) != 0 || v.VoiceNotice != "" {
		t.Error("stale clip")
	}
}

// The microphone may be gone, or another one the default, since the last check.
func TestVoiceStartLooksForTheMicrophone(t *testing.T) {
	h := voiceReady(t, voiceHold)
	file := filepath.Join(t.TempDir(), "args")
	h.tr.recorder = voice.New(fakeVoice(t, "echo \"$@\" > "+file+voiceHold), nil)
	h.tr.microphoneCmd = func(context.Context, []string) string { return "" }
	if v := voiceView(t, h, "rec-start"); v.Recording != nil || v.VoiceNotice != "microphone" || v.CanRecord {
		t.Fatalf("recorded without a microphone %+v", v)
	}
	if _, err := os.Stat(file); !os.IsNotExist(err) {
		t.Fatal("started a recorder")
	}
	h.tr.microphoneCmd = func(context.Context, []string) string { return "usb" }
	h.mustCall(t, "rec-check")
	h.mustCall(t, "rec-start")
	eventuallyVoice(t, func() bool { raw, _ := os.ReadFile(file); return string(raw) == "--target usb\n" })
	h.mustCall(t, "rec-cancel")
}

// Esc can cross the end of a recording: the panel still shows Huỷ.
func TestVoiceCancelAfterItEnded(t *testing.T) {
	h := voiceReady(t, voiceHold)
	finish := func() {
		h.tr.recorder = voice.New(fakeVoice(t, halfSecond), nil) // ends by itself
		h.mustCall(t, "rec-start")
		eventuallyVoice(t, func() bool { return len(h.tr.snapshotView().Items) == 1 })
	}
	finish()
	if v := voiceView(t, h, "rec-cancel"); len(v.Items) != 0 {
		t.Fatal("cancelled clip stays attached")
	}
	h.mustCall(t, "rec-check")
	finish()
	h.mustCall(t, "poll:0:0") // now the panel shows the card
	if v := voiceView(t, h, "rec-cancel"); len(v.Items) != 1 {
		t.Fatal("removed a clip the user has seen")
	}
}

func TestNoRecordingBehindTheLockScreen(t *testing.T) {
	h := voiceReady(t, halfSecond+voiceHold)
	h.tr.handleScreenLock(true)
	voiceReject(t, h, "rec-start", "InvalidAction")
	if h.tr.recorder.Status().Active {
		t.Fatal("microphone opened")
	}
	h.tr.handleScreenLock(false)
	voiceStart(t, h, .5)
}
