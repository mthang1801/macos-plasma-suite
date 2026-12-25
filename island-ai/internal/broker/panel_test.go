package broker

import (
	"bufio"
	"context"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"
	"unicode/utf8"

	"github.com/godbus/dbus/v5"
)

type testBlock struct {
	ID, Conversation           int
	Role, Kind, Text, Language string
}
type testResp struct {
	State, Model, Next, Delta string
	Used                      int
	More                      bool
	Blocks                    []testBlock
}

func openPanel(t *testing.T) (*trial, func(string) string) {
	check := func(ok bool, msg string, args ...any) {
		t.Helper()
		if !ok {
			t.Fatalf(msg, args...)
		}
	}
	cmd := exec.Command("dbus-daemon", "--session", "--nofork", "--print-address=1")
	out, err := cmd.StdoutPipe()
	if err != nil || cmd.Start() != nil {
		t.Fatal("private dbus-daemon unavailable")
	}
	t.Cleanup(func() { _ = cmd.Process.Kill(); _ = cmd.Wait() })
	addr, err := bufio.NewReader(out).ReadString('\n')
	if addr = strings.TrimSpace(addr); err != nil || addr == "" {
		t.Fatal("private dbus address unavailable")
	}
	t.Setenv("DBUS_SESSION_BUS_ADDRESS", addr)
	dial := func(name string) *dbus.Conn {
		c, err := dbus.Connect(addr)
		check(err == nil, "connect %s: %v", name, err)
		t.Cleanup(func() { _ = c.Close() })
		r, err := c.RequestName(name, dbus.NameFlagDoNotQueue)
		check(err == nil && r == dbus.RequestNameReplyPrimaryOwner, "acquire %s: %v %v", name, r, err)
		return c
	}
	srv, cli := dial(trialName), dial("org.kde.plasmashell")
	pr, pw, err := os.Pipe()
	check(err == nil, "pipe: %v", err)
	_, cancel := context.WithCancel(context.Background())
	t.Cleanup(func() { cancel(); _ = pw.Close(); _ = pr.Close() })
	tr := &trial{view: trialView{State: "login"}, bus: srv, pipe: pw, cancel: cancel, plain: "fixture"}
	const objPath = dbus.ObjectPath("/Chat")
	check(srv.Export(tr, objPath, trialName) == nil, "export trial failed")
	obj := cli.Object(trialName, objPath)
	call := func(req string) string {
		var raw string
		err := obj.Call(trialName+".Dispatch", 0, req).Store(&raw)
		check(err == nil, "Dispatch(%q): %v", req, err)
		return raw
	}
	check(tr.event(trialEvent{Kind: "ready", Value: "fixture"}), "ready rejected")
	return tr, call
}

func TestTrialIncrementalPollContract(t *testing.T) {
	tr, dispatch := openPanel(t)
	check := func(ok bool, msg string, args ...any) {
		t.Helper()
		if !ok {
			t.Fatalf(msg, args...)
		}
	}
	call := func(req string) (resp testResp) {
		raw := dispatch(req)
		var m map[string]json.RawMessage
		check(len(raw) <= 32*1024 && json.Unmarshal([]byte(raw), &m) == nil && json.Unmarshal([]byte(raw), &resp) == nil, "%q: oversized(%d)/bad JSON", req, len(raw))
		check(m["History"] == nil && utf8.ValidString(resp.Delta), "%q: History leaked or invalid UTF-8 delta", req)
		return resp
	}
	drain := func(cur string) (r testResp, blocks []testBlock, delta string, pages int) {
		for r.More = true; r.More; cur = r.Next {
			r = call("poll:" + cur)
			pages++
			blocks, delta = append(blocks, r.Blocks...), delta+r.Delta
			check(strings.Count(r.Next, ":") == 1 && (!r.More || (r.Next != cur && pages <= 32)), "poll:%s bad %q", cur, r.Next)
		}
		return
	}
	status := func(req, state string, used int) {
		s := call(req)
		check(s.State == state && s.Used == used && len(s.Blocks) == 0 && s.Delta == "", "%s status: %+v", req, s)
	}
	r, bs, d, _ := drain("0:0")
	check(r.State == "ready" && r.Model == "fixture" && r.Used == 0 && len(bs) == 0 && d == "" && r.Next == "0:0", "init: %+v", r)
	status("send:Hỏi Tiếng Việt", "streaming", 1)
	r, bs, d, _ = drain("0:0")
	check(len(bs) == 1 && bs[0].Role == "user" && bs[0].Kind == "text" && strings.Contains(bs[0].Text, "Hỏi Tiếng Việt") && d == "", "u1: %+v %q", bs, d)
	u1 := bs[0]
	for i, chunk := range []string{"# Tiêu đề\n\nTi", "ếng **Việt** <a href=\"x\">x</a>\n\n- mục một\n\n```go\nfmt.Println(\"ệ\")\n```"} {
		tr.event(trialEvent{Kind: "delta", Value: chunk})
		r, bs, d, _ = drain(r.Next)
		check(len(bs) == 0 && d == chunk && strings.HasPrefix(r.Next, "1:") && r.Next != "1:0", "d%d: next=%q b=%d d=%q", i+1, r.Next, len(bs), d)
	}
	big := strings.Repeat("\n\n"+strings.Repeat("a", 8000), 3) + "\n\n" + strings.Repeat("a", 4200) + strings.Repeat("ệ", 1000) + "\n\n" + strings.Repeat("a", 1000)
	for _, ch := range big {
		tr.event(trialEvent{Kind: "delta", Value: string(ch)})
	}
	r, bs, d, pages := drain(r.Next)
	check(len(bs) == 0 && pages >= 2 && d == big, "stream page: b=%d pages=%d len=%d/%d", len(bs), pages, len(d), len(big))
	tr.event(trialEvent{Kind: "done"})
	r, bs, d, pages = drain(r.Next)
	check(r.State == "ready" && d == "" && pages >= 2 && len(bs) >= 5, "done1: state=%q d=%q pages=%d b=%d", r.State, d, pages, len(bs))
	a1ID, cur, t1Total := bs[0].ID, r.Next, 1+len(bs)
	check(a1ID != u1.ID && bs[0].Kind == "heading" && bs[0].Text == "Tiêu đề" && bs[1].Kind == "text" && strings.Contains(bs[1].Text, "Tiếng <b>Việt</b>") && !strings.Contains(bs[1].Text, "<a") && strings.Contains(bs[1].Text, "&lt;a") &&
		bs[2].Kind == "list" && strings.Contains(bs[2].Text, "mục một") && !strings.HasPrefix(bs[2].Text, "- ") && bs[3].Kind == "code" && bs[3].Language == "go" && strings.Contains(bs[3].Text, `fmt.Println("ệ")`) && !strings.Contains(bs[3].Text, "```"), "md: %+v", bs[:4])
	for _, b := range bs {
		check(b.ID == a1ID && b.Role == "assistant" && b.Conversation == u1.Conversation, "boundary: %+v", b)
	}
	r, bs, d, _ = drain(cur)
	check(len(bs) == 0 && d == "" && r.Next == cur, "latest replay: b=%d d=%q", len(bs), d)
	r, bs, d, pages = drain("0:0")
	check(pages >= 2 && d == "" && r.Next == cur && len(bs) == t1Total && bs[0] == u1, "remount: pages=%d b=%d/%d", pages, len(bs), t1Total)
	status("send:ngắt", "streaming", 2)
	tr.event(trialEvent{Kind: "delta", Value: "dở dang"})
	r, bs, d, _ = drain(cur)
	check(len(bs) == 1 && bs[0].Role == "user" && bs[0].ID != a1ID && bs[0].ID != u1.ID && bs[0].Conversation == u1.Conversation && d == "dở dang", "t2: %+v %q", bs, d)
	u2ID := bs[0].ID
	tr.event(trialEvent{Kind: "interrupted", Value: "timeout"})
	r, bs, d, _ = drain(r.Next)
	hasErr := false
	for _, b := range bs {
		hasErr = hasErr || (b.Kind == "error" && b.Text == textAnswerInterrupted && b.ID != u2ID)
	}
	check(r.State == "interrupted" && d == "" && hasErr, "interrupted: %q %q %+v", r.State, d, bs)
	status("reset", "connecting", 2)
	tr.event(trialEvent{Kind: "ready", Value: "fixture"})
	r, bs, d, _ = drain(r.Next)
	check(r.State == "ready" && d == "" && (len(bs) == 0 || (bs[0].Role == "notice" && bs[0].Conversation > u1.Conversation)), "reset: %q %+v", r.State, bs)
	status("send:trống", "streaming", 3)
	tr.event(trialEvent{Kind: "empty"})
	r, bs, d, _ = drain(r.Next)
	check((r.State == "ready" || (r.Used >= trialLimit && r.State == "limit")) && d == "" && len(bs) >= 2 && bs[0].Role == "user" && bs[0].Conversation > u1.Conversation && bs[len(bs)-1].Role != "user" && bs[len(bs)-1].ID != bs[0].ID && bs[len(bs)-1].Conversation == bs[0].Conversation && bs[len(bs)-1].Text != "", "empty: %q %+v", r.State, bs)
	_, bs, d, _ = drain(r.Next)
	check(len(bs) == 0 && d == "", "final replay: b=%d d=%q", len(bs), d)
}

// Bound the total serialized response volume through Dispatch. Each synthetic
// reply is 32 KiB, split over 128 polls, followed by its finalized blocks.
// wireBytes counts the replies of five full turns polled chunk by chunk. A
// broker with a history also names the conversation in every reply.
func wireBytes(t *testing.T, records bool, question string) int {
	t.Helper()
	tr, dispatch := openPanel(t)
	title := ""
	if records {
		tr.openHistory(filepath.Join(t.TempDir(), "history"), time.Now)
		t.Cleanup(func() { tr.closeHistory() })
		quoted, _ := json.Marshal(question)
		title = `"Title":` + string(quoted)
	}
	cur := "0:0"
	total := 0
	poll := func() {
		t.Helper()
		for {
			raw := dispatch("poll:" + cur)
			total += len(raw)
			var page testResp
			if len(raw) > replyLimit || json.Unmarshal([]byte(raw), &page) != nil || page.More && page.Next == cur {
				t.Fatal("invalid poll response")
			}
			if page.State == "streaming" && !strings.Contains(raw, title) {
				t.Fatal("no title in", raw)
			}
			cur = page.Next
			if !page.More {
				return
			}
		}
	}
	// With a history the message is stored before the turn starts.
	streaming := func(turn int) {
		t.Helper()
		if records && turn == 0 && !tr.event(trialEvent{Kind: "opened", Value: "sess"}) {
			t.Fatal("session rejected")
		}
		for deadline := time.Now().Add(5 * time.Second); ; time.Sleep(time.Millisecond) {
			tr.mu.Lock()
			ok := tr.view.State == "streaming"
			tr.mu.Unlock()
			if ok {
				return
			}
			if time.Now().After(deadline) {
				t.Fatal("the turn never started")
			}
		}
	}
	chunk := strings.Repeat("x", 256)
	for turn := 0; turn < trialLimit; turn++ {
		total += len(dispatch("send:" + question))
		streaming(turn)
		poll()
		for range (32 << 10) / len(chunk) { // the answer the budgets are for
			if !tr.event(trialEvent{Kind: "delta", Value: chunk}) {
				t.Fatal("chunk rejected")
			}
			poll()
		}
		if !tr.event(trialEvent{Kind: "done", Value: ""}) {
			t.Fatal("completion rejected")
		}
		poll()
	}
	t.Logf("JSON responses over %d turns: %d bytes", trialLimit, total)
	return total
}

func TestPanelWireBudget(t *testing.T) {
	// 80 letters of three bytes each, the longest a Vietnamese title can be.
	long := strings.Repeat("ệ", 80)
	for _, c := range []struct {
		name     string
		records  bool
		question string
		max      int
	}{
		{"without history", false, "hello", 3 * trialLimit * replyLimit},
		{"history", true, "hello", 720 << 10},
		{"history and a long title", true, long, 720 << 10},
	} {
		t.Run(c.name, func(t *testing.T) {
			if total := wireBytes(t, c.records, c.question); total > c.max {
				t.Fatalf("%d bytes, over %d: transcript replayed during streaming", total, c.max)
			}
		})
	}
}

func TestPanelRejectOversizedModel(t *testing.T) {
	tr := trial{view: trialView{State: "login"}, plain: "fixture"}
	for _, id := range []string{strings.Repeat("a", 129), "gemini\nname"} {
		if tr.event(trialEvent{Kind: "ready", Value: id}) {
			t.Fatal("unbounded or malformed model name")
		}
	}
}
