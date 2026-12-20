package main

import (
	"bufio"
	"bytes"
	"encoding/json"
	"io"
	"slices"
	"strings"
	"testing"
)

func TestWorkerSettingsDenyDirectToolAccess(t *testing.T) {
	var cfg struct {
		AgentMode, ToolPermission string
		UseG1Credits              bool
		Permissions               struct{ Deny, Allow []string }
	}
	if json.Unmarshal([]byte(settings), &cfg) != nil || cfg.ToolPermission != "strict" || cfg.AgentMode != "" || cfg.UseG1Credits || len(cfg.Permissions.Allow) != 0 {
		t.Fatal("unsafe worker settings")
	}
	for _, tool := range []string{"read_file", "write_file", "read_url", "execute_url", "command", "unsandboxed"} {
		if !slices.Contains(cfg.Permissions.Deny, tool+"(*)") {
			t.Errorf("no deny for %s", tool)
		}
	}
}

// A discovery response must expose only the fixed fixture, never a source
// value, policy or path. Calling a tool during discovery must fail closed.
func TestMCPDiscovery(t *testing.T) {
	const hello = `{"jsonrpc":"2.0","id":7,"method":"initialize","params":{"protocolVersion":"2025-06-18","clientInfo":{"name":"fixture","version":"1"},"capabilities":{}}}` + "\n"
	const ready = `{"jsonrpc":"2.0","method":"notifications/initialized"}` + "\n"
	const list = `{"jsonrpc":"2.0","id":8,"method":"tools/list","params":{}}` + "\n"
	for _, bad := range []string{list, hello + list, hello + ready + requestFrame, hello + ready + strings.Repeat(" ", 32769) + list} {
		if discover(bufio.NewReader(strings.NewReader(bad)), io.Discard) == nil {
			t.Fatal("accepted incomplete or invalid negotiation")
		}
	}
	var wire bytes.Buffer
	if err := discover(bufio.NewReader(strings.NewReader(hello+ready+list)), &wire); err != nil {
		t.Fatal(err)
	}
	var init struct {
		ID     int
		Result struct{ ProtocolVersion string }
	}
	var inventory struct {
		ID     int
		Result struct{ Tools []struct{ Name string } }
	}
	dec := json.NewDecoder(&wire)
	if dec.Decode(&init) != nil || init.ID != 7 || init.Result.ProtocolVersion != "2025-06-18" || dec.Decode(&inventory) != nil || inventory.ID != 8 || len(inventory.Result.Tools) != 1 || inventory.Result.Tools[0].Name != "find_files" || dec.Decode(new(any)) != io.EOF {
		t.Fatal("unexpected discovery replies")
	}
}

func TestProbeDoesNotDispatchUntrustedArguments(t *testing.T) {
	for _, req := range []string{
		strings.Replace(requestFrame, "find_files", "command", 1),
		strings.Replace(requestFrame, "downloads", "other", 1),
		strings.Replace(requestFrame, `"arguments":{`, `"arguments":{"share":true,`, 1),
		strings.Replace(requestFrame, `"source":`, `"source":"other","source":`, 1),
		strings.TrimSpace(requestFrame),
	} {
		if readFixtureCall(bufio.NewReader(strings.NewReader(req))) == nil {
			t.Fatalf("unexpected dispatch for %s", req)
		}
	}
	if readFixtureCall(bufio.NewReader(strings.NewReader(requestFrame))) != nil {
		t.Fatal("valid call blocked")
	}
}

func TestSignedOutProbeCannotSendOrAuthorizeTools(t *testing.T) {
	const hello = `{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1}}` + "\n"
	const locked = `{"jsonrpc":"2.0","id":2,"error":{"code":-32000}}`
	for _, answer := range []string{locked, `{"jsonrpc":"2.0","id":2,"result":{"sessionId":"unexpected"}}`, `{"jsonrpc":"2.0","id":2,"method":"session/request_permission","params":{"toolCall":{"title":"find_files"}}}`, `{"jsonrpc":"2.0","id":2,"error":{"code":403}}`} {
		var out bytes.Buffer
		err := probeSession(bufio.NewReader(strings.NewReader(hello+answer+"\n")), &out)
		if (err == nil) != (answer == locked) {
			t.Fatal("wrong signed-out verdict")
		}
		dec := json.NewDecoder(&out)
		var init, session struct {
			Method string
			Params struct {
				MCPServers []struct {
					Command string
					Args    []string
					Env     []any
				}
			}
		}
		if dec.Decode(&init) != nil || init.Method != "initialize" || dec.Decode(&session) != nil || session.Method != "session/new" || dec.Decode(new(any)) != io.EOF {
			t.Fatal("unexpected ACP request")
		}
		servers := session.Params.MCPServers
		if len(servers) != 1 || servers[0].Command != "/check" || !slices.Equal(servers[0].Args, []string{"discover"}) || len(servers[0].Env) != 0 {
			t.Fatal("unexpected server")
		}
	}
}
