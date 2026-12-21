package tests

import (
	"bufio"
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"os/exec"
	"reflect"
	"strings"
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
	req := acp.Turn{Text: "check", PNG: png}
	if err := c.Prompt(t.Context(), req); err != acp.ErrDenied {
		t.Fatalf("unapproved: %v", err)
	}
	req.ShareImage = true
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
		{`{"id":4,"jsonrpc":"2.0","result":{"stopReason":"max_tokens"}}`, "max_tokens"},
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
