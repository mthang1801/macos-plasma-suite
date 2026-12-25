package tests

import (
	"bufio"
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"image"
	"image/jpeg"
	"image/png"
	"io"
	"os"
	"os/exec"
	"reflect"
	"strings"
	"sync/atomic"
	"testing"
	"time"
	"unicode/utf8"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
)

// Each '>' line is one expected client frame. '<' frames are unsolicited
// notifications, permission requests or replies from the simulated agent.
func TestMain(m *testing.M) {
	if os.Getenv("ISLAND_TRANSCRIPT") == "3" {
		os.Exit(replay(os.NewFile(3, "fixture"), os.Stdin, os.Stdout))
	}
	if os.Getenv("HOME") != "/home/test" || os.Getenv("XDG_RUNTIME_DIR") != "/run/test" || !strings.HasPrefix(os.Getenv("DBUS_SESSION_BUS_ADDRESS"), "unix:") {
		fmt.Fprintln(os.Stderr, "use ./test-offline.sh inside island-ai")
		os.Exit(2)
	}
	os.Exit(m.Run())
}

func replay(script, in io.Reader, out io.Writer) int {
	lines := bufio.NewScanner(script)
	lines.Buffer(make([]byte, 4096), 16<<20)
	wire := bufio.NewScanner(in)
	wire.Buffer(make([]byte, 4096), 16<<20)
	n := 0
	for lines.Scan() {
		line := lines.Text()
		if line == "" {
			continue
		}
		n++
		switch line[0] {
		case '>':
			var want, got any
			if !wire.Scan() || json.Unmarshal([]byte(line[1:]), &want) != nil || json.Unmarshal(wire.Bytes(), &got) != nil || !reflect.DeepEqual(got, want) {
				return n
			}
		case '<':
			if _, err := fmt.Fprintln(out, line[1:]); err != nil {
				return n
			}
		default:
			return n
		}
	}
	if lines.Err() != nil || wire.Scan() || wire.Err() != nil {
		return 100
	}
	return 0
}

func worker(t *testing.T, script string) *acp.Client {
	t.Helper()
	f, err := os.CreateTemp(t.TempDir(), "fixture")
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	if _, err := f.WriteString(script); err != nil {
		t.Fatal(err)
	}
	if _, err := f.Seek(0, 0); err != nil {
		t.Fatal(err)
	}
	cmd := exec.Command(os.Args[0])
	cmd.Env = []string{"ISLAND_TRANSCRIPT=3", "GORACE=atexit_sleep_ms=0"}
	cmd.ExtraFiles = []*os.File{f}
	in, err := cmd.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	out, err := cmd.StdinPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	timer := time.AfterFunc(5*time.Second, func() { _ = cmd.Process.Kill() })
	t.Cleanup(func() {
		defer timer.Stop()
		_ = out.Close()
		if err := cmd.Wait(); err != nil {
			t.Errorf("transcript mismatch (exit code is frame number): %v", err)
		}
	})
	return acp.New(in, out)
}

const initRequest = `>{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1,"clientCapabilities":{}}}
`
const initOK = initRequest + `<{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1,"agentCapabilities":{"loadSession":true,"promptCapabilities":{"image":true}},"authMethods":[{"id":"oauth-personal","name":"Google"}]}}
`
const newChat = `>{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/workspace","mcpServers":[]}}
`

func TestExplicitLogin(t *testing.T) {
	c := worker(t, initOK+newChat+`<{"jsonrpc":"2.0","id":2,"error":{"code":-32000,"message":"Login required"}}
>{"jsonrpc":"2.0","id":3,"method":"authenticate","params":{"methodId":"oauth-personal"}}
<{"jsonrpc":"2.0","id":3,"result":{}}
>{"jsonrpc":"2.0","id":4,"method":"session/new","params":{"cwd":"/workspace","mcpServers":[]}}
<{"jsonrpc":"2.0","id":4,"result":{"sessionId":"clean","configOptions":[`+models+`]}}
`)
	if err := c.Open(t.Context(), ""); err != acp.ErrSignIn {
		t.Fatalf("open: %v", err)
	}
	if err := c.SignIn(t.Context()); err != nil {
		t.Fatal(err)
	}
	if _, err := c.Select(t.Context(), "gemini-4-neon-high"); err != nil {
		t.Fatal(err)
	}
}

func TestProviderStopsWithoutRetry(t *testing.T) {
	for _, tc := range []struct {
		code   int
		reason string
		want   error
	}{
		{401, "", acp.ErrSignIn}, {403, "", acp.ErrDenied}, {429, "", acp.ErrQuota},
		{403, "TOS_VIOLATION", acp.ErrSuspended}, {403, "NOT_ENTITLED", acp.ErrEntitlement},
		{-32002, "", acp.ErrSessionGone},
	} {
		t.Run(fmt.Sprint(tc.code, tc.reason), func(t *testing.T) {
			c := worker(t, initOK+newChat+fmt.Sprintf(`<{"jsonrpc":"2.0","id":2,"error":{"code":%d,"message":"private-marker","data":{"reason":%q}}}
`, tc.code, tc.reason))
			if err := c.Open(t.Context(), ""); err != tc.want {
				t.Errorf("got %v, want %v", err, tc.want)
			}
		})
	}
}

const models = `{"id":"model-picker","type":"select","category":"model","currentValue":"gemini-4-neon-high","options":[{"value":"gemini-4-neon-high"},{"value":"gemini-4-hydrogen-medium"}]}`
const ready = initOK + newChat + `<{"jsonrpc":"2.0","id":2,"result":{"sessionId":"chat","configOptions":[` + models + `]}}
`
const selected = ready + `>{"jsonrpc":"2.0","id":3,"method":"session/set_config_option","params":{"sessionId":"chat","configId":"model-picker","value":"gemini-4-hydrogen-medium"}}
<{"jsonrpc":"2.0","id":3,"result":{"configOptions":[{"id":"model-picker","type":"select","category":"model","currentValue":"gemini-4-hydrogen-medium","options":[{"value":"gemini-4-neon-high"},{"value":"gemini-4-hydrogen-medium"}]}]}}
`

func TestModelRequiresConfirmation(t *testing.T) {
	c := worker(t, selected+`>{"jsonrpc":"2.0","id":4,"method":"session/set_config_option","params":{"sessionId":"chat","configId":"model-picker","value":"gemini-4-neon-high"}}
<{"jsonrpc":"2.0","id":4,"result":{"configOptions":[`+models+`]}}
`)
	if err := c.Open(t.Context(), ""); err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct{ choice, want string }{
		{"", "gemini-4-hydrogen-medium"}, {"gemini-4-neon-high", "gemini-4-neon-high"},
	} {
		if got, err := c.Select(t.Context(), tc.choice); err != nil || got != tc.want {
			t.Fatalf("model %q: %v", got, err)
		}
	}
	if _, err := c.Select(t.Context(), "missing"); err != acp.ErrChooseModel {
		t.Fatalf("missing preference: %v", err)
	}
}

func TestDefaultOnlyFallsBackToCLIGeminiMedium(t *testing.T) {
	for _, tc := range []struct{ current, available, want string }{
		{"gemini-4-carbon-medium", "gemini-4-carbon-medium", "gemini-4-carbon-medium"},
		{"gemini-4-neon-high", "gemini-4-neon-high", ""},
		{"other-medium", "gemini-4-carbon-medium", ""},
	} {
		c := worker(t, initOK+newChat+fmt.Sprintf(`<{"jsonrpc":"2.0","id":2,"result":{"sessionId":"chat","configOptions":[{"category":"model","type":"select","id":"m","currentValue":%q,"options":[{"value":%q}]}]}}
`, tc.current, tc.available))
		if err := c.Open(t.Context(), ""); err != nil {
			t.Fatal(err)
		}
		got, err := c.Select(t.Context(), "")
		if got != tc.want || (got == "" && err != acp.ErrChooseModel) || (got != "" && err != nil) {
			t.Errorf("CLI %s: %q, %v", tc.current, got, err)
		}
	}
}

const prompt = `>{"jsonrpc":"2.0","id":4,"method":"session/prompt","params":{"sessionId":"chat","prompt":[{"type":"text","text":"check"}]}}
`
const chunk = `<{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"chat","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Xin "}}}}
`
const end = `<{"jsonrpc":"2.0","id":4,"result":{"stopReason":"end_turn"}}
`

func openChat(t *testing.T, script string) *acp.Client {
	t.Helper()
	c := worker(t, selected+script)
	if err := c.Open(t.Context(), ""); err != nil {
		t.Fatal(err)
	}
	if _, err := c.Select(t.Context(), ""); err != nil {
		t.Fatal(err)
	}
	return c
}

func TestStreamOnlyCurrentSessionText(t *testing.T) {
	c := openChat(t, prompt+chunk+`<{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"old","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"old-marker"}}}}
<{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"chat","update":{"sessionUpdate":"agent_thought_chunk","content":{"type":"text","text":"private-marker"}}}}
<{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"chat","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"chào"}}}}
`+end)
	var chunks []string
	err := c.Prompt(t.Context(), acp.Turn{Text: "check", Delta: func(s string) error { chunks = append(chunks, s); return nil }})
	if err != nil || !reflect.DeepEqual(chunks, []string{"Xin ", "chào"}) {
		t.Fatalf("stream %v %v", chunks, err)
	}
}

func TestCancelStopsStreamWithoutAnotherPrompt(t *testing.T) {
	// A single frame yields two chunks. The mock can finish writing it
	// before cancellation closes the pipe, avoiding a race on a second write.
	twoChunks := strings.Replace(chunk, "Xin ", strings.Repeat("x", 32<<10), 1)
	c := openChat(t, prompt+twoChunks+`>{"jsonrpc":"2.0","method":"session/cancel","params":{"sessionId":"chat"}}
`)
	ctx, stop := context.WithCancel(t.Context())
	defer stop()
	count := 0
	err := c.Prompt(ctx, acp.Turn{Text: "check", Delta: func(string) error { count++; stop(); return nil }})
	if err != context.Canceled || count != 1 {
		t.Fatalf("%d chunks, %v", count, err)
	}
}

func TestOnePromptWithSeveralPermissionRequests(t *testing.T) {
	const review = `<{"jsonrpc":"2.0","id":"review","method":"session/request_permission","params":{"sessionId":"chat","toolCall":{"toolCallId":"step1","title":"Fixture read"},"options":[{"optionId":"always","kind":"allow_always"},{"optionId":"once","kind":"allow_once"},{"optionId":"no","kind":"reject_once"}]}}
`
	const denied = `>{"jsonrpc":"2.0","id":"review","result":{"outcome":{"outcome":"selected","optionId":"no"}}}
`
	const approved = `>{"jsonrpc":"2.0","id":"review","result":{"outcome":{"outcome":"selected","optionId":"once"}}}
`
	for _, allow := range []bool{false, true} {
		decision := denied
		if allow {
			decision = approved
		}
		c := openChat(t, prompt+review+decision+chunk+`<{"jsonrpc":"2.0","id":88,"method":"session/request_permission","params":{"sessionId":"chat","toolCall":{"toolCallId":"step2","title":"Fixture write"},"options":[{"optionId":"always","kind":"allow_always"}]}}
>{"jsonrpc":"2.0","id":88,"result":{"outcome":{"outcome":"cancelled"}}}
`+end)
		n := 0
		err := c.Prompt(t.Context(), acp.Turn{Text: "check", Review: func(ctx context.Context, id, title string) bool {
			n++
			return allow && id == "step1" && title == "Fixture read"
		}})
		if err != nil || n != 1 {
			t.Fatalf("%d reviews: %v", n, err)
		}
	}
}

func TestImageRequiresPermissionAndCapability(t *testing.T) {
	const pixel = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
	png, err := base64.StdEncoding.DecodeString(pixel)
	if err != nil {
		t.Fatal(err)
	}
	c := openChat(t, `>{"jsonrpc":"2.0","id":4,"method":"session/prompt","params":{"sessionId":"chat","prompt":[{"type":"text","text":"check"},{"type":"image","mimeType":"image/png","data":"`+pixel+`"}]}}
`+end)
	req := acp.Turn{Text: "check", Attachments: []acp.Attachment{{Kind: "image", Name: "pixel.png", MIME: "image/png", Data: png}}}
	if err := c.Prompt(t.Context(), req); err != acp.ErrDenied {
		t.Fatalf("unapproved: %v", err)
	}
	req.Share = true
	if err := c.Prompt(t.Context(), req); err != nil {
		t.Fatal(err)
	}
	noImage := worker(t, strings.Replace(selected, `"image":true`, `"image":false`, 1))
	if err := noImage.Open(t.Context(), ""); err != nil {
		t.Fatal(err)
	}
	if _, err := noImage.Select(t.Context(), ""); err != nil {
		t.Fatal(err)
	}
	if err := noImage.Prompt(t.Context(), req); err != acp.ErrDenied {
		t.Fatalf("unsupported: %v", err)
	}
}

func testJPEG(t *testing.T, w, h int) []byte {
	t.Helper()
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, image.NewNRGBA(image.Rect(0, 0, w, h)), nil); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func testPNG(t *testing.T, w, h int) []byte {
	t.Helper()
	var buf bytes.Buffer
	if err := png.Encode(&buf, image.NewNRGBA(image.Rect(0, 0, w, h))); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

const allCaps = `"promptCapabilities":{"image":true,"audio":true,"embeddedContext":true}`

func openAllCaps(t *testing.T, script string) *acp.Client {
	t.Helper()
	c := worker(t, strings.Replace(selected, `"promptCapabilities":{"image":true}`, allCaps, 1)+script)
	if err := c.Open(t.Context(), ""); err != nil {
		t.Fatal(err)
	}
	if _, err := c.Select(t.Context(), ""); err != nil {
		t.Fatal(err)
	}
	return c
}

func TestCapabilitiesReadsAudioAndEmbedded(t *testing.T) {
	c := worker(t, strings.Replace(initOK, `"promptCapabilities":{"image":true}`, allCaps, 1)+newChat+`<{"jsonrpc":"2.0","id":2,"error":{"code":-32000,"message":"login"}}
`)
	if err := c.Open(t.Context(), ""); err != acp.ErrSignIn {
		t.Fatalf("open: %v", err)
	}
	got := c.Capabilities()
	if !got.Image || !got.Audio || !got.Embedded || !got.LoadSession || !got.OAuthPersonal || got.TerminalLogin {
		t.Fatalf("unexpected capabilities: %+v", got)
	}
}

func TestAttachmentsBecomeContentBlocks(t *testing.T) {
	const pixel = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
	pngBytes, err := base64.StdEncoding.DecodeString(pixel)
	if err != nil {
		t.Fatal(err)
	}
	wavBytes := []byte("RIFF\x24\x00\x00\x00WAVEfmt ")
	textBytes := []byte("Xin chào\n")
	pdfBytes := []byte("%PDF-1.4\n%%EOF\n")
	atts := []acp.Attachment{
		{Kind: "image", Name: "anh.png", MIME: "image/png", Data: pngBytes},
		{Kind: "audio", Name: "voice.wav", MIME: "audio/wav", Data: wavBytes},
		{Kind: "text", Name: "ghi chú.md", MIME: "text/plain", Data: textBytes},
		{Kind: "pdf", Name: "a.pdf", MIME: "application/pdf", Data: pdfBytes},
	}
	wavB64 := base64.StdEncoding.EncodeToString(wavBytes)
	pdfB64 := base64.StdEncoding.EncodeToString(pdfBytes)
	wantBlocks := `{"type":"image","mimeType":"image/png","data":"` + pixel + `"},` +
		`{"type":"audio","mimeType":"audio/wav","data":"` + wavB64 + `"},` +
		`{"type":"resource","resource":{"uri":"attachment:///ghi%20ch%C3%BA.md","mimeType":"text/plain","text":"Xin chào\n"}},` +
		`{"type":"resource","resource":{"uri":"attachment:///a.pdf","mimeType":"application/pdf","blob":"` + pdfB64 + `"}}`

	t.Run("with text first", func(t *testing.T) {
		c := openAllCaps(t, `>{"jsonrpc":"2.0","id":4,"method":"session/prompt","params":{"sessionId":"chat","prompt":[{"type":"text","text":"check"},`+wantBlocks+`]}}
`+end)
		if err := c.Prompt(t.Context(), acp.Turn{Text: "check", Attachments: atts, Share: true}); err != nil {
			t.Fatal(err)
		}
	})

	t.Run("without text", func(t *testing.T) {
		c := openAllCaps(t, `>{"jsonrpc":"2.0","id":4,"method":"session/prompt","params":{"sessionId":"chat","prompt":[`+wantBlocks+`]}}
`+end)
		if err := c.Prompt(t.Context(), acp.Turn{Attachments: atts, Share: true}); err != nil {
			t.Fatal(err)
		}
	})

	t.Run("jpeg image", func(t *testing.T) {
		jpg := testJPEG(t, 4, 4)
		jpgB64 := base64.StdEncoding.EncodeToString(jpg)
		c := openAllCaps(t, `>{"jsonrpc":"2.0","id":4,"method":"session/prompt","params":{"sessionId":"chat","prompt":[{"type":"image","mimeType":"image/jpeg","data":"`+jpgB64+`"}]}}
`+end)
		if err := c.Prompt(t.Context(), acp.Turn{
			Attachments: []acp.Attachment{{Kind: "image", Name: "photo.jpg", MIME: "image/jpeg", Data: jpg}},
			Share:       true,
		}); err != nil {
			t.Fatal(err)
		}
	})
}

func TestAttachmentsRequireShareAndCapability(t *testing.T) {
	pngBytes := testPNG(t, 2, 2)
	wavBytes := []byte("RIFF\x24\x00\x00\x00WAVE")
	textBytes := []byte("hello")
	pdfBytes := []byte("%PDF-1.4\n")

	t.Run("share false and mismatch keep session usable", func(t *testing.T) {
		c := openAllCaps(t, prompt+end)
		for _, tc := range []struct {
			name string
			turn acp.Turn
		}{
			{"empty turn", acp.Turn{}},
			{"share false", acp.Turn{Text: "check", Attachments: []acp.Attachment{{Kind: "text", Name: "a.txt", MIME: "text/plain", Data: textBytes}}}},
			{"image wrong mime", acp.Turn{Share: true, Attachments: []acp.Attachment{{Kind: "image", Name: "a.png", MIME: "audio/wav", Data: pngBytes}}}},
			{"audio wrong mime", acp.Turn{Share: true, Attachments: []acp.Attachment{{Kind: "audio", Name: "a.wav", MIME: "image/png", Data: wavBytes}}}},
			{"text wrong mime", acp.Turn{Share: true, Attachments: []acp.Attachment{{Kind: "text", Name: "a.txt", MIME: "application/pdf", Data: textBytes}}}},
			{"pdf wrong mime", acp.Turn{Share: true, Attachments: []acp.Attachment{{Kind: "pdf", Name: "a.pdf", MIME: "text/plain", Data: pdfBytes}}}},
			{"unknown kind", acp.Turn{Share: true, Attachments: []acp.Attachment{{Kind: "video", Name: "a.mp4", MIME: "video/mp4", Data: textBytes}}}},
			{"invalid utf8 text", acp.Turn{Share: true, Attachments: []acp.Attachment{{Kind: "text", Name: "a.txt", MIME: "text/plain", Data: []byte{0xff, 0xfe}}}}},
		} {
			if err := c.Prompt(t.Context(), tc.turn); err != acp.ErrDenied {
				t.Errorf("%s: got %v, want ErrDenied", tc.name, err)
			}
		}
		if err := c.Prompt(t.Context(), acp.Turn{Text: "check"}); err != nil {
			t.Fatalf("session became unusable after refusal: %v", err)
		}
	})

	for _, tc := range []struct {
		name string
		caps string
		att  acp.Attachment
	}{
		{"no image", `"promptCapabilities":{"image":false,"audio":true,"embeddedContext":true}`, acp.Attachment{Kind: "image", Name: "a.png", MIME: "image/png", Data: pngBytes}},
		{"no audio", `"promptCapabilities":{"image":true,"audio":false,"embeddedContext":true}`, acp.Attachment{Kind: "audio", Name: "a.wav", MIME: "audio/wav", Data: wavBytes}},
		{"no embedded text", `"promptCapabilities":{"image":true,"audio":true,"embeddedContext":false}`, acp.Attachment{Kind: "text", Name: "a.txt", MIME: "text/plain", Data: textBytes}},
		{"no embedded pdf", `"promptCapabilities":{"image":true,"audio":true,"embeddedContext":false}`, acp.Attachment{Kind: "pdf", Name: "a.pdf", MIME: "application/pdf", Data: pdfBytes}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			c := worker(t, strings.Replace(selected, `"promptCapabilities":{"image":true}`, tc.caps, 1)+prompt+end)
			if err := c.Open(t.Context(), ""); err != nil {
				t.Fatal(err)
			}
			if _, err := c.Select(t.Context(), ""); err != nil {
				t.Fatal(err)
			}
			if err := c.Prompt(t.Context(), acp.Turn{Text: "check", Attachments: []acp.Attachment{tc.att}, Share: true}); err != acp.ErrDenied {
				t.Fatalf("got %v, want ErrDenied", err)
			}
			if err := c.Prompt(t.Context(), acp.Turn{Text: "check"}); err != nil {
				t.Fatalf("session became unusable after refusal: %v", err)
			}
		})
	}
}

func TestAttachmentLimits(t *testing.T) {
	six := make([]acp.Attachment, 6)
	for i := range six {
		six[i] = acp.Attachment{Kind: "text", Name: fmt.Sprintf("f%d.txt", i), MIME: "text/plain", Data: []byte("ok")}
	}
	tenMiB := make([]byte, 10<<20)
	oversizedImage := make([]byte, (5<<20)+1)
	bigPNG := testPNG(t, 4001, 2000)
	bigJPG := testJPEG(t, 4001, 2000)
	// Open last: the fixture is killed 5 seconds after it starts.
	c := openAllCaps(t, prompt+end)

	for _, tc := range []struct {
		name string
		atts []acp.Attachment
	}{
		{"six items", six},
		{"20 MiB plus 1", []acp.Attachment{
			{Kind: "pdf", Name: "1.pdf", MIME: "application/pdf", Data: tenMiB},
			{Kind: "pdf", Name: "2.pdf", MIME: "application/pdf", Data: tenMiB},
			{Kind: "text", Name: "3.txt", MIME: "text/plain", Data: []byte("x")},
		}},
		{"name with slash", []acp.Attachment{{Kind: "text", Name: "dir/a.txt", MIME: "text/plain", Data: []byte("ok")}}},
		{"name with backslash", []acp.Attachment{{Kind: "text", Name: `dir\a.txt`, MIME: "text/plain", Data: []byte("ok")}}},
		{"empty name", []acp.Attachment{{Kind: "text", Name: "", MIME: "text/plain", Data: []byte("ok")}}},
		{"dotdot name", []acp.Attachment{{Kind: "text", Name: "..", MIME: "text/plain", Data: []byte("ok")}}},
		{"png over 5 MiB", []acp.Attachment{{Kind: "image", Name: "a.png", MIME: "image/png", Data: oversizedImage}}},
		{"jpeg over 5 MiB", []acp.Attachment{{Kind: "image", Name: "a.jpg", MIME: "image/jpeg", Data: oversizedImage}}},
		{"png over 8M pixels", []acp.Attachment{{Kind: "image", Name: "big.png", MIME: "image/png", Data: bigPNG}}},
		{"jpeg over 8M pixels", []acp.Attachment{{Kind: "image", Name: "big.jpg", MIME: "image/jpeg", Data: bigJPG}}},
		{"jpeg corrupt", []acp.Attachment{{Kind: "image", Name: "bad.jpg", MIME: "image/jpeg", Data: testPNG(t, 2, 2)}}},
		{"png corrupt", []acp.Attachment{{Kind: "image", Name: "bad.png", MIME: "image/png", Data: testJPEG(t, 2, 2)}}},
	} {
		if err := c.Prompt(t.Context(), acp.Turn{Text: "check", Attachments: tc.atts, Share: true}); err != acp.ErrDenied {
			t.Errorf("%s: got %v, want ErrDenied", tc.name, err)
		}
	}
	if err := c.Prompt(t.Context(), acp.Turn{Text: "check"}); err != nil {
		t.Fatalf("session became unusable after refusal: %v", err)
	}
}

func TestReconnectLoadsOnlyTheChosenChatWithoutPrompt(t *testing.T) {
	c := worker(t, initOK+`>{"jsonrpc":"2.0","id":2,"method":"session/load","params":{"sessionId":"chat","cwd":"/workspace","mcpServers":[]}}
`+chunk+`<{"jsonrpc":"2.0","id":2,"result":{"configOptions":[`+models+`]}}
`)
	if err := c.Open(t.Context(), "chat"); err != nil {
		t.Fatal(err)
	}
	if choice, err := c.Select(t.Context(), "gemini-4-neon-high"); err != nil || choice != "gemini-4-neon-high" {
		t.Fatalf("restore: %v", err)
	}
	unknown := worker(t, strings.Replace(initOK, `"loadSession":true`, `"loadSession":false`, 1))
	if err := unknown.Open(t.Context(), "chat"); err != acp.ErrSessionGone {
		t.Fatalf("unsupported load: %v", err)
	}
}

func TestSeparateThinkingLevelIsSetBeforeSending(t *testing.T) {
	const separate = `{"category":"model","type":"select","id":"model","currentValue":"gemini-4-hydrogen","options":[{"value":"gemini-4-hydrogen"}]},{"id":"thought_level","type":"select","currentValue":"high","options":[{"value":"high"},{"value":"medium"}]}`
	c := worker(t, strings.Replace(ready, models, separate, 1)+`>{"jsonrpc":"2.0","id":3,"method":"session/set_config_option","params":{"sessionId":"chat","configId":"thought_level","value":"medium"}}
<{"jsonrpc":"2.0","id":3,"result":{"configOptions":[`+strings.Replace(separate, `"currentValue":"high"`, `"currentValue":"medium"`, 1)+`]}}
`+prompt+end)
	if err := c.Open(t.Context(), ""); err != nil {
		t.Fatal(err)
	}
	if got, err := c.Select(t.Context(), ""); got != "gemini-4-hydrogen" || err != nil {
		t.Fatalf("got %q %v", got, err)
	}
	if err := c.Prompt(t.Context(), acp.Turn{Text: "check"}); err != nil {
		t.Fatal(err)
	}
}

func TestLostIdentityLocksOldChat(t *testing.T) {
	c := openChat(t, prompt+`<{"jsonrpc":"2.0","id":4,"error":{"code":-32000,"message":"private"}}
`)
	if err := c.Prompt(t.Context(), acp.Turn{Text: "check"}); err != acp.ErrSignIn {
		t.Fatal(err)
	}
	if _, err := c.Select(t.Context(), "gemini-4-hydrogen-medium"); err == nil {
		t.Fatal("stale model remained usable")
	}
	if err := c.Prompt(t.Context(), acp.Turn{Text: "private"}); err == nil {
		t.Fatal("still connected")
	}
}

func TestBoundedTextDelivery(t *testing.T) {
	text := strings.Repeat("ả", 22000)
	c := openChat(t, prompt+strings.Replace(chunk, "Xin ", text, 1)+end)
	var got strings.Builder
	err := c.Prompt(t.Context(), acp.Turn{Text: "check", Delta: func(s string) error {
		if len(s) > 31<<10 || !utf8.ValidString(s) {
			t.Fatalf("unsafe chunk of %d bytes", len(s))
		}
		got.WriteString(s)
		return nil
	}})
	if err != nil || got.String() != text {
		t.Fatalf("incomplete stream: %v", err)
	}
}

type sink struct{ io.Writer }

func (sink) Close() error { return nil }

func BenchmarkStream256(b *testing.B) {
	script := selected + prompt + strings.Repeat(chunk, 256) + end
	var wire strings.Builder
	for _, line := range strings.Split(script, "\n") {
		if strings.HasPrefix(line, "<") {
			wire.WriteString(line[1:])
			wire.WriteByte('\n')
		}
	}
	b.ReportAllocs()
	b.SetBytes(int64(wire.Len()))
	for b.Loop() {
		c := acp.New(io.NopCloser(strings.NewReader(wire.String())), sink{io.Discard})
		if err := c.Open(b.Context(), ""); err != nil {
			b.Fatal(err)
		}
		if _, err := c.Select(b.Context(), ""); err != nil {
			b.Fatal(err)
		}
		n := 0
		if err := c.Prompt(b.Context(), acp.Turn{Text: "check", Delta: func(string) error { n++; return nil }}); err != nil || n != 256 {
			b.Fatalf("%d events, error %v", n, err)
		}
	}
}

func TestCancelWhileIdleWorkerDoesNotAnswer(t *testing.T) {
	c := openChat(t, prompt+`>{"jsonrpc":"2.0","method":"session/cancel","params":{"sessionId":"chat"}}
`)
	ctx, stop := context.WithTimeout(t.Context(), 150*time.Millisecond)
	defer stop()
	if err := c.Prompt(ctx, acp.Turn{Text: "check"}); err != context.DeadlineExceeded {
		t.Fatalf("hung worker: %v", err)
	}
}

func TestRejectMalformedResponseWithoutLeakingIt(t *testing.T) {
	for _, response := range []string{
		`{"id":2,"jsonrpc":"2.0","error":{"code":403},"result":{"sessionId":"private-marker"}}`,
		`{"id":3,"jsonrpc":"2.0","result":{"sessionId":"private-marker"}}`,
		`{"id":2,"jsonrpc":"2.0","result":null}`,
		`not valid JSON private-marker`,
	} {
		c := worker(t, initOK+newChat+"<"+response+"\n")
		if err := c.Open(t.Context(), ""); err != acp.ErrProtocol {
			t.Errorf("unexpected protocol outcome %v", err)
		}
	}
}

func TestEmptyProfileStopsAfterSessionRequest(t *testing.T) {
	c := worker(t, initOK+newChat+`<{"jsonrpc":"2.0","id":2,"error":{"code":-32000,"message":"private-marker"}}
`)
	if err := c.Open(t.Context(), ""); err != acp.ErrSignIn {
		t.Fatalf("open: %v", err)
	}
	if got := c.Capabilities(); !got.Image || !got.LoadSession || !got.OAuthPersonal || got.TerminalLogin {
		t.Fatal("expected only the advertised capabilities")
	}
}

func TestSessionStartupFailureDoesNotOfferLogin(t *testing.T) {
	// agy 1.6.0 rejected an absolute app-data-dir with an internal error.
	c := worker(t, initOK+newChat+`<{"jsonrpc":"2.0","id":2,"error":{"code":-32603,"message":"private-marker"}}
`)
	if err := c.Open(t.Context(), ""); err != acp.ErrProtocol {
		t.Fatalf("open: %v", err)
	}
	if err := c.SignIn(t.Context()); err != acp.ErrSignIn {
		t.Fatal("unexpected authentication after startup failure")
	}
}

func TestTerminalMethodDoesNotEnableBrowserLogin(t *testing.T) {
	init := strings.Replace(initOK, "oauth-personal", "terminal-login", 1)
	c := worker(t, init+newChat+`<{"jsonrpc":"2.0","id":2,"error":{"code":-32000,"message":"Authentication required"}}
`)
	if err := c.Open(t.Context(), ""); err != acp.ErrSignIn {
		t.Fatalf("open: %v", err)
	}
	if got := c.Capabilities(); got.OAuthPersonal || !got.TerminalLogin {
		t.Fatal("misidentified login method")
	}
	if err := c.SignIn(t.Context()); err != acp.ErrSignIn {
		t.Fatal("unexpected browser login")
	}
}

func TestPromptFailureLabelsArePrivate(t *testing.T) {
	for _, tc := range []struct{ response, stage string }{
		{`{"id":4,"jsonrpc":"2.0","error":{"code":-32603,"message":"private-marker","data":"private-marker"}}`, "rpc-internal"},
		{`{"id":4,"jsonrpc":"2.0","result":{"stopReason":"private-marker"}}`, "stop-reason"},
		{`{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"chat","update":{"sessionUpdate":"agent_message_chunk","content":[{"type":"text","text":"private-marker"}]}}}`, "frame"},
	} {
		c := openChat(t, prompt+"<"+tc.response+"\n")
		err := c.Prompt(t.Context(), acp.Turn{Text: "check", Delta: func(string) error { t.Fatal("unexpected content"); return nil }})
		if err != acp.ErrProtocol || c.FailureStage() != tc.stage {
			t.Errorf("expected fixed stage %s, got %s, %v", tc.stage, c.FailureStage(), err)
		}
	}
}

// A stop reason of the CLI's own ends the turn and leaves the session usable.
func TestPromptStopReasonsKeepTheSession(t *testing.T) {
	for _, tc := range []struct {
		reason string
		want   error
	}{{"max_tokens", acp.ErrLength}, {"max_turn_requests", acp.ErrLength}, {"refusal", acp.ErrRefused}} {
		c := openChat(t, prompt+`<{"id":4,"jsonrpc":"2.0","result":{"stopReason":"`+tc.reason+`"}}
`+strings.Replace(prompt, `"id":4`, `"id":5`, 1)+strings.Replace(end, `"id":4`, `"id":5`, 1))
		turn := acp.Turn{Text: "check", Delta: func(string) error { return nil }}
		if err := c.Prompt(t.Context(), turn); err != tc.want {
			t.Fatalf("%s: %v", tc.reason, err)
		}
		if err := c.Prompt(t.Context(), turn); err != nil || c.SessionID() == "" {
			t.Fatalf("%s: the next prompt: %v", tc.reason, err)
		}
	}
}

type trackReadCloser struct {
	io.ReadCloser
	closed atomic.Bool
}

func (tc *trackReadCloser) Close() error {
	tc.closed.Store(true)
	return tc.ReadCloser.Close()
}

type trackWriteCloser struct {
	io.WriteCloser
	closed atomic.Bool
}

func (tc *trackWriteCloser) Close() error {
	tc.closed.Store(true)
	return tc.WriteCloser.Close()
}

func openPipeAgent(t *testing.T) (*acp.Client, *trackReadCloser, *trackWriteCloser, *bufio.Scanner, *json.Encoder) {
	t.Helper()
	cliR, agyW := io.Pipe()
	agyR, cliW := io.Pipe()
	in := &trackReadCloser{ReadCloser: cliR}
	out := &trackWriteCloser{WriteCloser: cliW}
	t.Cleanup(func() {
		_ = cliR.Close()
		_ = agyW.Close()
		_ = agyR.Close()
		_ = cliW.Close()
	})
	c := acp.New(in, out)
	scan := bufio.NewScanner(agyR)
	scan.Buffer(make([]byte, 4096), 1<<20)
	enc := json.NewEncoder(agyW)

	done := make(chan struct{})
	go func() {
		defer close(done)
		// 1. initialize
		if !scan.Scan() {
			return
		}
		_ = enc.Encode(map[string]any{
			"jsonrpc": "2.0", "id": 1,
			"result": map[string]any{
				"protocolVersion": 1,
				"agentCapabilities": map[string]any{
					"loadSession":        true,
					"promptCapabilities": map[string]any{"image": true, "audio": true, "embeddedContext": true},
				},
				"authMethods": []map[string]any{{"id": "oauth-personal", "name": "Google"}},
			},
		})
		// 2. session/new
		if !scan.Scan() {
			return
		}
		_ = enc.Encode(map[string]any{
			"jsonrpc": "2.0", "id": 2,
			"result": map[string]any{
				"sessionId": "chat",
				"configOptions": []map[string]any{{
					"id": "model-picker", "type": "select", "category": "model",
					"currentValue": "gemini-4-hydrogen-medium",
					"options":      []map[string]any{{"value": "gemini-4-hydrogen-medium"}},
				}},
			},
		})
	}()
	if err := c.Open(t.Context(), ""); err != nil {
		t.Fatal(err)
	}
	<-done
	if _, err := c.Select(t.Context(), ""); err != nil {
		t.Fatal(err)
	}
	return c, in, out, scan, enc
}

func TestCancelKeepsSession(t *testing.T) {
	t.Run("cancelled keeps session and answers permission cancelled", func(t *testing.T) {
		c, _, _, scan, enc := openPipeAgent(t)
		cancelCh := make(chan struct{})
		gotDelta := make(chan string, 4)
		errCh := make(chan error, 1)
		reviewCalled := atomic.Bool{}

		go func() {
			errCh <- c.Prompt(t.Context(), acp.Turn{
				Text:   "first",
				Cancel: cancelCh,
				Delta:  func(s string) error { gotDelta <- s; return nil },
				Review: func(context.Context, string, string) bool {
					reviewCalled.Store(true)
					return true
				},
			})
		}()

		// Agent reads prompt id 3.
		if !scan.Scan() {
			t.Fatal("missing prompt")
		}
		_ = enc.Encode(map[string]any{
			"jsonrpc": "2.0", "method": "session/update",
			"params": map[string]any{
				"sessionId": "chat",
				"update":    map[string]any{"sessionUpdate": "agent_message_chunk", "content": map[string]any{"type": "text", "text": "partial"}},
			},
		})
		if d := <-gotDelta; d != "partial" {
			t.Fatalf("delta = %q", d)
		}
		close(cancelCh)

		// Expect session/cancel once.
		if !scan.Scan() {
			t.Fatal("missing session/cancel")
		}
		var cancelFrame struct {
			Method string
			Params struct{ SessionID string }
		}
		if err := json.Unmarshal(scan.Bytes(), &cancelFrame); err != nil || cancelFrame.Method != "session/cancel" || cancelFrame.Params.SessionID != "chat" {
			t.Fatalf("bad cancel frame: %s (%v)", scan.Text(), err)
		}

		// Permission request arriving after cancel must be answered cancelled without calling Review.
		_ = enc.Encode(map[string]any{
			"jsonrpc": "2.0", "id": 99, "method": "session/request_permission",
			"params": map[string]any{
				"sessionId": "chat",
				"toolCall":  map[string]any{"toolCallId": "t1", "title": "run"},
				"options":   []map[string]any{{"optionId": "allow", "kind": "allow_once"}, {"optionId": "deny", "kind": "reject_once"}},
			},
		})
		if !scan.Scan() {
			t.Fatal("missing permission reply")
		}
		var permReply struct {
			ID     int
			Result struct{ Outcome struct{ Outcome string } }
		}
		if err := json.Unmarshal(scan.Bytes(), &permReply); err != nil || permReply.ID != 99 || permReply.Result.Outcome.Outcome != "cancelled" {
			t.Fatalf("bad permission reply: %s (%v)", scan.Text(), err)
		}
		if reviewCalled.Load() {
			t.Fatal("Review must not be called after cancel")
		}

		// Agent replies stopReason cancelled.
		_ = enc.Encode(map[string]any{"jsonrpc": "2.0", "id": 3, "result": map[string]any{"stopReason": "cancelled"}})
		if err := <-errCh; err != acp.ErrCancelled {
			t.Fatalf("got %v, want ErrCancelled", err)
		}

		// Next prompt must work in the same session.
		errCh2 := make(chan error, 1)
		var second strings.Builder
		go func() {
			errCh2 <- c.Prompt(t.Context(), acp.Turn{
				Text:  "second",
				Delta: func(s string) error { second.WriteString(s); return nil },
			})
		}()
		if !scan.Scan() {
			t.Fatal("missing second prompt")
		}
		var p2 struct {
			ID     int
			Method string
			Params struct{ SessionID string }
		}
		if err := json.Unmarshal(scan.Bytes(), &p2); err != nil || p2.ID != 4 || p2.Method != "session/prompt" || p2.Params.SessionID != "chat" {
			t.Fatalf("bad second prompt: %s (%v)", scan.Text(), err)
		}
		_ = enc.Encode(map[string]any{
			"jsonrpc": "2.0", "method": "session/update",
			"params": map[string]any{
				"sessionId": "chat",
				"update":    map[string]any{"sessionUpdate": "agent_message_chunk", "content": map[string]any{"type": "text", "text": "ok"}},
			},
		})
		_ = enc.Encode(map[string]any{"jsonrpc": "2.0", "id": 4, "result": map[string]any{"stopReason": "end_turn"}})
		if err := <-errCh2; err != nil || second.String() != "ok" {
			t.Fatalf("second prompt: err=%v text=%q", err, second.String())
		}
	})

	t.Run("normal end after cancel", func(t *testing.T) {
		c, _, _, scan, enc := openPipeAgent(t)
		cancelCh := make(chan struct{})
		errCh := make(chan error, 1)
		go func() {
			errCh <- c.Prompt(t.Context(), acp.Turn{Text: "check", Cancel: cancelCh})
		}()
		if !scan.Scan() {
			t.Fatal("missing prompt")
		}
		close(cancelCh)
		if !scan.Scan() {
			t.Fatal("missing session/cancel")
		}
		_ = enc.Encode(map[string]any{"jsonrpc": "2.0", "id": 3, "result": map[string]any{"stopReason": "end_turn"}})
		if err := <-errCh; err != nil {
			t.Fatalf("normal end after cancel: got %v, want nil", err)
		}
	})

	t.Run("preclosed cancel keeps session", func(t *testing.T) {
		c, _, _, scan, enc := openPipeAgent(t)
		closed := make(chan struct{})
		close(closed)
		if err := c.Prompt(t.Context(), acp.Turn{Text: "skip", Cancel: closed}); err != acp.ErrCancelled {
			t.Fatalf("preclosed cancel: got %v, want ErrCancelled", err)
		}
		errCh := make(chan error, 1)
		go func() {
			errCh <- c.Prompt(t.Context(), acp.Turn{Text: "after"})
		}()
		if !scan.Scan() {
			t.Fatal("missing follow-up prompt")
		}
		_ = enc.Encode(map[string]any{"jsonrpc": "2.0", "id": 3, "result": map[string]any{"stopReason": "end_turn"}})
		if err := <-errCh; err != nil {
			t.Fatalf("follow-up prompt: %v", err)
		}
	})

	t.Run("unsolicited cancelled stays protocol error", func(t *testing.T) {
		c := openChat(t, prompt+"<"+`{"id":4,"jsonrpc":"2.0","result":{"stopReason":"cancelled"}}`+"\n")
		if err := c.Prompt(t.Context(), acp.Turn{Text: "check"}); err != acp.ErrProtocol || c.FailureStage() != "cancelled" {
			t.Fatalf("got err=%v stage=%q, want ErrProtocol/cancelled", err, c.FailureStage())
		}
	})

	t.Run("no answer within 5s closes transport", func(t *testing.T) {
		c, in, out, scan, _ := openPipeAgent(t)
		cancelCh := make(chan struct{})
		errCh := make(chan error, 1)
		start := time.Now()
		go func() {
			errCh <- c.Prompt(t.Context(), acp.Turn{Text: "hang", Cancel: cancelCh})
		}()
		if !scan.Scan() {
			t.Fatal("missing prompt")
		}
		close(cancelCh)
		if !scan.Scan() {
			t.Fatal("missing session/cancel")
		}
		err := <-errCh
		elapsed := time.Since(start)
		if err != acp.ErrProtocol {
			t.Fatalf("got %v, want ErrProtocol", err)
		}
		if !in.closed.Load() || !out.closed.Load() {
			t.Fatalf("transport not closed: in=%t out=%t", in.closed.Load(), out.closed.Load())
		}
		if elapsed < 4800*time.Millisecond || elapsed > 8*time.Second {
			t.Fatalf("unexpected timeout elapsed: %v", elapsed)
		}
		// Session must be invalidated.
		if err := c.Prompt(t.Context(), acp.Turn{Text: "after"}); err == nil {
			t.Fatal("expected error on invalidated session")
		}
	})
}

func openCustomPipeAgent(t *testing.T, configOptions []map[string]any) (*acp.Client, *bufio.Scanner, *json.Encoder) {
	t.Helper()
	cliR, agyW := io.Pipe()
	agyR, cliW := io.Pipe()
	t.Cleanup(func() {
		_ = cliR.Close()
		_ = agyW.Close()
		_ = agyR.Close()
		_ = cliW.Close()
	})
	c := acp.New(cliR, cliW)
	scan := bufio.NewScanner(agyR)
	scan.Buffer(make([]byte, 4096), 1<<20)
	enc := json.NewEncoder(agyW)

	done := make(chan struct{})
	go func() {
		defer close(done)
		if !scan.Scan() {
			return
		}
		_ = enc.Encode(map[string]any{
			"jsonrpc": "2.0", "id": 1,
			"result": map[string]any{
				"protocolVersion": 1,
				"agentCapabilities": map[string]any{
					"loadSession":        true,
					"promptCapabilities": map[string]any{"image": true, "audio": true, "embeddedContext": true},
				},
				"authMethods": []map[string]any{{"id": "oauth-personal", "name": "Google"}},
			},
		})
		if !scan.Scan() {
			return
		}
		_ = enc.Encode(map[string]any{
			"jsonrpc": "2.0", "id": 2,
			"result": map[string]any{
				"sessionId":     "chat",
				"configOptions": configOptions,
			},
		})
	}()
	if err := c.Open(t.Context(), ""); err != nil {
		t.Fatal(err)
	}
	<-done
	return c, scan, enc
}

func TestCatalogListsOnlyGemini(t *testing.T) {
	const mixed = `{"id":"model-picker","type":"select","category":"model","currentValue":"claude-4-opus","options":[` +
		`{"value":"claude-4-opus","name":"Claude 4 Opus"},` +
		`{"value":"gpt-5-high","name":"GPT 5"},` +
		`{"value":"gemini","name":"Missing Dash"},` +
		`{"value":"gemini-4-hydrogen-medium","name":"Gemini 4 Hydrogen (Medium)"},` +
		`{"value":"gemini-4-neon-high","name":"Gemini 4 Neon"},` +
		`{"value":"gemini-low","name":"Gemini Low Plain"}` +
		`]}`
	c := worker(t, strings.Replace(ready, models, mixed, 1))
	if err := c.Open(t.Context(), ""); err != nil {
		t.Fatal(err)
	}
	wantModels := []acp.Choice{
		{Value: "gemini-4-hydrogen", Name: "Gemini 4 Hydrogen", Current: false},
		{Value: "gemini-4-neon", Name: "Gemini 4 Neon", Current: false},
		{Value: "gemini-low", Name: "Gemini Low Plain", Current: false},
	}
	if got := c.Models(); !reflect.DeepEqual(got, wantModels) {
		t.Fatalf("Models() = %#v, want %#v", got, wantModels)
	}
	if got := c.Efforts(); len(got) != 0 {
		t.Fatalf("Efforts() with non-gemini current model = %#v, want empty", got)
	}
	for _, bad := range []string{"claude-4-opus", "gpt-5-high", "gemini", "missing"} {
		if err := c.SetModel(t.Context(), bad); err != acp.ErrChooseModel {
			t.Errorf("SetModel(%q) = %v, want ErrChooseModel", bad, err)
		}
	}
}

func TestCatalogBothShapes(t *testing.T) {
	combined := `{"id":"model-picker","type":"select","category":"model","currentValue":"gemini-4-hydrogen-medium","options":[` +
		`{"value":"gemini-4-hydrogen-low","name":"Gemini 4 Hydrogen (Low)"},` +
		`{"value":"gemini-4-hydrogen-medium"},` +
		`{"value":"gemini-4-hydrogen-high","name":"Gemini 4 Hydrogen - High"},` +
		`{"value":"gemini-4-neon-high"},` +
		`{"value":"gemini-4-plain"}` +
		`]}`
	separate := `{"id":"model-picker","type":"select","category":"model","currentValue":"gemini-4-hydrogen","options":[` +
		`{"value":"gemini-4-hydrogen","name":"Gemini 4 Hydrogen"},` +
		`{"value":"gemini-4-neon"},` +
		`{"value":"gemini-4-plain"}` +
		`]},{"id":"thought_level","type":"select","currentValue":"medium","options":[` +
		`{"value":"low"},{"value":"medium"},{"value":"high"}` +
		`]}`

	ca := worker(t, strings.Replace(ready, models, combined, 1))
	if err := ca.Open(t.Context(), ""); err != nil {
		t.Fatal(err)
	}
	cb := worker(t, strings.Replace(ready, models, separate, 1))
	if err := cb.Open(t.Context(), ""); err != nil {
		t.Fatal(err)
	}

	wantModels := []acp.Choice{
		{Value: "gemini-4-hydrogen", Name: "Gemini 4 Hydrogen", Current: true},
		{Value: "gemini-4-neon", Name: "Gemini 4 Neon", Current: false},
		{Value: "gemini-4-plain", Name: "Gemini 4 Plain", Current: false},
	}
	wantEfforts := []acp.Choice{
		{Value: "low", Name: "Low", Current: false},
		{Value: "medium", Name: "Medium", Current: true},
		{Value: "high", Name: "High", Current: false},
	}
	if !reflect.DeepEqual(ca.Models(), wantModels) || !reflect.DeepEqual(cb.Models(), wantModels) {
		t.Fatalf("models mismatch:\ncombined=%#v\nseparate=%#v\nwant=%#v", ca.Models(), cb.Models(), wantModels)
	}
	if !reflect.DeepEqual(ca.Efforts(), wantEfforts) || !reflect.DeepEqual(cb.Efforts(), wantEfforts) {
		t.Fatalf("efforts mismatch:\ncombined=%#v\nseparate=%#v\nwant=%#v", ca.Efforts(), cb.Efforts(), wantEfforts)
	}

	t.Run("combined keeps current else medium else first", func(t *testing.T) {
		opts := []map[string]any{{
			"id": "m", "type": "select", "category": "model",
			"currentValue": "gemini-4-alpha-high",
			"options": []map[string]any{
				{"value": "gemini-4-alpha-high"},
				{"value": "gemini-4-beta-low"},
				{"value": "gemini-4-beta-medium"},
				{"value": "gemini-4-beta-high"},
				{"value": "gemini-4-gamma-low"},
				{"value": "gemini-4-gamma-xhigh"},
				{"value": "gemini-4-plain"},
			},
		}}
		c, scan, enc := openCustomPipeAgent(t, opts)
		replySet := func(wantID, wantVal string) {
			t.Helper()
			if !scan.Scan() {
				t.Fatalf("missing set_config_option for %s", wantVal)
			}
			var req struct {
				ID     int
				Method string
				Params struct{ ConfigID, Value string }
			}
			if err := json.Unmarshal(scan.Bytes(), &req); err != nil || req.Method != "session/set_config_option" || req.Params.ConfigID != wantID || req.Params.Value != wantVal {
				t.Fatalf("got %s, want %s=%s", scan.Text(), wantID, wantVal)
			}
			next := []map[string]any{{
				"id": "m", "type": "select", "category": "model",
				"currentValue": wantVal, "options": opts[0]["options"],
			}}
			_ = enc.Encode(map[string]any{"jsonrpc": "2.0", "id": req.ID, "result": map[string]any{"configOptions": next}})
		}
		// alpha-high -> beta keeps high.
		done := make(chan error, 1)
		go func() { done <- c.SetModel(t.Context(), "gemini-4-beta") }()
		replySet("m", "gemini-4-beta-high")
		if err := <-done; err != nil {
			t.Fatalf("alpha->beta: %v", err)
		}
		// SetEffort to low on beta.
		go func() { done <- c.SetEffort(t.Context(), "low") }()
		replySet("m", "gemini-4-beta-low")
		if err := <-done; err != nil {
			t.Fatalf("effort low: %v", err)
		}
		// beta-low -> gamma keeps low.
		go func() { done <- c.SetModel(t.Context(), "gemini-4-gamma") }()
		replySet("m", "gemini-4-gamma-low")
		if err := <-done; err != nil {
			t.Fatalf("beta->gamma: %v", err)
		}
		// gamma-low -> plain (no efforts).
		go func() { done <- c.SetModel(t.Context(), "gemini-4-plain") }()
		replySet("m", "gemini-4-plain")
		if err := <-done; err != nil {
			t.Fatalf("gamma->plain: %v", err)
		}
		if len(c.Efforts()) != 0 {
			t.Fatalf("plain Efforts() = %#v, want empty", c.Efforts())
		}
		// plain (no effort) -> beta picks medium.
		go func() { done <- c.SetModel(t.Context(), "gemini-4-beta") }()
		replySet("m", "gemini-4-beta-medium")
		if err := <-done; err != nil {
			t.Fatalf("plain->beta: %v", err)
		}
		// beta-medium -> gamma (no medium) picks first offered (low).
		go func() { done <- c.SetModel(t.Context(), "gemini-4-gamma") }()
		replySet("m", "gemini-4-gamma-low")
		if err := <-done; err != nil {
			t.Fatalf("beta->gamma(first): %v", err)
		}
	})

	t.Run("separate thought_level keeps current else medium else first", func(t *testing.T) {
		opts := []map[string]any{
			{"id": "m", "type": "select", "category": "model", "currentValue": "gemini-4-alpha", "options": []map[string]any{
				{"value": "gemini-4-alpha"}, {"value": "gemini-4-beta"}, {"value": "gemini-4-gamma"},
			}},
			{"id": "thought_level", "type": "select", "currentValue": "high", "options": []map[string]any{
				{"value": "low"}, {"value": "medium"}, {"value": "high"},
			}},
		}
		c, scan, enc := openCustomPipeAgent(t, opts)
		done := make(chan error, 1)
		go func() { done <- c.SetModel(t.Context(), "gemini-4-beta") }()
		// 1. model -> beta, agent only offers low and medium now.
		if !scan.Scan() {
			t.Fatal("missing model set")
		}
		var req1 struct {
			ID     int
			Params struct{ ConfigID, Value string }
		}
		_ = json.Unmarshal(scan.Bytes(), &req1)
		if req1.Params.ConfigID != "m" || req1.Params.Value != "gemini-4-beta" {
			t.Fatalf("unexpected model req: %s", scan.Text())
		}
		_ = enc.Encode(map[string]any{"jsonrpc": "2.0", "id": req1.ID, "result": map[string]any{"configOptions": []map[string]any{
			{"id": "m", "type": "select", "category": "model", "currentValue": "gemini-4-beta", "options": opts[0]["options"]},
			{"id": "thought_level", "type": "select", "currentValue": "low", "options": []map[string]any{{"value": "low"}, {"value": "medium"}}},
		}}})
		// 2. high not offered -> picks medium.
		if !scan.Scan() {
			t.Fatal("missing effort set")
		}
		var req2 struct {
			ID     int
			Params struct{ ConfigID, Value string }
		}
		_ = json.Unmarshal(scan.Bytes(), &req2)
		if req2.Params.ConfigID != "thought_level" || req2.Params.Value != "medium" {
			t.Fatalf("unexpected effort req: %s", scan.Text())
		}
		_ = enc.Encode(map[string]any{"jsonrpc": "2.0", "id": req2.ID, "result": map[string]any{"configOptions": []map[string]any{
			{"id": "m", "type": "select", "category": "model", "currentValue": "gemini-4-beta", "options": opts[0]["options"]},
			{"id": "thought_level", "type": "select", "currentValue": "medium", "options": []map[string]any{{"value": "low"}, {"value": "medium"}}},
		}}})
		if err := <-done; err != nil {
			t.Fatalf("separate SetModel: %v", err)
		}
	})
}

func TestCatalogIsBounded(t *testing.T) {
	modelOpts := make([]map[string]any, 0, 40)
	// Invalid entries that must be dropped (never truncated).
	modelOpts = append(modelOpts,
		map[string]any{"value": "gemini-" + strings.Repeat("a", 122), "name": "Too Long Value"}, // 129 bytes
		map[string]any{"value": "gemini-4-ctrl\nname", "name": "Ctrl Value"},
		map[string]any{"value": "gemini-4-\u202ebidi", "name": "Bidi Value"},
		map[string]any{"value": "gemini-4-" + strings.Repeat("z", 70)}, // derived name > 64 runes
		map[string]any{"value": "gemini-4-badname", "name": "Bad\x07Name"},
		map[string]any{"value": "gemini-4-bidiname", "name": "Gemini\u202eEvil"},
		map[string]any{"value": "gemini-4-longname", "name": strings.Repeat("N", 65)},
	)
	for i := range 35 {
		modelOpts = append(modelOpts, map[string]any{"value": fmt.Sprintf("gemini-m-%02d", i)})
	}
	effortOpts := []map[string]any{
		{"value": strings.Repeat("e", 129)},
		{"value": "bad\x00effort"},
		{"value": "minimal"},
		{"value": "low"},
		{"value": "medium"},
		{"value": "high"},
		{"value": "xhigh"},
		{"value": "max"},
		{"value": "extra1"},
		{"value": "extra2"},
		{"value": "extra3"},
	}
	c, _, _ := openCustomPipeAgent(t, []map[string]any{
		{"id": "m", "type": "select", "category": "model", "currentValue": "gemini-m-00", "options": modelOpts},
		{"id": "thought_level", "type": "select", "currentValue": "medium", "options": effortOpts},
	})
	ms := c.Models()
	if len(ms) != 32 {
		t.Fatalf("len(Models()) = %d, want 32", len(ms))
	}
	es := c.Efforts()
	if len(es) != 8 {
		t.Fatalf("len(Efforts()) = %d, want 8", len(es))
	}
	for _, m := range ms {
		if !strings.HasPrefix(m.Value, "gemini-") || len(m.Value) > 128 || utf8.RuneCountInString(m.Name) > 64 || strings.ContainsAny(m.Name, "\x07\n\u202e") {
			t.Fatalf("unsafe model entry: %#v", m)
		}
		if strings.HasPrefix(m.Value, "gemini-aaa") || strings.Contains(m.Value, "ctrl") || strings.ContainsRune(m.Value, '\u202e') || strings.HasPrefix(m.Value, "gemini-4-zzz") {
			t.Fatalf("dropped entry appeared: %#v", m)
		}
	}
	// Fallback derived names for unusable names.
	byVal := map[string]string{}
	for _, m := range ms {
		byVal[m.Value] = m.Name
	}
	for val, want := range map[string]string{
		"gemini-4-badname":  "Gemini 4 Badname",
		"gemini-4-bidiname": "Gemini 4 Bidiname",
		"gemini-4-longname": "Gemini 4 Longname",
	} {
		if byVal[val] != want {
			t.Errorf("fallback name for %s = %q, want %q", val, byVal[val], want)
		}
	}
	for _, e := range es {
		if len(e.Value) > 128 || utf8.RuneCountInString(e.Name) > 64 || strings.Contains(e.Value, "bad") || strings.HasPrefix(e.Value, "eee") {
			t.Fatalf("unsafe effort entry: %#v", e)
		}
	}
}

func TestFailedSwitchBlocksSending(t *testing.T) {
	opts := []map[string]any{{
		"id": "m", "type": "select", "category": "model",
		"currentValue": "gemini-4-hydrogen-medium",
		"options": []map[string]any{
			{"value": "gemini-4-hydrogen-medium"},
			{"value": "gemini-4-neon-medium"},
		},
	}}
	t.Run("unconfirmed switch blocks prompt until later switch succeeds", func(t *testing.T) {
		c, scan, enc := openCustomPipeAgent(t, opts)
		done := make(chan error, 1)
		// Initial confirmed selection.
		go func() { done <- c.SetModel(t.Context(), "gemini-4-hydrogen") }()
		if err := <-done; err != nil {
			t.Fatal(err)
		}
		// Switch to neon, agent responds with still hydrogen (unconfirmed).
		go func() { done <- c.SetModel(t.Context(), "gemini-4-neon") }()
		if !scan.Scan() {
			t.Fatal("missing set_config_option")
		}
		var req struct{ ID int }
		_ = json.Unmarshal(scan.Bytes(), &req)
		_ = enc.Encode(map[string]any{"jsonrpc": "2.0", "id": req.ID, "result": map[string]any{"configOptions": opts}})
		if err := <-done; err != acp.ErrChooseModel {
			t.Fatalf("unconfirmed switch: got %v, want ErrChooseModel", err)
		}
		// Next Prompt must fail until a later change succeeds.
		if err := c.Prompt(t.Context(), acp.Turn{Text: "blocked"}); err != acp.ErrChooseModel {
			t.Fatalf("prompt after unconfirmed switch: got %v, want ErrChooseModel", err)
		}
		// Later confirmed switch succeeds and re-enables Prompt.
		go func() { done <- c.SetModel(t.Context(), "gemini-4-neon") }()
		if !scan.Scan() {
			t.Fatal("missing second set_config_option")
		}
		var req2 struct{ ID int }
		_ = json.Unmarshal(scan.Bytes(), &req2)
		nextOpts := []map[string]any{{
			"id": "m", "type": "select", "category": "model",
			"currentValue": "gemini-4-neon-medium", "options": opts[0]["options"],
		}}
		_ = enc.Encode(map[string]any{"jsonrpc": "2.0", "id": req2.ID, "result": map[string]any{"configOptions": nextOpts}})
		if err := <-done; err != nil {
			t.Fatalf("second switch failed: %v", err)
		}
		go func() { done <- c.Prompt(t.Context(), acp.Turn{Text: "allowed"}) }()
		if !scan.Scan() {
			t.Fatal("missing prompt")
		}
		var preq struct{ ID int }
		_ = json.Unmarshal(scan.Bytes(), &preq)
		_ = enc.Encode(map[string]any{"jsonrpc": "2.0", "id": preq.ID, "result": map[string]any{"stopReason": "end_turn"}})
		if err := <-done; err != nil {
			t.Fatalf("prompt after recovery: %v", err)
		}
	})

	t.Run("quota error on switch keeps model unchanged and session alive", func(t *testing.T) {
		c, scan, enc := openCustomPipeAgent(t, opts)
		done := make(chan error, 1)
		go func() { done <- c.SetModel(t.Context(), "gemini-4-neon") }()
		if !scan.Scan() {
			t.Fatal("missing set_config_option")
		}
		var req struct{ ID int }
		_ = json.Unmarshal(scan.Bytes(), &req)
		_ = enc.Encode(map[string]any{"jsonrpc": "2.0", "id": req.ID, "error": map[string]any{"code": 429, "message": "quota"}})
		if err := <-done; err != acp.ErrQuota {
			t.Fatalf("quota switch: got %v, want ErrQuota", err)
		}
		// Model remains hydrogen (never switched or cleared).
		ms := c.Models()
		if len(ms) != 2 || !ms[0].Current || ms[0].Value != "gemini-4-hydrogen" {
			t.Fatalf("model changed or lost on quota error: %#v", ms)
		}
		// Prompt stays blocked until a later switch succeeds.
		if err := c.Prompt(t.Context(), acp.Turn{Text: "blocked"}); err != acp.ErrChooseModel {
			t.Fatalf("prompt after quota switch: got %v, want ErrChooseModel", err)
		}
		// Re-confirming hydrogen succeeds without losing session.
		if err := c.SetModel(t.Context(), "gemini-4-hydrogen"); err != nil {
			t.Fatalf("re-confirm after quota switch: %v", err)
		}
	})
}

var resumeReady = strings.Replace(ready, `"loadSession":true`, `"loadSession":true,"sessionCapabilities":{"resume":{},"close":{}}`, 1)

func sessionRequest(id int, method, session string) string {
	return fmt.Sprintf(`>{"jsonrpc":"2.0","id":%d,"method":"session/%s","params":{"sessionId":%q,"cwd":"/workspace","mcpServers":[]}}
`, id, method, session)
}

func result(id int, body string) string {
	return fmt.Sprintf(`<{"jsonrpc":"2.0","id":%d,"result":%s}
`, id, body)
}

const configResult = `{"configOptions":[` + models + `]}`

func setRequest(id int, session string) string {
	return fmt.Sprintf(`>{"jsonrpc":"2.0","id":%d,"method":"session/set_config_option","params":{"sessionId":%q,"configId":"model-picker","value":"gemini-4-hydrogen-medium"}}
`, id, session)
}

var hydrogenResult = `{"configOptions":[` + strings.Replace(models, `"currentValue":"gemini-4-neon-high"`, `"currentValue":"gemini-4-hydrogen-medium"`, 1) + `]}`

func promptRequest(id int, session string) string {
	return fmt.Sprintf(`>{"jsonrpc":"2.0","id":%d,"method":"session/prompt","params":{"sessionId":%q,"prompt":[{"type":"text","text":"check"}]}}
`, id, session)
}

func update(session, text string) string {
	return fmt.Sprintf(`<{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":%q,"update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":%q}}}}
`, session, text)
}

const endTurn = `{"stopReason":"end_turn"}`

func TestResumeSendsNoPromptAndKeepsID(t *testing.T) {
	c := worker(t, resumeReady+sessionRequest(3, "resume", "old")+result(3, configResult))
	if err := c.Open(t.Context(), ""); err != nil {
		t.Fatal(err)
	}
	if !c.Capabilities().Resume || c.SessionID() != "chat" {
		t.Fatal("resume not advertised or no session")
	}
	if err := c.Resume(t.Context(), "old"); err != nil {
		t.Fatal(err)
	}
	if c.SessionID() != "old" {
		t.Fatal("session ID not kept")
	}
}

func TestResumeFallsBackToLoadAndDropsReplay(t *testing.T) {
	const tool = `<{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"old","update":{"sessionUpdate":"tool_call_update","content":[{"type":"content"}]}}}
`
	c := worker(t, ready+sessionRequest(3, "load", "old")+update("old", "replayed")+tool+result(3, configResult)+
		setRequest(4, "old")+result(4, hydrogenResult)+promptRequest(5, "old")+update("old", "live")+result(5, endTurn))
	if err := c.Open(t.Context(), ""); err != nil {
		t.Fatal(err)
	}
	if err := c.Resume(t.Context(), "old"); err != nil {
		t.Fatal(err)
	}
	if _, err := c.Select(t.Context(), ""); err != nil {
		t.Fatal(err)
	}
	var got strings.Builder
	if err := c.Prompt(t.Context(), acp.Turn{Text: "check", Delta: func(s string) error { got.WriteString(s); return nil }}); err != nil {
		t.Fatal(err)
	}
	if got.String() != "live" {
		t.Fatalf("answer = %q", got.String())
	}
	neither := worker(t, strings.Replace(ready, `"loadSession":true`, `"loadSession":false`, 1))
	if err := neither.Open(t.Context(), ""); err != nil {
		t.Fatal(err)
	}
	if err := neither.Resume(t.Context(), "old"); err != acp.ErrSessionGone || neither.SessionID() != "chat" {
		t.Fatalf("unsupported resume: %v", err)
	}
}

func TestUnknownSessionLeavesTheConnectionUsable(t *testing.T) {
	chosen := resumeReady + setRequest(3, "chat") + result(3, hydrogenResult) + sessionRequest(4, "resume", "old")
	refused := func(code int) string {
		return fmt.Sprintf(`<{"jsonrpc":"2.0","id":4,"error":{"code":%d,"message":"private"}}
`, code)
	}
	open := func(t *testing.T, c *acp.Client, want error) {
		t.Helper()
		if err := c.Open(t.Context(), ""); err != nil {
			t.Fatal(err)
		}
		if _, err := c.Select(t.Context(), ""); err != nil {
			t.Fatal(err)
		}
		if err := c.Resume(t.Context(), "old"); err != want {
			t.Fatalf("resume: got %v, want %v", err, want)
		}
		if c.SessionID() != "chat" || len(c.Models()) != 2 {
			t.Fatal("a refused resume lost the session in use or its models")
		}
	}
	t.Run("new session", func(t *testing.T) {
		c := worker(t, chosen+refused(-32002)+`>{"jsonrpc":"2.0","id":5,"method":"session/new","params":{"cwd":"/workspace","mcpServers":[]}}
`+result(5, `{"sessionId":"next",`+configResult[1:])+setRequest(6, "next")+result(6, hydrogenResult)+promptRequest(7, "next")+result(7, endTurn))
		open(t, c, acp.ErrSessionGone)
		if err := c.NewSession(t.Context()); err != nil {
			t.Fatal(err)
		}
		if err := c.Prompt(t.Context(), acp.Turn{Text: "check"}); err != acp.ErrChooseModel {
			t.Fatalf("a new session needs its model again: %v", err)
		}
		if _, err := c.Select(t.Context(), ""); err != nil {
			t.Fatal(err)
		}
		if err := c.Prompt(t.Context(), acp.Turn{Text: "check"}); err != nil || c.SessionID() != "next" {
			t.Fatal(err)
		}
	})
	for code, want := range map[int]error{-32002: acp.ErrSessionGone, 429: acp.ErrQuota, 403: acp.ErrDenied} {
		t.Run(fmt.Sprint("previous session ", code), func(t *testing.T) {
			c := worker(t, chosen+refused(code)+promptRequest(5, "chat")+result(5, endTurn))
			open(t, c, want)
			if err := c.Prompt(t.Context(), acp.Turn{Text: "check"}); err != nil {
				t.Fatal(err)
			}
		})
	}
}

func TestResumeWithoutConfigKeepsTheKnownModels(t *testing.T) {
	c := worker(t, resumeReady+setRequest(3, "chat")+result(3, hydrogenResult)+
		sessionRequest(4, "resume", "old")+result(4, `{}`)+
		setRequest(5, "old")+result(5, hydrogenResult)+promptRequest(6, "old")+result(6, endTurn))
	if err := c.Open(t.Context(), ""); err != nil {
		t.Fatal(err)
	}
	if _, err := c.Select(t.Context(), ""); err != nil {
		t.Fatal(err)
	}
	want := c.Models()
	if err := c.Resume(t.Context(), "old"); err != nil {
		t.Fatal(err)
	}
	for i := range want {
		want[i].Current = false
	}
	if !reflect.DeepEqual(c.Models(), want) || len(c.Efforts()) != 0 {
		t.Fatalf("models = %#v, efforts = %#v", c.Models(), c.Efforts())
	}
	if err := c.SetEffort(t.Context(), "medium"); err != acp.ErrChooseModel {
		t.Fatalf("effort without a current model: %v", err)
	}
	if err := c.Prompt(t.Context(), acp.Turn{Text: "check"}); err != acp.ErrChooseModel {
		t.Fatalf("prompt before the model is set again: %v", err)
	}
	// The same value as the previous session: it must still be sent.
	if err := c.SetModel(t.Context(), "gemini-4-hydrogen"); err != nil {
		t.Fatal(err)
	}
	if err := c.Prompt(t.Context(), acp.Turn{Text: "check"}); err != nil {
		t.Fatal(err)
	}
}

// openOn opens a client on a list of model options, the first of them current.
func openOn(t *testing.T, current string, script string, values ...string) *acp.Client {
	t.Helper()
	options := make([]string, len(values))
	for i, v := range values {
		options[i] = fmt.Sprintf(`{"value":%q}`, v)
	}
	config := fmt.Sprintf(`{"id":"model-picker","type":"select","category":"model","currentValue":%q,"options":[%s]}`, current, strings.Join(options, ","))
	c := worker(t, strings.Replace(resumeReady, models, config, 1)+script)
	if err := c.Open(t.Context(), ""); err != nil {
		t.Fatal(err)
	}
	return c
}

func TestBareResumeNeverSelectsForTheUser(t *testing.T) {
	for _, previous := range []string{"gemini-4-neon-high", "gemini-4-neon-medium"} {
		t.Run(previous, func(t *testing.T) {
			// The transcript allows no request after the resume.
			c := openOn(t, previous, sessionRequest(3, "resume", "old")+result(3, `{}`), previous, "gemini-4-carbon-low")
			if err := c.Resume(t.Context(), "old"); err != nil {
				t.Fatal(err)
			}
			if got, err := c.Select(t.Context(), ""); got != "" || err != acp.ErrChooseModel {
				t.Fatalf("selected %q: %v", got, err)
			}
		})
	}
}

func TestDefaultWithoutMediumSendsNothing(t *testing.T) {
	c := openOn(t, "gemini-4-neon-high", "", "gemini-4-neon-high", "gemini-4-hydrogen")
	if got, err := c.Select(t.Context(), ""); got != "" || err != acp.ErrChooseModel {
		t.Fatalf("selected %q: %v", got, err)
	}
}

func dropped(t *testing.T, c *acp.Client) {
	t.Helper()
	if c.SessionID() != "" || len(c.Models()) != 0 {
		t.Fatal("kept the previous session or its models")
	}
	if err := c.Prompt(t.Context(), acp.Turn{Text: "check"}); err != acp.ErrChooseModel {
		t.Fatalf("prompt: %v", err)
	}
}

func TestWrongSessionInAReplyDropsTheSession(t *testing.T) {
	const newSession = `>{"jsonrpc":"2.0","id":4,"method":"session/new","params":{"cwd":"/workspace","mcpServers":[]}}
`
	chosen := resumeReady + setRequest(3, "chat") + result(3, hydrogenResult)
	for name, tc := range map[string]struct {
		script string
		open   func(*acp.Client) error
	}{
		"other on resume": {chosen + sessionRequest(4, "resume", "old") + result(4, `{"sessionId":"other"}`),
			func(c *acp.Client) error { return c.Resume(t.Context(), "old") }},
		"none on new": {chosen + newSession + result(4, configResult),
			func(c *acp.Client) error { return c.NewSession(t.Context()) }},
	} {
		t.Run(name, func(t *testing.T) {
			c := worker(t, tc.script)
			if err := c.Open(t.Context(), ""); err != nil {
				t.Fatal(err)
			}
			if _, err := c.Select(t.Context(), ""); err != nil {
				t.Fatal(err)
			}
			if err := tc.open(c); err != acp.ErrProtocol || c.FailureStage() != "result" {
				t.Fatalf("got %v at %q", err, c.FailureStage())
			}
			dropped(t, c)
		})
	}
	t.Run("none at first open", func(t *testing.T) {
		c := worker(t, initOK+newChat+result(2, configResult))
		if err := c.Open(t.Context(), ""); err != acp.ErrProtocol {
			t.Fatal(err)
		}
		if err := c.SignIn(t.Context()); err != acp.ErrSignIn {
			t.Fatalf("sign-in after a broken reply: %v", err)
		}
	})
}

func TestRefusedAccountDropsTheSession(t *testing.T) {
	chosen := resumeReady + setRequest(3, "chat") + result(3, hydrogenResult)
	for reason, want := range map[string]error{"TOS_VIOLATION": acp.ErrSuspended, "NOT_ENTITLED": acp.ErrEntitlement} {
		t.Run(reason, func(t *testing.T) {
			c := worker(t, chosen+sessionRequest(4, "resume", "old")+fmt.Sprintf(`<{"jsonrpc":"2.0","id":4,"error":{"code":403,"message":"private","data":{"reason":%q}}}
`, reason))
			if err := c.Open(t.Context(), ""); err != nil {
				t.Fatal(err)
			}
			if _, err := c.Select(t.Context(), ""); err != nil {
				t.Fatal(err)
			}
			if err := c.Resume(t.Context(), "old"); err != want {
				t.Fatal(err)
			}
			dropped(t, c)
		})
	}
}
