package acp_test

import (
	"bufio"
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"slices"
	"strings"
	"sync"
	"testing"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
)

type wireFrame struct {
	Method string                     `json:"method"`
	Params map[string]json.RawMessage `json:"params"`
}

func decodeFrames(t *testing.T, raw []byte) []wireFrame {
	t.Helper()
	var frames []wireFrame
	sc := bufio.NewScanner(bytes.NewReader(raw))
	for sc.Scan() {
		var f wireFrame
		if err := json.Unmarshal(sc.Bytes(), &f); err != nil {
			t.Fatalf("unmarshal outgoing frame %q: %v", sc.Text(), err)
		}
		frames = append(frames, f)
	}
	if err := sc.Err(); err != nil {
		t.Fatalf("scan outgoing frames: %v", err)
	}
	return frames
}

func assertSessionParams(t *testing.T, f wireFrame, wantMethod, wantSession, wantCWD string, wantAdditional []string) {
	t.Helper()
	if f.Method != wantMethod {
		t.Fatalf("method = %q, want %q", f.Method, wantMethod)
	}
	var gotCWD string
	rawCWD, ok := f.Params["cwd"]
	if !ok || json.Unmarshal(rawCWD, &gotCWD) != nil {
		t.Fatalf("%s missing valid cwd in params %v", wantMethod, f.Params)
	}
	if gotCWD != wantCWD {
		t.Fatalf("%s cwd = %q, want %q", wantMethod, gotCWD, wantCWD)
	}
	rawMCP, ok := f.Params["mcpServers"]
	if !ok || string(rawMCP) != "[]" {
		t.Fatalf("%s mcpServers = %s (present=%v), want []", wantMethod, string(rawMCP), ok)
	}
	wantKeys := 2
	rawSess, hasSess := f.Params["sessionId"]
	if wantSession == "" {
		if hasSess {
			t.Fatalf("%s unexpectedly sent sessionId = %s", wantMethod, string(rawSess))
		}
	} else {
		wantKeys++
		var gotSess string
		if !hasSess || json.Unmarshal(rawSess, &gotSess) != nil || gotSess != wantSession {
			t.Fatalf("%s sessionId = %s (present=%v), want %q", wantMethod, string(rawSess), hasSess, wantSession)
		}
	}
	rawAdd, hasAdd := f.Params["additionalDirectories"]
	if len(wantAdditional) == 0 {
		if hasAdd {
			t.Fatalf("%s unexpectedly sent additionalDirectories = %s", wantMethod, string(rawAdd))
		}
	} else {
		wantKeys++
		var gotAdd []string
		if !hasAdd || json.Unmarshal(rawAdd, &gotAdd) != nil {
			t.Fatalf("%s additionalDirectories = %s (present=%v), want %q", wantMethod, string(rawAdd), hasAdd, wantAdditional)
		}
		if !slices.Equal(gotAdd, wantAdditional) {
			t.Fatalf("%s additionalDirectories = %q, want %q", wantMethod, gotAdd, wantAdditional)
		}
	}
	if len(f.Params) != wantKeys {
		t.Fatalf("%s param count = %d (%v), want %d", wantMethod, len(f.Params), f.Params, wantKeys)
	}
}

func makeReplies(replies ...string) io.ReadCloser {
	return io.NopCloser(strings.NewReader(strings.Join(replies, "\n") + "\n"))
}

type workspaceLifecycleCase struct {
	ws                acp.Workspace
	supportAdditional bool
	mutateCallerSlice bool
	resumeID          string
}

func newWorkspaceClient(t *testing.T, ws acp.Workspace, replies ...string) (*acp.Client, *writeBuffer) {
	t.Helper()
	out := &writeBuffer{}
	c, err := acp.NewWithWorkspace(makeReplies(replies...), out, ws)
	if err != nil {
		t.Fatalf("NewWithWorkspace() error = %v", err)
	}
	t.Cleanup(c.Close)
	return c, out
}

func assertNewAndResumeLifecycle(t *testing.T, tc workspaceLifecycleCase) {
	t.Helper()
	init := `{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1,"agentCapabilities":{"loadSession":true,"sessionCapabilities":{"resume":{}}}}}`
	if tc.supportAdditional {
		init = `{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1,"agentCapabilities":{"loadSession":true,"sessionCapabilities":{"resume":{},"additionalDirectories":{}}}}}`
	}
	resumeID := tc.resumeID
	if resumeID == "" {
		resumeID = "s-old"
	}

	bindWS := tc.ws
	var callerSlice []string
	if tc.mutateCallerSlice {
		if len(tc.ws.AdditionalDirectories) == 0 {
			t.Fatal("mutateCallerSlice requires non-empty AdditionalDirectories")
		}
		callerSlice = slices.Clone(tc.ws.AdditionalDirectories)
		bindWS.AdditionalDirectories = callerSlice
	}

	c, out := newWorkspaceClient(t, bindWS,
		init,
		`{"jsonrpc":"2.0","id":2,"result":{"sessionId":"s-1"}}`,
		`{"jsonrpc":"2.0","id":3,"result":{"sessionId":"s-2"}}`,
		`{"jsonrpc":"2.0","id":4,"result":{"sessionId":"`+resumeID+`"}}`,
	)
	if tc.mutateCallerSlice {
		// Mutate caller slice after binding to prove the client cloned it.
		for i := range callerSlice {
			callerSlice[i] = "/mutated" + callerSlice[i]
		}
	}

	if err := c.Open(t.Context(), ""); err != nil {
		t.Fatalf("Open() error = %v", err)
	}
	if err := c.NewSession(t.Context()); err != nil {
		t.Fatalf("NewSession() error = %v", err)
	}
	if err := c.Resume(t.Context(), resumeID); err != nil {
		t.Fatalf("Resume() error = %v", err)
	}

	frames := decodeFrames(t, out.Bytes())
	if len(frames) != 4 {
		t.Fatalf("sent %d frames, want 4", len(frames))
	}
	assertSessionParams(t, frames[1], "session/new", "", tc.ws.CWD, tc.ws.AdditionalDirectories)
	assertSessionParams(t, frames[2], "session/new", "", tc.ws.CWD, tc.ws.AdditionalDirectories)
	assertSessionParams(t, frames[3], "session/resume", resumeID, tc.ws.CWD, tc.ws.AdditionalDirectories)
}

func runWorkspaceLifecycle(t *testing.T, newResumeName, signInName string, tc workspaceLifecycleCase) {
	t.Helper()

	t.Run(newResumeName, func(t *testing.T) {
		assertNewAndResumeLifecycle(t, tc)
	})

	t.Run("openLoad_and_fallbackLoad", func(t *testing.T) {
		init := `{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1,"agentCapabilities":{"loadSession":true,"sessionCapabilities":{}}}}`
		if tc.supportAdditional {
			init = `{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1,"agentCapabilities":{"loadSession":true,"sessionCapabilities":{"additionalDirectories":{}}}}}`
		}
		c, out := newWorkspaceClient(t, tc.ws,
			init,
			`{"jsonrpc":"2.0","id":2,"result":{"sessionId":"s-loaded"}}`,
			`{"jsonrpc":"2.0","id":3,"result":{"sessionId":"s-fb"}}`,
		)

		if err := c.Open(t.Context(), "s-loaded"); err != nil {
			t.Fatalf("Open(session) error = %v", err)
		}
		if err := c.Resume(t.Context(), "s-fb"); err != nil {
			t.Fatalf("Resume(fallback) error = %v", err)
		}

		frames := decodeFrames(t, out.Bytes())
		if len(frames) != 3 {
			t.Fatalf("sent %d frames, want 3", len(frames))
		}
		assertSessionParams(t, frames[1], "session/load", "s-loaded", tc.ws.CWD, tc.ws.AdditionalDirectories)
		assertSessionParams(t, frames[2], "session/load", "s-fb", tc.ws.CWD, tc.ws.AdditionalDirectories)
	})

	t.Run(signInName, func(t *testing.T) {
		init := `{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1,"agentCapabilities":{},"authMethods":[{"id":"oauth-personal"}]}}`
		if tc.supportAdditional {
			init = `{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1,"agentCapabilities":{"sessionCapabilities":{"additionalDirectories":{}}},"authMethods":[{"id":"oauth-personal"}]}}`
		}
		c, out := newWorkspaceClient(t, tc.ws,
			init,
			`{"jsonrpc":"2.0","id":2,"error":{"code":401}}`,
			`{"jsonrpc":"2.0","id":3,"result":{}}`,
			`{"jsonrpc":"2.0","id":4,"result":{"sessionId":"s-authed"}}`,
		)

		if err := c.Open(t.Context(), ""); err != acp.ErrSignIn {
			t.Fatalf("Open() error = %v, want ErrSignIn", err)
		}
		if err := c.SignIn(t.Context()); err != nil {
			t.Fatalf("SignIn() error = %v", err)
		}

		frames := decodeFrames(t, out.Bytes())
		if len(frames) != 4 {
			t.Fatalf("sent %d frames, want 4", len(frames))
		}
		assertSessionParams(t, frames[1], "session/new", "", tc.ws.CWD, tc.ws.AdditionalDirectories)
		assertSessionParams(t, frames[3], "session/new", "", tc.ws.CWD, tc.ws.AdditionalDirectories)
	})
}

func TestWorkspaceBoundCWDAcrossLifecycle(t *testing.T) {
	runWorkspaceLifecycle(t, "new_newAgain_resume", "signin_keeps_bound_cwd", workspaceLifecycleCase{
		ws: acp.Workspace{CWD: "/home/dev/Dự án Việt/my app"},
	})
}

type noIOStream struct{ t *testing.T }

func (s noIOStream) Read([]byte) (int, error) {
	s.t.Helper()
	s.t.Fatal("unexpected Read before workspace validation")
	return 0, io.EOF
}

func (s noIOStream) Write([]byte) (int, error) {
	s.t.Helper()
	s.t.Fatal("unexpected Write before workspace validation")
	return 0, io.ErrClosedPipe
}

func (s noIOStream) Close() error {
	s.t.Helper()
	s.t.Fatal("unexpected Close on rejected workspace")
	return nil
}

func TestWorkspaceValidationBeforeWireIO(t *testing.T) {
	invalid := []struct {
		name string
		ws   acp.Workspace
	}{
		{name: "empty", ws: acp.Workspace{CWD: ""}},
		{name: "relative_word", ws: acp.Workspace{CWD: "workspace"}},
		{name: "relative_sub", ws: acp.Workspace{CWD: "a/b"}},
		{name: "relative_dot", ws: acp.Workspace{CWD: "./repo"}},
		{name: "relative_dotdot", ws: acp.Workspace{CWD: "../repo"}},
		{name: "relative_tilde", ws: acp.Workspace{CWD: "~/repo"}},
		{name: "windows_drive", ws: acp.Workspace{CWD: "C:/repo"}},
		{name: "windows_backslash", ws: acp.Workspace{CWD: `\repo`}},
		{name: "leading_space", ws: acp.Workspace{CWD: " /repo"}},
		{name: "traversal_root", ws: acp.Workspace{CWD: "/.."}},
		{name: "traversal_mid", ws: acp.Workspace{CWD: "/home/dev/../other"}},
		{name: "traversal_end", ws: acp.Workspace{CWD: "/home/dev/.."}},
		{name: "non_clean_trailing_slash", ws: acp.Workspace{CWD: "/home/dev/"}},
		{name: "non_clean_double_root", ws: acp.Workspace{CWD: "//"}},
		{name: "non_clean_leading_double_slash", ws: acp.Workspace{CWD: "//home/dev"}},
		{name: "non_clean_inner_double_slash", ws: acp.Workspace{CWD: "/home//dev"}},
		{name: "non_clean_root_dot", ws: acp.Workspace{CWD: "/."}},
		{name: "non_clean_mid_dot", ws: acp.Workspace{CWD: "/home/./dev"}},
		{name: "non_clean_end_dot", ws: acp.Workspace{CWD: "/home/dev/."}},
		{name: "nul_byte", ws: acp.Workspace{CWD: "/home/dev\x00/repo"}},
		{name: "control_lf", ws: acp.Workspace{CWD: "/home/dev\n/repo"}},
		{name: "control_cr", ws: acp.Workspace{CWD: "/home/dev\r/repo"}},
		{name: "control_tab", ws: acp.Workspace{CWD: "/home/dev\t/repo"}},
		{name: "control_esc", ws: acp.Workspace{CWD: "/home/dev\x1b/repo"}},
		{name: "control_del", ws: acp.Workspace{CWD: "/home/dev\x7f/repo"}},
		{name: "control_c1", ws: acp.Workspace{CWD: "/home/dev\u0085/repo"}},
		{name: "invalid_utf8_ff", ws: acp.Workspace{CWD: "/home/dev/\xff/repo"}},
		{name: "invalid_utf8_seq", ws: acp.Workspace{CWD: "/home/dev/\xc3\x28/repo"}},
		{name: "extra_empty", ws: acp.Workspace{CWD: "/repo", AdditionalDirectories: []string{""}}},
		{name: "extra_relative", ws: acp.Workspace{CWD: "/repo", AdditionalDirectories: []string{"lib"}}},
		{name: "extra_traversal", ws: acp.Workspace{CWD: "/repo", AdditionalDirectories: []string{"/a/../b"}}},
		{name: "extra_non_clean", ws: acp.Workspace{CWD: "/repo", AdditionalDirectories: []string{"/lib/"}}},
		{name: "extra_nul", ws: acp.Workspace{CWD: "/repo", AdditionalDirectories: []string{"/lib\x00"}}},
		{name: "extra_control", ws: acp.Workspace{CWD: "/repo", AdditionalDirectories: []string{"/lib\n"}}},
		{name: "extra_invalid_utf8", ws: acp.Workspace{CWD: "/repo", AdditionalDirectories: []string{"/lib/\xff"}}},
		{name: "extra_mixed_valid_and_invalid", ws: acp.Workspace{CWD: "/repo", AdditionalDirectories: []string{"/good", "/bad/"}}},
		{name: "extra_duplicate", ws: acp.Workspace{CWD: "/repo", AdditionalDirectories: []string{"/lib", "/other", "/lib"}}},
		{name: "extra_primary_as_extra", ws: acp.Workspace{CWD: "/repo", AdditionalDirectories: []string{"/lib", "/repo"}}},
	}

	for _, tc := range invalid {
		t.Run("reject/"+tc.name, func(t *testing.T) {
			stream := noIOStream{t: t}
			c, err := acp.NewWithWorkspace(stream, stream, tc.ws)
			if !errors.Is(err, acp.ErrInvalidWorkspace) {
				t.Fatalf("NewWithWorkspace(%+v) error = %v, want ErrInvalidWorkspace", tc.ws, err)
			}
			if c != nil {
				t.Fatalf("NewWithWorkspace(%+v) returned non-nil client on error", tc.ws)
			}
		})
	}

	valid := []struct {
		name string
		ws   acp.Workspace
	}{
		{name: "root", ws: acp.Workspace{CWD: "/"}},
		{name: "nonexistent_spaces_unicode", ws: acp.Workspace{CWD: "/nonexistent/Dự án Việt/my app/  spaced  "}},
		{name: "hidden_and_double_dots_in_name", ws: acp.Workspace{CWD: "/home/dev/.config/v1..2/..notes"}},
		{name: "empty_additional_slice", ws: acp.Workspace{CWD: "/repo", AdditionalDirectories: []string{}}},
		{name: "multi_root_unicode", ws: acp.Workspace{CWD: "/repo", AdditionalDirectories: []string{"/repo/sub", "/shared/Thư viện 1"}}},
	}

	for _, tc := range valid {
		t.Run("accept/"+tc.name, func(t *testing.T) {
			stream := noIOStream{t: t}
			c, err := acp.NewWithWorkspace(stream, stream, tc.ws)
			if err != nil {
				t.Fatalf("NewWithWorkspace(%+v) error = %v, want nil", tc.ws, err)
			}
			if c == nil {
				t.Fatalf("NewWithWorkspace(%+v) returned nil client", tc.ws)
			}
		})
	}
}

func TestWorkspaceAdditionalDirectoriesWireLifecycle(t *testing.T) {
	const customCWD = "/home/dev/Dự án chính"
	wantExtra := []string{"/home/dev/Thư viện B", "/home/dev/lib A"}

	runWorkspaceLifecycle(t, "new_newAgain_resume_and_clone", "signin_resends_additionalDirectories", workspaceLifecycleCase{
		ws:                acp.Workspace{CWD: customCWD, AdditionalDirectories: wantExtra},
		supportAdditional: true,
		mutateCallerSlice: true,
	})

	for _, tc := range []struct {
		name string
		dirs []string
	}{
		{name: "nil_slice", dirs: nil},
		{name: "empty_slice", dirs: []string{}},
	} {
		t.Run("omitted_when_empty/"+tc.name, func(t *testing.T) {
			assertNewAndResumeLifecycle(t, workspaceLifecycleCase{
				ws:                acp.Workspace{CWD: customCWD, AdditionalDirectories: tc.dirs},
				supportAdditional: true,
				resumeID:          "s-res",
			})
		})
	}
}

func TestWorkspaceAdditionalDirectoriesRequiresCapability(t *testing.T) {
	cases := []struct {
		name      string
		agentCaps string
		session   string
	}{
		{
			name:      "open_new_missing_flag",
			agentCaps: `{"loadSession":true,"sessionCapabilities":{"resume":{}}}`,
		},
		{
			name:      "open_load_missing_flag",
			agentCaps: `{"loadSession":true,"sessionCapabilities":{"resume":{}}}`,
			session:   "s-existing",
		},
		{
			name:      "open_load_without_loadSession_still_reports_unsupported",
			agentCaps: `{"loadSession":false,"sessionCapabilities":{}}`,
			session:   "s-existing",
		},
		{
			name:      "malformed_bool_flag",
			agentCaps: `{"loadSession":true,"sessionCapabilities":{"resume":{},"additionalDirectories":true}}`,
		},
		{
			name:      "malformed_null_flag",
			agentCaps: `{"loadSession":true,"sessionCapabilities":{"resume":{},"additionalDirectories":null}}`,
		},
		{
			name:      "malformed_array_flag",
			agentCaps: `{"loadSession":true,"sessionCapabilities":{"resume":{},"additionalDirectories":[]}}`,
		},
		{
			name:      "absent_sessionCapabilities",
			agentCaps: `{"loadSession":true}`,
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			init := `{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1,"agentCapabilities":` + tc.agentCaps + `,"authMethods":[{"id":"oauth-personal"}]}}`
			out := &writeBuffer{}
			// Supply follow-up replies so any unintended RPC would succeed instead of masking itself as EOF.
			c, err := acp.NewWithWorkspace(makeReplies(
				init,
				`{"jsonrpc":"2.0","id":2,"result":{"sessionId":"s-bad"}}`,
				`{"jsonrpc":"2.0","id":3,"result":{"sessionId":"s-bad2"}}`,
				`{"jsonrpc":"2.0","id":4,"result":{}}`,
			), out, acp.Workspace{
				CWD:                   "/home/dev/repo",
				AdditionalDirectories: []string{"/home/dev/extra"},
			})
			if err != nil {
				t.Fatalf("NewWithWorkspace() error = %v", err)
			}
			t.Cleanup(c.Close)

			err = c.Open(t.Context(), tc.session)
			if !errors.Is(err, acp.ErrAdditionalDirectoriesUnsupported) || !errors.Is(err, errors.ErrUnsupported) {
				t.Fatalf("Open(%q) error = %v, want ErrAdditionalDirectoriesUnsupported", tc.session, err)
			}
			if c.Capabilities().AdditionalDirectories {
				t.Fatalf("Capabilities().AdditionalDirectories = true, want false")
			}
			if got := c.SessionID(); got != "" {
				t.Fatalf("SessionID() = %q, want empty", got)
			}

			// Later attempts on the same failed client must also fail with no further RPCs.
			for _, attempt := range []struct {
				label string
				call  func() error
			}{
				{label: "NewSession", call: func() error { return c.NewSession(t.Context()) }},
				{label: "Resume", call: func() error { return c.Resume(t.Context(), "s-old") }},
				{label: "Open_new", call: func() error { return c.Open(t.Context(), "") }},
				{label: "Open_load", call: func() error { return c.Open(t.Context(), "s-old") }},
				{label: "SignIn", call: func() error { return c.SignIn(t.Context()) }},
			} {
				if err := attempt.call(); !errors.Is(err, acp.ErrAdditionalDirectoriesUnsupported) {
					t.Fatalf("%s() after unsupported Open error = %v, want ErrAdditionalDirectoriesUnsupported", attempt.label, err)
				}
			}

			frames := decodeFrames(t, out.Bytes())
			if len(frames) != 1 || frames[0].Method != "initialize" {
				t.Fatalf("sent %d frames (%+v), want only initialize", len(frames), frames)
			}
			if got := c.SessionID(); got != "" {
				t.Fatalf("SessionID() after later attempts = %q, want empty", got)
			}
		})
	}
}

func TestWorkspaceDefaultClientAndCrossClientIsolation(t *testing.T) {
	t.Run("default_new_stays_workspace", func(t *testing.T) {
		c, out, err := openWithInit(
			t,
			`{"protocolVersion":1,"agentCapabilities":{"loadSession":true,"sessionCapabilities":{"resume":{},"additionalDirectories":{}}}}`,
			`{"jsonrpc":"2.0","id":3,"result":{"sessionId":"s-2"}}`,
			`{"jsonrpc":"2.0","id":4,"result":{"sessionId":"s-res"}}`,
		)
		if err != nil {
			t.Fatalf("openWithInit() error = %v", err)
		}
		if err := c.NewSession(t.Context()); err != nil {
			t.Fatalf("NewSession() error = %v", err)
		}
		if err := c.Resume(t.Context(), "s-res"); err != nil {
			t.Fatalf("Resume() error = %v", err)
		}
		frames := decodeFrames(t, out.Bytes())
		if len(frames) != 4 {
			t.Fatalf("sent %d frames, want 4", len(frames))
		}
		assertSessionParams(t, frames[1], "session/new", "", "/workspace", nil)
		assertSessionParams(t, frames[2], "session/new", "", "/workspace", nil)
		assertSessionParams(t, frames[3], "session/resume", "s-res", "/workspace", nil)
	})

	t.Run("no_cross_client_bleed", func(t *testing.T) {
		specs := []struct {
			name       string
			useDefault bool
			ws         acp.Workspace
			wantCWD    string
		}{
			{name: "default", useDefault: true, wantCWD: "/workspace"},
			{name: "single_a", ws: acp.Workspace{CWD: "/home/dev/repo A"}, wantCWD: "/home/dev/repo A"},
			{name: "multi_b", ws: acp.Workspace{CWD: "/home/dev/repo B", AdditionalDirectories: []string{"/shared/2", "/shared/1"}}, wantCWD: "/home/dev/repo B"},
			{name: "multi_c", ws: acp.Workspace{CWD: "/home/dev/repo C", AdditionalDirectories: []string{"/shared/1", "/shared/3"}}, wantCWD: "/home/dev/repo C"},
		}

		init := `{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1,"agentCapabilities":{"loadSession":true,"sessionCapabilities":{"resume":{},"additionalDirectories":{}}}}}`
		var wg sync.WaitGroup
		outs := make([]*writeBuffer, len(specs))
		errs := make([]error, len(specs))

		for i, sp := range specs {
			outs[i] = &writeBuffer{}
			in := makeReplies(
				init,
				`{"jsonrpc":"2.0","id":2,"result":{"sessionId":"s-1"}}`,
				`{"jsonrpc":"2.0","id":3,"result":{"sessionId":"s-2"}}`,
				`{"jsonrpc":"2.0","id":4,"result":{"sessionId":"s-old"}}`,
			)
			var c *acp.Client
			if sp.useDefault {
				c = acp.New(in, outs[i])
			} else {
				var err error
				c, err = acp.NewWithWorkspace(in, outs[i], sp.ws)
				if err != nil {
					t.Fatalf("%s: NewWithWorkspace() error = %v", sp.name, err)
				}
			}
			t.Cleanup(c.Close)

			wg.Add(1)
			go func(idx int, client *acp.Client) {
				defer wg.Done()
				if err := client.Open(t.Context(), ""); err != nil {
					errs[idx] = err
					return
				}
				if err := client.NewSession(t.Context()); err != nil {
					errs[idx] = err
					return
				}
				errs[idx] = client.Resume(t.Context(), "s-old")
			}(i, c)
		}
		wg.Wait()

		for i, sp := range specs {
			if errs[i] != nil {
				t.Fatalf("%s: session flow error = %v", sp.name, errs[i])
			}
			frames := decodeFrames(t, outs[i].Bytes())
			if len(frames) != 4 {
				t.Fatalf("%s: sent %d frames, want 4", sp.name, len(frames))
			}
			assertSessionParams(t, frames[1], "session/new", "", sp.wantCWD, sp.ws.AdditionalDirectories)
			assertSessionParams(t, frames[2], "session/new", "", sp.wantCWD, sp.ws.AdditionalDirectories)
			assertSessionParams(t, frames[3], "session/resume", "s-old", sp.wantCWD, sp.ws.AdditionalDirectories)
		}
	})
}

func TestWorkspaceSessionMismatchRejected(t *testing.T) {
	cases := []struct {
		name       string
		ws         acp.Workspace
		init       string
		openSess   string
		resumeSess string
		replies    []string
		wantMethod string
	}{
		{
			name:       "open_new_empty_session_id",
			ws:         acp.Workspace{CWD: "/home/dev/repo"},
			init:       `{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1,"agentCapabilities":{}}}`,
			replies:    []string{`{"jsonrpc":"2.0","id":2,"result":{"sessionId":""}}`},
			wantMethod: "session/new",
		},
		{
			name:       "open_load_mismatched_session_id",
			ws:         acp.Workspace{CWD: "/home/dev/repo", AdditionalDirectories: []string{"/home/dev/extra"}},
			init:       `{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1,"agentCapabilities":{"loadSession":true,"sessionCapabilities":{"additionalDirectories":{}}}}}`,
			openSess:   "s-want",
			replies:    []string{`{"jsonrpc":"2.0","id":2,"result":{"sessionId":"s-other"}}`},
			wantMethod: "session/load",
		},
		{
			name:       "resume_mismatched_session_id",
			ws:         acp.Workspace{CWD: "/home/dev/repo", AdditionalDirectories: []string{"/home/dev/extra"}},
			init:       `{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1,"agentCapabilities":{"sessionCapabilities":{"resume":{},"additionalDirectories":{}}}}}`,
			resumeSess: "s-want",
			replies: []string{
				`{"jsonrpc":"2.0","id":2,"result":{"sessionId":"s-open"}}`,
				`{"jsonrpc":"2.0","id":3,"result":{"sessionId":"s-other"}}`,
			},
			wantMethod: "session/resume",
		},
		{
			name:       "fallback_load_mismatched_session_id",
			ws:         acp.Workspace{CWD: "/home/dev/repo", AdditionalDirectories: []string{"/home/dev/extra"}},
			init:       `{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1,"agentCapabilities":{"loadSession":true,"sessionCapabilities":{"additionalDirectories":{}}}}}`,
			resumeSess: "s-want",
			replies: []string{
				`{"jsonrpc":"2.0","id":2,"result":{"sessionId":"s-open"}}`,
				`{"jsonrpc":"2.0","id":3,"result":{"sessionId":"s-other"}}`,
			},
			wantMethod: "session/load",
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			out := &writeBuffer{}
			allReplies := append([]string{tc.init}, tc.replies...)
			c, err := acp.NewWithWorkspace(makeReplies(allReplies...), out, tc.ws)
			if err != nil {
				t.Fatalf("NewWithWorkspace() error = %v", err)
			}
			t.Cleanup(c.Close)

			var gotErr error
			if tc.resumeSess == "" {
				gotErr = c.Open(t.Context(), tc.openSess)
			} else {
				if err := c.Open(t.Context(), ""); err != nil {
					t.Fatalf("Open() setup error = %v", err)
				}
				gotErr = c.Resume(t.Context(), tc.resumeSess)
			}

			if !errors.Is(gotErr, acp.ErrProtocol) {
				t.Fatalf("error = %v, want ErrProtocol", gotErr)
			}
			if got := c.SessionID(); got != "" {
				t.Fatalf("SessionID() = %q, want empty", got)
			}
			if got := c.FailureStage(); got != "result" {
				t.Fatalf("FailureStage() = %q, want result", got)
			}

			frames := decodeFrames(t, out.Bytes())
			last := frames[len(frames)-1]
			wantSess := tc.openSess
			if tc.resumeSess != "" {
				wantSess = tc.resumeSess
			}
			assertSessionParams(t, last, tc.wantMethod, wantSess, tc.ws.CWD, tc.ws.AdditionalDirectories)
		})
	}
}
