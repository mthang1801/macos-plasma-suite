package broker

import (
	"encoding/json"
	"fmt"
	"slices"
	"strings"
	"sync/atomic"
	"testing"
	"unsafe"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/history"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/worker"
)

// A broker with a Limit of 0 takes messages whatever their number.
func TestNoLimit(t *testing.T) {
	h := newComposeHarness(t, "ready", 100)
	h.tr.limit = 0
	h.mustCall(t, "send:một câu nữa")
	if msg := readWorkerMsg(t, h.pr); msg.Kind != "send" {
		t.Fatalf("worker got %q", msg.Kind)
	}
	if !h.tr.event(trialEvent{Kind: "done"}) {
		t.Fatal("end of the turn refused")
	}
	if v := h.tr.snapshotView(); v.State != "ready" || v.Used != 101 {
		t.Fatalf("state %s after %d messages", v.State, v.Used)
	}
}

// A reply over D-Bus stays small, however long an answer may be: the cap of a
// reply is not the cap of an answer.
func TestRepliesStayWithinReplyLimit(t *testing.T) {
	if replyLimit != 32<<10 {
		t.Fatal("reply limit", replyLimit)
	}
	x := newHistHarness(t, 0, nil)
	text := strings.Repeat("\x01", 32<<10) // six bytes each in JSON
	chat, _, msg := x.oldExact(x.tr.worker, "s1", "hỏi", text)
	x.must("chat-open:" + chat)
	for _, req := range []string{"poll:0:0", `history:{"Search":"","Archived":false,"Cursor":""}`,
		fmt.Sprintf(`answer:{"Chat":"%s","Message":%d,"Offset":0}`, chat, msg)} {
		raw, derr := x.tr.Dispatch(":1.ui", req)
		if derr != nil || len(raw) > 32<<10 {
			t.Errorf("%.20s: %d bytes, %v", req, len(raw), derr)
		}
	}
}

// longAnswer is an answer of exactly the limit, in paragraphs.
func longAnswer() string {
	const piece = "Một đoạn của câu trả lời rất dài, có **chữ đậm** và `mã`.\n\n"
	s := strings.Repeat(piece, worker.AnswerLimit/len(piece))
	return s + strings.Repeat("x", worker.AnswerLimit-len(s))
}

func feed(t *testing.T, tr *Broker, text string) {
	t.Helper()
	for _, chunk := range splitUTF8(text, worker.InputLimit) {
		if !tr.event(worker.Event{Kind: "delta", Value: chunk}) {
			t.Fatal("delta refused")
		}
	}
}

// An answer that became too long is kept with its status, goes to the tab in
// pages, can be copied whole, and the next message goes to the same session.
func TestAnswerAtTheLimitIsKeptAndTheSessionGoesOn(t *testing.T) {
	x := newHistHarness(t, 0, nil)
	var lines []string
	x.tr.logf = func(line string) { lines = append(lines, line) }
	x.must("send:hỏi")
	x.expect("send", "")
	text := longAnswer()
	feed(t, x.tr, text)
	x.event("limit", "")
	now := x.until("ready", func(c chatReply) bool { return c.State == "ready" })
	if now.Used != 1 || !slices.Contains(lines, "cut=1") {
		t.Fatal(now.Used, lines)
	}
	x.disk(now.Chat, "hỏi", "limit:"+text)

	var rows []chatBlock
	for cursor, more := "0:0", true; more; {
		raw, derr := x.tr.Dispatch(":1.ui", "poll:"+cursor)
		var page chatReply
		if derr != nil || len(raw) > replyLimit || json.Unmarshal([]byte(raw), &page) != nil {
			t.Fatal("page", len(raw), derr)
		}
		size := 0
		for _, b := range page.Blocks {
			size += len(b.Text)
		}
		if size > trialPageBytes || page.More && page.Next == cursor {
			t.Fatal("text of a page", size)
		}
		rows, cursor, more = append(rows, page.Blocks...), page.Next, page.More
	}
	last := rows[len(rows)-1]
	if last.Status != "limit" || last.Message == 0 || last.Role != "assistant" {
		t.Fatalf("the last row: %s %q message %d", last.Role, last.Status, last.Message)
	}
	for _, b := range rows[:len(rows)-1] {
		if b.Status != "" || b.Role == "notice" {
			t.Fatalf("a row before the last: %s %q", b.Role, b.Status)
		}
	}
	if got, _ := x.readAllAnswer(now.Chat, last.Message); got != text {
		t.Fatal("copied", len(got))
	}

	// Opened again from the history, the last row still says why it ends.
	x.must("chat-new")
	x.must("chat-open:" + now.Chat)
	x.until("opened", func(c chatReply) bool { return c.Chat == now.Chat && c.State == "ready" })
	_, again, _ := x.read()
	if end := again[len(again)-1]; end.Status != "limit" || end.Message != last.Message {
		t.Fatalf("after reopening: %s %q message %d", end.Role, end.Status, end.Message)
	}

	x.must("send:Tiếp tục")
	if msg := x.expect("send", ""); msg.Text != "Tiếp tục" {
		t.Fatal("sent", msg.Text)
	}
	x.silent() // no new session and no reset
}

// A cut answer that could not be saved has no number for the tab to show it by,
// so the page says it in words.
func TestUnsavedCutAnswerSaysSo(t *testing.T) {
	var p trialPanel
	p.appendAnswer(history.Message{Text: "phần đầu", Status: "limit"}, "", "text", "chưa lưu")
	var got []string
	for _, b := range p.blocks {
		got = append(got, b.Role+":"+b.Text)
	}
	want := []string{"assistant:phần đầu", "notice:[Câu trả lời quá dài nên đã dừng.]", "notice:chưa lưu"}
	if !slices.Equal(got, want) {
		t.Fatalf("%q", got)
	}
}

// A download from which conversations were left out says how many and names one.
func TestExportSaysWhatWasLeftOut(t *testing.T) {
	x := newExportRig(t, 0)
	one, two := x.kept("một"), x.kept("hai")
	c := x.begin(zipReq("/home/u/a.zip", one, two))
	c.left = []string{strings.Repeat("\"", 80), "cuộc khác"}
	x.finish(c, nil)
	x.wantExport(exportInfo{State: "done", Done: 2, Total: 2, Name: "a.zip", Folder: "/home/u",
		Left: 2, LeftName: strings.Repeat("\"", 80)})
}

// An answer that the tab is watching is one run of bytes, not one for the store
// and one for the page. That holds too after leaving and coming back.
func TestLiveAnswerIsHeldOnce(t *testing.T) {
	for _, prefix := range []string{"", "```go\n"} {
		checkLiveAnswer(t, prefix)
	}
}

func checkLiveAnswer(t *testing.T, prefix string) {
	t.Helper()
	x := newHistHarness(t, 0, nil)
	x.must("send:hỏi")
	x.expect("send", "")
	held := func() {
		t.Helper()
		x.tr.mu.Lock()
		defer x.tr.mu.Unlock()
		if _, ok := x.tr.pollPage(0, 0, false); !ok {
			t.Fatal("poll refused")
		}
		whole, page := x.tr.live.text.String(), x.tr.panel.preview.String()
		if page != whole || unsafe.StringData(page) != unsafe.StringData(whole) {
			t.Fatalf("%d bytes live, %d on the page, in two places", len(whole), len(page))
		}
		if x.tr.panel.stream.source != &x.tr.live.text {
			t.Fatal("parser has a separate answer buffer")
		}
		if prefix == "" {
			return
		}
		// An open code fence needs no escaping. Its rows can borrow the live bytes.
		offset := len(prefix)
		for _, block := range x.tr.panel.stream.Tail() {
			if block.Kind != "code" || unsafe.StringData(block.Text) != unsafe.StringData(whole[offset:]) {
				t.Fatalf("copied code at byte %d of %d", offset, len(whole))
			}
			offset += len(block.Text)
		}
		if offset < len(whole)-1 {
			t.Fatalf("only %d of %d bytes shown", offset, len(whole))
		}
	}
	feed(t, x.tr, prefix)
	feed(t, x.tr, strings.Repeat("một dòng\n", 1000))
	held()
	feed(t, x.tr, strings.Repeat("dòng nữa\n", 9000)) // past a growth of the buffer
	held()
	chat := x.state().Chat
	x.must("chat-new")
	feed(t, x.tr, "khi đang xem chỗ khác\n")
	x.must("chat-open:" + chat)
	held()
	feed(t, x.tr, strings.Repeat("về rồi\n", 9000))
	held()
}

func TestLiveCodePagesBorrowCurrentAnswer(t *testing.T) {
	var b Broker
	b.panel.appendPreview("```go\n")
	n, k := 0, 0
	for _, size := range []int{3400, 5400, 500 << 10} {
		b.panel.appendPreview(strings.Repeat("x", size-b.panel.preview.Len()))
		for more := true; more; {
			raw, ok := b.pollPage(n, k, false)
			var p trialPage
			if !ok || json.Unmarshal(raw, &p) != nil || p.Reset || p.More && p.Next == formatCursor(n, k) {
				t.Fatal("stalled code page")
			}
			n, k, _ = parseCursor(p.Next)
			more = p.More
		}
		text := b.panel.previewText()
		offset := len("```go\n")
		for _, row := range b.panel.tail.snap {
			if unsafe.StringData(text[offset:]) != unsafe.StringData(row.Text) {
				t.Fatalf("%d bytes: snapshot copied or pinned old data at %d", size, offset)
			}
			offset += len(row.Text)
		}
		if offset != size {
			t.Fatalf("got %d, want %d", offset, size)
		}
	}
}

// readCounter counts the reads of whole conversations.
type readCounter struct {
	histStore
	reads atomic.Int32
}

func (s *readCounter) Read(chat string) (history.Meta, []history.Message, error) {
	s.reads.Add(1)
	return s.histStore.Read(chat)
}

// Copying a long answer takes many requests. The conversation is read once for
// them, not once for each, and nothing is served that could not be read anew.
func TestCopyOfALongAnswerReadsItOnce(t *testing.T) {
	x := newHistHarness(t, 0, nil)
	text := longAnswer()
	chat, _, msg := x.oldExact(x.tr.worker, "s1", "hỏi", text)
	s := &readCounter{histStore: x.tr.hist}
	x.tr.hist = s
	for range 2 {
		s.reads.Store(0)
		got, parts := x.readAllAnswer(chat, msg)
		if got != text || len(parts) < worker.AnswerLimit/(16<<10) || s.reads.Load() != 1 {
			t.Fatalf("%d bytes in %d parts, %d reads", len(got), len(parts), s.reads.Load())
		}
		x.tr.mu.Lock()
		held := len(x.tr.copying.text)
		x.tr.mu.Unlock()
		if held != 0 {
			t.Fatal("kept after the last part:", held)
		}
	}
	// A part of another answer, or of a deleted conversation, is not served from it.
	other, _, otherMsg := x.oldExact(x.tr.worker, "s2", "hỏi", strings.ToUpper(text))
	first, errName := x.callAnswer(chat, msg, 0)
	if errName != "" || !first.More {
		t.Fatal(errName)
	}
	if part, errName := x.callAnswer(other, otherMsg, first.Offset); errName != "" || !strings.HasPrefix(strings.ToUpper(text)[first.Offset:], part.Text) {
		t.Fatal("the other answer:", errName)
	}
	if _, errName := x.callAnswer(chat, msg, 0); errName != "" {
		t.Fatal(errName)
	}
	if err := s.Delete([]string{chat}); err != nil {
		t.Fatal(err)
	}
	if _, errName := x.callAnswer(chat, msg, first.Offset); errName == "" {
		t.Fatal("a part of a deleted conversation")
	}
}

// What was being copied is forgotten at sign-out.
func TestSignOutForgetsTheCopiedAnswer(t *testing.T) {
	x := newHistHarness(t, 0, nil)
	chat, _, msg := x.oldExact(x.tr.worker, "s1", "hỏi", longAnswer())
	if _, errName := x.callAnswer(chat, msg, 0); errName != "" {
		t.Fatal(errName)
	}
	x.must("logout")
	x.tr.mu.Lock()
	defer x.tr.mu.Unlock()
	if x.tr.copying.text != "" {
		t.Fatal("still held")
	}
}

// A refusal is said under the answer, now and after reopening, and the session
// takes the next message.
func TestRefusedAnswer(t *testing.T) {
	for _, text := range []string{"Tôi bắt đầu trả lời", ""} {
		x := newHistHarness(t, 0, nil)
		x.must("send:hỏi")
		x.expect("send", "")
		if text != "" {
			x.event("delta", text)
		}
		x.event("refused", "")
		now := x.until("ready", func(c chatReply) bool { return c.State == "ready" })
		x.disk(now.Chat, "hỏi", "refused:"+text)
		check := func(when string) {
			t.Helper()
			rows, _ := allRows(t, x)
			last := rows[len(rows)-1]
			if last.Status != "refused" || last.Message == 0 || text == "" && strings.Trim(last.Text, "[]") != "Gemini từ chối trả lời." || text != "" && last.Text != text {
				t.Fatalf("%s: %s %q %q message %d", when, last.Role, last.Text, last.Status, last.Message)
			}
		}
		check("live")
		x.must("chat-new")
		x.must("chat-open:" + now.Chat)
		x.until("opened", func(c chatReply) bool { return c.Chat == now.Chat && c.State == "ready" })
		check("reopened")
		x.must("send:câu khác")
		x.expect("send", "")
		x.silent()
	}
}
