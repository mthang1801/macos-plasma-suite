package worker

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// Not a test: run by TestSessionWithACLI as the CLI, a process speaking ACP.
func TestHelperCLI(t *testing.T) {
	if os.Getenv("ISLAND_TEST_CLI") != "1" {
		return
	}
	for lines := bufio.NewScanner(os.Stdin); lines.Scan(); {
		var f struct {
			ID     int
			Method string
		}
		if json.Unmarshal(lines.Bytes(), &f) != nil {
			os.Exit(1)
		}
		var result string
		switch f.Method {
		case "initialize":
			result = `{"protocolVersion":1,"authMethods":[{"id":"oauth-personal"}]}`
		case "session/new":
			result = `{"sessionId":"chat","configOptions":[{"id":"m","category":"model","type":"select","currentValue":"gemini-4-hydrogen-medium","options":[{"value":"gemini-4-hydrogen-medium"}]}]}`
		case "session/prompt":
			fmt.Println(`{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"chat","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"xin chào"}}}}`)
			result = `{"stopReason":"end_turn"}`
		default:
			os.Exit(1)
		}
		fmt.Printf(`{"jsonrpc":"2.0","id":%d,"result":%s}`+"\n", f.ID, result)
	}
	os.Exit(0)
}

// The session opens, ready is called once, and only then is a message taken.
func TestSessionWithACLI(t *testing.T) {
	t.Setenv("ISLAND_TEST_CLI", "1")
	ctx, cancel := context.WithTimeout(t.Context(), 20*time.Second)
	defer cancel()
	in, send := io.Pipe()
	out, events := io.Pipe()
	ready := 0
	done := make(chan error, 1)
	go func() {
		err := Session(ctx, in, events, []string{os.Args[0], "-test.run=^TestHelperCLI$"}, ModelState{}, Budget{Limit: 1}, func() { ready++ })
		events.Close()
		done <- err
	}()
	var seen []string
	for dec := json.NewDecoder(out); ; {
		var ev Event
		if dec.Decode(&ev) != nil {
			break
		}
		seen = append(seen, ev.Kind)
		if ev.Kind == "ready" {
			go json.NewEncoder(send).Encode(Message{Kind: "send", Text: "chào"})
		}
	}
	if err := <-done; err != nil || ready != 1 || fmt.Sprint(seen) != "[catalog ready delta done]" {
		t.Fatal(err, ready, seen)
	}
}

// Bytes pass both ways, and wait returns once ctx ends.
func TestRelay(t *testing.T) {
	socket := filepath.Join(t.TempDir(), "s")
	l, err := net.Listen("unix", socket)
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	go func() {
		for {
			c, err := l.Accept()
			if err != nil {
				return
			}
			go func() { defer c.Close(); io.Copy(c, c) }()
		}
	}()
	for _, limit := range []time.Duration{0, time.Minute} {
		ctx, cancel := context.WithTimeout(t.Context(), 20*time.Second)
		addr, wait, err := Relay(ctx, socket, limit)
		if err != nil {
			t.Fatal(err)
		}
		c, err := net.Dial("tcp4", addr)
		if err != nil {
			t.Fatal(err)
		}
		c.SetDeadline(time.Now().Add(5 * time.Second))
		var got [4]byte
		io.WriteString(c, "ping")
		if _, err := io.ReadFull(c, got[:]); err != nil || string(got[:]) != "ping" {
			t.Fatal(limit, err, got)
		}
		c.Close()
		cancel()
		wait()
		if _, err := net.DialTimeout("tcp4", addr, time.Second); err == nil {
			t.Fatal("still listening")
		}
	}
}
