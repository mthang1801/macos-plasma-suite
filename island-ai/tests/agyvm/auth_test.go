package main

import (
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestIsolatedProfileMetadata(t *testing.T) {
	root := t.TempDir()
	if err := os.Chmod(root, 0700); err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(root, "private")
	if err := os.WriteFile(path, []byte("synthetic"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := checkProfile(root); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(path, 0644); err != nil {
		t.Fatal(err)
	}
	if checkProfile(root) == nil {
		t.Fatal("readable outside profile")
	}
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink("/invalid", path); err != nil {
		t.Fatal(err)
	}
	if checkProfile(root) == nil {
		t.Fatal("followed symlink")
	}
}

func TestSandboxSingleTurn(t *testing.T) {
	const session = `{"jsonrpc":"2.0","id":2,"result":{"sessionId":"isolated","configOptions":[{"id":"model","category":"model","type":"select","currentValue":"gemini-4-hydrogen-medium","options":[{"value":"gemini-4-hydrogen-medium"}]}]}}` + "\n"
	const delta = `{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"isolated","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"ISLAND_OK"}}}}` + "\n"
	const request = `{"jsonrpc":"2.0","method":"session/request_permission","id":12,"params":{"sessionId":"isolated","toolCall":{"toolCallId":"test"},"options":[{"optionId":"yes","kind":"allow_once"},{"optionId":"no","kind":"reject_once"}]}}` + "\n"
	const end = `{"jsonrpc":"2.0","id":3,"result":{"stopReason":"end_turn"}}` + "\n"
	for _, tc := range []struct {
		input   string
		prompts int
		success bool
	}{
		{session + delta + end, 1, true},
		{session + end, 1, false},
		{session + strings.Replace(delta, "ISLAND_OK", "ISLAND_", 1) + strings.Replace(delta, "ISLAND_OK", "OK", 1) + end, 1, true},
		{session + strings.Replace(delta, "ISLAND_OK", strings.Repeat(" ", 64)+"ISLAND_OK", 1) + end, 1, false},
		{session + request + delta + end, 1, false},
		{session + `{"jsonrpc":"2.0","id":3,"error":{"code":403,"data":{"reason":"TOS_VIOLATION"}}}` + "\n", 1, false},
		{session + strings.ReplaceAll(delta, "ISLAND_OK", "other") + end, 1, false},
		{session + `{"jsonrpc":"2.0","id":3,"error":{"code":429,"message":"private"}}` + "\n", 1, false},
		{strings.ReplaceAll(session, "gemini-4-hydrogen-medium", "third-party"), 0, false},
		{`{"jsonrpc":"2.0","id":2,"error":{"code":401}}` + "\n", 0, false},
	} {
		var out strings.Builder
		in := io.NopCloser(strings.NewReader(helloFrame + tc.input))
		err := verifySession(t.Context(), in, nopSink{&out}, func() bool { return true })
		if (err == nil) != tc.success || strings.Count(out.String(), `"session/prompt"`) != tc.prompts || strings.Contains(out.String(), "private") || strings.Count(out.String(), testPrompt) != tc.prompts ||
			(strings.Contains(tc.input, request) && !strings.Contains(out.String(), `"optionId":"no"`)) {
			t.Fatal("unexpected live decision", err)
		}
	}
}

func TestLoginOnlyNeverPrompts(t *testing.T) {
	for _, ask := range []func() bool{nil, func() bool { return false }} {
		var out strings.Builder
		in := io.NopCloser(strings.NewReader(helloFrame + sessionFrame))
		err := verifySession(t.Context(), in, nopSink{&out}, ask)
		if err != nil || strings.Count(out.String(), "\n") != 2 || !strings.Contains(out.String(), "session/new") || strings.Contains(out.String(), "session/prompt") {
			t.Fatalf("login should stop after opening the session: %v", err)
		}
	}
}

func TestTerminalConsent(t *testing.T) {
	for _, tc := range []struct {
		line string
		want bool
	}{{"1\n", true}, {"0\n", false}, {"11\n", false}, {"1", false}, {"\n", false}} {
		r, w, err := os.Pipe()
		if err != nil {
			t.Fatal(err)
		}
		if _, err := w.WriteString(tc.line); err != nil {
			t.Fatal(err)
		}
		got := readConsent(r, time.Now().Add(50*time.Millisecond))
		r.Close()
		w.Close()
		if got != tc.want {
			t.Fatalf("unexpected choice for %q", tc.line)
		}
	}
}

func TestBrowserCONNECTOnly(t *testing.T) {
	for _, tc := range []struct{ req, want string }{
		{"CONNECT accounts.google.com:443 HTTP/1.1\r\nHost: accounts.google.com:443\r\nUser-Agent: test\r\n", "accounts.google.com:443"},
		{"GET / HTTP/1.1\r\nHost: accounts.google.com\r\n", ""},
		{"CONNECT localhost:443 HTTP/1.1\r\n", ""},
		{"CONNECT accounts.google.com:80 HTTP/1.1\r\n", ""},
		{"CONNECT accounts.google.com:443 HTTP/1.1\r\nContent-Length: 3\r\n", ""},
	} {
		if got := browserTarget(strings.NewReader(tc.req + "\r\n")); got != tc.want {
			t.Errorf("browser tunnel %q, want %q", got, tc.want)
		}
	}
}
