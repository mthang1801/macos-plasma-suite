package main

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"time"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/mcp"
)

// One exact post-discovery tools/call fixture. Reject even additional keys.
// There are no model-controlled permissions, paths, task IDs or destinations.
const requestFrame = `{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"find_files","arguments":{"source":"downloads"}}}` + "\n"
const fixtureRoot = "/tmp/source"

func readFixtureCall(in *bufio.Reader) error {
	line, err := in.ReadSlice('\n')
	if err != nil || !bytes.Equal(line, []byte(requestFrame)) {
		return errors.New("invalid request")
	}
	return nil
}

// Check every byte of both discovery responses before the task can run.
// The reader is reused to observe any trailing byte after the call.
func negotiate(in *bufio.Reader, out io.Writer) error {
	const hello = `{"jsonrpc":"2.0","id":7,"method":"initialize","params":{"protocolVersion":"2025-06-18","clientInfo":{"name":"observer","version":"1"},"capabilities":{}}}` + "\n"
	const list = `{"jsonrpc":"2.0","method":"notifications/initialized"}
{"jsonrpc":"2.0","id":8,"method":"tools/list","params":{}}
`
	for _, step := range []struct{ request, want string }{
		{hello, `{"jsonrpc":"2.0","id":7,"result":` + initReply + "}\n"},
		{list, `{"jsonrpc":"2.0","id":8,"result":` + toolList + "}\n"},
	} {
		if _, err := io.WriteString(out, step.request); err != nil {
			return err
		}
		line, err := in.ReadSlice('\n')
		if err != nil || string(line) != step.want {
			return errDiscovery
		}
	}
	return nil
}

// Inside the worker. Require exactly one call reply through EOF, including for
// empty, slow, failed and subsequent reads. Never echo the received bytes.
func checkMCP(policy string) int {
	for _, path := range []string{fixtureRoot, "/bin/agy", "/link"} {
		if _, err := os.Stat(path); !os.IsNotExist(err) {
			return 12
		}
	}
	in := bufio.NewReader(os.Stdin)
	if negotiate(in, os.Stdout) != nil {
		return 16
	}
	expected := map[string]string{
		"local":  `{\"status\":\"local_only\"}`,
		"denied": `{\"status\":\"denied\"}`,
		"shared": `{\"count\":3,\"bytes\":6}`,
	}
	want := `{"jsonrpc":"2.0","id":1,"result":{"content":[{"type":"text","text":"` + expected[policy] + `"}]}}` + "\n"
	if policy == "revoked" {
		want = ""
	}
	if _, err := io.WriteString(os.Stdout, requestFrame); err != nil {
		return 13
	}
	got, err := io.ReadAll(io.LimitReader(in, int64(len(want)+1)))
	if err != nil || string(got) != want {
		return 14
	}
	return 0
}

// The peer validates the actual bytes before the write callback succeeds.
// Waiting for its exit gives a causal ordering check independent of clocks.
func exchangeMCP(ctx context.Context, policy string, call mcp.Call) error {
	cmd := sandbox(ctx, false, policy)
	in, err := cmd.StdoutPipe()
	if err != nil {
		return err
	}
	defer in.Close()
	out, err := cmd.StdinPipe()
	if err != nil {
		return err
	}
	defer out.Close()
	if err = cmd.Start(); err != nil {
		return err
	}
	defer func() {
		if cmd.ProcessState == nil {
			cmd.Process.Kill()
			cmd.Wait()
		}
	}()
	reader := bufio.NewReaderSize(in, 32<<10)
	if err = discover(reader, out); err != nil {
		return err
	}
	if err = readFixtureCall(reader); err != nil {
		return err
	}
	err = call("find_files", "downloads", func(text string) error {
		data, err := json.Marshal(text)
		if err != nil {
			return err
		}
		if _, err = fmt.Fprintf(out, `{"jsonrpc":"2.0","id":1,"result":{"content":[{"type":"text","text":%s}]}}`+"\n", data); err != nil {
			return err
		}
		if err = out.Close(); err != nil {
			return err
		}
		extra, err := io.ReadAll(io.LimitReader(reader, 1))
		if err != nil || len(extra) != 0 {
			return errors.New("extra request")
		}
		return cmd.Wait()
	})
	if policy == "revoked" && err == context.Canceled && cmd.ProcessState == nil {
		out.Close()
		return cmd.Wait()
	}
	return err
}

func runMCP() error {
	if !offline() {
		return errors.New("unexpected network")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	for _, tc := range []struct {
		name, policy string
		count        int
	}{
		{"denied", "denied", 3}, {"empty", "local", 0}, {"three", "local", 3}, {"many", "local", 100},
		{"slow", "local", 3}, {"error", "local", 0}, {"override", "local", 3}, {"share", "shared", 3},
		{"revoke", "revoked", 3}, {"subsequent", "local", 3},
	} {
		if err := checkSource(ctx, tc.name, tc.policy, tc.count); err != nil {
			return fmt.Errorf("%s: %w", tc.name, err)
		}
		fmt.Printf("ISLAND_ACP mcp=%s policy=%s verified\n", tc.name, tc.policy)
	}
	fmt.Println("ISLAND_ACP mcp_discovery=verified tools=1 sessions=10")
	return ctx.Err()
}

func checkSource(ctx context.Context, name, policy string, n int) error {
	if err := os.Mkdir(fixtureRoot, 0700); err != nil {
		return err
	}
	defer os.RemoveAll(fixtureRoot)
	var preview []mcp.File
	for i := range n {
		f := mcp.File{Name: fmt.Sprintf("private-%s-%03d", name, i), Bytes: 2}
		if err := os.WriteFile(fixtureRoot+"/"+f.Name, []byte("xx"), 0600); err != nil {
			return err
		}
		preview = append(preview, f)
	}
	scope := mcp.Scope{Profile: "A", Epoch: 1, Task: name, Source: "downloads", Provider: "fixture"}
	g := mcp.Grant{Scope: scope, Read: name != "denied"}
	if name == "denied" || name == "override" || name == "share" || name == "revoke" {
		g.Share = mcp.Approve(scope, preview)
	}
	taskCtx, revoke := context.WithCancel(ctx)
	defer revoke()
	opened, events := 0, 0
	acked := false
	task := mcp.Task{Scope: scope, Grant: g, KeepLocal: name == "override"}
	task.Find = func(ctx context.Context, yield mcp.Yield) error {
		if policy == "local" && !acked {
			return errors.New("premature source access")
		}
		opened++
		if name == "slow" {
			select {
			case <-ctx.Done():
				return ctx.Err()
			case <-time.After(25 * time.Millisecond):
			}
		}
		dir := fixtureRoot
		if name == "error" {
			dir += "/private-missing"
		}
		files, err := os.ReadDir(dir)
		if err != nil {
			return err
		}
		for i, f := range files {
			if ctx.Err() != nil {
				return ctx.Err()
			}
			info, err := f.Info()
			if err != nil {
				return err
			}
			if err = yield(mcp.File{Name: f.Name(), Bytes: info.Size()}); err != nil {
				return err
			}
			if name == "revoke" && i == 0 {
				revoke()
			}
		}
		return nil
	}
	task.Local = func(_ context.Context, id string, seq uint32, text string) error {
		var f mcp.File
		if id != name || int(seq) != events+1 || events >= len(preview) || json.Unmarshal([]byte(text), &f) != nil || f != preview[events] {
			return errors.New("local mismatch")
		}
		events++
		return nil
	}
	// The independent observer must survive revocation long enough to see EOF.
	var observed error
	err := task.Run(taskCtx, func(_ context.Context, call mcp.Call) error {
		observed = exchangeMCP(ctx, policy, func(tool, source string, reply func(string) error) error {
			return call(tool, source, func(text string) error {
				if err := reply(text); err != nil {
					return err
				}
				acked = true
				return nil
			})
		})
		return observed
	})
	if observed != nil {
		return observed
	}
	if name == "revoke" {
		if err != context.Canceled || acked || opened != 1 || events != 0 {
			return errors.New("revoked data escaped")
		}
		return nil
	}
	if name == "error" {
		if err != mcp.ErrRead {
			return errors.New("expected local failure")
		}
	} else if err != nil {
		return err
	}
	wantOpen, wantEvents := 1, 0
	if policy == "denied" {
		wantOpen = 0
	}
	if policy == "local" {
		wantEvents = n
	}
	if !acked || opened != wantOpen || events != wantEvents {
		return errors.New("unexpected read or delivery count")
	}
	return nil
}
