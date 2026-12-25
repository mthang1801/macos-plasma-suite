package main

// What the tests of the VM program use of the broker and the worker: only what
// the packages offer to any program.

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"os/exec"
	"strings"
	"testing"
	"time"

	"github.com/godbus/dbus/v5"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/broker"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/worker"
)

type (
	trialEvent = worker.Event
	workerMsg  = worker.Message
)

const trialOutput = worker.AnswerLimit

// manualTurns is one worker that hands every message to client.
func manualTurns(ctx context.Context, r io.Reader, w io.Writer, client worker.Prompter) error {
	budget := worker.Budget{Limit: trialLimit}
	return worker.Dialog(ctx, r, w, budget, &worker.ModelState{}, func(_ context.Context, send func(worker.Prompter) error) error {
		return send(client)
	})
}

// The host reads the VM's lines by these prefixes.
func TestLogPrefixes(t *testing.T) {
	r, w, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	old := os.Stdout
	os.Stdout = w
	trialLog("ready")
	acpLog("connect=example")
	os.Stdout = old
	_ = w.Close()
	out, err := io.ReadAll(r)
	_ = r.Close()
	if err != nil || string(out) != "ISLAND_TRIAL ready\nISLAND_ACP connect=example\n" {
		t.Fatalf("%q %v", out, err)
	}
}

// privateBus runs a bus of the test's own and returns a way to connect to it.
func privateBus(t *testing.T) func() *dbus.Conn {
	t.Helper()
	// A socket path has to be short, which t.TempDir is not.
	sockets, err := os.MkdirTemp("", "bus")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.RemoveAll(sockets) })
	// The shell stops the bus and removes the folder once its input closes, which
	// happens also when a test run dies without running any cleanup.
	daemon := exec.Command("sh", "-c", `dbus-daemon --session --nofork --print-address=1 --address="unix:path=$1/s" &
exec >/dev/null; cat; kill $!; wait; rm -r -- "$1"`, "sh", sockets)
	in, err := daemon.StdinPipe()
	if err != nil {
		t.Fatal(err)
	}
	out, err := daemon.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := daemon.Start(); err != nil {
		t.Fatal(err)
	}
	// Runs before the removal of the folder.
	t.Cleanup(func() { _ = in.Close(); _ = daemon.Wait() })
	addr, err := bufio.NewReader(out).ReadString('\n')
	if err != nil {
		t.Fatal(err)
	}
	return func() *dbus.Conn {
		c, err := dbus.Connect(strings.TrimSpace(addr))
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = c.Close() })
		return c
	}
}

// demoUI is the tab's side of a broker.
type demoUI struct {
	t       *testing.T
	b       *broker.Broker
	replies []string
	tokens  int
}

type demoReply struct {
	State, Model, Chat, Live string
	Models                   []acp.Choice
	Items                    []struct{ ID string }
	Turn                     struct{ Token, State string }
	Next                     string
	More                     bool
	Blocks                   []demoBlock
}

type demoBlock struct {
	Message int
	Role    string
}

func (u *demoUI) must(request string) demoReply {
	u.t.Helper()
	raw, derr := u.b.Dispatch(":1.ui", request)
	if derr != nil {
		u.t.Fatalf("%.40s: %s", request, derr.Name)
	}
	if len(raw) > 32<<10 { // a reply over D-Bus
		u.t.Fatalf("%.20s: reply of %d bytes", request, len(raw))
	}
	u.replies = append(u.replies, raw)
	var reply demoReply
	if err := json.Unmarshal([]byte(raw), &reply); err != nil {
		u.t.Fatalf("%.20s: %v", request, err)
	}
	return reply
}

func (u *demoUI) state() demoReply {
	u.t.Helper()
	return u.must("poll:0:0")
}

func (u *demoUI) until(what string, cond func(demoReply) bool) demoReply {
	u.t.Helper()
	for deadline := time.Now().Add(5 * time.Second); ; time.Sleep(time.Millisecond) {
		reply := u.state()
		if cond(reply) {
			return reply
		}
		if time.Now().After(deadline) {
			u.t.Fatalf("never %s: %+v", what, reply)
		}
	}
}

// answered sends text as the page does and waits until its answer is finished.
func (u *demoUI) answered(text string) demoReply {
	u.t.Helper()
	now := u.state()
	ids := []string{}
	for _, item := range now.Items {
		ids = append(ids, item.ID)
	}
	u.tokens++
	token := fmt.Sprintf("tk-%d", u.tokens)
	body, _ := json.Marshal(map[string]any{"Text": text, "Items": ids, "Confirm": false, "Token": token, "Chat": now.Chat})
	if reply := u.must("turn:" + string(body)); reply.Turn.Token != token {
		u.t.Fatalf("reply speaks of another turn: %+v", reply)
	}
	u.until("sent", func(r demoReply) bool { return r.Turn.State == "sent" })
	return u.until("idle", func(r demoReply) bool { return r.State == "ready" && r.Live == "" })
}

// answer is the stored Markdown of an answer.
func (u *demoUI) answer(chat string, message int) string {
	u.t.Helper()
	var all strings.Builder
	for offset := 0; ; {
		body, _ := json.Marshal(map[string]any{"Chat": chat, "Message": message, "Offset": offset})
		raw, derr := u.b.Dispatch(":1.ui", "answer:"+string(body))
		if derr != nil {
			u.t.Fatalf("answer %d: %s", message, derr.Name)
		}
		var part struct {
			Text   string
			Offset int
			More   bool
		}
		if err := json.Unmarshal([]byte(raw), &part); err != nil {
			u.t.Fatal(err)
		}
		all.WriteString(part.Text)
		if offset = part.Offset; !part.More {
			return all.String()
		}
	}
}
