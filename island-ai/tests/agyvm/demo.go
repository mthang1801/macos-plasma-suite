// The scripted agent mode of the trial VM, kernel word island.demo=1: an ACP
// agent of our own stands where the CLI stands, so broker, worker and history
// run as they do, with no CLI, account or network.
package main

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/worker"
)

const (
	// demoEnd closes the long answer.
	demoEnd   = "— Hết câu trả lời dài —"
	demoPiece = 24 // runes in one update
)

func kernelWord(cmdline, word string) bool {
	return slices.Contains(strings.Fields(cmdline), word)
}

func hasDemoArg(cmdline string) bool { return kernelWord(cmdline, "island.demo=1") }

// trialMode is what the broker runs its worker as. The scripted agent is never
// mixed with another mode.
func trialMode(cmdline string, smoke bool) (string, bool) {
	media, demo := hasMediaArg(cmdline), hasDemoArg(cmdline)
	switch {
	case demo && (media || smoke), media && smoke:
		return "", false
	case demo:
		return "demo", true
	case media:
		return "media", true
	case smoke:
		return "echo", true
	}
	return "manual", true
}

// preflight is what has to pass before the worker starts. Both checks run the
// CLI and reach the network, which the scripted mode does not have.
func preflight(mode string) []string {
	if mode == "demo" {
		return nil
	}
	return []string{"fresh", "tls"}
}

// demoAgent keeps its sessions for as long as the worker lives, as the CLI does.
type demoAgent struct {
	pause  time.Duration // between two pieces of an answer
	forget bool          // a session that is opened again has lost its past
	mu     sync.Mutex
	chats  map[string]*demoChat
}

type demoChat struct {
	model   string
	asked   []string
	resumed bool // since the last prompt
}

func newDemoAgent(pause time.Duration, forget bool) *demoAgent {
	return &demoAgent{pause: pause, forget: forget, chats: map[string]*demoChat{}}
}

func demoModels(current string) []map[string]any {
	var options []map[string]any
	for _, model := range []string{"Hydrogen", "Neon", "Carbon"} {
		for _, effort := range []string{"Low", "Medium", "High"} {
			options = append(options, map[string]any{
				"value": "gemini-4-" + strings.ToLower(model+"-"+effort),
				"name":  "Gemini 4 " + model + " (" + effort + ")",
			})
		}
	}
	return []map[string]any{{"id": "model", "category": "model", "type": "select", "currentValue": current, "options": options}}
}

// answer is fixed but for what the check has to see: the words that arrived,
// and what the session remembers of earlier ones.
func demoAnswer(text string, earlier []string, resumed bool) string {
	memory := fmt.Sprintf("Mình nhớ %d câu trước trong cuộc này.", len(earlier))
	if len(earlier) > 0 {
		memory += " Câu đầu tiên: «" + earlier[0] + "»"
	}
	opened := "không"
	if resumed {
		opened = "có"
	}
	var b strings.Builder
	fmt.Fprintf(&b, "## Trả lời thử\n\nBạn vừa hỏi: «%s»\n\n%s\n\nMở lại phiên: %s.\n\n", text, memory, opened)
	b.WriteString("- Câu trả lời này được viết sẵn.\n- Không có tài khoản, không có mạng.\n- Chữ đến từng phần.\n\n")
	b.WriteString("```go\nfunc main() {\n\tprintln(\"xin chào\")\n}\n```\n")
	if strings.Contains(text, "dài") {
		for i := 1; i <= 30; i++ {
			fmt.Fprintf(&b, "\nĐoạn %d. Đây là một đoạn viết sẵn để thử câu trả lời dài, đủ chữ để phải cuộn khung mà đọc tiếp.\n", i)
		}
		b.WriteString("\n" + demoEnd + "\n")
	}
	return b.String()
}

type demoFrame struct {
	ID     *int
	Method string
	Params struct {
		SessionID, Value string
		Prompt           []struct{ Text string }
	}
}

type demoConn struct {
	mu  sync.Mutex
	out *json.Encoder
}

func (c *demoConn) write(v map[string]any) {
	v["jsonrpc"] = "2.0"
	c.mu.Lock()
	defer c.mu.Unlock()
	_ = c.out.Encode(v)
}

// serve speaks ACP until in ends. An answer is written aside, so that
// session/cancel is read meanwhile.
func (a *demoAgent) serve(in io.Reader, out io.Writer) {
	c := &demoConn{out: json.NewEncoder(out)}
	var wg sync.WaitGroup
	stop := func() {}
	defer func() { stop(); wg.Wait() }()
	lines := bufio.NewScanner(in)
	lines.Buffer(make([]byte, 4096), workerLineLimit)
	for lines.Scan() {
		var f demoFrame
		if json.Unmarshal(lines.Bytes(), &f) != nil {
			return
		}
		switch {
		case f.ID == nil:
			if f.Method == "session/cancel" {
				stop()
			}
		case f.Method == "session/prompt":
			ctx, cancel := context.WithCancel(context.Background())
			stop = cancel
			wg.Add(1)
			go func() { defer wg.Done(); a.prompt(ctx, c, f) }()
		default:
			if result := a.call(f); result != nil {
				c.write(map[string]any{"id": *f.ID, "result": result})
			} else {
				c.write(map[string]any{"id": *f.ID, "error": map[string]any{"code": -32002, "message": "no such session"}})
			}
		}
	}
}

// call answers all but a prompt. nil is a session that is not there.
func (a *demoAgent) call(f demoFrame) map[string]any {
	a.mu.Lock()
	defer a.mu.Unlock()
	chat := a.chats[f.Params.SessionID]
	switch f.Method {
	case "initialize":
		return map[string]any{
			"protocolVersion": 1,
			"agentCapabilities": map[string]any{
				"loadSession":         true,
				"sessionCapabilities": map[string]any{"resume": map[string]any{}},
				"promptCapabilities":  map[string]any{"image": true},
			},
			"authMethods": []map[string]any{{"id": "oauth-personal"}},
		}
	case "session/new":
		id := fmt.Sprintf("demo-%d", len(a.chats)+1)
		a.chats[id] = &demoChat{model: "gemini-4-hydrogen-medium"}
		return map[string]any{"sessionId": id, "configOptions": demoModels(a.chats[id].model)}
	}
	if chat == nil {
		return nil
	}
	switch f.Method {
	case "session/resume", "session/load":
		chat.resumed = true
		if a.forget {
			chat.asked = nil
		}
	case "session/set_config_option":
		chat.model = f.Params.Value
	default:
		return nil
	}
	return map[string]any{"configOptions": demoModels(chat.model)}
}

func (a *demoAgent) prompt(ctx context.Context, c *demoConn, f demoFrame) {
	var text strings.Builder
	for _, block := range f.Params.Prompt {
		text.WriteString(block.Text)
	}
	a.mu.Lock()
	chat := a.chats[f.Params.SessionID]
	var answer string
	if chat != nil {
		answer = demoAnswer(text.String(), chat.asked, chat.resumed)
		chat.asked, chat.resumed = append(chat.asked, text.String()), false
	}
	a.mu.Unlock()
	if chat == nil {
		c.write(map[string]any{"id": *f.ID, "error": map[string]any{"code": -32002, "message": "no such session"}})
		return
	}
	stopped := "end_turn"
	for runes := []rune(answer); len(runes) > 0 && stopped == "end_turn"; {
		n := min(demoPiece, len(runes))
		c.write(map[string]any{"method": "session/update", "params": map[string]any{
			"sessionId": f.Params.SessionID,
			"update":    map[string]any{"sessionUpdate": "agent_message_chunk", "content": map[string]any{"type": "text", "text": string(runes[:n])}},
		}})
		runes = runes[n:]
		select {
		case <-ctx.Done():
			stopped = "cancelled"
		case <-time.After(a.pause):
		}
	}
	c.write(map[string]any{"id": *f.ID, "result": map[string]any{"stopReason": stopped}})
}

// connect is a new client of this agent over a pair of pipes.
func (a *demoAgent) connect() (*acp.Client, func()) {
	clientIn, agentOut := io.Pipe()
	agentIn, clientOut := io.Pipe()
	done := make(chan struct{})
	go func() {
		defer close(done)
		a.serve(agentIn, agentOut)
		_ = agentOut.Close()
		_ = agentIn.Close()
	}()
	return acp.New(clientIn, clientOut), func() {
		_ = clientOut.Close()
		_ = clientIn.Close()
		<-done
	}
}

// demoWorker is the worker's loop with the scripted agent in place of the CLI.
func demoWorker(ctx context.Context, in io.Reader, out io.Writer, used int, agent *demoAgent) error {
	state := &worker.ModelState{}
	budget := worker.Budget{Used: used, Limit: trialLimit}
	return worker.Dialog(ctx, in, out, budget, state, func(ctx context.Context, send func(worker.Prompter) error) error {
		client, end := agent.connect()
		defer end()
		return worker.Connect(ctx, client, out, state, send)
	})
}

// demoSession is demoWorker in the sandbox. As in the other modes, what the
// broker says arrives on standard output.
func demoSession(forget bool) int {
	if demoWorker(context.Background(), os.Stdout, os.Stdout, initialUsed(), newDemoAgent(20*time.Millisecond, forget)) != nil {
		return 83
	}
	return 0
}
