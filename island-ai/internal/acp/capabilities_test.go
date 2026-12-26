package acp_test

import (
	"bufio"
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"strings"
	"testing"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
)

type writeBuffer struct {
	bytes.Buffer
}

func (*writeBuffer) Close() error { return nil }

type rpcRequest struct {
	Method string `json:"method"`
	Params struct {
		SessionID string `json:"sessionId"`
	} `json:"params"`
}

func openWithInit(t *testing.T, initResult string, extraReplies ...string) (*acp.Client, *writeBuffer, error) {
	t.Helper()
	var lines strings.Builder
	lines.WriteString(`{"jsonrpc":"2.0","id":1,"result":` + initResult + "}\n")
	lines.WriteString(`{"jsonrpc":"2.0","id":2,"result":{"sessionId":"s-new"}}` + "\n")
	for _, reply := range extraReplies {
		lines.WriteString(reply + "\n")
	}
	out := &writeBuffer{}
	c := acp.New(io.NopCloser(strings.NewReader(lines.String())), out)
	t.Cleanup(c.Close)
	err := c.Open(t.Context(), "")
	return c, out, err
}

func sentRequests(t *testing.T, raw []byte) []rpcRequest {
	t.Helper()
	var reqs []rpcRequest
	sc := bufio.NewScanner(bytes.NewReader(raw))
	for sc.Scan() {
		var req rpcRequest
		if err := json.Unmarshal(sc.Bytes(), &req); err != nil {
			t.Fatalf("unmarshal outgoing frame %q: %v", sc.Text(), err)
		}
		reqs = append(reqs, req)
	}
	if err := sc.Err(); err != nil {
		t.Fatalf("scan outgoing frames: %v", err)
	}
	return reqs
}

func TestResumeCapabilityRequiresJSONObject(t *testing.T) {
	cases := []struct {
		name       string
		agentCaps  string
		wantResume bool
	}{
		{
			name:       "empty_object",
			agentCaps:  `{"sessionCapabilities":{"resume":{}}}`,
			wantResume: true,
		},
		{
			name:       "object_with_future_fields",
			agentCaps:  `{"sessionCapabilities":{"resume":{"mode":"fast","nested":{"v":2}}}}`,
			wantResume: true,
		},
		{
			name:       "null",
			agentCaps:  `{"sessionCapabilities":{"resume":null}}`,
			wantResume: false,
		},
		{
			name:       "bool_true",
			agentCaps:  `{"sessionCapabilities":{"resume":true}}`,
			wantResume: false,
		},
		{
			name:       "bool_false",
			agentCaps:  `{"sessionCapabilities":{"resume":false}}`,
			wantResume: false,
		},
		{
			name:       "string_nonempty",
			agentCaps:  `{"sessionCapabilities":{"resume":"yes"}}`,
			wantResume: false,
		},
		{
			name:       "string_empty",
			agentCaps:  `{"sessionCapabilities":{"resume":""}}`,
			wantResume: false,
		},
		{
			name:       "string_object_like",
			agentCaps:  `{"sessionCapabilities":{"resume":"{}"}}`,
			wantResume: false,
		},
		{
			name:       "number_one",
			agentCaps:  `{"sessionCapabilities":{"resume":1}}`,
			wantResume: false,
		},
		{
			name:       "number_zero",
			agentCaps:  `{"sessionCapabilities":{"resume":0}}`,
			wantResume: false,
		},
		{
			name:       "array_empty",
			agentCaps:  `{"sessionCapabilities":{"resume":[]}}`,
			wantResume: false,
		},
		{
			name:       "array_with_object",
			agentCaps:  `{"sessionCapabilities":{"resume":[{}]}}`,
			wantResume: false,
		},
		{
			name:       "missing_key",
			agentCaps:  `{"sessionCapabilities":{}}`,
			wantResume: false,
		},
		{
			name:       "missing_session_capabilities",
			agentCaps:  `{}`,
			wantResume: false,
		},
		{
			name:       "wrong_case_pascal",
			agentCaps:  `{"sessionCapabilities":{"Resume":{}}}`,
			wantResume: false,
		},
		{
			name:       "wrong_case_upper",
			agentCaps:  `{"sessionCapabilities":{"RESUME":{}}}`,
			wantResume: false,
		},
		{
			name:       "spelling_variant_snake",
			agentCaps:  `{"sessionCapabilities":{"resume_session":{}}}`,
			wantResume: false,
		},
		{
			name:       "spelling_variant_camel",
			agentCaps:  `{"sessionCapabilities":{"resumeSession":{}}}`,
			wantResume: false,
		},
		{
			name:       "container_wrong_case",
			agentCaps:  `{"SessionCapabilities":{"resume":{}}}`,
			wantResume: false,
		},
		{
			name:       "container_snake_case",
			agentCaps:  `{"session_capabilities":{"resume":{}}}`,
			wantResume: false,
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			initResult := `{"protocolVersion":1,"agentCapabilities":` + tc.agentCaps + `}`
			c, _, err := openWithInit(t, initResult)
			if err != nil {
				t.Fatalf("Open() error = %v, want nil", err)
			}
			if got := c.Capabilities().Resume; got != tc.wantResume {
				t.Fatalf("Capabilities().Resume = %v, want %v", got, tc.wantResume)
			}
		})
	}
}

func TestResumeWireFallback(t *testing.T) {
	t.Run("malformed_resume_with_loadSession_falls_back_to_session_load", func(t *testing.T) {
		initResult := `{"protocolVersion":1,"agentCapabilities":{"loadSession":true,"sessionCapabilities":{"resume":true}}}`
		c, out, err := openWithInit(t, initResult, `{"jsonrpc":"2.0","id":3,"result":{"sessionId":"s-prev"}}`)
		if err != nil {
			t.Fatalf("Open() error = %v, want nil", err)
		}
		if c.Capabilities().Resume {
			t.Fatalf("Capabilities().Resume = true, want false")
		}
		if !c.Capabilities().LoadSession {
			t.Fatalf("Capabilities().LoadSession = false, want true")
		}
		if err := c.Resume(t.Context(), "s-prev"); err != nil {
			t.Fatalf("Resume() error = %v, want nil", err)
		}
		if got := c.SessionID(); got != "s-prev" {
			t.Fatalf("SessionID() = %q, want %q", got, "s-prev")
		}
		reqs := sentRequests(t, out.Bytes())
		if len(reqs) != 3 {
			t.Fatalf("sent %d requests (%+v), want 3", len(reqs), reqs)
		}
		if reqs[2].Method != "session/load" || reqs[2].Params.SessionID != "s-prev" {
			t.Fatalf("3rd request = %+v, want method session/load sessionId s-prev", reqs[2])
		}
	})

	t.Run("malformed_resume_without_loadSession_returns_ErrSessionGone", func(t *testing.T) {
		initResult := `{"protocolVersion":1,"agentCapabilities":{"loadSession":false,"sessionCapabilities":{"resume":true}}}`
		c, out, err := openWithInit(t, initResult)
		if err != nil {
			t.Fatalf("Open() error = %v, want nil", err)
		}
		if c.Capabilities().Resume {
			t.Fatalf("Capabilities().Resume = true, want false")
		}
		err = c.Resume(t.Context(), "s-prev")
		if !errors.Is(err, acp.ErrSessionGone) {
			t.Fatalf("Resume() error = %v, want %v", err, acp.ErrSessionGone)
		}
		reqs := sentRequests(t, out.Bytes())
		if len(reqs) != 2 {
			t.Fatalf("sent %d requests (%+v), want only initialize and session/new", len(reqs), reqs)
		}
	})

	t.Run("valid_resume_object_uses_session_resume", func(t *testing.T) {
		initResult := `{"protocolVersion":1,"agentCapabilities":{"loadSession":true,"sessionCapabilities":{"resume":{"future":1}}}}`
		c, out, err := openWithInit(t, initResult, `{"jsonrpc":"2.0","id":3,"result":{"sessionId":"s-prev"}}`)
		if err != nil {
			t.Fatalf("Open() error = %v, want nil", err)
		}
		if !c.Capabilities().Resume {
			t.Fatalf("Capabilities().Resume = false, want true")
		}
		if err := c.Resume(t.Context(), "s-prev"); err != nil {
			t.Fatalf("Resume() error = %v, want nil", err)
		}
		reqs := sentRequests(t, out.Bytes())
		if len(reqs) != 3 {
			t.Fatalf("sent %d requests (%+v), want 3", len(reqs), reqs)
		}
		if reqs[2].Method != "session/resume" || reqs[2].Params.SessionID != "s-prev" {
			t.Fatalf("3rd request = %+v, want method session/resume sessionId s-prev", reqs[2])
		}
	})

	t.Run("valid_resume_object_without_loadSession_uses_session_resume", func(t *testing.T) {
		initResult := `{"protocolVersion":1,"agentCapabilities":{"loadSession":false,"sessionCapabilities":{"resume":{}}}}`
		c, out, err := openWithInit(t, initResult, `{"jsonrpc":"2.0","id":3,"result":{"sessionId":"s-prev"}}`)
		if err != nil {
			t.Fatalf("Open() error = %v, want nil", err)
		}
		if !c.Capabilities().Resume || c.Capabilities().LoadSession {
			t.Fatalf("Capabilities() = %+v, want Resume=true LoadSession=false", c.Capabilities())
		}
		if err := c.Resume(t.Context(), "s-prev"); err != nil {
			t.Fatalf("Resume() error = %v, want nil", err)
		}
		reqs := sentRequests(t, out.Bytes())
		if len(reqs) != 3 || reqs[2].Method != "session/resume" || reqs[2].Params.SessionID != "s-prev" {
			t.Fatalf("requests = %+v, want 3rd request session/resume for s-prev", reqs)
		}
	})

	t.Run("malformed_container_with_loadSession_falls_back_to_session_load", func(t *testing.T) {
		initResult := `{"protocolVersion":1,"agentCapabilities":{"loadSession":true,"sessionCapabilities":"bad"}}`
		c, out, err := openWithInit(t, initResult, `{"jsonrpc":"2.0","id":3,"result":{"sessionId":"s-prev"}}`)
		if err != nil {
			t.Fatalf("Open() error = %v, want nil", err)
		}
		if err := c.Resume(t.Context(), "s-prev"); err != nil {
			t.Fatalf("Resume() error = %v, want nil", err)
		}
		reqs := sentRequests(t, out.Bytes())
		if len(reqs) != 3 || reqs[2].Method != "session/load" {
			t.Fatalf("requests = %+v, want 3rd request session/load", reqs)
		}
	})

	t.Run("malformed_container_without_loadSession_returns_ErrSessionGone", func(t *testing.T) {
		initResult := `{"protocolVersion":1,"agentCapabilities":{"loadSession":false,"sessionCapabilities":true}}`
		c, out, err := openWithInit(t, initResult)
		if err != nil {
			t.Fatalf("Open() error = %v, want nil", err)
		}
		err = c.Resume(t.Context(), "s-prev")
		if !errors.Is(err, acp.ErrSessionGone) {
			t.Fatalf("Resume() error = %v, want %v", err, acp.ErrSessionGone)
		}
		reqs := sentRequests(t, out.Bytes())
		if len(reqs) != 2 {
			t.Fatalf("sent %d requests (%+v), want 2", len(reqs), reqs)
		}
	})
}

func TestMalformedSessionCapabilitiesContainerIgnored(t *testing.T) {
	containers := []struct {
		name string
		raw  string
	}{
		{name: "null", raw: `null`},
		{name: "bool_true", raw: `true`},
		{name: "bool_false", raw: `false`},
		{name: "string", raw: `"resume"`},
		{name: "number", raw: `1`},
		{name: "array", raw: `["resume"]`},
	}

	for _, tc := range containers {
		t.Run(tc.name, func(t *testing.T) {
			initResult := `{"protocolVersion":1,"agentCapabilities":{"loadSession":true,"promptCapabilities":{"image":true,"audio":true,"embeddedContext":true},"sessionCapabilities":` + tc.raw + `}}`
			c, _, err := openWithInit(t, initResult)
			if err != nil {
				t.Fatalf("Open() error = %v, want nil (malformed sessionCapabilities must be ignored)", err)
			}
			caps := c.Capabilities()
			if !caps.LoadSession || !caps.Image || !caps.Audio || !caps.Embedded {
				t.Fatalf("sibling capabilities lost: %+v", caps)
			}
			if caps.Resume || caps.List || caps.Fork || caps.Close || caps.AdditionalDirectories {
				t.Fatalf("session capabilities unexpectedly set: %+v", caps)
			}
		})
	}
}

func TestLoadSessionRemainsBoolean(t *testing.T) {
	t.Run("true", func(t *testing.T) {
		c, _, err := openWithInit(t, `{"protocolVersion":1,"agentCapabilities":{"loadSession":true}}`)
		if err != nil {
			t.Fatalf("Open() error = %v, want nil", err)
		}
		if !c.Capabilities().LoadSession {
			t.Fatalf("LoadSession = false, want true")
		}
	})

	t.Run("false", func(t *testing.T) {
		c, _, err := openWithInit(t, `{"protocolVersion":1,"agentCapabilities":{"loadSession":false}}`)
		if err != nil {
			t.Fatalf("Open() error = %v, want nil", err)
		}
		if c.Capabilities().LoadSession {
			t.Fatalf("LoadSession = true, want false")
		}
	})

	t.Run("missing", func(t *testing.T) {
		c, _, err := openWithInit(t, `{"protocolVersion":1,"agentCapabilities":{}}`)
		if err != nil {
			t.Fatalf("Open() error = %v, want nil", err)
		}
		if c.Capabilities().LoadSession {
			t.Fatalf("LoadSession = true, want false")
		}
	})

	for _, tc := range []struct {
		name string
		raw  string
	}{
		{name: "object_rejected", raw: `{}`},
		{name: "string_rejected", raw: `"true"`},
		{name: "number_rejected", raw: `1`},
		{name: "array_rejected", raw: `[]`},
	} {
		t.Run(tc.name, func(t *testing.T) {
			_, _, err := openWithInit(t, `{"protocolVersion":1,"agentCapabilities":{"loadSession":`+tc.raw+`}}`)
			if !errors.Is(err, acp.ErrProtocol) {
				t.Fatalf("Open() error = %v, want %v", err, acp.ErrProtocol)
			}
		})
	}
}

var sessionCapFields = []string{"Resume", "List", "Fork", "Close", "AdditionalDirectories"}

func assertSessionFlags(t *testing.T, caps acp.Capabilities, want map[string]bool) {
	t.Helper()
	raw, err := json.Marshal(caps)
	if err != nil {
		t.Fatalf("marshal Capabilities: %v", err)
	}
	var got map[string]bool
	if err := json.Unmarshal(raw, &got); err != nil {
		t.Fatalf("unmarshal Capabilities: %v", err)
	}
	concrete := map[string]bool{
		"Resume":                caps.Resume,
		"List":                  caps.List,
		"Fork":                  caps.Fork,
		"Close":                 caps.Close,
		"AdditionalDirectories": caps.AdditionalDirectories,
	}
	for _, field := range sessionCapFields {
		val, ok := got[field]
		if !ok {
			t.Fatalf("Capabilities missing exported field %q (marshaled %s)", field, raw)
		}
		if val != want[field] {
			t.Fatalf("Capabilities.%s = %v, want %v (marshaled %s)", field, val, want[field], raw)
		}
		if concrete[field] != want[field] {
			t.Fatalf("concrete Capabilities.%s = %v, want %v", field, concrete[field], want[field])
		}
	}
}

func TestSessionCapabilitiesHandshake(t *testing.T) {
	cases := []struct {
		name     string
		init     string
		wantLoad bool
		want     map[string]bool
	}{
		{
			name:     "agy_1_6_4_all_five_empty_objects",
			init:     `{"protocolVersion":1,"agentInfo":{"name":"agy","version":"1.6.4"},"agentCapabilities":{"loadSession":true,"sessionCapabilities":{"resume":{},"list":{},"fork":{},"close":{},"additionalDirectories":{}}}}`,
			wantLoad: true,
			want: map[string]bool{
				"Resume":                true,
				"List":                  true,
				"Fork":                  true,
				"Close":                 true,
				"AdditionalDirectories": true,
			},
		},
		{
			name:     "all_five_with_future_fields",
			init:     `{"protocolVersion":1,"agentCapabilities":{"sessionCapabilities":{"resume":{"silent":true},"list":{"pageSize":50},"fork":{"shallow":false},"close":{"graceMs":1000},"additionalDirectories":{"max":4,"nested":{"ok":true}}}}}`,
			wantLoad: false,
			want: map[string]bool{
				"Resume":                true,
				"List":                  true,
				"Fork":                  true,
				"Close":                 true,
				"AdditionalDirectories": true,
			},
		},
		{
			name: "only_resume",
			init: `{"protocolVersion":1,"agentCapabilities":{"sessionCapabilities":{"resume":{}}}}`,
			want: map[string]bool{"Resume": true},
		},
		{
			name: "only_list",
			init: `{"protocolVersion":1,"agentCapabilities":{"sessionCapabilities":{"list":{}}}}`,
			want: map[string]bool{"List": true},
		},
		{
			name: "only_fork",
			init: `{"protocolVersion":1,"agentCapabilities":{"sessionCapabilities":{"fork":{}}}}`,
			want: map[string]bool{"Fork": true},
		},
		{
			name: "only_close",
			init: `{"protocolVersion":1,"agentCapabilities":{"sessionCapabilities":{"close":{}}}}`,
			want: map[string]bool{"Close": true},
		},
		{
			name: "only_additionalDirectories",
			init: `{"protocolVersion":1,"agentCapabilities":{"sessionCapabilities":{"additionalDirectories":{}}}}`,
			want: map[string]bool{"AdditionalDirectories": true},
		},
		{
			name: "partial_resume_and_close",
			init: `{"protocolVersion":1,"agentCapabilities":{"sessionCapabilities":{"resume":{},"close":{}}}}`,
			want: map[string]bool{"Resume": true, "Close": true},
		},
		{
			name: "partial_list_fork_additionalDirectories",
			init: `{"protocolVersion":1,"agentCapabilities":{"sessionCapabilities":{"list":{},"fork":{"v":1},"additionalDirectories":{}}}}`,
			want: map[string]bool{"List": true, "Fork": true, "AdditionalDirectories": true},
		},
		{
			name: "partial_mixed_valid_and_malformed",
			init: `{"protocolVersion":1,"agentCapabilities":{"sessionCapabilities":{"resume":true,"list":{},"fork":null,"close":{"v":2},"additionalDirectories":[]}}}`,
			want: map[string]bool{"List": true, "Close": true},
		},
		{
			name: "sibling_meta_does_not_enable_other_flags",
			init: `{"protocolVersion":1,"agentCapabilities":{"sessionCapabilities":{"resume":{"_meta":{"list":{},"fork":{},"close":{},"additionalDirectories":{}}}}}}`,
			want: map[string]bool{"Resume": true},
		},
		{
			name: "absent_agentCapabilities",
			init: `{"protocolVersion":1}`,
		},
		{
			name: "null_agentCapabilities",
			init: `{"protocolVersion":1,"agentCapabilities":null}`,
		},
		{
			name:     "absent_sessionCapabilities",
			init:     `{"protocolVersion":1,"agentCapabilities":{"loadSession":true}}`,
			wantLoad: true,
		},
		{
			name:     "empty_sessionCapabilities",
			init:     `{"protocolVersion":1,"agentCapabilities":{"loadSession":true,"sessionCapabilities":{}}}`,
			wantLoad: true,
		},
		{
			name:     "malformed_container_array",
			init:     `{"protocolVersion":1,"agentCapabilities":{"loadSession":true,"sessionCapabilities":["list","fork","close","additionalDirectories"]}}`,
			wantLoad: true,
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			c, _, err := openWithInit(t, tc.init)
			if err != nil {
				t.Fatalf("Open() error = %v, want nil", err)
			}
			caps := c.Capabilities()
			if caps.LoadSession != tc.wantLoad {
				t.Fatalf("Capabilities().LoadSession = %v, want %v", caps.LoadSession, tc.wantLoad)
			}
			assertSessionFlags(t, caps, tc.want)
		})
	}
}

func TestSessionCapabilitiesRejectMalformedValues(t *testing.T) {
	keys := []string{"resume", "list", "fork", "close", "additionalDirectories"}
	badValues := []struct {
		name string
		raw  string
	}{
		{name: "null", raw: `null`},
		{name: "bool_true", raw: `true`},
		{name: "bool_false", raw: `false`},
		{name: "string_empty", raw: `""`},
		{name: "string_nonempty", raw: `"yes"`},
		{name: "string_object_like", raw: `"{}"`},
		{name: "number_zero", raw: `0`},
		{name: "number_one", raw: `1`},
		{name: "array_empty", raw: `[]`},
		{name: "array_with_object", raw: `[{}]`},
	}

	for _, key := range keys {
		for _, val := range badValues {
			t.Run(key+"/"+val.name, func(t *testing.T) {
				initResult := `{"protocolVersion":1,"agentCapabilities":{"sessionCapabilities":{"` + key + `":` + val.raw + `}}}`
				c, _, err := openWithInit(t, initResult)
				if err != nil {
					t.Fatalf("Open() error = %v, want nil", err)
				}
				assertSessionFlags(t, c.Capabilities(), nil)
			})
		}
	}
}

func TestSessionCapabilitiesNoGuessing(t *testing.T) {
	cases := []struct {
		name string
		init string
	}{
		{
			name: "agent_version_and_loadSession_do_not_imply_session_caps",
			init: `{"protocolVersion":1,"agentInfo":{"name":"agy","version":"1.6.4"},"agentCapabilities":{"loadSession":true}}`,
		},
		{
			name: "top_level_meta_ignored",
			init: `{"protocolVersion":1,"_meta":{"sessionCapabilities":{"resume":{},"list":{},"fork":{},"close":{},"additionalDirectories":{}}},"agentCapabilities":{}}`,
		},
		{
			name: "agentCapabilities_meta_ignored",
			init: `{"protocolVersion":1,"agentCapabilities":{"_meta":{"sessionCapabilities":{"resume":{},"list":{},"fork":{},"close":{},"additionalDirectories":{}}}}}`,
		},
		{
			name: "sessionCapabilities_meta_ignored",
			init: `{"protocolVersion":1,"agentCapabilities":{"sessionCapabilities":{"_meta":{"resume":{},"list":{},"fork":{},"close":{},"additionalDirectories":{}}}}}`,
		},
		{
			name: "spelling_variants_on_keys_ignored",
			init: `{"protocolVersion":1,"agentCapabilities":{"sessionCapabilities":{"Resume":{},"RESUME":{},"List":{},"LIST":{},"listSessions":{},"Fork":{},"FORK":{},"forkSession":{},"Close":{},"CLOSE":{},"closeSession":{},"AdditionalDirectories":{},"ADDITIONALDIRECTORIES":{},"additional_directories":{},"additionaldirectories":{},"additionalDirs":{}}}}`,
		},
		{
			name: "container_pascal_case_ignored",
			init: `{"protocolVersion":1,"agentCapabilities":{"SessionCapabilities":{"resume":{},"list":{},"fork":{},"close":{},"additionalDirectories":{}}}}`,
		},
		{
			name: "container_snake_case_ignored",
			init: `{"protocolVersion":1,"agentCapabilities":{"session_capabilities":{"resume":{},"list":{},"fork":{},"close":{},"additionalDirectories":{}}}}`,
		},
		{
			name: "unknown_sibling_keys_ignored",
			init: `{"protocolVersion":1,"agentCapabilities":{"sessionCapabilities":{"delete":{},"archive":{},"search":{}}}}`,
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			c, _, err := openWithInit(t, tc.init)
			if err != nil {
				t.Fatalf("Open() error = %v, want nil", err)
			}
			assertSessionFlags(t, c.Capabilities(), nil)
		})
	}
}
