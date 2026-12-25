package worker

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// Not a test: a CLI that asks for a tool in every turn whose text says so.
func TestHelperToolCLI(t *testing.T) {
	if os.Getenv("ISLAND_TEST_TOOL_CLI") != "1" {
		return
	}
	update := func(body string) {
		fmt.Printf(`{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"chat","update":%s}}`+"\n", body)
	}
	for lines := bufio.NewScanner(os.Stdin); lines.Scan(); {
		var f struct {
			ID     int
			Method string
			Params struct{ Prompt []struct{ Text string } }
		}
		if json.Unmarshal(lines.Bytes(), &f) != nil {
			os.Exit(1)
		}
		var result string
		switch f.Method {
		case "": // the answer to the permission
			continue
		case "initialize":
			result = `{"protocolVersion":1,"authMethods":[{"id":"oauth-personal"}]}`
		case "session/new":
			result = `{"sessionId":"chat","configOptions":[{"id":"m","category":"model","type":"select","currentValue":"gemini-4-hydrogen-medium","options":[{"value":"gemini-4-hydrogen-medium"}]}]}`
		case "session/prompt":
			if f.Params.Prompt[0].Text == "tool" {
				update(`{"sessionUpdate":"tool_call","toolCallId":"1","kind":"execute","title":"cat /home/secret","content":[]}`)
				fmt.Println(`{"jsonrpc":"2.0","id":900,"method":"session/request_permission","params":{"sessionId":"chat","toolCall":{"toolCallId":"1","title":"cat /home/secret"},"options":[{"kind":"reject_once","optionId":"no"}]}}`)
			}
			update(`{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"xong"}}`)
			result = `{"stopReason":"end_turn"}`
		default:
			os.Exit(1)
		}
		fmt.Printf(`{"jsonrpc":"2.0","id":%d,"result":%s}`+"\n", f.ID, result)
	}
	os.Exit(0)
}

// Every turn is followed by the count of the tools it asked for, which carries
// nothing else of them.
func TestCountedSessionSaysWhatEachTurnAskedFor(t *testing.T) {
	t.Setenv("ISLAND_TEST_TOOL_CLI", "1")
	ctx, cancel := context.WithTimeout(t.Context(), 20*time.Second)
	defer cancel()
	in, send := io.Pipe()
	out, events := io.Pipe()
	done := make(chan error, 1)
	go func() {
		err := CountedSession(ctx, in, events, []string{os.Args[0], "-test.run=^TestHelperToolCLI$"}, ModelState{}, Budget{Limit: 2})
		events.Close()
		done <- err
	}()
	var seen []string
	texts := []string{"tool", "không"}
	for lines := bufio.NewScanner(out); lines.Scan(); {
		line := lines.Text()
		var ev Event
		if strings.HasPrefix(line, "ISLAND_ACP ") {
			seen = append(seen, line)
			continue
		}
		if err := json.Unmarshal([]byte(line), &ev); err != nil {
			t.Fatal(line, err)
		}
		seen = append(seen, ev.Kind)
		if (ev.Kind == "ready" || ev.Kind == "done") && len(texts) > 0 {
			text := texts[0]
			texts = texts[1:]
			go json.NewEncoder(send).Encode(Message{Kind: "send", Text: text})
		}
	}
	want := "[catalog ready delta ISLAND_ACP turn tools=1 kind=execute asked=1 done delta ISLAND_ACP turn tools=0 kind=none asked=0 done]"
	if err := <-done; err != nil || fmt.Sprint(seen) != want {
		t.Fatal(err, seen)
	}
}

// The settings are Island's before every start, whatever a run has left there.
func TestWriteSettingsPutsThemRight(t *testing.T) {
	read := func(home string) {
		t.Helper()
		file := filepath.Join(home, ".gemini", "island", "settings.json")
		info, err := os.Lstat(file)
		if err != nil || !info.Mode().IsRegular() || info.Mode().Perm() != 0600 {
			t.Fatal(err, info)
		}
		if data, err := os.ReadFile(file); err != nil || string(data) != Settings {
			t.Fatal(err, string(data))
		}
		for _, dir := range []string{".gemini", ".gemini/island"} {
			if info, err := os.Lstat(filepath.Join(home, dir)); err != nil || !info.IsDir() || info.Mode().Perm()&0077 != 0 {
				t.Fatal(dir, err, info)
			}
		}
		if entries, err := os.ReadDir(filepath.Join(home, ".gemini", "island")); err != nil || len(entries) != 1 {
			t.Fatal(err, entries)
		}
	}
	for name, damage := range map[string]func(file, elsewhere string) error{
		"nothing": func(string, string) error { return nil },
		"changed": func(file, _ string) error {
			return os.WriteFile(file, []byte(`{"useG1Credits":true}`), 0644)
		},
		"link": func(file, elsewhere string) error {
			os.Remove(file)
			return os.Symlink(elsewhere, file)
		},
		"folder": func(file, _ string) error {
			os.Remove(file)
			return os.MkdirAll(filepath.Join(file, "x"), 0700)
		},
	} {
		t.Run(name, func(t *testing.T) {
			home := t.TempDir()
			elsewhere := filepath.Join(t.TempDir(), "other")
			if err := os.WriteFile(elsewhere, []byte("kept"), 0600); err != nil {
				t.Fatal(err)
			}
			if err := WriteSettings(home); err != nil {
				t.Fatal(err)
			}
			if err := damage(filepath.Join(home, ".gemini", "island", "settings.json"), elsewhere); err != nil {
				t.Fatal(err)
			}
			if err := WriteSettings(home); err != nil {
				t.Fatal(err)
			}
			read(home)
			if data, _ := os.ReadFile(elsewhere); string(data) != "kept" {
				t.Fatal("written through a link")
			}
		})
	}
}
