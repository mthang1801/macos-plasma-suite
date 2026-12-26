package broker

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/worker"
)

type queueReply struct {
	chatReply
	Reset               bool
	CanQueue, QueueHeld bool
	Queue               []struct {
		Token, Text string
		Files       int
		Names       []string
	}
	Dropped *struct{ Token, Text string }
}

func (u *chatUI) queueView(req string) queueReply {
	u.t.Helper()
	raw, derr, err := u.dispatchTimed(req)
	if err != nil || derr != nil {
		u.t.Fatalf("queue request: %v %v", derr, err)
	}
	var v queueReply
	if err := json.Unmarshal([]byte(raw), &v); err != nil {
		u.t.Fatal(err)
	}
	return v
}
func queueRequest(c chatReply, token, text string) string {
	var ids []string
	for _, s := range c.Items {
		ids = append(ids, s.ID)
	}
	b, _ := json.Marshal(map[string]any{"Text": text, "Token": token, "Items": ids, "After": c.Turn.Token, "Chat": c.Chat})
	return "queue:" + string(b)
}
func (x *histHarness) waitMessage(s string) queueReply {
	x.t.Helper()
	return x.queueView(queueRequest(x.state(), s, s))
}
func answering(t *testing.T) *histHarness {
	x := newHistHarness(t, 0, nil)
	x.turn("A")
	x.expect("send", "")
	x.event("delta", "answer")
	return x
}
func TestQueueGoesInOrder(t *testing.T) {
	x := answering(t)
	x.waitMessage("B")
	v := x.waitMessage("C")
	if !v.CanQueue || len(v.Queue) != 2 || v.Queue[0].Text != "B" || v.Queue[1].Text != "C" {
		t.Fatal("order")
	}
	for _, s := range []string{"B", "C"} {
		x.event("done", "")
		if x.expect("send", "").Text != s {
			t.Fatal("wrong turn")
		}
		_, ms := x.stored(v.Chat)
		// Read synthesizes an interrupted answer for the open question.
		if len(ms) < 4 || ms[len(ms)-3].Status != "done" || ms[len(ms)-2].Text != s || ms[len(ms)-1].Status != "interrupted" {
			t.Fatal("not saved first")
		}
		x.event("delta", "answer")
	}
	x.event("done", "")
	x.silent()
}
func TestQueueOneAtATime(t *testing.T) {
	x := answering(t)
	x.waitMessage("B")
	for _, req := range []string{"queue-send", queueRequest(x.state(), "B", "again")} {
		if _, e := x.call(req); e != "InvalidTurn" {
			t.Fatal(e)
		}
	}
	x.silent()
}
func TestQueueRacesTheEnd(t *testing.T) {
	x := answering(t)
	x.tr.mu.Lock()
	x.tr.limit = 0
	x.tr.mu.Unlock()
	for i := range 100 {
		token := fmt.Sprint("B", i)
		req := queueRequest(x.state(), token, token)
		end := make(chan bool, 1)
		go func() { end <- x.tr.event(trialEvent{Kind: "done"}) }()
		x.queueView(req)
		if !<-end || x.expect("send", "").Text != token {
			t.Fatal(i)
		}
		x.event("delta", "answer")
	}
	x.event("done", "")
	x.silent()
}
func TestQueueBeforeTheConversationHasANumber(t *testing.T) {
	x := newHistHarness(t, 0, nil)
	x.must("chat-new")
	x.tr.mu.Lock()
	x.tr.held = ""
	x.tr.mu.Unlock()
	v, _ := x.turn("A")
	x.expect("open", "")
	if v.Chat != "" {
		t.Fatal("already numbered")
	}
	x.queueView(queueRequest(v, "B", "B"))
	x.event("opened", "session")
	x.expect("send", "")
	x.event("delta", "answer")
	x.event("done", "")
	if x.expect("send", "").Text != "B" || x.state().Chat == "" {
		t.Fatal("lost new chat")
	}
}
func TestQueueHeldAfter(t *testing.T) {
	for _, end := range []string{"cancelled", "interrupted", "limit", "refused", "empty", "lock", "other", "stop"} {
		t.Run(end, func(t *testing.T) {
			x := answering(t)
			v := x.waitMessage("B")
			switch end {
			case "lock":
				x.tr.mu.Lock()
				x.tr.screenLocked = true
				x.tr.mu.Unlock()
				x.event("done", "")
			case "stop":
				x.must("cancel")
				x.expect("cancel", "")
				x.event("done", "")
			case "other":
				x.must("chat-new")
				if len(x.queueView("poll:0:0").Queue) != 0 {
					t.Fatal("wrong chat")
				}
				x.event("done", "")
				x.must("chat-open:" + v.Chat)
			case "interrupted":
				x.event(end, "timeout")
			default:
				x.event(end, "")
			}
			held := x.queueView("poll:0:0")
			if !held.QueueHeld || len(held.Queue) != 1 {
				t.Fatal("not held")
			}
			x.silent()
		})
	}
}
func TestHeldQueueNeedsAPress(t *testing.T) {
	x := answering(t)
	x.waitMessage("B")
	x.waitMessage("C")
	x.event("cancelled", "")
	x.silent()
	x.must("queue-send")
	if x.expect("send", "").Text != "B" {
		t.Fatal("wrong head")
	}
	x.event("delta", "ok")
	x.event("done", "")
	if x.expect("send", "").Text != "C" {
		t.Fatal("did not resume")
	}
}
func TestNewMessageLeavesHeldQueue(t *testing.T) {
	x := answering(t)
	x.waitMessage("B")
	x.event("cancelled", "")
	x.turn("C")
	if x.expect("send", "").Text != "C" {
		t.Fatal("wrong message")
	}
	x.event("delta", "ok")
	x.event("done", "")
	x.silent()
	if !x.queueView("poll:0:0").QueueHeld {
		t.Fatal("released")
	}
}
func TestDropGivesTextAndFilesBack(t *testing.T) {
	x := answering(t)
	x.attach(x.note("b.txt", "B"))
	v := x.waitMessage("B")
	if len(v.Items) != 0 || len(v.Queue) != 1 || v.Queue[0].Files != 1 || !slices.Equal(v.Queue[0].Names, []string{"b.txt"}) {
		t.Fatal("files")
	}
	x.attach(x.note("c.txt", "C"))
	v = x.queueView("queue-drop:B")
	if v.Dropped == nil || v.Dropped.Token != "B" || v.Dropped.Text != "B" || len(v.Items) != 2 || v.Items[0].Name != "c.txt" || v.Items[1].Name != "b.txt" {
		t.Fatal("restore")
	}
	if _, e := x.call("queue-drop:B"); e != "QueueGone" {
		t.Fatal(e)
	}
}
func TestQueueNoRoom(t *testing.T) {
	x := answering(t)
	x.attach(x.note("b.txt", "B"))
	x.waitMessage("B")
	for i := range maxTurnItems {
		x.attach(x.note(fmt.Sprintf("%d.txt", i), "C"))
	}
	if _, e := x.call("queue-drop:B"); e != "QueueNoRoom" {
		t.Fatal(e)
	}
	v := x.queueView("poll:0:0")
	if len(v.Queue) != 1 || len(v.Items) != maxTurnItems {
		t.Fatal("partial restore")
	}
}
func TestDropRacesTheStart(t *testing.T) {
	x := answering(t)
	x.waitMessage("B")
	done := make(chan bool, 1)
	go func() { done <- x.tr.event(trialEvent{Kind: "done"}) }()
	_, err := x.call("queue-drop:B")
	if !<-done {
		t.Fatal("end")
	}
	switch err {
	case "":
		x.silent()
	case "QueueGone":
		if x.expect("send", "").Text != "B" {
			t.Fatal("lost")
		}
	default:
		t.Fatal(err)
	}
}
func TestQueueKeepsFilesApart(t *testing.T) {
	x := answering(t)
	for _, s := range []string{"B", "C"} {
		x.attach(x.note(s+".txt", s))
		x.waitMessage(s)
	}
	x.attach(x.note("D.txt", "D"))
	for _, s := range []string{"B", "C"} {
		x.event("done", "")
		m := x.expect("send", "")
		if len(m.Items) != 1 || m.Items[0].Name != s+".txt" {
			t.Fatal("mixed")
		}
		x.event("delta", "ok")
	}
	if files := x.state().Items; len(files) != 1 || files[0].Name != "D.txt" {
		t.Fatal("lost draft")
	}
}
func TestQueueFull(t *testing.T) {
	x := answering(t)
	for i := range 5 {
		x.waitMessage(fmt.Sprint(i))
	}
	if _, e := x.call(queueRequest(x.state(), "six", "six")); e != "QueueFull" {
		t.Fatal(e)
	}
}
func TestQueueEndsWith(t *testing.T) {
	for _, end := range []string{"logout", "delete", "helper"} {
		t.Run(end, func(t *testing.T) {
			x := answering(t)
			x.attach(mustWriteFile(t, t.TempDir(), "b.png", testPNG(t, 20, 20)))
			path := x.tr.staged[0].thumbPath
			if _, err := os.Stat(path); err != nil {
				t.Fatal(err)
			}
			v := x.waitMessage("B")
			x.event("cancelled", "")
			switch end {
			case "logout":
				x.must("logout")
			case "delete":
				x.must(x.idsJSON("chat-delete:", []string{v.Chat}, nil))
			case "helper":
				x.tr.cleanupStaging()
			}
			if _, err := os.Stat(path); !os.IsNotExist(err) {
				t.Fatal("thumbnail remains")
			}
		})
	}
}
func TestQueueTextIsNotInEveryPoll(t *testing.T) {
	x := answering(t)
	x.waitMessage("B")
	v := x.queueView("poll:0:0")
	if len(v.Queue) != 1 || v.Queue[0].Text != "B" {
		t.Fatal("missing on replay")
	}
	v = x.queueView("poll:" + v.Next)
	if len(v.Queue) > 0 && (v.Queue[0].Text != "" || len(v.Queue[0].Names) != 0) {
		t.Fatal("resent")
	}
}
func TestQueueEscapedTextFits(t *testing.T) {
	x := answering(t)
	for i := range 5 {
		x.queueView(queueRequest(x.state(), fmt.Sprint(i), strings.Repeat("\x01", 4095)+"x"))
	}
	if len(x.queueView("poll:0:0").Queue) != 5 {
		t.Fatal("missing rows")
	}
}
func TestOldTabUnchanged(t *testing.T) {
	x := answering(t)
	if x.queueView("poll:0:0").CanQueue {
		t.Fatal("legacy poll changed")
	}
	if !x.queueView("poll:edit:0:0").CanQueue {
		t.Fatal("no support")
	}
	req, _ := x.turnRequest("B", x.state().Chat, nil)
	if _, e := x.call(req); e != "InvalidTurn" {
		t.Fatal(e)
	}
	x.silent()
}
func TestQueueSurvivesARestartedCLI(t *testing.T) {
	a := newScriptAgent(t)
	r := newCLIRig(t, a, "")
	arrived, release := a.hang("session/prompt")
	defer release()
	r.send("A")
	r.arrive(arrived)
	r.queueView(queueRequest(r.state_(), "B", "B"))
	r.must("cancel")
	release()
	r.until("stopped", func(c chatReply) bool { return c.State == "ready" })
	r.release()
	r.must("queue-send")
	r.sent("B")
	if !slices.Equal(a.allPrompts(), []string{"A", "B"}) {
		t.Fatal("wrong prompts")
	}
}

func TestQueueReopensReleasedSession(t *testing.T) {
	x := answering(t)
	x.waitMessage("B")
	x.event("cancelled", "")
	x.tr.mu.Lock()
	session := x.tr.held
	x.tr.held, x.tr.heldFresh = "", false
	x.tr.mu.Unlock()
	x.must("queue-send")
	x.expect("open", session)
	x.event("opened", session)
	if x.expect("send", "").Text != "B" {
		t.Fatal("wrong turn")
	}
	x.silent()
}

func TestQueueLateAfterStop(t *testing.T) {
	x := answering(t)
	req := queueRequest(x.state(), "B", "B")
	x.event("cancelled", "")
	if !x.queueView(req).QueueHeld {
		t.Fatal("sent after stop")
	}
	x.silent()
}
func TestQueueQuestions(t *testing.T) {
	x := answering(t)
	if !x.queueView("poll:edit:0:0").CanQueue {
		t.Fatal("no support")
	}
	x.attach(x.note("secret.txt", "test"))
	x.tr.mu.Lock()
	x.tr.pref.ShareAccepted = false
	x.tr.staged[0].meta.Warn = "secret"
	x.tr.mu.Unlock()
	req := queueRequest(x.state(), "B", "B")
	if _, e := x.call(req); e != "ConsentRequired" {
		t.Fatal(e)
	}
	x.must("share-accept")
	if _, e := x.call(req); e != "SecretWarning" {
		t.Fatal(e)
	}
	if len(x.state().Items) != 1 {
		t.Fatal("lost item")
	}
}

func BenchmarkPollWithQueue(b *testing.B) {
	for _, n := range []int{0, 5} {
		b.Run(fmt.Sprint(n), func(b *testing.B) {
			tr := newTrial(trialView{State: "streaming"}, nil, nil, func() {}, "", b.TempDir())
			tr.records = true
			tr.viewNo = 1
			tr.chat = strings.Repeat("a", 32)
			tr.panel.appendMessage("user", "text", "A", "")
			tr.queue.chat = tr.chat
			for i := range n {
				tr.queue.messages = append(tr.queue.messages, waitingMessage{token: fmt.Sprint(i), text: strings.Repeat("x", 16<<10)})
			}
			b.ReportAllocs()
			for b.Loop() {
				if _, ok := tr.pollPage(1, 0, true); !ok {
					b.Fatal("poll")
				}
			}
		})
	}
}

func TestQueueLockBeforeAnswer(t *testing.T) {
	x := answering(t)
	x.waitMessage("B")
	x.tr.handleScreenLock(true)
	x.tr.handleScreenLock(false)
	x.event("done", "")
	if !x.queueView("poll:0:0").QueueHeld {
		t.Fatal("lock did not hold queue")
	}
	x.silent()
}

func TestQueueNoAutomaticRetryAfterRefusal(t *testing.T) {
	x := answering(t)
	x.waitMessage("B")
	x.tr.mu.Lock()
	x.tr.held = ""
	x.tr.mu.Unlock()
	x.event("done", "")
	x.expect("open", "sess-first")
	x.must("cancel")
	x.event("opened", "sess-first")
	v := x.queueView("poll:0:0")
	if !v.QueueHeld || len(v.Queue) != 1 || v.Turn.State != "refused" {
		t.Fatal("lost refused turn")
	}
	x.silent()
}

func TestQueueHeldAtBudgetLimit(t *testing.T) {
	for _, drop := range []bool{true, false} {
		name := "keep-then-cleanup"
		if drop {
			name = "drop-then-cleanup"
		}
		t.Run(name, func(t *testing.T) {
			x := newHistHarness(t, trialLimit-2, nil)
			x.turn("A")
			x.expect("send", "")
			x.event("delta", "ok")

			x.attach(mustWriteFile(t, t.TempDir(), "b.png", testPNG(t, 20, 20)))
			x.waitMessage("B")
			x.attach(mustWriteFile(t, t.TempDir(), "c.png", testPNG(t, 20, 20)))
			thumbC := x.tr.staged[0].thumbPath
			stageDir := filepath.Dir(thumbC)
			x.waitMessage("C")
			// Non-queue draft must still be cleaned at limit.
			x.attach(mustWriteFile(t, t.TempDir(), "d.png", testPNG(t, 20, 20)))
			thumbD := x.tr.staged[0].thumbPath

			x.event("done", "")
			m := x.expect("send", "")
			if m.Text != "B" || len(m.Items) != 1 || m.Items[0].Name != "b.png" {
				t.Fatalf("wrong queued turn: %+v", m)
			}
			x.event("delta", "last")
			x.event("done", "")

			v := x.queueView("poll:edit:0:0")
			if v.State != "limit" || v.Used != trialLimit {
				t.Fatalf("expected limit/%d, got %s/%d", trialLimit, v.State, v.Used)
			}
			if !v.QueueHeld || len(v.Queue) != 1 || v.Queue[0].Token != "C" || v.Queue[0].Files != 1 {
				t.Fatalf("queue wiped at budget limit: held=%v rows=%+v", v.QueueHeld, v.Queue)
			}
			if len(v.Items) != 0 {
				t.Fatalf("non-queue draft remained at limit: %+v", v.Items)
			}
			if _, err := os.Stat(thumbD); !os.IsNotExist(err) {
				t.Fatalf("non-queue draft thumb leaked at limit: %v", err)
			}
			if _, err := os.Stat(thumbC); err != nil {
				t.Fatalf("queued thumb missing at limit: %v", err)
			}
			if _, e := x.call("queue-send"); e != "InvalidTurn" {
				t.Fatalf("queue-send at limit: %q", e)
			}
			x.silent()

			if drop {
				d := x.queueView("queue-drop:C")
				if d.Dropped == nil || d.Dropped.Token != "C" || d.Dropped.Text != "C" || len(d.Items) != 1 || d.Items[0].Name != "c.png" || len(d.Queue) != 0 || d.QueueHeld {
					t.Fatalf("drop at limit: %+v", d)
				}
				if _, err := os.Stat(thumbC); err != nil {
					t.Fatalf("dropped thumb missing: %v", err)
				}
			}

			x.tr.cleanupStaging()
			if _, err := os.Stat(thumbC); !os.IsNotExist(err) {
				t.Fatalf("queued thumb leaked after cleanup: %v", err)
			}
			if _, err := os.Stat(stageDir); !os.IsNotExist(err) {
				t.Fatalf("stageDir leaked after cleanup: %v", err)
			}
		})
	}
}

func TestQueueHeldAcrossWorkerFailure(t *testing.T) {
	for _, drop := range []bool{true, false} {
		name := "keep-then-cleanup"
		if drop {
			name = "drop-then-cleanup"
		}
		t.Run(name, func(t *testing.T) {
			x := answering(t)
			x.attach(mustWriteFile(t, t.TempDir(), "b.png", testPNG(t, 20, 20)))
			thumbB := x.tr.staged[0].thumbPath
			stageDir := filepath.Dir(thumbB)
			x.waitMessage("B")
			x.event("cancelled", "")
			// Non-queue draft while idle with held queue.
			x.attach(mustWriteFile(t, t.TempDir(), "d.png", testPNG(t, 20, 20)))
			thumbD := x.tr.staged[0].thumbPath

			x.tr.failSession("transport")

			v := x.queueView("poll:edit:0:0")
			if v.State != "failed" {
				t.Fatalf("state = %q, want failed", v.State)
			}
			if !v.QueueHeld || len(v.Queue) != 1 || v.Queue[0].Token != "B" || v.Queue[0].Text != "B" || v.Queue[0].Files != 1 {
				t.Fatalf("held queue wiped across worker failure: held=%v rows=%+v", v.QueueHeld, v.Queue)
			}
			if len(v.Items) != 0 {
				t.Fatalf("non-queue draft remained after failure: %+v", v.Items)
			}
			if _, err := os.Stat(thumbD); !os.IsNotExist(err) {
				t.Fatalf("non-queue draft thumb leaked: %v", err)
			}
			if _, err := os.Stat(thumbB); err != nil {
				t.Fatalf("queued thumb missing after failure: %v", err)
			}
			if _, e := x.call("queue-send"); e != "InvalidTurn" {
				t.Fatalf("queue-send after failure: %q", e)
			}

			if drop {
				d := x.queueView("queue-drop:B")
				if d.Dropped == nil || d.Dropped.Token != "B" || d.Dropped.Text != "B" || len(d.Items) != 1 || d.Items[0].Name != "b.png" || len(d.Queue) != 0 || d.QueueHeld {
					t.Fatalf("drop after failure: %+v", d)
				}
			}

			x.tr.cleanupStaging()
			if _, err := os.Stat(thumbB); !os.IsNotExist(err) {
				t.Fatalf("queued thumb leaked after cleanup: %v", err)
			}
			if _, err := os.Stat(stageDir); !os.IsNotExist(err) {
				t.Fatalf("stageDir leaked after cleanup: %v", err)
			}
		})
	}
}

func TestQueuePollWhileOpening(t *testing.T) {
	x := newHistHarness(t, 0, nil)
	x.must("chat-new")
	x.tr.mu.Lock()
	x.tr.held = ""
	x.tr.mu.Unlock()
	v, _ := x.turn("A")
	x.expect("open", "")
	if v.Chat != "" {
		t.Fatal("already numbered")
	}

	// 5 long texts that fit within replyLimit together (15 KiB) to expose retransmission.
	longTexts := make([]string, 5)
	for i := range 5 {
		longTexts[i] = fmt.Sprintf("m%d-%s", i, strings.Repeat("x", 3000))
		x.queueView(queueRequest(v, fmt.Sprintf("q%d", i), longTexts[i]))
	}

	// First poll while opening (no blocks yet, Next stays "0:0") delivers rows once.
	p1 := x.queueView("poll:edit:0:0")
	if p1.Next != "0:0" || len(p1.Queue) != 5 || p1.Queue[0].Text != longTexts[0] {
		t.Fatalf("first poll while opening: next=%q rows=%d", p1.Next, len(p1.Queue))
	}
	// Repeated unchanged poll:0:0 must not retransmit the 5 long texts.
	for i := range 3 {
		p := x.queueView("poll:0:0")
		if p.Next != "0:0" {
			t.Fatalf("poll %d unexpected cursor %q", i, p.Next)
		}
		for _, r := range p.Queue {
			if r.Text != "" || len(r.Names) != 0 {
				t.Fatalf("retransmitted long queue text on unchanged poll:0:0 (%d bytes)", len(r.Text))
			}
		}
		if len(p.Queue) != 0 {
			t.Fatalf("unchanged poll:0:0 resent %d queue rows", len(p.Queue))
		}
	}

	// Real cursor reset while total == 0 restores rows.
	pr := x.queueView("poll:edit:5:0")
	if !pr.Reset || len(pr.Queue) != 5 || pr.Queue[4].Text != longTexts[4] {
		t.Fatalf("real reset lost queue rows: reset=%v rows=%d", pr.Reset, len(pr.Queue))
	}
	if p := x.queueView("poll:edit:0:0"); len(p.Queue) != 0 {
		t.Fatalf("unchanged poll after reset resent rows: %d", len(p.Queue))
	}

	// Queue change while total == 0 delivers updated rows once, then stops.
	x.queueView("queue-drop:q4")
	pc := x.queueView("poll:edit:0:0")
	if len(pc.Queue) != 4 || pc.Queue[3].Text != longTexts[3] {
		t.Fatalf("change lost rows: %d", len(pc.Queue))
	}
	if p := x.queueView("poll:edit:0:0"); len(p.Queue) != 0 {
		t.Fatalf("unchanged poll after change resent rows: %d", len(p.Queue))
	}
	x.queueView(queueRequest(v, "q4", longTexts[4]))
	if p := x.queueView("poll:edit:0:0"); len(p.Queue) != 5 {
		t.Fatalf("re-enqueue lost rows: %d", len(p.Queue))
	}
	if p := x.queueView("poll:edit:0:0"); len(p.Queue) != 0 {
		t.Fatalf("unchanged poll after re-enqueue resent rows: %d", len(p.Queue))
	}

	// Finish opening A so the conversation has an ID and user block (total == 1).
	x.event("opened", "sess-opening")
	x.expect("send", "")
	chatA := x.state().Chat
	if chatA == "" {
		t.Fatal("missing chat ID after opened")
	}

	// Reopening (fresh poll:edit:0:0 with rows) keeps rows, next poll does not resend.
	ro := x.queueView("poll:edit:0:0")
	if ro.Next == "0:0" || len(ro.Queue) != 5 || ro.Queue[0].Text != longTexts[0] {
		t.Fatalf("reopen lost rows: next=%q rows=%d", ro.Next, len(ro.Queue))
	}
	if p := x.queueView("poll:edit:" + ro.Next); len(p.Queue) != 0 {
		t.Fatalf("unchanged poll after reopen resent rows: %d", len(p.Queue))
	}

	// Switching away and switching back must not lose rows (even on non-zero or stale-view poll).
	other := x.must("chat-new")
	if p := x.queueView("poll:edit:0:0"); len(p.Queue) != 0 {
		t.Fatalf("leaked rows onto other chat: %d", len(p.Queue))
	}
	back := x.must("chat-open:" + chatA)
	sb := x.queueView(fmt.Sprintf("poll:edit:%d:0:0", back.View))
	if len(sb.Queue) != 5 || sb.Queue[0].Text != longTexts[0] {
		t.Fatalf("lost rows after switching back: %d", len(sb.Queue))
	}
	if p := x.queueView(fmt.Sprintf("poll:edit:%d:%s", back.View, sb.Next)); len(p.Queue) != 0 {
		t.Fatalf("unchanged poll after switch resent rows: %d", len(p.Queue))
	}
	// Stale view cursor also restores rows.
	stale := x.queueView(fmt.Sprintf("poll:edit:%d:1:0", other.View))
	if len(stale.Queue) != 5 || stale.Queue[0].Text != longTexts[0] {
		t.Fatalf("stale-view poll lost rows: %d", len(stale.Queue))
	}
}

func TestQueueActionsFitReplyLimit(t *testing.T) {
	for _, tc := range []struct {
		name     string
		fileChar string
		textChar string
	}{
		{"angle-names-and-ctrl-text", "<", "\x01"},
		{"quote-names-and-ctrl-text", "\"", "\x01"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			x := answering(t)
			dir := t.TempDir()
			var paths []string
			for i := range worker.MaxItems {
				fname := strings.Repeat(tc.fileChar, 245) + fmt.Sprintf("_%d.png", i)
				paths = append(paths, mustWriteFile(t, dir, fname, testPNG(t, 12, 12)))
			}
			// Maximum allowed text (worker.InputLimit == 4096).
			maxText := strings.Repeat(tc.textChar, worker.InputLimit-1) + "x"
			// Text over limit must still be rejected.
			if _, e := x.call(queueRequest(x.state(), "over", maxText+"y")); e != "InvalidTurn" {
				t.Fatalf("text over InputLimit accepted: %q", e)
			}

			x.attach(paths...)
			// Enqueue first message with 5 worst-case files + worst-case 4096 text.
			x.queueView(queueRequest(x.state(), "q0", maxText))
			for i := 1; i < 5; i++ {
				x.queueView(queueRequest(x.state(), fmt.Sprintf("q%d", i), maxText))
			}

			// Poll fits replyLimit and keeps all 5 rows.
			p := x.queueView("poll:edit:0:0")
			if len(p.Queue) != 5 {
				t.Fatalf("poll rows = %d, want 5", len(p.Queue))
			}

			// Dropping q0 returns full 4096-byte text and all 5 worst-case files within replyLimit.
			d := x.queueView("queue-drop:q0")
			if d.Dropped == nil || d.Dropped.Token != "q0" || d.Dropped.Text != maxText {
				t.Fatalf("dropped text corrupted: len=%d", len(d.Dropped.Text))
			}
			if len(d.Items) != worker.MaxItems {
				t.Fatalf("dropped items = %d, want %d", len(d.Items), worker.MaxItems)
			}

			// Hold queue and trigger queue-send with 5 worst-case files still staged in draft.
			x.event("cancelled", "")
			raw, derr, err := x.dispatchTimed("queue-send")
			if err != nil || derr != nil || len(raw) > replyLimit {
				t.Fatalf("queue-send reply: len=%d derr=%v err=%v", len(raw), derr, err)
			}
			if x.expect("send", "").Text != maxText {
				t.Fatal("wrong sent text")
			}
		})
	}
}

func TestQueueStopDuringOpening(t *testing.T) {
	t.Run("stop-while-first-turn-opening", func(t *testing.T) {
		x := newHistHarness(t, 0, nil)
		x.must("chat-new")
		x.tr.mu.Lock()
		x.tr.held = ""
		x.tr.mu.Unlock()
		v, _ := x.turn("A")
		x.expect("open", "")
		x.queueView(queueRequest(v, "B", "B"))
		x.must("cancel")
		x.event("opened", "sess-stop-open")
		got := x.queueView("poll:edit:0:0")
		if got.Turn.State != turnRefused || got.Turn.Reason != reasonCancelled {
			t.Fatalf("turn = %+v, want refused/cancelled", got.Turn)
		}
		if !got.QueueHeld || len(got.Queue) != 1 || got.Queue[0].Token != "B" {
			t.Fatalf("queue after stop during opening: held=%v rows=%+v", got.QueueHeld, got.Queue)
		}
		x.silent()
	})

	t.Run("stop-while-queued-turn-opening", func(t *testing.T) {
		x := answering(t)
		x.attach(x.note("b.txt", "B"))
		x.waitMessage("B")
		x.waitMessage("C")
		x.tr.mu.Lock()
		x.tr.held = ""
		x.tr.mu.Unlock()
		x.event("done", "")
		x.expect("open", "sess-first")
		x.must("cancel")
		x.event("opened", "sess-first")

		got := x.queueView("poll:edit:0:0")
		if !got.QueueHeld || len(got.Queue) != 2 || got.Queue[0].Token != "B" || got.Queue[1].Token != "C" {
			t.Fatalf("queue after stop during queued opening: held=%v rows=%+v", got.QueueHeld, got.Queue)
		}
		x.silent()
		// Can still drop B and recover its file.
		d := x.queueView("queue-drop:B")
		if d.Dropped == nil || d.Dropped.Text != "B" || len(d.Items) != 1 || d.Items[0].Name != "b.txt" || len(d.Queue) != 1 || !d.QueueHeld {
			t.Fatalf("drop after stop: %+v", d)
		}
	})

	t.Run("lock-while-queued-turn-opening", func(t *testing.T) {
		x := answering(t)
		x.attach(x.note("b.txt", "B"))
		x.waitMessage("B")
		x.waitMessage("C")
		x.tr.mu.Lock()
		x.tr.held = ""
		x.tr.mu.Unlock()
		x.event("done", "")
		x.expect("open", "sess-first")
		x.tr.handleScreenLock(true)
		x.event("opened", "sess-first")

		x.silent()
		got := x.queueView("poll:edit:0:0")
		if !got.QueueHeld || len(got.Queue) != 2 || got.Queue[0].Token != "B" || got.Queue[1].Token != "C" {
			t.Fatalf("lock during queued opening did not hold B: held=%v rows=%+v state=%q", got.QueueHeld, got.Queue, got.State)
		}
		if _, e := x.call("queue-send"); e != "InvalidTurn" {
			t.Fatalf("queue-send while locked: %q", e)
		}
		x.tr.handleScreenLock(false)
		x.must("queue-send")
		m := x.expect("send", "")
		if m.Text != "B" || len(m.Items) != 1 || m.Items[0].Name != "b.txt" {
			t.Fatalf("wrong send after unlock: %+v", m)
		}
	})

	t.Run("advance-stops-playback-without-deadlock", func(t *testing.T) {
		x := answering(t)
		x.waitMessage("B")
		x.tr.mu.Lock()
		x.tr.view.Playing = "clip-1"
		x.tr.mu.Unlock()
		// Hold voiceMu while advancing: finishTurnEvent must release histMu before
		// stopRemovedPlayer acquires voiceMu (lock order: voiceMu -> histMu -> mu).
		x.tr.voiceMu.Lock()
		done := make(chan bool, 1)
		go func() { done <- x.tr.event(trialEvent{Kind: "done"}) }()
		m, ok := x.next(500 * time.Millisecond)
		x.tr.voiceMu.Unlock()
		if !<-done {
			t.Fatal("done refused")
		}
		if !ok || m.Kind != "send" || m.Text != "B" {
			t.Fatalf("deadlock or blocked send while voiceMu held: ok=%v msg=%+v", ok, m)
		}
	})

	t.Run("lock-during-last-delivery-never-leaves-empty-held", func(t *testing.T) {
		x := answering(t)
		x.waitMessage("B")
		x.clog()
		x.event("done", "")
		// Wait until B is writing on the pipe (t.live != nil && t.live.writing).
		for deadline := time.Now().Add(2 * time.Second); ; time.Sleep(time.Millisecond) {
			x.tr.mu.Lock()
			writing := x.tr.live != nil && x.tr.live.writing
			x.tr.mu.Unlock()
			if writing {
				break
			}
			if time.Now().After(deadline) {
				t.Fatal("B never started writing")
			}
		}
		x.tr.handleScreenLock(true)
		// Drain clogged pipe so B finishes writing and delivers.
		_ = x.h.pr.SetReadDeadline(time.Now().Add(2 * time.Second))
		for {
			line, err := x.out.ReadBytes('\n')
			if err != nil {
				t.Fatalf("drain pipe: %v", err)
			}
			if strings.Contains(string(line), `"Text":"B"`) {
				break
			}
		}
		v := x.until("delivered", func(c chatReply) bool { return c.State == "streaming" && c.Turn.State == turnSent })
		_ = v
		q := x.queueView("poll:edit:0:0")
		if q.QueueHeld || len(q.Queue) != 0 {
			t.Fatalf("empty queue left held: held=%v rows=%+v", q.QueueHeld, q.Queue)
		}
	})
}

func TestQueueOpeningFilesRemainSeparate(t *testing.T) {
	t.Run("cannot-steal-opening-file", func(t *testing.T) {
		x := newHistHarness(t, 0, nil)
		x.must("chat-new")
		x.tr.mu.Lock()
		x.tr.held = ""
		x.tr.mu.Unlock()
		x.attach(x.note("a.txt", "A"))
		v, _ := x.turn("A")
		x.expect("open", "")
		// v.Items still shows a.txt while opening; claiming it for B must fail.
		if _, e := x.call(queueRequest(v, "B", "B")); e != "ItemsChanged" {
			t.Fatalf("queued turn stole opening file: %q", e)
		}
		// Queueing B with no items succeeds and keeps a.txt for A.
		noItems := v
		noItems.Items = nil
		x.queueView(queueRequest(noItems, "B", "B"))
		x.event("opened", "sess-sep1")
		mA := x.expect("send", "")
		if mA.Text != "A" || len(mA.Items) != 1 || mA.Items[0].Name != "a.txt" {
			t.Fatalf("A lost its file: %+v", mA)
		}
		x.event("delta", "ok")
		x.event("done", "")
		mB := x.expect("send", "")
		if mB.Text != "B" || len(mB.Items) != 0 {
			t.Fatalf("B got A's file: %+v", mB)
		}
	})

	t.Run("non-prefix-opening-file-stays-separate", func(t *testing.T) {
		x := newHistHarness(t, 0, nil)
		x.must("chat-new")
		x.tr.mu.Lock()
		x.tr.held = ""
		x.tr.mu.Unlock()
		x.attach(x.note("a.txt", "A"))
		v, _ := x.turn("A")
		x.expect("open", "")
		// Simulate b.txt ahead of a.txt in staged (as restoreLocked does).
		x.tr.mu.Lock()
		aItem := x.tr.staged[0]
		bItem := internalStaged{
			meta: stagedItem{ID: "id-b", Kind: "text", Name: "b.txt", Bytes: 1},
			att:  acp.Attachment{Kind: "text", Name: "b.txt", MIME: "text/plain", Data: []byte("B")},
		}
		x.tr.staged = []internalStaged{bItem, aItem}
		x.tr.rebuildItemsLocked()
		x.tr.mu.Unlock()

		// Claiming a.txt must fail; claiming b.txt must take only b.txt.
		reqA, _ := json.Marshal(map[string]any{"Text": "B", "Token": "B", "Items": []string{aItem.meta.ID}, "After": v.Turn.Token, "Chat": v.Chat})
		if _, e := x.call("queue:" + string(reqA)); e != "ItemsChanged" {
			t.Fatalf("stole opening file at non-prefix index: %q", e)
		}
		reqB, _ := json.Marshal(map[string]any{"Text": "B", "Token": "B", "Items": []string{"id-b"}, "After": v.Turn.Token, "Chat": v.Chat})
		x.queueView("queue:" + string(reqB))

		x.event("opened", "sess-sep2")
		mA := x.expect("send", "")
		if mA.Text != "A" || len(mA.Items) != 1 || mA.Items[0].Name != "a.txt" {
			t.Fatalf("A got wrong file: %+v", mA)
		}
		x.event("delta", "ok")
		x.event("done", "")
		mB := x.expect("send", "")
		if mB.Text != "B" || len(mB.Items) != 1 || mB.Items[0].Name != "b.txt" {
			t.Fatalf("B got wrong file: %+v", mB)
		}
	})

	t.Run("queued-opening-keeps-files-separate-from-next-queued", func(t *testing.T) {
		x := answering(t)
		x.attach(x.note("b.txt", "B"))
		x.waitMessage("B")
		x.attach(x.note("c.txt", "C"))
		x.tr.mu.Lock()
		x.tr.held = ""
		x.tr.mu.Unlock()
		x.event("done", "")
		x.expect("open", "sess-first")
		// B is now opening with b.txt (inside queue); c.txt is in staged.
		x.queueView(queueRequest(x.state(), "C", "C"))
		x.event("opened", "sess-first")
		mB := x.expect("send", "")
		if mB.Text != "B" || len(mB.Items) != 1 || mB.Items[0].Name != "b.txt" {
			t.Fatalf("B mixed files: %+v", mB)
		}
		x.event("delta", "ok")
		x.event("done", "")
		mC := x.expect("send", "")
		if mC.Text != "C" || len(mC.Items) != 1 || mC.Items[0].Name != "c.txt" {
			t.Fatalf("C mixed files: %+v", mC)
		}
	})
}

func TestQueueAfterPreviousTurnAsNextStarts(t *testing.T) {
	t.Run("same-chat-queues-behind-B", func(t *testing.T) {
		x := answering(t)
		reqC := queueRequest(x.state(), "C", "C") // After == A
		x.waitMessage("B")
		x.event("done", "")
		if x.expect("send", "").Text != "B" {
			t.Fatal("B did not start")
		}
		// C arrives with After=A right after B started on the same chat.
		v := x.queueView(reqC)
		if len(v.Queue) != 1 || v.Queue[0].Token != "C" || v.QueueHeld {
			t.Fatalf("C not queued safely behind B: %+v", v)
		}
		x.event("delta", "ok")
		x.event("done", "")
		if x.expect("send", "").Text != "C" {
			t.Fatal("C did not run after B")
		}
		x.event("delta", "ok")
		x.event("done", "")
		x.silent()
	})

	t.Run("duplicate-token-rejected", func(t *testing.T) {
		x := answering(t)
		dupB := queueRequest(x.state(), "B", "B") // After == A, Token == B
		x.waitMessage("B")
		x.event("done", "")
		if x.expect("send", "").Text != "B" {
			t.Fatal("B did not start")
		}
		if _, e := x.call(dupB); e != "InvalidTurn" {
			t.Fatalf("duplicate B accepted: %q", e)
		}
		x.silent()
	})

	t.Run("wrong-chat-rejected", func(t *testing.T) {
		x := answering(t)
		reqC := queueRequest(x.state(), "C", "C") // After == A, Chat == chat1
		x.waitMessage("B")
		x.event("done", "")
		if x.expect("send", "").Text != "B" {
			t.Fatal("B did not start")
		}
		x.must("chat-new")
		if _, e := x.call(reqC); e != "InvalidTurn" {
			t.Fatalf("C accepted on wrong chat: %q", e)
		}
		x.silent()
	})

	t.Run("unrelated-manual-turn-rejects-stale-after", func(t *testing.T) {
		x := answering(t)
		reqC := queueRequest(x.state(), "C", "C") // After == A
		x.event("cancelled", "")
		x.turn("D")
		if x.expect("send", "").Text != "D" {
			t.Fatal("D did not start")
		}
		if _, e := x.call(reqC); e != "InvalidTurn" {
			t.Fatalf("stale After=A accepted during unrelated turn D: %q", e)
		}
		x.silent()
	})
}

func TestQueueValidationMatchesTurn(t *testing.T) {
	x := answering(t)
	s := x.state()

	for _, bad := range []struct {
		name string
		req  string
	}{
		{"empty-no-items", queueRequest(s, "t1", "   ")},
		{"over-limit", queueRequest(s, "t2", strings.Repeat("a", worker.InputLimit+1))},
		{"nul-byte", queueRequest(s, "t3", "hi\x00there")},
		{"bad-token", queueRequest(s, "bad token!", "hi")},
		{"edits-nonzero", func() string {
			b, _ := json.Marshal(map[string]any{"Text": "hi", "Token": "t5", "Items": []string{}, "After": s.Turn.Token, "Chat": s.Chat, "Edits": 2})
			return "queue:" + string(b)
		}()},
	} {
		t.Run(bad.name, func(t *testing.T) {
			if _, e := x.call(bad.req); e != "InvalidTurn" {
				t.Fatalf("%s: got %q, want InvalidTurn", bad.name, e)
			}
		})
	}

	// Empty Chat is rejected once a turn started on an already-numbered conversation.
	t.Run("empty-chat-on-numbered", func(t *testing.T) {
		x := answering(t)
		x.event("done", "")
		x.turn("A2")
		x.expect("send", "")
		x.event("delta", "ans2")
		s2 := x.state()
		b, _ := json.Marshal(map[string]any{"Text": "hi", "Token": "t4", "Items": []string{}, "After": s2.Turn.Token, "Chat": ""})
		if _, e := x.call("queue:" + string(b)); e != "InvalidTurn" {
			t.Fatalf("empty-chat-on-numbered: got %q, want InvalidTurn", e)
		}
	})

	// Empty text WITH a staged file is allowed (matches turn:).
	t.Run("file-only", func(t *testing.T) {
		x := answering(t)
		x.attach(x.note("only.txt", "data"))
		v := x.queueView(queueRequest(x.state(), "fileonly", ""))
		if len(v.Queue) != 1 || v.Queue[0].Files != 1 {
			t.Fatalf("file-only queue failed: %+v", v)
		}
		x.event("done", "")
		if x.expect("send", "").Text != "" {
			t.Fatal("wrong file-only turn")
		}
	})

	// Disallowed states after turn ends (e.g. choose, connecting for model change,
	// disconnected, stopped) reject queue: just like turn:.
	t.Run("disallowed-states", func(t *testing.T) {
		x := answering(t)
		x.event("done", "")
		s2 := x.state()
		for _, tc := range []struct {
			name  string
			setup func()
		}{
			{"choose", func() { x.tr.view.State = "choose" }},
			{"model-change", func() { x.tr.view.State = "connecting"; x.tr.pendingModel = true }},
			{"disconnected", func() { x.tr.desk = &desk{off: true}; x.tr.view.State = stateOff }},
			{"stopped", func() { x.tr.desk = nil; x.tr.sup = &supervisor{stopped: true}; x.tr.view.State = "stopped" }},
		} {
			t.Run(tc.name, func(t *testing.T) {
				x.tr.mu.Lock()
				x.tr.pendingModel = false
				tc.setup()
				x.tr.mu.Unlock()
				if _, e := x.call(queueRequest(s2, "tok-"+tc.name, "hi")); e != "InvalidTurn" {
					t.Fatalf("queue accepted in %s state: %q", tc.name, e)
				}
			})
		}
	})
}

func TestQueueOpeningRefusalNoLossOrRepeat(t *testing.T) {
	x := answering(t)
	x.attach(x.note("b.txt", "B"))
	x.waitMessage("B")
	x.tr.mu.Lock()
	x.tr.held = ""
	x.tr.mu.Unlock()
	x.event("done", "")
	x.expect("open", "sess-first")
	x.event("open-failed", "gone")

	v := x.queueView("poll:edit:0:0")
	if !v.QueueHeld || len(v.Queue) != 1 || v.Queue[0].Token != "B" || v.Queue[0].Files != 1 {
		t.Fatalf("lost B after open-failed: held=%v rows=%+v", v.QueueHeld, v.Queue)
	}
	x.silent()

	// Restore open access and send an unrelated turn C; held B must not auto-advance.
	x.tr.mu.Lock()
	x.tr.resumeFailed = false
	x.tr.held = "sess-first"
	x.tr.mu.Unlock()
	x.turn("C")
	if x.expect("send", "").Text != "C" {
		t.Fatal("C did not send")
	}
	x.event("delta", "ok")
	x.event("done", "")
	x.silent()
	v = x.queueView("poll:edit:0:0")
	if !v.QueueHeld || len(v.Queue) != 1 || v.Queue[0].Token != "B" {
		t.Fatalf("held B advanced after unrelated send: %+v", v)
	}

	// Explicit queue-send sends B once with its file.
	x.must("queue-send")
	m := x.expect("send", "")
	if m.Text != "B" || len(m.Items) != 1 || m.Items[0].Name != "b.txt" {
		t.Fatalf("queue-send after refusal: %+v", m)
	}
	x.event("delta", "ok")
	x.event("done", "")
	x.silent()
}

func TestQueueHelperEndsDuringWrite(t *testing.T) {
	hookWrote := func(x *histHarness) (<-chan struct{}, func()) {
		wrote, goOn := make(chan struct{}), make(chan struct{})
		var hit, release sync.Once
		x.tr.turnStep = func(at string) {
			if at == "wrote" {
				hit.Do(func() {
					close(wrote)
					<-goOn
				})
			}
		}
		return wrote, func() { release.Do(func() { close(goOn) }) }
	}
	waitCh := func(t *testing.T, ch <-chan struct{}, what string) {
		t.Helper()
		select {
		case <-ch:
		case <-time.After(2 * time.Second):
			t.Fatalf("timed out waiting for %s", what)
		}
	}
	waitClosed := func(t *testing.T, x *histHarness) {
		t.Helper()
		tick := time.NewTicker(time.Millisecond)
		defer tick.Stop()
		timeout := time.NewTimer(2 * time.Second)
		defer timeout.Stop()
		for {
			x.tr.mu.Lock()
			gone, live := x.tr.workerGone, x.tr.live
			writing := live != nil && live.writing
			state := x.tr.view.State
			x.tr.mu.Unlock()
			if gone && live == nil && state != "streaming" && state != "connecting" {
				return
			}
			select {
			case <-tick.C:
			case <-timeout.C:
				t.Fatalf("live answer stranded after workerEnded: workerGone=%v live=%v writing=%v state=%q", gone, live != nil, writing, state)
			}
		}
	}
	checkInterruptedOnce := func(t *testing.T, x *histHarness, chat string, wantMsgs int, wantText string) {
		t.Helper()
		if chat == "" {
			t.Fatal("missing chat ID")
		}
		x.tr.mu.Lock()
		gone, live, state := x.tr.workerGone, x.tr.live, x.tr.view.State
		x.tr.mu.Unlock()
		if !gone || live != nil || state != "failed" {
			t.Fatalf("unexpected state after workerEnded: workerGone=%v live=%v state=%q", gone, live != nil, state)
		}
		disk := onDisk(t, x.dir)
		if n := strings.Count(disk, `"status":"interrupted"`); n != 1 {
			t.Fatalf("interrupted answer records on disk = %d, want 1\n%s", n, disk)
		}
		_, ms := x.stored(chat)
		if len(ms) != wantMsgs {
			t.Fatalf("stored messages = %d, want %d: %+v", len(ms), wantMsgs, ms)
		}
		last := ms[len(ms)-1]
		if last.Role != "assistant" || last.Status != "interrupted" || last.Text != wantText {
			t.Fatalf("last stored message = %+v, want interrupted %q", last, wantText)
		}
		_, blocks, delta := x.read()
		if delta != "" {
			t.Fatalf("unclosed live delta = %q", delta)
		}
		interrupted := 0
		for _, b := range blocks {
			if b.Status == "interrupted" {
				interrupted++
			}
		}
		if interrupted != 1 {
			t.Fatalf("interrupted panel blocks = %d, want 1: %+v", interrupted, blocks)
		}
		if got := x.notices(); len(got) != 0 {
			t.Fatalf("unexpected error notices on normal shutdown: %q", got)
		}
		// Repeated shutdown steps must not duplicate the interrupted answer.
		x.tr.workerEnded()
		x.tr.endLiveAnswer("")
		if n := strings.Count(onDisk(t, x.dir), `"status":"interrupted"`); n != 1 {
			t.Fatalf("duplicate interrupted record after repeated shutdown: %d", n)
		}
		if _, ms2 := x.stored(chat); len(ms2) != wantMsgs {
			t.Fatalf("stored messages changed after repeated shutdown: %d", len(ms2))
		}
		if _, blocks2, _ := x.read(); len(blocks2) != len(blocks) {
			t.Fatalf("panel blocks changed after repeated shutdown: %d -> %d", len(blocks), len(blocks2))
		}
	}

	t.Run("auto-sent-head", func(t *testing.T) {
		x := answering(t)
		chat := x.state().Chat
		x.waitMessage("B")
		x.attach(x.note("c.txt", "C"))
		x.waitMessage("C")

		wrote, release := hookWrote(x)
		defer release()
		x.event("done", "")
		if msg, ok := x.next(2 * time.Second); !ok || msg.Kind != "send" || msg.Text != "B" {
			t.Fatalf("worker got %v %+v, want send B", ok, msg)
		}
		waitCh(t, wrote, "wrote")
		x.tr.mu.Lock()
		writing := x.tr.live != nil && x.tr.live.writing
		x.tr.mu.Unlock()
		if !writing {
			t.Fatal("expected live turn still writing at wrote hook")
		}
		x.tr.workerEnded()
		release()

		waitClosed(t, x)
		v := x.queueView("poll:edit:0:0")
		if v.State != "failed" || v.Live != "" || v.Turn.Token != "B" || v.Turn.State != turnSent {
			t.Fatalf("view after workerEnded = %+v", v)
		}
		if !v.QueueHeld || len(v.Queue) != 1 || v.Queue[0].Token != "C" || v.Queue[0].Text != "C" || v.Queue[0].Files != 1 {
			t.Fatalf("waiting successor changed: held=%v queue=%+v", v.QueueHeld, v.Queue)
		}
		x.silent()
		if strings.Contains(onDisk(t, x.dir), `"text":"C"`) {
			t.Fatal("waiting successor C was recorded on disk")
		}
		checkInterruptedOnce(t, x, chat, 4, "")
	})

	t.Run("queue-send-head-streaming", func(t *testing.T) {
		x := answering(t)
		chat := x.state().Chat
		x.waitMessage("B")
		x.waitMessage("C")
		x.event("cancelled", "")

		wrote, release := hookWrote(x)
		defer release()
		x.must("queue-send")
		if msg, ok := x.next(2 * time.Second); !ok || msg.Kind != "send" || msg.Text != "B" {
			t.Fatalf("worker got %v %+v, want send B", ok, msg)
		}
		waitCh(t, wrote, "wrote")
		// Deliver partial output before workerEnded so state is already "streaming" while lt.writing is true.
		x.event("delta", "partial")
		x.tr.mu.Lock()
		writing := x.tr.live != nil && x.tr.live.writing
		state := x.tr.view.State
		x.tr.mu.Unlock()
		if !writing || state != "streaming" {
			t.Fatalf("expected streaming while writing, got writing=%v state=%q", writing, state)
		}
		x.tr.workerEnded()
		release()

		waitClosed(t, x)
		v := x.queueView("poll:edit:0:0")
		if v.State != "failed" || v.Live != "" || !v.QueueHeld || len(v.Queue) != 1 || v.Queue[0].Token != "C" {
			t.Fatalf("view after streaming workerEnded = %+v", v)
		}
		x.silent()
		if strings.Contains(onDisk(t, x.dir), `"text":"C"`) {
			t.Fatal("waiting successor C was recorded on disk")
		}
		checkInterruptedOnce(t, x, chat, 4, "partial")
	})

	t.Run("ordinary-send", func(t *testing.T) {
		x := newHistHarness(t, 0, nil)
		wrote, release := hookWrote(x)
		defer release()
		type sendRes struct {
			errName string
			err     error
		}
		done := make(chan sendRes, 1)
		go func() {
			_, errName, err := x.callErr("send:một")
			done <- sendRes{errName, err}
		}()
		if msg, ok := x.next(2 * time.Second); !ok || msg.Kind != "send" || msg.Text != "một" {
			t.Fatalf("worker got %v %+v, want send một", ok, msg)
		}
		waitCh(t, wrote, "wrote")
		x.tr.mu.Lock()
		writing := x.tr.live != nil && x.tr.live.writing
		x.tr.mu.Unlock()
		if !writing {
			t.Fatal("expected ordinary send still writing at wrote hook")
		}
		x.tr.workerEnded()
		release()

		select {
		case res := <-done:
			if res.err != nil || res.errName != "" {
				t.Fatalf("send: %q %v", res.errName, res.err)
			}
		case <-time.After(2 * time.Second):
			t.Fatal("timed out waiting for ordinary send return")
		}
		x.tr.mu.Lock()
		gone, live, state := x.tr.workerGone, x.tr.live, x.tr.view.State
		x.tr.mu.Unlock()
		if !gone || live != nil || state != "failed" {
			t.Fatalf("ordinary send stranded after workerEnded: workerGone=%v live=%v state=%q", gone, live != nil, state)
		}
		x.silent()
		checkInterruptedOnce(t, x, x.state().Chat, 2, "")
	})
}
