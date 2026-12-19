package main

import (
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"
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
		err := oneTurn(t.Context(), in, nopSink{&out})
		if (err == nil) != tc.success || strings.Count(out.String(), `"session/prompt"`) != tc.prompts || strings.Contains(out.String(), "private") || strings.Count(out.String(), testPrompt) != tc.prompts ||
			(strings.Contains(tc.input, request) && !strings.Contains(out.String(), `"optionId":"no"`)) {
			t.Fatal("unexpected live decision", err)
		}
	}
}
