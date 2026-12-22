package main

import (
	"bytes"
	"context"
	"fmt"
	"image"
	"image/png"
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
)

func writeFakeSamples(t *testing.T) string {
	t.Helper()
	dir := t.TempDir()
	files := map[string][]byte{
		"sample.png": {0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n'},
		"sample.pdf": []byte("%PDF-1.4\n%%EOF\n"),
		"sample.wav": []byte("RIFF\x24\x00\x00\x00WAVEfmt "),
	}
	for name, data := range files {
		if err := os.WriteFile(filepath.Join(dir, name), data, 0600); err != nil {
			t.Fatal(err)
		}
	}
	return dir
}

type fakeMediaPrompter struct {
	turns   []acp.Turn
	replies []string
	errs    []error
}

func (f *fakeMediaPrompter) Prompt(_ context.Context, t acp.Turn) error {
	idx := len(f.turns)
	f.turns = append(f.turns, t)
	if idx < len(f.replies) && f.replies[idx] != "" && t.Delta != nil {
		if err := t.Delta(f.replies[idx]); err != nil {
			return err
		}
	}
	if idx < len(f.errs) {
		return f.errs[idx]
	}
	return nil
}

func TestMediaProbe(t *testing.T) {
	t.Run("all pass without leaking replies", func(t *testing.T) {
		dir := writeFakeSamples(t)
		var out bytes.Buffer
		fake := &fakeMediaPrompter{
			replies: []string{"secret-reply CAM 47", "secret-reply lemon thirty six", "secret-reply LAM 82"},
		}
		err := runMediaPrompts(t.Context(), fake, &out, dir, mediaLimit, func() bool { return true })
		if err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		if len(fake.turns) != 3 {
			t.Fatalf("sent %d turns, want 3", len(fake.turns))
		}
		wantKinds := []struct{ kind, mime string }{
			{"image", "image/png"},
			{"audio", "audio/wav"},
			{"pdf", "application/pdf"},
		}
		for i, want := range wantKinds {
			turn := fake.turns[i]
			if !turn.Share || len(turn.Attachments) != 1 || turn.Attachments[0].Kind != want.kind || turn.Attachments[0].MIME != want.mime {
				t.Fatalf("turn %d mismatch: %+v", i, turn)
			}
		}
		got := out.String()
		want := "ISLAND_MEDIA image=pass\nISLAND_MEDIA audio=pass\nISLAND_MEDIA pdf=pass\n"
		if got != want || strings.Contains(got, "secret-reply") || strings.Contains(got, dir) {
			t.Fatalf("got output %q, want %q", got, want)
		}
	})

	t.Run("numeric markers", func(t *testing.T) {
		dir := writeFakeSamples(t)
		var out bytes.Buffer
		fake := &fakeMediaPrompter{
			replies: []string{"CAM 47", "it said 36", "82"},
		}
		if err := runMediaPrompts(t.Context(), fake, &out, dir, mediaLimit, func() bool { return true }); err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		if !strings.Contains(out.String(), "ISLAND_MEDIA audio=pass\nISLAND_MEDIA pdf=pass\n") {
			t.Fatalf("got %q", out.String())
		}
	})

	// Real turns are few. The first miss must be explained before the next.
	t.Run("a miss stops the run", func(t *testing.T) {
		dir := writeFakeSamples(t)
		var out bytes.Buffer
		fake := &fakeMediaPrompter{replies: []string{"147", "82", "36"}}
		if err := runMediaPrompts(t.Context(), fake, &out, dir, mediaLimit, func() bool { return true }); err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		if out.String() != "ISLAND_MEDIA image=miss\n" || len(fake.turns) != 1 {
			t.Fatalf("turns=%d output=%q", len(fake.turns), out.String())
		}
	})

	t.Run("consent refused sends zero prompts", func(t *testing.T) {
		dir := writeFakeSamples(t)
		for _, ask := range []func() bool{nil, func() bool { return false }} {
			var out bytes.Buffer
			fake := &fakeMediaPrompter{}
			if err := runMediaPrompts(t.Context(), fake, &out, dir, mediaLimit, ask); err != nil {
				t.Fatalf("unexpected error: %v", err)
			}
			if len(fake.turns) != 0 || out.Len() != 0 {
				t.Fatalf("refused consent sent %d turns, output %q", len(fake.turns), out.String())
			}
		}
	})

	t.Run("quota on sample 1 stops before sample 2", func(t *testing.T) {
		dir := writeFakeSamples(t)
		var out bytes.Buffer
		fake := &fakeMediaPrompter{
			replies: []string{"secret-quota"},
			errs:    []error{acp.ErrQuota},
		}
		if err := runMediaPrompts(t.Context(), fake, &out, dir, mediaLimit, func() bool { return true }); err != acp.ErrQuota {
			t.Fatalf("got err %v, want ErrQuota", err)
		}
		if len(fake.turns) != 1 || out.String() != "ISLAND_MEDIA image=quota\n" {
			t.Fatalf("turns=%d output=%q", len(fake.turns), out.String())
		}
	})

	t.Run("protocol error on sample 2 stops before sample 3", func(t *testing.T) {
		dir := writeFakeSamples(t)
		var out bytes.Buffer
		fake := &fakeMediaPrompter{
			replies: []string{"CAM 47", "bad"},
			errs:    []error{nil, acp.ErrProtocol},
		}
		if err := runMediaPrompts(t.Context(), fake, &out, dir, mediaLimit, func() bool { return true }); err != acp.ErrProtocol {
			t.Fatalf("got err %v, want ErrProtocol", err)
		}
		want := "ISLAND_MEDIA image=pass\nISLAND_MEDIA audio=protocol\n"
		if len(fake.turns) != 2 || out.String() != want {
			t.Fatalf("turns=%d output=%q, want %q", len(fake.turns), out.String(), want)
		}
	})

	t.Run("missing sample sends zero prompts", func(t *testing.T) {
		dir := writeFakeSamples(t)
		if err := os.Remove(filepath.Join(dir, "sample.pdf")); err != nil {
			t.Fatal(err)
		}
		var out bytes.Buffer
		fake := &fakeMediaPrompter{}
		if err := runMediaPrompts(t.Context(), fake, &out, dir, mediaLimit, func() bool { return true }); err == nil {
			t.Fatal("expected error for missing sample")
		}
		if len(fake.turns) != 0 || out.String() != "ISLAND_MEDIA pdf=sample\n" {
			t.Fatalf("turns=%d output=%q", len(fake.turns), out.String())
		}
	})

	t.Run("options list gemini only plus thought_level", func(t *testing.T) {
		const init = `{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1,"agentCapabilities":{"loadSession":true,"promptCapabilities":{"image":true,"audio":true,"embeddedContext":true}},"authMethods":[{"id":"oauth-personal"}]}}` + "\n"
		const sess = `{"jsonrpc":"2.0","id":2,"result":{"sessionId":"m","configOptions":[` +
			`{"id":"model","category":"model","type":"select","currentValue":"gemini-4-hydrogen","options":[{"value":"gemini-4-hydrogen"},{"value":"other-vendor-1"},{"value":"gemini-4-neon"}]},` +
			`{"id":"thought_level","type":"select","currentValue":"medium","options":[{"value":"low"},{"value":"medium"},{"value":"high"}]},` +
			`{"id":"mode","type":"select","currentValue":"ask","options":[{"value":"ask"},{"value":"edit"}]}` +
			`]}}` + "\n"
		var wire bytes.Buffer
		c := acp.New(io.NopCloser(strings.NewReader(init+sess)), nopSink{&wire})
		if err := c.Open(t.Context(), ""); err != nil {
			t.Fatal(err)
		}
		var out bytes.Buffer
		for _, opt := range c.ConfigOptions() {
			if line, ok := formatMediaOptionLine(opt); ok {
				fmt.Fprintln(&out, line)
			}
		}
		want := "ISLAND_MEDIA option=model values=gemini-4-hydrogen,gemini-4-neon\n" +
			"ISLAND_MEDIA option=thought_level values=low,medium,high\n"
		if out.String() != want {
			t.Fatalf("got %q, want %q", out.String(), want)
		}
	})
}

func TestMediaWhitelist(t *testing.T) {
	many32 := make([]string, 32)
	many33 := make([]string, 33)
	for i := range many32 {
		many32[i] = fmt.Sprintf("gemini-%d", i)
		many33[i] = many32[i]
	}
	many33[32] = "gemini-32"

	lines := []string{
		"ISLAND_MEDIA option=model values=gemini-4-hydrogen,gemini-4-neon",
		"ISLAND_MEDIA option=thought_level values=low,medium,high",
		"ISLAND_MEDIA option=model values=" + strings.Join(many32, ","),
		"ISLAND_MEDIA option=model values=" + strings.Join(many33, ","),
		"ISLAND_MEDIA option=model values=gemini-4-hydrogen,claude-x",
		"ISLAND_MEDIA option=other values=low,high",
		"ISLAND_MEDIA image=pass",
		"ISLAND_MEDIA pdf=miss",
		"ISLAND_MEDIA audio=quota",
		"ISLAND_MEDIA audio=rpc-internal",
		"ISLAND_MEDIA audio=secret-reply",
		"ISLAND_MEDIA image=pass\rextra",
		"ISLAND_MEDIA text=pass",
		"ISLAND_ACP phase=login",
		"ISLAND_TRIAL ready",
		`{"Kind":"delta","Value":"secret reply CAM 47"}`,
		"/home/mvt/secret/path",
		strings.Repeat("x", maxMediaLineLen+100),
		"ISLAND_MEDIA audio=pass",
	}
	var out bytes.Buffer
	forwardMediaLines(strings.NewReader(strings.Join(lines, "\n")+"\n"), &out)
	want := strings.Join([]string{
		"ISLAND_MEDIA option=model values=gemini-4-hydrogen,gemini-4-neon",
		"ISLAND_MEDIA option=thought_level values=low,medium,high",
		"ISLAND_MEDIA option=model values=" + strings.Join(many32, ","),
		"ISLAND_MEDIA image=pass",
		"ISLAND_MEDIA pdf=miss",
		"ISLAND_MEDIA audio=quota",
		"ISLAND_MEDIA audio=rpc-internal",
		"ISLAND_MEDIA audio=pass",
	}, "\n") + "\n"
	if out.String() != want {
		t.Fatalf("whitelist mismatch:\ngot:\n%s\nwant:\n%s", out.String(), want)
	}
}

func TestMediaModeCmdline(t *testing.T) {
	for _, tc := range []struct {
		cmdline string
		want    bool
	}{
		{"root=LABEL=ISLAND43 island.media=1 quiet\n", true},
		{"island.media=1", true},
		{"island.media=0", false},
		{"island.media=10", false},
		{"foo=island.media=1", false},
		{"", false},
	} {
		if got := hasMediaArg(tc.cmdline); got != tc.want {
			t.Errorf("hasMediaArg(%q) = %v, want %v", tc.cmdline, got, tc.want)
		}
	}
}

// A run that dies before the first sample must still say why.
func TestMediaSessionLines(t *testing.T) {
	for line, want := range map[string]bool{
		"ISLAND_MEDIA session=opened":    true,
		"ISLAND_MEDIA session=sign-in":   true,
		"ISLAND_MEDIA session=model":     true,
		"ISLAND_MEDIA session=pass":      false,
		"ISLAND_MEDIA session=/home/x":   false,
		"ISLAND_MEDIA image=opened":      false,
		"ISLAND_MEDIA session=quota now": false,
	} {
		if isMediaLine(line) != want {
			t.Errorf("%q: want %t", line, want)
		}
	}
}

// The first signed-in run on 2026-12-22 stopped with session=model and no
// option line. These lines must say what the CLI offered, never its content.
func TestMediaSetupShape(t *testing.T) {
	const init = `{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1,"agentCapabilities":{"promptCapabilities":{"image":true}},"authMethods":[{"id":"oauth-personal"}]}}` + "\n"
	const update = `{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"m","update":{"sessionUpdate":"config_option_update","configOptions":[]}}}` + "\n"
	for _, tc := range []struct{ name, before, result, want string }{
		{"no config options at all", "", `"sessionId":"m"`,
			"ISLAND_MEDIA setup options=none models=none gemini=0 updates=0\n"},
		{"empty list and an update", update, `"sessionId":"m","configOptions":[]`,
			"ISLAND_MEDIA setup options=0 models=none gemini=0 updates=1\n"},
		{"models field", "", `"sessionId":"m","models":{"currentModelId":"gemini-4-hydrogen","availableModels":[{"modelId":"gemini-4-hydrogen","name":"private"},{"modelId":"other-1"}]}`,
			"ISLAND_MEDIA setup options=none models=2 gemini=1 updates=0\n"},
		{"models field of another type", "", `"sessionId":"m","models":["x"]`,
			"ISLAND_MEDIA setup options=none models=other gemini=0 updates=0\n"},
		{"unknown and grouped options", "", `"sessionId":"m","configOptions":[` +
			`{"id":"/home/x","category":"secret@example.com","type":"radio","options":[{"value":"a"}]},` +
			`{"id":"m","category":"model","type":"select","options":[{"group":"g","name":"n","options":[{"value":"gemini-4-neon"},{"value":"b"}]}]}]`,
			"ISLAND_MEDIA setup options=2 models=none gemini=0 updates=0\n" +
				"ISLAND_MEDIA setup option=other/other/1/0\n" +
				"ISLAND_MEDIA setup option=model/select/2/1\n"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			var wire, out bytes.Buffer
			c := acp.New(io.NopCloser(strings.NewReader(init+tc.before+`{"jsonrpc":"2.0","id":2,"result":{`+tc.result+`}}`+"\n")), nopSink{&wire})
			if err := c.Open(t.Context(), ""); err != nil {
				t.Fatal(err)
			}
			writeMediaSetup(&out, c.SetupShape())
			if out.String() != tc.want {
				t.Fatalf("got %q, want %q", out.String(), tc.want)
			}
		})
	}
	for _, line := range []string{
		"ISLAND_MEDIA setup options=a@b.c models=none gemini=0 updates=0",
		"ISLAND_MEDIA setup option=model/select/1/1/x",
		"ISLAND_MEDIA setup option=mail/select/1/1",
		"ISLAND_MEDIA setup ",
	} {
		if isMediaLine(line) {
			t.Errorf("accepted %q", line)
		}
	}
}

// Setup sends no turn, so it may be repeated. A run that sent one may not.
func TestMediaSetupRetry(t *testing.T) {
	type step struct {
		sent bool
		err  error
	}
	for _, tc := range []struct {
		name  string
		steps []step
		calls int
		want  error
	}{
		{"works at once", []step{{true, nil}}, 1, nil},
		{"works on the second try", []step{{false, acp.ErrChooseModel}, {true, nil}}, 2, nil},
		{"gives up after three", []step{{false, acp.ErrChooseModel}, {false, acp.ErrChooseModel}, {false, acp.ErrChooseModel}, {true, nil}}, 3, acp.ErrChooseModel},
		{"never after a turn", []step{{true, acp.ErrChooseModel}, {true, nil}}, 1, acp.ErrChooseModel},
		{"never on quota", []step{{false, acp.ErrQuota}, {true, nil}}, 1, acp.ErrQuota},
		{"never on a refused sign-in", []step{{false, acp.ErrSignIn}, {true, nil}}, 1, acp.ErrSignIn},
	} {
		t.Run(tc.name, func(t *testing.T) {
			calls := 0
			err := retryMediaSetup(t.Context(), 0, func(sent *bool) error {
				s := tc.steps[calls]
				calls++
				*sent = s.sent
				return s.err
			})
			if err != tc.want || calls != tc.calls {
				t.Fatalf("err=%v calls=%d, want %v and %d", err, calls, tc.want, tc.calls)
			}
		})
	}
	ctx, stop := context.WithCancel(t.Context())
	calls := 0
	err := retryMediaSetup(ctx, time.Hour, func(*bool) error { calls++; stop(); return acp.ErrChooseModel })
	if calls != 1 || err == nil {
		t.Fatalf("cancelled wait: calls=%d err=%v", calls, err)
	}
}

// The run on 2026-12-22 answered three turns and matched none. Over the real
// wire format, each turn must say why without recording the reply.
func TestMediaTurnReport(t *testing.T) {
	const open = `{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1,"agentCapabilities":{"promptCapabilities":{"image":true,"audio":true,"embeddedContext":true}}}}` + "\n" +
		`{"jsonrpc":"2.0","id":2,"result":{"sessionId":"m","configOptions":[{"id":"model","category":"model","type":"select","currentValue":"gemini-4-hydrogen","options":[{"value":"gemini-helium"},{"value":"gemini-4-hydrogen"}]},` +
		`{"id":"thought_level","category":"thought_level","type":"select","currentValue":"medium","options":[{"value":"medium"}]}]}}` + "\n"
	const done = `{"jsonrpc":"2.0","id":3,"result":{"stopReason":"end_turn"}}` + "\n"
	event := func(update string) string {
		return `{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"m","update":{` + update + `}}}` + "\n"
	}
	say := func(text string) string {
		return event(`"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"` + text + `"}`)
	}
	const ask = `{"jsonrpc":"2.0","id":"p","method":"session/request_permission","params":{"sessionId":"m","toolCall":{"toolCallId":"t","title":"Read /home/secret"},"options":[{"kind":"allow_once","optionId":"y"},{"kind":"reject_once","optionId":"n"}]}}` + "\n"
	for _, tc := range []struct{ name, wire, want string }{
		{"split marker", say("CAM 4") + say("7"),
			"ISLAND_MEDIA turn=image text=6 tools=0 tool=none asked=0 saved=0 same=0 said=number\nISLAND_MEDIA reply=image CAM 47\nISLAND_MEDIA image=pass\n"},
		{"nothing", "",
			"ISLAND_MEDIA turn=image text=0 tools=0 tool=none asked=0 saved=0 same=0 said=empty\nISLAND_MEDIA reply=image -\nISLAND_MEDIA image=miss\n"},
		{"tried to read a file", event(`"sessionUpdate":"tool_call","toolCallId":"t","kind":"read","title":"/home/secret"`) + ask +
			event(`"sessionUpdate":"tool_call_update","toolCallId":"t","kind":"read","content":[{"type":"content"}]`) + say("I can't see an image."),
			"ISLAND_MEDIA turn=image text=21 tools=1 tool=read asked=1 saved=0 same=0 said=unseen\nISLAND_MEDIA reply=image I can't see an image.\nISLAND_MEDIA image=miss\n"},
		{"unknown tool", event(`"sessionUpdate":"tool_call","toolCallId":"t","kind":"/home/secret"`) + say("hello"),
			"ISLAND_MEDIA turn=image text=5 tools=1 tool=other asked=0 saved=0 same=0 said=text\nISLAND_MEDIA reply=image hello\nISLAND_MEDIA image=miss\n"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			dir := t.TempDir()
			for name, data := range map[string][]byte{"sample.png": tinyPNG(t), "sample.pdf": []byte("%PDF-1.4"), "sample.wav": []byte("RIFF")} {
				if err := os.WriteFile(filepath.Join(dir, name), data, 0600); err != nil {
					t.Fatal(err)
				}
			}
			var sent, out bytes.Buffer
			c := acp.New(io.NopCloser(strings.NewReader(open+tc.wire+done)), nopSink{&sent})
			if err := c.Open(t.Context(), ""); err != nil {
				t.Fatal(err)
			}
			if _, err := c.Select(t.Context(), ""); err != nil {
				t.Fatal(err)
			}
			_ = runMediaPrompts(t.Context(), c, &out, dir, mediaLimit, func() bool { return true })
			first, _, _ := strings.Cut(out.String(), "ISLAND_MEDIA turn=audio")
			first, _, _ = strings.Cut(first, "ISLAND_MEDIA audio=")
			if first != tc.want {
				t.Fatalf("got %q, want %q", first, tc.want)
			}
		})
	}
	for _, line := range []string{
		"ISLAND_MEDIA turn=image text=5 tools=1 tool=/home/x asked=0 saved=0 same=0 said=text",
		"ISLAND_MEDIA turn=image text=5 tools=1 tool=read asked=0 saved=0 same=0 said=CAM 47",
		"ISLAND_MEDIA turn=image text=5",
	} {
		if isMediaLine(line) {
			t.Errorf("accepted %q", line)
		}
	}
}

func tinyPNG(t *testing.T) []byte {
	t.Helper()
	var b bytes.Buffer
	if err := png.Encode(&b, image.NewGray(image.Rect(0, 0, 2, 2))); err != nil {
		t.Fatal(err)
	}
	return b.Bytes()
}

// The CLI sends an account refusal as an ordinary answer that ends normally.
// On 2026-12-22 it was counted as a missed image. It must read as a refusal
// and stop the run, even if the text happens to contain a marker.
func TestMediaLicenseRefusal(t *testing.T) {
	const refusal = "\u26a0 You do not have a valid license of this product. Please contact your administrator to request a license. (#47)"
	dir := writeFakeSamples(t)
	var out bytes.Buffer
	fake := &fakeMediaPrompter{replies: []string{refusal, "82", "36"}}
	err := runMediaPrompts(t.Context(), fake, &out, dir, mediaLimit, func() bool { return true })
	if err != acp.ErrEntitlement || len(fake.turns) != 1 || out.String() != "ISLAND_MEDIA image=access\n" {
		t.Fatalf("err=%v turns=%d output=%q", err, len(fake.turns), out.String())
	}
	out.Reset()
	writeMediaTurn(&out, "image", refusal, acp.TurnReport{Tool: "none"}, 0, 0)
	if !strings.HasSuffix(out.String(), " said=license\n") {
		t.Fatalf("got %q", out.String())
	}
}

// Counts by extension or size only. No file is opened.
func TestMediaSavedCount(t *testing.T) {
	dir := t.TempDir()
	for name, size := range map[string]int{"a/x.png": 3, "b/media_1": 77, "settings.json": 5, "token": 9} {
		path := filepath.Join(dir, name)
		if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, make([]byte, size), 0000); err != nil {
			t.Fatal(err)
		}
	}
	if saved, same := savedMedia(dir, "sample.png", 77); saved != 2 || same != 1 {
		t.Fatalf("got %d and %d, want 2 and 1", saved, same)
	}
	if saved, same := savedMedia(filepath.Join(dir, "none"), "sample.png", 77); saved != 0 || same != 0 {
		t.Fatalf("missing directory: got %d and %d", saved, same)
	}
}

// Only answers about our own samples are recorded, as plain words. Paths,
// addresses, links and control characters cannot get through.
func TestMediaReplyIsFiltered(t *testing.T) {
	for in, want := range map[string]string{
		"":                             "-",
		"The image shows \"CAM 47\".":  "The image shows 'CAM 47'.",
		"a@b.com /home/x\n\x1b[31mred": "a_b.com _home_x __31mred",
		"Ảnh có chữ":                   "_nh c_ ch_",
		strings.Repeat("a", 500):       strings.Repeat("a", 240),
	} {
		var out bytes.Buffer
		writeMediaReply(&out, "image", in)
		if out.String() != "ISLAND_MEDIA reply=image "+want+"\n" {
			t.Errorf("%q gave %q", in, out.String())
		}
	}
	for _, line := range []string{"ISLAND_MEDIA reply=image /home/x", "ISLAND_MEDIA reply=image a@b.com", "ISLAND_MEDIA reply=text hi", "ISLAND_MEDIA reply=image ", "ISLAND_MEDIA reply=image " + strings.Repeat("a", 241)} {
		if isMediaLine(line) {
			t.Errorf("accepted %q", line)
		}
	}
}

// Turns spent in earlier runs lower the limit of this one.
func TestMediaBudget(t *testing.T) {
	for _, tc := range []struct{ limit, turns int }{{0, 0}, {1, 1}, {2, 2}, {3, 3}, {9, 3}, {-1, 0}} {
		var out bytes.Buffer
		fake := &fakeMediaPrompter{replies: []string{"47", "36", "82"}}
		if err := runMediaPrompts(t.Context(), fake, &out, writeFakeSamples(t), tc.limit, func() bool { return true }); err != nil {
			t.Fatal(err)
		}
		if len(fake.turns) != tc.turns {
			t.Errorf("limit %d sent %d turns, want %d", tc.limit, len(fake.turns), tc.turns)
		}
	}
}

// /usage reads the account quota without a model turn. It runs first, so an
// account without a plan is found before a real turn is spent.
func TestMediaUsage(t *testing.T) {
	for _, tc := range []struct {
		reply string
		err   error
		want  string
		fails error
	}{
		{"Gemini 5h limit 100% remaining for me@example.com", nil, "ok", nil},
		{"3 remaining", nil, "ok", nil},
		{"You do not have a valid license of this product.", nil, "license", acp.ErrEntitlement},
		{"Please verify your account at https://example.com", nil, "other", nil},
		{" ", nil, "empty", nil},
		{"", acp.ErrQuota, "quota", acp.ErrQuota},
		{"", acp.ErrEntitlement, "access", acp.ErrEntitlement},
		// Any other failure ends this CLI process. A new one skips the check.
		{"", acp.ErrProtocol, "protocol", acp.ErrChooseModel},
	} {
		var out bytes.Buffer
		fake := &fakeMediaPrompter{replies: []string{tc.reply}, errs: []error{tc.err}}
		if err := checkMediaUsage(t.Context(), fake, &out); err != tc.fails {
			t.Errorf("%q %v: got error %v, want %v", tc.reply, tc.err, err, tc.fails)
		}
		if out.String() != "ISLAND_MEDIA usage="+tc.want+"\n" {
			t.Errorf("%q %v: got %q", tc.reply, tc.err, out.String())
		}
		if len(fake.turns) != 1 || fake.turns[0].Text != "/usage" || len(fake.turns[0].Attachments) != 0 {
			t.Errorf("sent %+v", fake.turns)
		}
	}
	if isMediaLine("ISLAND_MEDIA usage=100") || isMediaLine("ISLAND_MEDIA image=license") {
		t.Error("accepted a value outside the fixed words")
	}
}
