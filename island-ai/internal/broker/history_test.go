package broker

import (
	"archive/zip"
	"bufio"
	"bytes"
	"context"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"testing"
	"time"
	"unicode/utf8"

	"github.com/godbus/dbus/v5"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/history"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/voice"
	"golang.org/x/sys/unix"
)

type chatBlock struct {
	ID, Conversation, Message int
	Role, Kind, Text          string
	Ended, Millis             int64
	Status, Rating            string
}

type chatReply struct {
	State, Model, ModelNotice string
	Used                      int
	Items                     []stagedItem
	Models                    []acp.Choice
	View, Rev                 int
	Chat, Title, Live, Access string
	Run                       string
	Turn                      struct{ Token, State, Reason string }
	Carried                   bool
	Lazy, Unlimited, Starting bool
	Lock                      string
	Desktop                   bool
	Trouble, Version, Says    string
	Hint                      string
	Recording                 *recView
	VoiceNotice               string
	Next, Delta               string
	More                      bool
	Blocks                    []chatBlock
}

// narrowPipe makes the pipe to the worker hold one page and returns a text that
// does not fit in it: the write then waits for a reader, and attaching the text
// stays short with -race.
func narrowPipe(t *testing.T, pw *os.File) string {
	t.Helper()
	raw, err := pw.SyscallConn() // Fd would take the deadlines away
	if err == nil {
		control := raw.Control(func(fd uintptr) {
			_, err = unix.FcntlInt(fd, unix.F_SETPIPE_SZ, os.Getpagesize())
		})
		err = errors.Join(control, err)
	}
	if err != nil {
		t.Fatal("narrow the pipe:", err)
	}
	return strings.Repeat("a", 2*os.Getpagesize())
}

// chatUI is the panel's side of the D-Bus call.
type chatUI struct {
	t       *testing.T
	tr      *trial
	dir     string // the history folder
	mu      sync.Mutex
	replies []string
	tokens  int
}

func (u *chatUI) dispatchTimed(req string) (string, *dbus.Error, error) {
	var raw string
	var derr *dbus.Error
	returned := make(chan struct{})
	go func() {
		raw, derr = u.tr.Dispatch(":1.ui", req)
		close(returned)
	}()
	// This finds a call that hangs. It does not measure speed: an attach takes
	// seconds with -race on a busy machine.
	select {
	case <-returned:
	case <-time.After(20 * time.Second):
		return "", nil, fmt.Errorf("%.40s: Dispatch did not return", req)
	}
	if derr != nil {
		return "", derr, nil
	}
	if len(raw) > replyLimit {
		return "", nil, fmt.Errorf("%.20s: reply of %d bytes > %d", req, len(raw), replyLimit)
	}
	return raw, nil, nil
}

func (u *chatUI) callErr(req string) (chatReply, string, error) {
	var reply chatReply
	raw, derr, err := u.dispatchTimed(req)
	if err != nil {
		return reply, "", err
	}
	if derr != nil {
		return reply, strings.TrimPrefix(derr.Name, "com.macosglass.IslandAI1.Error."), nil
	}
	u.mu.Lock()
	u.replies = append(u.replies, raw)
	u.mu.Unlock()
	if err := json.Unmarshal([]byte(raw), &reply); err != nil {
		return reply, "", fmt.Errorf("%.20s: %v", req, err)
	}
	return reply, "", nil
}

func (u *chatUI) call(req string) (chatReply, string) {
	u.t.Helper()
	reply, errName, err := u.callErr(req)
	if err != nil {
		u.t.Fatal(err)
	}
	return reply, errName
}

func (u *chatUI) must(req string) chatReply {
	u.t.Helper()
	reply, errName := u.call(req)
	if errName != "" {
		u.t.Fatalf("%.40s: %s", req, errName)
	}
	return reply
}

func (u *chatUI) state() chatReply {
	u.t.Helper()
	return u.must("poll:0:0")
}

// read returns every page of the viewed conversation.
func (u *chatUI) read() (last chatReply, blocks []chatBlock, delta string) {
	u.t.Helper()
	for cursor := "0:0"; ; cursor = last.Next {
		last = u.must("poll:" + cursor)
		blocks, delta = append(blocks, last.Blocks...), delta+last.Delta
		if !last.More {
			return last, blocks, delta
		}
	}
}

func (u *chatUI) until(what string, cond func(chatReply) bool) chatReply {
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

func (u *chatUI) idle() chatReply {
	u.t.Helper()
	return u.until("idle", func(r chatReply) bool { return r.State == "ready" && r.Live == "" })
}

func (u *chatUI) turnRequest(text, chat string, items []string) (string, string) {
	u.tokens++
	token := fmt.Sprintf("tk-%d", u.tokens)
	if items == nil {
		items = []string{}
	}
	body, _ := json.Marshal(map[string]any{"Text": text, "Items": items, "Confirm": false, "Token": token, "Chat": chat})
	return "turn:" + string(body), token
}

// turn sends text to the viewed conversation, as the new page does.
func (u *chatUI) turn(text string) (chatReply, string) {
	u.t.Helper()
	now := u.state()
	var ids []string
	for _, item := range now.Items {
		ids = append(ids, item.ID)
	}
	req, token := u.turnRequest(text, now.Chat, ids)
	reply := u.must(req)
	if reply.Turn.Token != token {
		u.t.Fatalf("reply speaks of another turn: %+v", reply)
	}
	return reply, token
}

// answered sends text and waits until its answer is finished.
func (u *chatUI) answered(text string) chatReply {
	u.t.Helper()
	u.turn(text)
	u.until("sent", func(r chatReply) bool { return r.Turn.State == "sent" })
	return u.idle()
}

func (u *chatUI) refused(token, reason string) chatReply {
	u.t.Helper()
	reply := u.until("settled", func(r chatReply) bool { return r.Turn.State != "opening" })
	if reply.Turn.Token != token || reply.Turn.State != "refused" || reply.Turn.Reason != reason {
		u.t.Fatalf("turn = %+v, want refused %s", reply.Turn, reason)
	}
	return reply
}

func (u *chatUI) attach(files ...string) chatReply {
	u.t.Helper()
	urls := make([]string, len(files))
	for i, f := range files {
		urls[i] = fileURL(f)
	}
	body, _ := json.Marshal(urls)
	u.must("share-accept")
	return u.must("attach:" + string(body))
}

func (u *chatUI) note(name, text string) string {
	u.t.Helper()
	return mustWriteFile(u.t, u.t.TempDir(), name, []byte(text))
}

// conversation reads one stored conversation through the broker's own store.
func (u *chatUI) stored(chat string) (history.Meta, []history.Message) {
	u.t.Helper()
	meta, msgs, err := u.tr.hist.Read(chat)
	if err != nil {
		u.t.Fatalf("read: %v", err)
	}
	return meta, msgs
}

func (u *chatUI) chats() []history.Meta {
	u.t.Helper()
	page, err := u.tr.hist.List(history.Query{})
	if err != nil {
		u.t.Fatalf("list: %v", err)
	}
	return page.Rows
}

// old records a conversation from earlier, with the session it was held in.
func (u *chatUI) old(worker, session, question, answer string) string {
	u.t.Helper()
	st := u.tr.hist
	if st == nil {
		u.t.Fatal("no history")
	}
	chat, _, err := st.BeginTurn("", "gemini-4-hydrogen", "medium", question, nil)
	if err == nil {
		_, err = st.EndTurn(chat, history.Message{Text: answer, Status: "done"})
	}
	if err == nil && session != "" {
		err = st.SetSession(chat, history.Session{Worker: worker, ACP: session})
	}
	if err != nil {
		u.t.Fatal(err)
	}
	return chat
}

func onDisk(t *testing.T, dir string) string {
	t.Helper()
	files, _ := filepath.Glob(filepath.Join(dir, "*", "chats", "*.jsonl"))
	var all strings.Builder
	for _, f := range files {
		data, err := os.ReadFile(f)
		if err != nil {
			t.Fatal(err)
		}
		all.Write(data)
	}
	return all.String()
}

func chatFile(t *testing.T, dir, chat string) string {
	t.Helper()
	files, _ := filepath.Glob(filepath.Join(dir, "*", "chats", chat+".jsonl"))
	if len(files) != 1 {
		t.Fatalf("files of the conversation: %v", files)
	}
	return files[0]
}

func blockText(blocks []chatBlock) string {
	var b strings.Builder
	for _, block := range blocks {
		fmt.Fprintf(&b, "%s: %s\n", block.Role, block.Text)
	}
	return b.String()
}

// ---- A broker with the real worker loop and the scripted agent ----

type chatRig struct {
	*chatUI
	a      *scriptAgent
	child  *os.File // the worker's end of the socket
	close  func()
	broker context.Context // ends when the broker is told to end
	worker context.Context // the worker's time
	served chan int        // the exit code, once the worker has ended

	sentMu sync.Mutex
	sent   []workerMsg
	line   []byte
}

// Write records what the broker sends to the worker.
func (r *chatRig) Write(p []byte) (int, error) {
	r.sentMu.Lock()
	defer r.sentMu.Unlock()
	r.line = append(r.line, p...)
	for {
		line, rest, found := bytes.Cut(r.line, []byte("\n"))
		if !found {
			return len(p), nil
		}
		var msg workerMsg
		if json.Unmarshal(line, &msg) == nil {
			msg.Items = nil
			r.sent = append(r.sent, msg)
		}
		r.line = rest
	}
}

func (r *chatRig) posted() []workerMsg {
	r.sentMu.Lock()
	defer r.sentMu.Unlock()
	return slices.Clone(r.sent)
}

func (r *chatRig) kinds(from int) string {
	var kinds []string
	for _, m := range r.posted()[from:] {
		kinds = append(kinds, m.Kind)
	}
	return strings.Join(kinds, " ")
}

// kill ends the worker as a crash does.
func (r *chatRig) kill() {
	r.t.Helper()
	_ = unix.Shutdown(int(r.child.Fd()), unix.SHUT_RDWR)
}

// ended waits until the broker has settled the end of the worker.
func (r *chatRig) ended() int {
	r.t.Helper()
	select {
	case code := <-r.served:
		return code
	case <-time.After(5 * time.Second):
		r.t.Fatal("the worker has not ended")
		return 0
	}
}

func newChatRig(t *testing.T, a *scriptAgent) *chatRig {
	t.Helper()
	return newChatRigUsed(t, a, 0)
}

func newChatRigUsed(t *testing.T, a *scriptAgent, used int) *chatRig {
	t.Helper()
	return newChatRigFor(t, a, used, func(broker context.Context) (context.Context, context.CancelFunc) {
		return context.WithTimeout(broker, time.Hour)
	})
}

// newChatRigFor takes what makes the worker's time: it is killed when that ends.
func newChatRigFor(t *testing.T, a *scriptAgent, used int, life func(context.Context) (context.Context, context.CancelFunc)) *chatRig {
	t.Helper()
	pair, err := unix.Socketpair(unix.AF_UNIX, unix.SOCK_STREAM|unix.SOCK_CLOEXEC|unix.SOCK_NONBLOCK, 0)
	if err != nil {
		t.Fatal(err)
	}
	pipe, child := os.NewFile(uintptr(pair[0]), "ui"), os.NewFile(uintptr(pair[1]), "worker")
	broker, quit := context.WithCancel(context.Background())
	ctx, cancel := life(broker)
	tr := newTrial(trialView{State: "login", Used: used}, nil, pipe, cancel, t.TempDir(), filepath.Join(t.TempDir(), "island-ai"))
	tr.ownerCheck = func(dbus.Sender) bool { return true }
	tr.quit = quit
	dir := filepath.Join(t.TempDir(), "history")
	tr.openHistory(dir, time.Now)
	r := &chatRig{chatUI: &chatUI{t: t, tr: tr, dir: dir}, a: a, child: child, broker: broker, worker: ctx, served: make(chan int, 1)}

	// Killing the sandbox closes the worker's end.
	killed := make(chan struct{})
	go func() {
		defer close(killed)
		<-ctx.Done()
		_ = unix.Shutdown(pair[1], unix.SHUT_RDWR)
	}()
	worker, served := make(chan struct{}), make(chan struct{})
	var werr error
	go func() {
		defer close(worker)
		werr = a.run(ctx, io.TeeReader(child, r), child, used)
		_ = unix.Shutdown(pair[1], unix.SHUT_RDWR)
	}()
	go func() {
		defer close(served)
		r.served <- tr.serveWorker(broker, ctx, cancel, pipe, func() error { <-worker; return werr })
	}()
	r.close = sync.OnceFunc(func() {
		quit()
		_ = unix.Shutdown(pair[0], unix.SHUT_RDWR)
		<-worker
		<-served
		<-killed
		tr.closeHistory()
		tr.cleanupStaging()
		_ = pipe.Close()
		_ = child.Close()
	})
	t.Cleanup(r.close)
	r.until("signed in", func(c chatReply) bool { return c.State == "ready" })
	return r
}

// received waits until the broker has had all of text from the worker.
func (u *chatUI) received(text string) {
	u.t.Helper()
	for deadline := time.Now().Add(5 * time.Second); ; time.Sleep(time.Millisecond) {
		u.tr.mu.Lock()
		got := u.tr.live != nil && u.tr.live.text.String() == text
		u.tr.mu.Unlock()
		if got {
			return
		}
		if time.Now().After(deadline) {
			u.t.Fatalf("the broker never had %q", text)
		}
	}
}

// gate makes the agent's answers wait: what is sent on chunks is streamed,
// closing it finishes the answer.
func gate(a *scriptAgent) (chunks chan string) {
	chunks = make(chan string)
	a.answer = func(_ string, send func(string), cancelled <-chan struct{}) {
		for {
			select {
			case chunk, ok := <-chunks:
				if !ok {
					return
				}
				send(chunk)
			case <-cancelled:
				return
			case <-a.done:
				return
			}
		}
	}
	return chunks
}

// ---- A broker whose worker is the test itself ----

type histHarness struct {
	*chatUI
	h   *composeHarness
	out *bufio.Reader // what the broker writes to the worker
}

func newHistHarness(t *testing.T, used int, now func() time.Time) *histHarness {
	t.Helper()
	h := newComposeHarness(t, "login", used)
	dir := filepath.Join(t.TempDir(), "history")
	if now == nil {
		now = time.Now
	}
	h.tr.openHistory(dir, now)
	t.Cleanup(func() { h.tr.closeHistory() })
	x := &histHarness{chatUI: &chatUI{t: t, tr: h.tr, dir: dir}, h: h, out: bufio.NewReader(h.pr)}
	x.event("ready", "fixture")
	if h.tr.snapshotView().State == "connecting" {
		x.expect("open", "")
		x.event("opened", "sess-first")
	}
	return x
}

func (x *histHarness) event(kind, value string) {
	x.t.Helper()
	if !x.tr.event(trialEvent{Kind: kind, Value: value}) {
		x.t.Fatalf("broker refused %s", kind)
	}
}

// next returns the next message for the worker, or false if none comes.
func (x *histHarness) next(wait time.Duration) (workerMsg, bool) {
	x.t.Helper()
	var msg workerMsg
	_ = x.h.pr.SetReadDeadline(time.Now().Add(wait))
	line, err := x.out.ReadBytes('\n')
	if err != nil {
		return msg, false
	}
	if err := json.Unmarshal(line, &msg); err != nil {
		x.t.Fatal(err)
	}
	return msg, true
}

func (x *histHarness) expect(kind, value string) workerMsg {
	x.t.Helper()
	msg, ok := x.next(2 * time.Second)
	if !ok || msg.Kind != kind || msg.Value != value {
		x.t.Fatalf("worker got %v %q %q, want %s %q", ok, msg.Kind, msg.Value, kind, value)
	}
	if kind == "send" { // the turn is published once the write returns
		for deadline := time.Now().Add(2 * time.Second); ; time.Sleep(time.Millisecond) {
			x.tr.mu.Lock()
			done := x.tr.live == nil || x.tr.live.asked == nil
			x.tr.mu.Unlock()
			if done {
				break
			}
			if time.Now().After(deadline) {
				x.t.Fatal("never published")
			}
		}
	}
	return msg
}

func (x *histHarness) silent() {
	x.t.Helper()
	if msg, ok := x.next(150 * time.Millisecond); ok {
		x.t.Fatalf("worker got %s %q", msg.Kind, msg.Value)
	}
}

// ---- Recording ----

func TestMessageIsOnDiskBeforeTheWorkerGetsIt(t *testing.T) {
	x := newHistHarness(t, 0, nil)
	// Too large for the pipe: the write waits until the test reads.
	x.attach(x.note("big.txt", narrowPipe(t, x.h.pw)))
	x.turn("Ghi trước khi gửi")
	first := make([]byte, 1)
	_ = x.h.pr.SetReadDeadline(time.Now().Add(2 * time.Second))
	if _, err := io.ReadFull(x.h.pr, first); err != nil {
		t.Fatal("nothing was sent:", err)
	}
	disk := onDisk(t, x.dir)
	if !strings.Contains(disk, "Ghi trước khi gửi") || !strings.Contains(disk, "big.txt") {
		t.Fatalf("the worker got the message before the disk did: %.200q", disk)
	}
	if strings.Contains(disk, "aaaaaaaa") {
		t.Fatal("content of an attachment was stored")
	}
	if _, err := x.out.ReadString('\n'); err != nil {
		t.Fatal(err)
	}
}

func TestSendStopsWhenHistoryCannotBeWritten(t *testing.T) {
	check := func(t *testing.T, x *histHarness, reason string) {
		t.Helper()
		x.attach(x.note("a.txt", "x"))
		before := x.state()
		_, token := x.turn("Không được gửi")
		after := x.refused(token, reason)
		if after.State != "ready" || after.Used != before.Used || len(after.Items) != 1 {
			t.Fatalf("after a refused turn: %+v", after)
		}
		x.silent()
		if strings.Contains(onDisk(t, x.dir), "Không được gửi") {
			t.Fatal("a refused message is on disk")
		}
	}
	t.Run("read-only folder", func(t *testing.T) {
		x := newHistHarness(t, 0, nil)
		folders, _ := filepath.Glob(filepath.Join(x.dir, "*", "chats"))
		if len(folders) != 1 {
			t.Fatal("no conversation folder:", folders)
		}
		if err := os.Chmod(folders[0], 0o500); err != nil {
			t.Fatal(err)
		}
		defer os.Chmod(folders[0], 0o700)
		check(t, x, "history")
	})
	t.Run("full", func(t *testing.T) {
		dir := filepath.Join(t.TempDir(), "history")
		st, err := history.Open(dir, time.Now)
		if err != nil {
			t.Fatal(err)
		}
		st.Close()
		folders, _ := filepath.Glob(filepath.Join(dir, "*", "chats"))
		full := filepath.Join(folders[0], strings.Repeat("ab", 16)+".jsonl")
		if err := os.WriteFile(full, nil, 0o600); err != nil {
			t.Fatal(err)
		}
		if err := os.Truncate(full, history.Limit); err != nil {
			t.Fatal(err)
		}
		x := newHistHarness(t, 0, nil)
		x.tr.hist.Close()
		x.tr.openHistory(dir, time.Now)
		x.dir = dir
		check(t, x, "full")
		// The page of today has no token: it is told by a notice.
		x.must("detach:" + x.state().Items[0].ID)
		x.must("send:Không được gửi")
		want := "Lịch sử đã đầy 50 MB. Tải xuống hoặc xóa bớt cuộc cũ rồi gửi lại."
		if got := x.notices(); !slices.Equal(got, []string{want}) {
			t.Fatalf("notices: %q", got)
		}
	})
}

// ---- One viewed, one live ----

func TestReturnToLiveChatShowsWholeAnswer(t *testing.T) {
	a := newScriptAgent(t)
	chunks := gate(a)
	r := newChatRig(t, a)
	other := r.old(r.tr.worker, a.addSession(), "câu cũ", "trả lời cũ")

	r.turn("Câu hỏi đang trả lời")
	live := r.until("streaming", func(c chatReply) bool { return c.State == "streaming" })
	if live.Chat == "" || live.Live != live.Chat || live.Access != "open" {
		t.Fatalf("live view: %+v", live)
	}
	chunks <- "Một, "
	r.until("first part", func(c chatReply) bool { return c.Delta == "Một, " })

	away := r.must("chat-open:" + other)
	if away.View == live.View || away.Chat != other || away.Live != live.Chat || away.State != "streaming" {
		t.Fatalf("other conversation: %+v", away)
	}
	for _, part := range []string{"hai, ", "ba, ", "bốn, "} {
		chunks <- part
	}
	r.received("Một, hai, ba, bốn, ")
	back := r.must("chat-open:" + live.Chat)
	if back.View == away.View || back.Chat != live.Chat {
		t.Fatalf("back: %+v", back)
	}
	r.until("caught up", func(c chatReply) bool { return c.Delta == "Một, hai, ba, bốn, " })
	_, blocks, delta := r.read()
	if delta != "Một, hai, ba, bốn, " || len(blocks) != 1 || blocks[0].Role != "user" || blocks[0].Message == 0 {
		t.Fatalf("live answer: %q\n%s", delta, blockText(blocks))
	}

	chunks <- "năm."
	close(chunks)
	r.idle()
	end, blocks, delta := r.read()
	if delta != "" || len(blocks) != 2 || blocks[1].Text != "Một, hai, ba, bốn, năm." {
		t.Fatalf("finished answer: %q\n%s", delta, blockText(blocks))
	}
	last := blocks[1]
	_, msgs := r.stored(live.Chat)
	if len(msgs) != 2 || msgs[1].Text != last.Text || msgs[1].ID != last.Message || msgs[1].Status != "done" {
		t.Fatalf("stored: %+v", msgs)
	}
	if last.Status != "done" || last.Ended == 0 || last.Rating != "" || last.Millis < 0 {
		t.Fatalf("row of the answer: %+v", last)
	}
	if end.Turn.State != "sent" {
		t.Fatalf("turn: %+v", end.Turn)
	}
}

func TestDeltasNeverReachAnotherConversation(t *testing.T) {
	a := newScriptAgent(t)
	chunks := gate(a)
	r := newChatRig(t, a)
	r.turn("Câu của A")
	chat := r.until("streaming", func(c chatReply) bool { return c.State == "streaming" }).Chat
	fresh := r.must("chat-new")
	if fresh.Chat != "" || fresh.Live != chat || fresh.Title != "" {
		t.Fatalf("new conversation: %+v", fresh)
	}
	chunks <- "chữ của A"
	r.received("chữ của A")
	for range 3 {
		if _, blocks, delta := r.read(); len(blocks) != 0 || delta != "" {
			t.Fatalf("leaked: %q\n%s", delta, blockText(blocks))
		}
	}
	close(chunks)
	done := r.idle()
	if _, blocks, delta := r.read(); len(blocks) != 0 || delta != "" || done.Chat != "" {
		t.Fatalf("leaked at the end: %q\n%s", delta, blockText(blocks))
	}
	r.must("chat-open:" + chat)
	if _, blocks, _ := r.read(); len(blocks) != 2 || blocks[1].Text != "chữ của A" {
		t.Fatalf("answer of A:\n%s", blockText(blocks))
	}
}

func TestOneAnswerAtATime(t *testing.T) {
	a := newScriptAgent(t)
	chunks := gate(a)
	r := newChatRig(t, a)
	r.turn("Câu của A")
	r.until("streaming", func(c chatReply) bool { return c.State == "streaming" })
	r.must("chat-new")
	staged := r.attach(r.note("b.txt", "của B"))
	req, _ := r.turnRequest("Câu của B", "", []string{staged.Items[0].ID})
	if _, errName := r.call(req); errName != "InvalidTurn" {
		t.Fatalf("second answer: %q", errName)
	}
	if _, errName := r.call("send:Câu của B"); errName != "InvalidTurn" {
		t.Fatalf("second answer by send: %q", errName)
	}
	if _, errName := r.call("model:default"); errName != "InvalidAction" {
		t.Fatalf("model change while answering: %q", errName)
	}
	if now := r.state(); len(now.Items) != 1 || now.Used != 1 {
		t.Fatalf("draft of B: %+v", now)
	}
	close(chunks)
	r.idle()
	if len(r.chats()) != 1 || strings.Contains(onDisk(t, r.dir), "Câu của B") {
		t.Fatal("B was recorded")
	}
}

func TestOpeningOldChatSendsNothingToTheWorker(t *testing.T) {
	a := newScriptAgent(t)
	r := newChatRig(t, a)
	first := r.old(r.tr.worker, a.addSession(), "một", "1")
	second := r.old(r.tr.worker, a.addSession(), "hai", "2")
	before, requests := len(r.posted()), len(a.requests())
	rev := r.state().Rev

	opened := r.must("chat-open:" + first)
	if opened.Chat != first || opened.Title != "một" || opened.Access != "open" || opened.State != "ready" || opened.Used != 0 {
		t.Fatalf("opened: %+v", opened)
	}
	_, blocks, _ := r.read()
	if len(blocks) != 2 || blocks[0].Role != "user" || blocks[0].Text != "một" || blocks[1].Role != "assistant" || blocks[1].Text != "1" ||
		blocks[0].Message == 0 || blocks[1].Message <= blocks[0].Message || blocks[1].Status != "done" || blocks[1].Ended == 0 {
		t.Fatalf("stored text: %+v", blocks)
	}
	r.must("chat-open:" + second)
	r.must("chat-new")
	r.must("chat-open:" + first)
	time.Sleep(50 * time.Millisecond)
	if len(r.posted()) != before || len(a.requests()) != requests || r.state().Rev != rev {
		t.Fatalf("reading asked for something: %q, %+v", r.kinds(before), a.requests()[requests:])
	}
	for _, bad := range []string{"chat-open:", "chat-open:../x", "chat-open:" + strings.Repeat("0", 32)} {
		if _, errName := r.call(bad); errName != "InvalidAction" {
			t.Fatalf("%q: %q", bad, errName)
		}
	}
}

func TestFirstSendResumesOnce(t *testing.T) {
	a := newScriptAgent(t)
	r := newChatRig(t, a)
	session := a.addSession()
	chat := r.old(r.tr.worker, session, "trước", "rồi")
	r.must("chat-open:" + chat)
	before := len(r.posted())

	reply, _ := r.turn("tiếp một")
	if reply.State != "connecting" || reply.Turn.State != "opening" || reply.Used != 0 {
		t.Fatalf("while opening: %+v", reply)
	}
	r.until("sent", func(c chatReply) bool { return c.Turn.State == "sent" })
	r.idle()
	r.answered("tiếp hai")
	if got := r.kinds(before); got != "open send send" {
		t.Fatalf("worker got %q", got)
	}
	if r.posted()[before].Value != session {
		t.Fatalf("opened %q", r.posted()[before].Value)
	}
	if a.count("session/resume", session) != 1 || !slices.Equal(a.prompts(session), []string{"tiếp một", "tiếp hai"}) {
		t.Fatalf("resumes %d, prompts %v", a.count("session/resume", session), a.prompts(session))
	}
	now, blocks, _ := r.read()
	if now.Chat != chat || now.Used != 2 || len(blocks) != 6 {
		t.Fatalf("after: %+v\n%s", now, blockText(blocks))
	}
	if _, msgs := r.stored(chat); len(msgs) != 6 {
		t.Fatalf("stored: %+v", msgs)
	}
}

func TestNewConversationGetsItsOwnSession(t *testing.T) {
	a := newScriptAgent(t)
	r := newChatRig(t, a)
	first := r.answered("một").Chat
	r.must("chat-new")
	second := r.answered("hai").Chat
	one, err1 := r.tr.hist.Session(first)
	two, err2 := r.tr.hist.Session(second)
	if err1 != nil || err2 != nil || one.ACP == "" || two.ACP == "" || one.ACP == two.ACP || one.Worker != r.tr.worker || two.Worker != r.tr.worker {
		t.Fatalf("sessions %+v %+v %v %v", one, two, err1, err2)
	}
	r.must("chat-open:" + first)
	r.answered("một nữa")
	if !slices.Equal(a.prompts(one.ACP), []string{"một", "một nữa"}) || !slices.Equal(a.prompts(two.ACP), []string{"hai"}) {
		t.Fatalf("prompts %v %v", a.prompts(one.ACP), a.prompts(two.ACP))
	}
}

func TestEndedWhenWorkerDiffers(t *testing.T) {
	a := newScriptAgent(t)
	r := newChatRig(t, a)
	session := a.addSession()
	chat := r.old("an earlier worker", session, "trước", "rồi")
	before := len(r.posted())
	opened := r.must("chat-open:" + chat)
	if opened.Access != "ended" || opened.State != "ready" {
		t.Fatalf("opened: %+v", opened)
	}
	req, _ := r.turnRequest("nữa", chat, nil)
	for _, send := range []string{req, "send:nữa"} {
		if _, errName := r.call(send); errName != "InvalidTurn" {
			t.Fatalf("sending in an ended conversation: %q", errName)
		}
	}
	if len(r.posted()) != before || r.state().Used != 0 {
		t.Fatalf("worker got %q", r.kinds(before))
	}
}

func TestFailedResumeKeepsDraftAndTurn(t *testing.T) {
	for _, c := range []struct {
		name    string
		session func(a *scriptAgent) string
	}{
		{"gone", func(*scriptAgent) string { return "no-such-session" }},
		{"quota", func(a *scriptAgent) string { a.fail("session/resume", 429); return a.addSession() }},
	} {
		t.Run(c.name, func(t *testing.T) {
			a := newScriptAgent(t)
			r := newChatRig(t, a)
			chat := r.old(r.tr.worker, c.session(a), "trước", "rồi")
			r.must("chat-open:" + chat)
			// The scripted agent takes images only.
			r.attach(mustWriteFile(t, t.TempDir(), "a.png", testPNG(t, 2, 2)))
			_, token := r.turn("nữa")
			after := r.refused(token, "open")
			if after.State != "ready" || after.Used != 0 || len(after.Items) != 1 || after.Access != "failed" || after.Chat != chat {
				t.Fatalf("after: %+v", after)
			}
			if a.count("session/prompt", "") != 0 || strings.Contains(onDisk(t, r.dir), "nữa") {
				t.Fatal("the message went somewhere")
			}
			// Nothing is sent to the session that stayed in use.
			before := len(r.posted())
			req, _ := r.turnRequest("nữa", chat, []string{after.Items[0].ID})
			if _, errName := r.call(req); errName != "InvalidTurn" {
				t.Fatalf("send after a failed resume: %q", errName)
			}
			if len(r.posted()) != before {
				t.Fatalf("worker got %q", r.kinds(before))
			}
			// The draft moves to a new conversation, which works.
			carried := r.must("chat-carry")
			if !carried.Carried || carried.Chat != "" || carried.Access != "open" || len(carried.Items) != 1 {
				t.Fatalf("carried: %+v", carried)
			}
			done := r.answered("nữa")
			if done.Chat == "" || done.Chat == chat || done.Used != 1 {
				t.Fatalf("new conversation: %+v", done)
			}
		})
	}
}

// ---- Drafts ----

func TestStagedItemsBelongToOneConversation(t *testing.T) {
	x := newHistHarness(t, 0, nil)
	chat := x.old(x.tr.worker, "sess-old", "trước", "rồi")
	big := append([]byte("%PDF-1.4\n"), make([]byte, 9<<20)...)
	dir := t.TempDir()
	one, two := mustWriteFile(t, dir, "one.pdf", big), mustWriteFile(t, dir, "two.pdf", big)
	three := mustWriteFile(t, dir, "three.pdf", append([]byte("%PDF-1.4\n"), make([]byte, 3<<20)...))

	fresh := x.attach(one, two)
	if len(fresh.Items) != 2 {
		t.Fatalf("new conversation: %+v", fresh)
	}
	other := x.must("chat-open:" + chat)
	if len(other.Items) != 0 {
		t.Fatalf("items followed: %+v", other.Items)
	}
	var rejected attachReply
	body, _ := json.Marshal([]string{fileURL(three)})
	raw := x.h.mustCall(t, "attach:"+string(body))
	if json.Unmarshal([]byte(raw), &rejected) != nil || len(rejected.Rejected) != 1 || rejected.Rejected[0].Reason != "total" || len(rejected.Items) != 0 {
		t.Fatalf("20 MiB over all conversations: %+v", rejected.Rejected)
	}
	small := x.attach(x.note("c.txt", "c"))
	if len(small.Items) != 1 {
		t.Fatalf("other: %+v", small.Items)
	}
	// Detach and send see only the viewed conversation.
	x.must("detach:" + fresh.Items[0].ID)
	req, _ := x.turnRequest("hỏi", chat, []string{fresh.Items[0].ID, fresh.Items[1].ID})
	if _, errName := x.call(req); errName != "ItemsChanged" {
		t.Fatalf("items of another conversation: %q", errName)
	}
	back := x.must("chat-new")
	if len(back.Items) != 2 || back.Items[0].Name != "one.pdf" || back.Items[1].Name != "two.pdf" {
		t.Fatalf("back: %+v", back.Items)
	}
	if again := x.must("chat-open:" + chat); len(again.Items) != 1 || again.Items[0].Name != "c.txt" {
		t.Fatalf("again: %+v", again.Items)
	}
	x.must("logout")
	if now := x.h.tr.snapshotView(); len(now.Items) != 0 || x.h.tr.stagedBytesLocked() != 0 {
		t.Fatal("drafts outlived the session")
	}
}

func TestCarryMovesItemsOnlyIntoAnEmptyDraft(t *testing.T) {
	x := newHistHarness(t, 0, nil)
	chat := x.old(x.tr.worker, "sess-old", "trước", "rồi")
	x.must("chat-open:" + chat)
	x.attach(x.note("a.txt", "a"))
	moved := x.must("chat-carry")
	if !moved.Carried || moved.Chat != "" || len(moved.Items) != 1 || moved.Items[0].Name != "a.txt" {
		t.Fatalf("carried: %+v", moved)
	}
	if old := x.must("chat-open:" + chat); len(old.Items) != 0 {
		t.Fatalf("copied, not moved: %+v", old.Items)
	}
	x.attach(x.note("b.txt", "b"))
	kept := x.must("chat-carry")
	if kept.Carried || kept.Chat != "" || len(kept.Items) != 1 || kept.Items[0].Name != "a.txt" {
		t.Fatalf("overwrote a draft: %+v", kept)
	}
	if old := x.must("chat-open:" + chat); len(old.Items) != 1 || old.Items[0].Name != "b.txt" {
		t.Fatalf("lost: %+v", old.Items)
	}
	x.silent()
}

// ---- Models and reconnecting ----

func TestModelChangeOpensTheSessionFirst(t *testing.T) {
	a := newScriptAgent(t)
	r := newChatRig(t, a)
	session := a.addSession()
	chat := r.old(r.tr.worker, session, "trước", "rồi")
	r.must("chat-open:" + chat)
	other := func(c chatReply) string {
		for _, m := range c.Models {
			if !m.Current {
				return m.Value
			}
		}
		t.Fatalf("models: %+v", c.Models)
		return ""
	}
	want := other(r.state())
	before := len(r.posted())
	if reply := r.must("model:" + want); reply.State != "connecting" || reply.Used != 0 {
		t.Fatalf("while opening: %+v", reply)
	}
	r.idle()
	if got := r.kinds(before); got != "open model" {
		t.Fatalf("worker got %q", got)
	}
	if a.current().SessionID() != session || currentChoice(a.current().Models()) != want {
		t.Fatalf("model set on %s", a.current().SessionID())
	}
	r.answered("nữa")
	if a.count("session/resume", session) != 1 || !slices.Equal(a.prompts(session), []string{"nữa"}) {
		t.Fatalf("resumes %d, prompts %v", a.count("session/resume", session), a.prompts(session))
	}
	// A new conversation after a turn needs a session of its own first.
	r.must("chat-new")
	before = len(r.posted())
	want = other(r.state())
	r.must("model:" + want)
	r.idle()
	if got := r.kinds(before); got != "open model" || r.posted()[before].Value != "" {
		t.Fatalf("worker got %q", got)
	}
	fresh := a.current().SessionID()
	r.answered("mới")
	if r.kinds(before) != "open model send" || fresh == session || !slices.Equal(a.prompts(fresh), []string{"mới"}) {
		t.Fatalf("worker got %q, session %s, prompts %v", r.kinds(before), fresh, a.prompts(fresh))
	}
}

func TestInterruptedChatReconnectsOnlyOnUserAction(t *testing.T) {
	broken := func(a *scriptAgent) {
		a.answer = func(_ string, send func(string), _ <-chan struct{}) { send("trả lời") }
		a.breakPrompt()
	}
	setup := func(t *testing.T) (*scriptAgent, *chatRig, string, string) {
		a := newScriptAgent(t)
		broken(a)
		r := newChatRig(t, a)
		r.turn("câu bị ngắt")
		chat := r.until("interrupted", func(c chatReply) bool { return c.State == "interrupted" && c.Live == "" }).Chat
		session, err := r.tr.hist.Session(chat)
		if err != nil || session.ACP == "" {
			t.Fatal("no session:", err)
		}
		before := len(r.posted())
		r.must("chat-open:" + chat)
		r.read()
		req, _ := r.turnRequest("nữa", chat, nil)
		if _, errName := r.call(req); errName != "InvalidTurn" {
			t.Fatalf("send while interrupted: %q", errName)
		}
		time.Sleep(50 * time.Millisecond)
		if len(r.posted()) != before || r.state().State != "interrupted" {
			t.Fatalf("reconnected on its own: %q", r.kinds(before))
		}
		if _, msgs := r.stored(chat); len(msgs) != 2 || msgs[1].Status != "interrupted" {
			t.Fatalf("stored: %+v", msgs)
		}
		return a, r, chat, session.ACP
	}
	resumed := func(t *testing.T, a *scriptAgent, r *chatRig, chat, session string) {
		r.idle()
		r.must("chat-open:" + chat)
		r.answered("nữa")
		if a.count("session/resume", session) != 1 || !slices.Equal(a.prompts(session), []string{"câu bị ngắt", "nữa"}) {
			t.Fatalf("resumes %d, prompts %v", a.count("session/resume", session), a.prompts(session))
		}
	}
	t.Run("reset", func(t *testing.T) {
		a, r, chat, session := setup(t)
		r.must("reset")
		resumed(t, a, r, chat, session)
	})
	t.Run("new conversation", func(t *testing.T) {
		a, r, chat, session := setup(t)
		before := len(r.posted())
		if fresh := r.must("chat-new"); fresh.Chat != "" {
			t.Fatalf("new: %+v", fresh)
		}
		r.idle()
		if r.posted()[before].Kind != "reset" {
			t.Fatalf("worker got %q", r.kinds(before))
		}
		if _, blocks, _ := r.read(); len(blocks) != 0 {
			t.Fatalf("a new conversation is empty:\n%s", blockText(blocks))
		}
		resumed(t, a, r, chat, session)
	})
}

// ---- The page ----

func TestOldCursorRestartsTheView(t *testing.T) {
	a := newScriptAgent(t)
	r := newChatRig(t, a)
	other := r.old(r.tr.worker, a.addSession(), "khác", "đáp")
	first := r.answered("một")
	end, _, _ := r.read()
	v := fmt.Sprint(end.View)
	if same := r.must("poll:" + v + ":" + end.Next); len(same.Blocks) != 0 || same.View != first.View {
		t.Fatalf("current view: %+v", same)
	}
	r.must("chat-open:" + other)
	again := r.must("poll:" + v + ":" + end.Next)
	if again.View == end.View || again.Chat != other || len(again.Blocks) != 2 || again.Blocks[0].Text != "khác" ||
		again.Next != "2:0" || len(again.Models) == 0 {
		t.Fatalf("restarted: %+v", again)
	}
	if same := r.must("poll:" + fmt.Sprint(again.View) + ":" + again.Next); len(same.Blocks) != 0 {
		t.Fatalf("repeated: %+v", same)
	}
	if old := r.must("poll:2:0"); len(old.Blocks) != 0 || old.Chat != other {
		t.Fatalf("the old form means the current view: %+v", old)
	}
	r.must("chat-new")
	if empty := r.must("poll:" + fmt.Sprint(again.View) + ":2:0"); len(empty.Blocks) != 0 || empty.Next != "0:0" {
		t.Fatalf("empty view: %+v", empty)
	}
	for _, bad := range []string{"poll:1:2:3:4", "poll:x:0:0", "poll:-1:0:0", "poll::0:0"} {
		if _, errName := r.call(bad); errName != "InvalidAction" {
			t.Fatalf("%q: %q", bad, errName)
		}
	}
}

// ---- While opening ----

func TestCancelWhileOpeningSendsNothing(t *testing.T) {
	a := newScriptAgent(t)
	r := newChatRig(t, a)
	session := a.addSession()
	chat := r.old(r.tr.worker, session, "trước", "rồi")
	r.must("chat-open:" + chat)
	arrived, release := a.hang("session/resume")
	defer release()
	_, token := r.turn("đừng gửi")
	<-arrived
	before := len(r.posted())
	if reply := r.must("cancel"); reply.State != "connecting" {
		t.Fatalf("cancel: %+v", reply)
	}
	release()
	after := r.refused(token, "cancelled")
	if after.State != "ready" || after.Used != 0 || a.count("session/prompt", "") != 0 || len(r.posted()) != before {
		t.Fatalf("after: %+v, worker got %q", after, r.kinds(before))
	}
	if strings.Contains(onDisk(t, r.dir), "đừng gửi") {
		t.Fatal("recorded")
	}
}

func TestLogoutWhileOpeningEndsAtOnce(t *testing.T) {
	x := newHistHarness(t, 0, nil)
	chat := x.old(x.tr.worker, "sess-old", "trước", "rồi")
	x.must("chat-open:" + chat)
	x.turn("đừng gửi")
	x.expect("open", "sess-old")
	stored, err := os.ReadFile(chatFile(t, x.dir, chat))
	if err != nil {
		t.Fatal(err)
	}
	start := time.Now()
	out := x.must("logout")
	if time.Since(start) > time.Second || out.State != "closed" || out.Chat != "" || out.Turn.State != "refused" {
		t.Fatalf("logout: %v %+v", time.Since(start), out)
	}
	if _, err := x.tr.hist.List(history.Query{}); err != history.ErrLocked {
		t.Fatal("history not locked:", err)
	}
	// The open ends after the sign-out.
	x.tr.event(trialEvent{Kind: "opened", Value: "sess-old"})
	x.silent()
	after, err := os.ReadFile(chatFile(t, x.dir, chat))
	if err != nil || !bytes.Equal(stored, after) {
		t.Fatal("written after the lock:", err)
	}
}

func TestWorkerDeathAtEveryStepOfATurn(t *testing.T) {
	agree := func(t *testing.T, x *histHarness, chat string, used, items int, answer string) {
		t.Helper()
		now := x.until("stopped", func(c chatReply) bool { return c.State == "failed" && c.Turn.State != "opening" && c.Live == "" })
		if now.Used != used || len(now.Items) != items {
			t.Fatalf("used %d items %d, want %d %d: %+v", now.Used, len(now.Items), used, items, now)
		}
		if (used == 0) != (now.Turn.State == "refused" && now.Turn.Reason == "worker") {
			t.Fatalf("turn: %+v", now.Turn)
		}
		var msgs []history.Message
		for deadline := time.Now().Add(2 * time.Second); ; time.Sleep(time.Millisecond) {
			_, msgs = x.stored(chat)
			if answer == "none" || len(msgs) == 4 && msgs[3].Status == "interrupted" {
				break
			}
			if time.Now().After(deadline) {
				t.Fatalf("stored: %+v", msgs)
			}
		}
		switch {
		case answer == "none" && len(msgs) != 2:
			t.Fatalf("recorded: %+v", msgs)
		case answer != "none" && (msgs[2].Text != "nữa" || msgs[3].Text != strings.TrimPrefix(answer, "-")):
			t.Fatalf("stored: %+v", msgs)
		}
	}
	// A conversation is viewed whose session the worker does not hold, so the
	// turn has every step.
	setup := func(t *testing.T) (*histHarness, string) {
		x := newHistHarness(t, 0, nil)
		chat := x.old(x.tr.worker, "sess-old", "trước", "rồi")
		x.must("chat-open:" + chat)
		x.attach(x.note("big.txt", narrowPipe(t, x.h.pw)))
		return x, chat
	}
	t.Run("before opened", func(t *testing.T) {
		x, chat := setup(t)
		x.turn("nữa")
		x.expect("open", "sess-old")
		x.tr.failSession("transport")
		agree(t, x, chat, 0, 1, "none")
		x.silent()
	})
	for _, step := range []string{"opened", "recorded"} {
		t.Run(step, func(t *testing.T) {
			x, chat := setup(t)
			reached := make(chan struct{})
			x.tr.turnStep = func(at string) {
				if at == step {
					x.tr.failSession("transport")
					close(reached)
				}
			}
			x.turn("nữa")
			x.expect("open", "sess-old")
			x.event("opened", "sess-old")
			select {
			case <-reached:
			case <-time.After(2 * time.Second):
				t.Fatal("step not reached")
			}
			if step == "opened" {
				agree(t, x, chat, 0, 1, "none")
			} else {
				agree(t, x, chat, 0, 1, "-")
			}
			x.silent()
		})
	}
	t.Run("during the write", func(t *testing.T) {
		x, chat := setup(t)
		x.turn("nữa")
		x.expect("open", "sess-old")
		x.event("opened", "sess-old")
		// Nobody reads, so the broker stays in its write.
		x.writing()
		x.tr.failSession("transport")
		x.h.pr.Close()
		agree(t, x, chat, 0, 1, "-")
	})
	t.Run("during the write, the pipe first", func(t *testing.T) {
		x, chat := setup(t)
		x.turn("nữa")
		x.expect("open", "sess-old")
		x.event("opened", "sess-old")
		x.writing()
		x.h.pr.Close()
		agree(t, x, chat, 0, 1, "-")
		x.tr.failSession("transport")
		agree(t, x, chat, 0, 1, "-")
		if got := x.notices(); !slices.Equal(got, []string{unsentNotice}) {
			t.Fatalf("notices: %q", got)
		}
	})
	t.Run("during the answer", func(t *testing.T) {
		x, chat := setup(t)
		x.turn("nữa")
		x.expect("open", "sess-old")
		x.event("opened", "sess-old")
		if msg, ok := x.next(2 * time.Second); !ok || msg.Kind != "send" {
			t.Fatal("not sent")
		}
		x.event("delta", "một phần")
		x.tr.failSession("transport")
		agree(t, x, chat, 1, 0, "một phần")
		_, blocks, delta := x.read()
		if delta != "" || !strings.Contains(blockText(blocks), "assistant: một phần") {
			t.Fatalf("shown: %q\n%s", delta, blockText(blocks))
		}
	})
}

func TestNextTurnWaitsForTheStoredAnswer(t *testing.T) {
	var mu sync.Mutex
	var slow chan struct{}
	entered := make(chan struct{}, 1)
	x := newHistHarness(t, 0, func() time.Time {
		mu.Lock()
		wait := slow
		mu.Unlock()
		if wait != nil {
			select {
			case entered <- struct{}{}:
			default:
			}
			<-wait
		}
		return time.Now()
	})
	x.must("send:một")
	chat := x.state().Chat
	x.expect("send", "")
	x.event("delta", "đáp")

	mu.Lock()
	slow = make(chan struct{})
	mu.Unlock()
	release := sync.OnceFunc(func() {
		mu.Lock()
		defer mu.Unlock()
		close(slow)
		slow = nil
	})
	defer release()
	done := make(chan bool, 1)
	go func() { done <- x.tr.event(trialEvent{Kind: "done", Value: ""}) }()
	select {
	case <-entered:
	case <-time.After(2 * time.Second):
		t.Fatal("the answer is not stored when it ends")
	}
	// The disk is not finished, so nothing may start.
	if now := x.state(); now.State != "streaming" || now.Live != chat || now.Delta != "đáp" {
		t.Fatalf("before the answer is stored: %+v", now)
	}
	req, _ := x.turnRequest("hai", chat, nil)
	for _, send := range []string{req, "send:hai"} {
		if _, errName := x.call(send); errName != "InvalidTurn" {
			t.Fatalf("second turn: %q", errName)
		}
	}
	x.must("chat-new")
	if now := x.state(); now.State != "streaming" {
		t.Fatalf("reading during a slow write: %+v", now)
	}
	release()
	if !<-done {
		t.Fatal("done refused")
	}
	x.must("chat-open:" + chat)
	x.idle()
	x.turn("hai")
	x.expect("send", "")
}

func TestDispatchReturnsWhileOpening(t *testing.T) {
	a := newScriptAgent(t)
	r := newChatRig(t, a)
	chat := r.old(r.tr.worker, a.addSession(), "trước", "rồi")
	r.must("chat-open:" + chat)
	_, release := a.hang("session/resume")
	defer release()
	for _, req := range []string{"turn", "poll:0:0", "cancel", "chat-new", "chat-open:" + chat} {
		start := time.Now()
		var reply chatReply
		if req == "turn" {
			reply, _ = r.turn("nữa")
		} else {
			reply = r.must(req)
		}
		if took := time.Since(start); took > 100*time.Millisecond || reply.State != "connecting" {
			t.Fatalf("%s took %v: %+v", req, took, reply)
		}
	}
}

func TestUnsavedAnswerIsShownWithANotice(t *testing.T) {
	x := newHistHarness(t, 0, nil)
	x.must("send:hỏi")
	x.expect("send", "")
	chat := x.state().Chat
	if chat == "" {
		t.Fatal("not recorded")
	}
	file := chatFile(t, x.dir, chat)
	if err := os.Chmod(file, 0o400); err != nil {
		t.Fatal(err)
	}
	defer os.Chmod(file, 0o600)
	x.event("delta", "câu trả lời")
	x.event("done", "")
	now, blocks, delta := x.read()
	text := blockText(blocks)
	if now.State != "ready" || delta != "" || !strings.Contains(text, "assistant: câu trả lời\n") ||
		!strings.Contains(text, "notice: Câu trả lời này chưa được lưu vào lịch sử.\n") {
		t.Fatalf("%+v %q\n%s", now, delta, text)
	}
}

func TestIDsNeverReachRepliesOrLogs(t *testing.T) {
	var replies []string
	var worker string
	output := captureVoiceOutput(t, func() {
		a := newScriptAgent(t)
		a.answer = func(_ string, send func(string), _ <-chan struct{}) { send("đáp") }
		r := newChatRig(t, a)
		worker = r.tr.worker
		chat := r.answered("một").Chat
		gone := r.old(r.tr.worker, "s-gone", "mất", "rồi")
		ended := r.old("s-other-worker", "s-ended", "xong", "rồi")
		r.must("chat-open:" + ended)
		r.read()
		r.must("chat-open:" + gone)
		_, token := r.turn("nữa")
		r.refused(token, "open")
		r.must("chat-open:" + chat)
		r.read()
		r.must("chat-new")
		a.breakPrompt()
		r.turn("ngắt")
		r.until("interrupted", func(c chatReply) bool { return c.State == "interrupted" && c.Live == "" })
		r.must("reset")
		r.idle()
		r.must("chat-open:" + chat)
		r.answered("hai")
		r.read()
		r.tr.failSession("transport")
		r.read()
		r.must("logout")
		r.close()
		replies = r.replies
	})
	if worker == "" || !strings.Contains(output, logMark) {
		t.Fatal("nothing to check")
	}
	secret := regexp.MustCompile(`\bs[0-9]+\b|s-gone|s-ended|s-other-worker|` + regexp.QuoteMeta(worker))
	for _, reply := range replies {
		if found := secret.FindString(reply); found != "" {
			t.Fatalf("%q in a reply: %.300s", found, reply)
		}
	}
	if found := secret.FindString(output); found != "" {
		t.Fatalf("%q in the output:\n%s", found, output)
	}
}

func TestCancelBeforeSendWithoutHistory(t *testing.T) {
	h := newComposeHarness(t, "ready", 0)
	h.tr.turnStep = func(at string) {
		if at == "recorded" {
			h.mustCall(t, "cancel")
		}
	}
	var reply trialView
	if err := json.Unmarshal([]byte(h.mustCall(t, "send:đừng gửi")), &reply); err != nil {
		t.Fatal(err)
	}
	if reply.State != "ready" || reply.Used != 0 {
		t.Fatalf("cancelled before the send: %+v", reply)
	}
}

// ---- The lifetime ----

// readable checks that the history can still be read and nothing sent.
func readable(t *testing.T, r *chatRig, chat string, want ...string) {
	t.Helper()
	r.must("chat-new")
	opened := r.must("chat-open:" + chat)
	if opened.Access != "ended" {
		t.Fatalf("access: %+v", opened)
	}
	_, blocks, _ := r.read()
	for _, text := range want {
		if !strings.Contains(blockText(blocks), text) {
			t.Fatalf("missing %q:\n%s", text, blockText(blocks))
		}
	}
	req, _ := r.turnRequest("nữa", chat, nil)
	for _, send := range []string{req, "send:nữa", "reset", "model:default"} {
		if _, errName := r.call(send); errName == "" {
			t.Fatalf("%.10s accepted without a worker", send)
		}
	}
	if r.broker.Err() != nil {
		t.Fatal("the broker ended with the worker")
	}
}

func TestHistoryReadableAfterWorkerEnds(t *testing.T) {
	a := newScriptAgent(t)
	r := newChatRig(t, a)
	chat := r.answered("một").Chat
	r.kill()
	if code := r.ended(); code != 79 {
		t.Fatalf("exit code %d", code)
	}
	if r.worker.Err() == nil {
		t.Fatal("the worker's time goes on")
	}
	now := r.state()
	if now.State != "failed" || now.Access != "ended" {
		t.Fatalf("after the worker: %+v", now)
	}
	readable(t, r, chat, "user: một", "assistant: reply")
}

func TestHistoryReadableAtTurnLimit(t *testing.T) {
	a := newScriptAgent(t)
	r := newChatRigUsed(t, a, trialLimit-1)
	r.turn("câu cuối")
	chat := r.until("at the limit", func(c chatReply) bool { return c.State == "limit" }).Chat
	if code := r.ended(); code != 0 {
		t.Fatalf("exit code %d", code)
	}
	if now := r.state(); now.State != "limit" || now.Access != "ended" || now.Used != trialLimit {
		t.Fatalf("after the last turn: %+v", now)
	}
	readable(t, r, chat, "user: câu cuối", "assistant: reply")
}

func TestWorkerEndSavesTheLiveAnswer(t *testing.T) {
	a := newScriptAgent(t)
	chunks := gate(a)
	r := newChatRig(t, a)
	r.turn("hỏi")
	chat := r.until("streaming", func(c chatReply) bool { return c.State == "streaming" }).Chat
	chunks <- "một phần"
	r.until("first part", func(c chatReply) bool { return c.Delta == "một phần" })
	r.must("chat-new")
	r.kill()
	r.ended()
	now := r.state()
	if now.State != "failed" || now.Live != "" {
		t.Fatalf("after the worker: %+v", now)
	}
	if _, msgs := r.stored(chat); len(msgs) != 2 || msgs[1].Text != "một phần" || msgs[1].Status != "interrupted" {
		t.Fatalf("stored: %+v", msgs)
	}
	readable(t, r, chat, "assistant: một phần")
}

// handTime is a worker's time that runs out when the test says so.
type handTime struct {
	context.Context // for Deadline and Value
	done            chan struct{}
	once            sync.Once
	err             error // set before done is closed
}

func (h *handTime) end(err error) {
	h.once.Do(func() {
		h.err = err
		close(h.done)
	})
}

func (h *handTime) Done() <-chan struct{} { return h.done }

func (h *handTime) Err() error {
	select {
	case <-h.done:
		return h.err
	default:
		return nil
	}
}

// A worker out of time is one that ended.
func TestWorkerTimeoutKeepsTheBroker(t *testing.T) {
	a := newScriptAgent(t)
	var worker *handTime
	r := newChatRigFor(t, a, 0, func(broker context.Context) (context.Context, context.CancelFunc) {
		worker = &handTime{Context: broker, done: make(chan struct{})}
		context.AfterFunc(broker, func() { worker.end(context.Canceled) })
		return worker, func() { worker.end(context.Canceled) }
	})
	chat := r.answered("một").Chat
	worker.end(context.DeadlineExceeded)
	if code := r.ended(); code != 79 || r.worker.Err() != context.DeadlineExceeded {
		t.Fatalf("exit code %d, %v", code, r.worker.Err())
	}
	if now := r.state(); now.State != "failed" {
		t.Fatalf("after the worker: %+v", now)
	}
	if got := r.notices(); !slices.Equal(got, []string{endedNotice}) {
		t.Fatalf("notices: %q", got)
	}
	readable(t, r, chat, "user: một")
}

func TestLogoutLocksHistory(t *testing.T) {
	lockedForGood := func(t *testing.T, dir string) {
		t.Helper()
		next, err := history.Open(dir, time.Now)
		if err != nil {
			t.Fatal("the next login:", err)
		}
		defer next.Close()
		if page, err := next.List(history.Query{}); err != nil || len(page.Rows) != 0 {
			t.Fatalf("shown to the next login: %+v %v", page.Rows, err)
		}
	}
	t.Run("signed out", func(t *testing.T) {
		a := newScriptAgent(t)
		r := newChatRig(t, a)
		chat := r.answered("bí mật").Chat
		if out := r.must("logout"); out.State != "closed" || out.Chat != "" {
			t.Fatalf("logout: %+v", out)
		}
		r.ended()
		if r.broker.Err() == nil || r.worker.Err() == nil {
			t.Fatal("still running after the sign-out")
		}
		for _, req := range []string{"chat-open:" + chat, "chat-new", "chat-carry"} {
			if _, errName := r.call(req); errName != "InvalidAction" {
				t.Fatalf("%.10s after the sign-out: %q", req, errName)
			}
		}
		r.tr.closeHistory()
		lockedForGood(t, r.dir)
	})
	t.Run("lock not written", func(t *testing.T) {
		a := newScriptAgent(t)
		r := newChatRig(t, a)
		r.answered("bí mật")
		profiles, _ := filepath.Glob(filepath.Join(r.dir, "*", "chats"))
		if len(profiles) != 1 {
			t.Fatal("profiles:", profiles)
		}
		profile := filepath.Dir(profiles[0])
		if err := os.Chmod(profile, 0o500); err != nil {
			t.Fatal(err)
		}
		defer os.Chmod(profile, 0o700)
		out := r.must("logout")
		if out.State != "failed" || r.broker.Err() != nil {
			t.Fatalf("reported as complete: %+v", out)
		}
		if _, blocks, _ := r.read(); !strings.Contains(blockText(blocks), lockNotice) {
			t.Fatalf("no notice:\n%s", blockText(blocks))
		}
		if _, errName := r.call("chat-new"); errName != "InvalidAction" {
			t.Fatalf("reading after sign-out: %q", errName)
		}
		if err := os.Chmod(profile, 0o700); err != nil {
			t.Fatal(err)
		}
		// Ending the broker writes the lock that could not be written.
		r.tr.closeHistory()
		lockedForGood(t, r.dir)
	})
	t.Run("sign-out again", func(t *testing.T) {
		x := newHistHarness(t, 0, nil)
		x.old(x.tr.worker, "sess-old", "bí mật", "rồi")
		profiles, _ := filepath.Glob(filepath.Join(x.dir, "*", "chats"))
		profile := filepath.Dir(profiles[0])
		if err := os.Chmod(profile, 0o500); err != nil {
			t.Fatal(err)
		}
		defer os.Chmod(profile, 0o700)
		if out := x.must("logout"); out.State != "failed" {
			t.Fatalf("reported as complete: %+v", out)
		}
		if err := os.Chmod(profile, 0o700); err != nil {
			t.Fatal(err)
		}
		if out := x.must("logout"); out.State != "closed" {
			t.Fatalf("second sign-out: %+v", out)
		}
		x.tr.closeHistory()
		lockedForGood(t, x.dir)
	})
}

func TestSignalClosesTheStore(t *testing.T) {
	for _, sig := range []syscall.Signal{syscall.SIGINT, syscall.SIGTERM, syscall.SIGHUP} {
		// The test survives the signal even if the broker ignores it.
		guard := make(chan os.Signal, 1)
		signal.Notify(guard, sig)
		ctx, stop := SignalContext()
		if err := syscall.Kill(os.Getpid(), sig); err != nil {
			t.Fatal(err)
		}
		<-guard
		select {
		case <-ctx.Done():
		case <-time.After(time.Second):
			t.Errorf("%v does not end the broker", sig)
		}
		stop()
		signal.Stop(guard)
	}

	x := newHistHarness(t, 0, nil)
	x.must("send:hỏi")
	x.expect("send", "")
	chat := x.state().Chat
	x.event("delta", "một phần")
	if _, err := history.Open(x.dir, time.Now); err != history.ErrBusy {
		t.Fatal("not held:", err)
	}
	x.tr.closeHistory()
	next, err := history.Open(x.dir, time.Now)
	if err != nil {
		t.Fatal("the profile is still held:", err)
	}
	defer next.Close()
	_, msgs, err := next.Read(chat)
	if err != nil || len(msgs) != 2 || msgs[1].Text != "một phần" || msgs[1].Status != "interrupted" {
		t.Fatalf("stored: %+v %v", msgs, err)
	}
	// What still comes from the worker changes nothing.
	x.tr.event(trialEvent{Kind: "done", Value: ""})
}

func TestAnswerWithoutTextStillHasItsRow(t *testing.T) {
	x := newHistHarness(t, 0, nil)
	x.must("send:hỏi")
	x.expect("send", "")
	x.tr.failSession("transport")
	_, blocks, _ := x.read()
	var rows []chatBlock
	for _, block := range blocks {
		if block.Status != "" {
			rows = append(rows, block)
		}
	}
	if len(rows) != 1 || rows[0].Text != "Lượt bị ngắt." || rows[0].Status != "interrupted" || rows[0].Message == 0 || rows[0].Ended == 0 {
		t.Fatalf("no row for the answer:\n%s", blockText(blocks))
	}
}

// A turn on its way when the broker closes the store must not go unrecorded.
func TestNothingIsSentOnceTheStoreIsClosed(t *testing.T) {
	x := newHistHarness(t, 0, nil)
	x.tr.turnStep = func(at string) {
		if at == "opened" {
			x.tr.closeHistory()
		}
	}
	_, token := x.turn("không ghi được")
	x.refused(token, "worker")
	x.silent()
}

// ---- The page of today keeps working ----

func TestOldRequestsStillRecord(t *testing.T) {
	a := newScriptAgent(t)
	// The answers to "một" and "ba" wait until the reply to send has been
	// checked: a finished answer would leave nothing streaming.
	checked := make(chan struct{})
	a.answer = func(text string, send func(string), _ <-chan struct{}) {
		if text != "hai" {
			select {
			case <-checked:
			case <-a.done:
				return
			}
		}
		send("đáp")
	}
	r := newChatRig(t, a)
	before := len(r.posted())
	// It clears its draft only if the reply to send already counts the turn.
	if reply := r.must("send:một"); reply.State != "streaming" || reply.Used != 1 {
		t.Fatalf("send: %+v", reply)
	}
	checked <- struct{}{}
	first := r.idle().Chat
	a.breakPrompt()
	r.must("send:hai")
	r.until("interrupted", func(c chatReply) bool { return c.State == "interrupted" && c.Live == "" })
	r.must("reset")
	r.idle()
	// "New conversation" on that page is reset: the next text does not go into
	// the old conversation, and no open holds the reply back.
	if reply := r.must("send:ba"); reply.State != "streaming" || reply.Used != 3 {
		t.Fatalf("send after reset: %+v", reply)
	}
	checked <- struct{}{}
	last := r.idle()
	_, blocks, _ := r.read()
	text := blockText(blocks)
	for _, want := range []string{"user: một", "user: hai", "Phiên mới", "user: ba"} {
		if !strings.Contains(text, want) {
			t.Fatalf("the page lost %q:\n%s", want, text)
		}
	}
	if last.Chat == first || len(r.chats()) != 2 {
		t.Fatalf("conversations: %+v", r.chats())
	}
	if got := r.kinds(before); got != "send send reset open send" {
		t.Fatalf("worker got %q", got)
	}
	if _, msgs := r.stored(first); len(msgs) != 4 {
		t.Fatalf("first conversation: %+v", msgs)
	}
}

// ---- The session ends once, whoever notices ----

const lockNotice = textSignOutUnfinished

const endedNotice = textSessionFailed

// notices lists the page's notices that do not stand for an answer.
func (u *chatUI) notices() []string {
	u.t.Helper()
	var texts []string
	_, blocks, _ := u.read()
	for _, block := range blocks {
		if block.Role == "notice" && block.Status == "" {
			texts = append(texts, block.Text)
		}
	}
	return texts
}

// clog fills the pipe, so that the next write to the worker stays in it.
func (x *histHarness) clog() {
	x.t.Helper()
	_ = x.tr.pipe.SetWriteDeadline(time.Now().Add(50 * time.Millisecond))
	if _, err := x.tr.pipe.Write(make([]byte, 4<<20)); err == nil {
		x.t.Fatal("the pipe did not fill")
	}
	_ = x.tr.pipe.SetWriteDeadline(time.Time{})
}

// stuck sends a request and returns once it is writing to the worker.
func (x *histHarness) stuck(request string) (done chan struct{}) {
	x.t.Helper()
	done = make(chan struct{})
	go func() {
		defer close(done)
		_, _ = x.tr.Dispatch(":1.ui", request)
	}()
	for deadline := time.Now().Add(2 * time.Second); x.tr.pipeMu.TryLock(); time.Sleep(time.Millisecond) {
		x.tr.pipeMu.Unlock()
		if time.Now().After(deadline) {
			x.t.Fatal("never wrote")
		}
	}
	return done
}

func wait(t *testing.T, done chan struct{}) {
	t.Helper()
	select {
	case <-done:
	case <-time.After(5 * time.Second):
		t.Fatal("still waiting for it to finish")
	}
}

// draft stages a picture, which has a thumbnail, and a text too large for the pipe.
func (x *histHarness) draft() []stagedItem {
	x.t.Helper()
	picture := mustWriteFile(x.t, x.t.TempDir(), "a.png", testPNG(x.t, 8, 8))
	items := x.attach(picture, x.note("big.txt", narrowPipe(x.t, x.h.pw))).Items
	if len(items) != 2 || items[0].Thumb == "" {
		x.t.Fatalf("draft: %+v", items)
	}
	return items
}

// settled checks what is left once the session has ended.
func (x *histHarness) settled(state string, used int, draft []stagedItem, notices ...string) chatReply {
	x.t.Helper()
	now := x.until("settled", func(c chatReply) bool { return c.Live == "" && c.Turn.State != "opening" })
	if now.State != state || now.Used != used {
		x.t.Fatalf("state %s used %d, want %s %d", now.State, now.Used, state, used)
	}
	if !slices.Equal(now.Items, draft) {
		x.t.Fatalf("draft: %+v, want %+v", now.Items, draft)
	}
	for _, item := range draft {
		if path, ok := parseFileURL(item.Thumb); ok {
			if _, err := os.Stat(path); err != nil {
				x.t.Fatal("thumbnail:", err)
			}
		}
	}
	if got := x.notices(); !slices.Equal(got, notices) {
		x.t.Fatalf("notices: %q, want %q", got, notices)
	}
	return now
}

func (x *histHarness) disk(chat string, statusAndText ...string) {
	x.t.Helper()
	var got []string
	want := statusAndText
	for deadline := time.Now().Add(2 * time.Second); ; time.Sleep(time.Millisecond) {
		_, msgs := x.stored(chat)
		got = nil
		for _, m := range msgs {
			got = append(got, strings.TrimPrefix(m.Status+":"+m.Text, ":"))
		}
		if slices.Equal(got, want) {
			return
		}
		if time.Now().After(deadline) {
			x.t.Fatalf("on disk: %q, want %q", got, want)
		}
	}
}

func TestSessionEndsOnceWhenTheSendFails(t *testing.T) {
	setup := func(t *testing.T) (*histHarness, []stagedItem) {
		x := newHistHarness(t, 0, nil)
		draft := x.draft()
		x.turn("nữa")
		x.writing()
		return x, draft
	}
	check := func(t *testing.T, x *histHarness, draft []stagedItem, notice string) {
		t.Helper()
		now := x.settled("failed", 0, draft, notice)
		if now.Turn.State != "refused" || now.Turn.Reason != "worker" {
			t.Fatalf("turn: %+v", now.Turn)
		}
		x.disk(now.Chat, "nữa", "interrupted:")
	}
	t.Run("write error, then worker end", func(t *testing.T) {
		x, draft := setup(t)
		x.h.pr.Close()
		check(t, x, draft, unsentNotice)
		x.tr.failSession("transport")
		check(t, x, draft, unsentNotice)
	})
	t.Run("worker end, then write error", func(t *testing.T) {
		x, draft := setup(t)
		x.tr.failSession("transport")
		x.h.pr.Close()
		check(t, x, draft, endedNotice)
		x.tr.failSession("transport")
		check(t, x, draft, endedNotice)
	})
}

func TestSessionEndsOnceWhenTheOpenFails(t *testing.T) {
	setup := func(t *testing.T) (*histHarness, string, []stagedItem) {
		x := newHistHarness(t, 0, nil)
		chat := x.old(x.tr.worker, "sess-old", "trước", "rồi")
		x.must("chat-open:" + chat)
		return x, chat, x.draft()
	}
	check := func(t *testing.T, x *histHarness, chat string, draft []stagedItem, notice string) {
		t.Helper()
		now := x.settled("failed", 0, draft, notice)
		if now.Turn.State != "refused" || now.Turn.Reason != "worker" {
			t.Fatalf("turn: %+v", now.Turn)
		}
		x.disk(chat, "trước", "done:rồi")
	}
	t.Run("post fails, then worker end", func(t *testing.T) {
		x, chat, draft := setup(t)
		x.h.pr.Close()
		x.turn("nữa")
		check(t, x, chat, draft, unsentNotice)
		x.tr.failSession("transport")
		check(t, x, chat, draft, unsentNotice)
	})
	t.Run("worker end, then post fails", func(t *testing.T) {
		x, chat, draft := setup(t)
		x.tr.pipeMu.Lock() // holds the post back
		x.turn("nữa")
		x.tr.failSession("transport")
		x.h.pr.Close()
		x.tr.pipeMu.Unlock()
		time.Sleep(50 * time.Millisecond) // the post has nothing to show
		check(t, x, chat, draft, endedNotice)
	})
}

func TestSessionEndsOnceWhenCancelFails(t *testing.T) {
	setup := func(t *testing.T) (*histHarness, []stagedItem) {
		x := newHistHarness(t, 0, nil)
		x.must("send:hỏi")
		x.expect("send", "")
		x.event("delta", "một phần")
		return x, x.draft() // for the next turn
	}
	check := func(t *testing.T, x *histHarness, draft []stagedItem, notice string) {
		t.Helper()
		now := x.settled("failed", 1, draft, notice)
		x.disk(now.Chat, "hỏi", "interrupted:một phần")
		if _, blocks, delta := x.read(); delta != "" || !strings.Contains(blockText(blocks), "assistant: một phần\n") {
			t.Fatalf("answer: %q\n%s", delta, blockText(blocks))
		}
	}
	t.Run("cancel fails, then worker end", func(t *testing.T) {
		x, draft := setup(t)
		x.h.pr.Close()
		x.must("cancel")
		check(t, x, draft, unsentNotice)
		x.tr.event(trialEvent{Kind: "cancelled", Value: ""}) // too late
		x.tr.failSession("transport")
		check(t, x, draft, unsentNotice)
	})
	t.Run("worker end, then cancel fails", func(t *testing.T) {
		x, draft := setup(t)
		x.clog()
		done := x.stuck("cancel")
		x.tr.failSession("transport")
		x.h.pr.Close()
		wait(t, done)
		check(t, x, draft, endedNotice)
	})
}

func TestDraftSurvivesALostModelChangeOrReconnect(t *testing.T) {
	for _, c := range []struct {
		request, notice string
		used            int
		setup           func(t *testing.T) (*histHarness, []stagedItem)
	}{
		{"model:gemini-x", "[Không gửi được yêu cầu đổi mô hình.]", 0, func(t *testing.T) (*histHarness, []stagedItem) {
			x := newHistHarness(t, 0, nil)
			x.tr.mu.Lock()
			x.tr.view.Models, x.tr.hasCatalog = []acp.Choice{{Value: "gemini-x", Name: "X"}}, true
			x.tr.mu.Unlock()
			return x, x.draft()
		}},
		{"reset", "[Không gửi được yêu cầu đặt lại.]", 1, func(t *testing.T) (*histHarness, []stagedItem) {
			x := newHistHarness(t, 0, nil)
			x.must("send:hỏi")
			x.expect("send", "")
			draft := x.draft() // for the next turn
			x.event("interrupted", "timeout")
			return x, draft
		}},
	} {
		kind, _, _ := strings.Cut(c.request, ":")
		t.Run(kind+", write error then worker end", func(t *testing.T) {
			x, draft := c.setup(t)
			x.h.pr.Close()
			x.must(c.request)
			x.settled("failed", c.used, draft, c.notice)
			x.tr.failSession("transport")
			x.settled("failed", c.used, draft, c.notice)
		})
		t.Run(kind+", worker end then write error", func(t *testing.T) {
			x, draft := c.setup(t)
			x.clog()
			done := x.stuck(c.request)
			x.tr.failSession("transport")
			x.h.pr.Close()
			wait(t, done)
			x.settled("failed", c.used, draft, endedNotice)
		})
	}
}

// The worker ends by itself after its last turn, so a "cancel" that cannot be
// written does not say the turn failed. What the worker wrote says.
func TestCancelRacingTheLastTurn(t *testing.T) {
	setup := func(t *testing.T) (*histHarness, string) {
		x := newHistHarness(t, trialLimit-1, nil)
		x.must("send:cuối")
		x.expect("send", "")
		x.event("delta", "đủ")
		return x, x.state().Chat
	}
	atLimit := func(t *testing.T, x *histHarness, chat string) {
		t.Helper()
		x.settled("limit", trialLimit, []stagedItem{})
		x.disk(chat, "cuối", "done:đủ")
	}
	t.Run("cancel fails, then done", func(t *testing.T) {
		x, chat := setup(t)
		x.h.pr.Close()
		x.must("cancel")
		x.event("done", "")
		atLimit(t, x, chat)
		x.tr.workerEnded()
		atLimit(t, x, chat)
	})
	t.Run("done, then cancel fails", func(t *testing.T) {
		x, chat := setup(t)
		x.clog()
		done := x.stuck("cancel")
		x.event("done", "")
		x.h.pr.Close()
		wait(t, done)
		atLimit(t, x, chat)
		x.tr.failSession("transport") // a crash after the last answer
		atLimit(t, x, chat)
	})
	// No "done" ever comes: the end of the worker ends the turn.
	lost := func(t *testing.T, x *histHarness, chat string, draft []stagedItem) {
		t.Helper()
		x.settled("failed", trialLimit, draft, endedNotice)
		x.disk(chat, "cuối", "interrupted:đủ")
	}
	t.Run("cancel fails, then worker end", func(t *testing.T) {
		x, chat := setup(t)
		draft := x.draft()
		x.h.pr.Close()
		x.must("cancel")
		x.tr.failSession("transport")
		lost(t, x, chat, draft)
	})
	t.Run("worker end, then cancel fails", func(t *testing.T) {
		x, chat := setup(t)
		draft := x.draft()
		x.clog()
		done := x.stuck("cancel")
		x.tr.failSession("transport")
		x.h.pr.Close()
		wait(t, done)
		lost(t, x, chat, draft)
	})
}

func TestSessionEndsOnceWhenTheLockFails(t *testing.T) {
	for _, order := range []string{"lock failure, then worker end", "worker end, then lock failure"} {
		t.Run(order, func(t *testing.T) {
			var after, reply chatReply
			var page []string
			var profile string
			var msgs []history.Message
			output := captureVoiceOutput(t, func() {
				a := newScriptAgent(t)
				chunks := gate(a)
				r := newChatRig(t, a)
				r.turn("hỏi")
				chat := r.until("streaming", func(c chatReply) bool { return c.State == "streaming" }).Chat
				chunks <- "một phần"
				r.received("một phần")
				folders, _ := filepath.Glob(filepath.Join(r.dir, "*", "chats"))
				profile = filepath.Dir(folders[0])
				if strings.HasPrefix(order, "worker") {
					r.kill()
					r.ended()
				}
				if err := os.Chmod(profile, 0o500); err != nil {
					t.Error(err)
				}
				reply = r.must("logout")
				if !strings.HasPrefix(order, "worker") {
					r.ended()
				}
				after, page = r.state(), r.notices()
				data, _ := os.ReadFile(chatFile(t, r.dir, chat))
				msgs = []history.Message{{Text: string(data)}}
				_ = os.Chmod(profile, 0o700)
				r.close()
			})
			if reply.State != "failed" || after.State != "failed" || after.Used != 1 || after.Live != "" || len(after.Items) != 0 {
				t.Fatalf("after: %+v", after)
			}
			if !slices.Equal(page, []string{lockNotice}) {
				t.Fatalf("notices: %q", page)
			}
			if !strings.Contains(msgs[0].Text, `"status":"interrupted"`) && !strings.Contains(msgs[0].Text, `"Status":"interrupted"`) {
				t.Fatalf("on disk: %s", msgs[0].Text)
			}
			// session.sh says the history stays readable on this line.
			if strings.HasPrefix(order, "lock") && (strings.Contains(output, "worker-ended") || !strings.Contains(output, logMark+"discarded")) {
				t.Fatalf("output:\n%s", output)
			}
		})
	}
}

// ---- The smaller findings of the review ----

func TestBlankAnswerHasTheWordsOfItsStatus(t *testing.T) {
	x := newHistHarness(t, 0, nil)
	for status, words := range map[string]string{"stopped": "Đã dừng.", "interrupted": "Lượt bị ngắt.", "done": "Gemini không trả về văn bản."} {
		chat, _, err := x.tr.hist.BeginTurn("", "m", "e", "hỏi "+status, nil)
		if err == nil {
			_, err = x.tr.hist.EndTurn(chat, history.Message{Text: " \n ", Status: status})
		}
		if err != nil {
			t.Fatal(err)
		}
		x.must("chat-open:" + chat)
		_, blocks, _ := x.read()
		if len(blocks) != 2 || blocks[1].Text != words || blocks[1].Status != status {
			t.Fatalf("%s:\n%s", status, blockText(blocks))
		}
	}
	x.must("chat-new")
	x.must("send:dừng")
	x.expect("send", "")
	x.event("delta", " \n ")
	x.event("cancelled", "")
	_, blocks, _ := x.read()
	if len(blocks) != 2 || blocks[1].Text != "[Đã dừng.]" || blocks[1].Status != "stopped" {
		t.Fatalf("live:\n%s", blockText(blocks))
	}
}

func TestStoppedAnswerWithTextHasNoNotice(t *testing.T) {
	t.Run("stored multi-block", func(t *testing.T) {
		x := newHistHarness(t, 0, nil)
		x.must("send:hỏi")
		x.expect("send", "")
		x.event("delta", "đoạn đầu\n\n```go\nx := 1\n```")
		x.event("cancelled", "")
		_, blocks, _ := x.read()
		if len(blocks) < 3 {
			t.Fatalf("expected multi-block answer, got %+v", blocks)
		}
		for _, b := range blocks {
			if b.Role == "notice" && b.Text == "[Đã dừng.]" {
				t.Fatalf("unexpected [Đã dừng.] notice row: %+v", blocks)
			}
		}
		if blocks[1].Status != "" {
			t.Fatalf("earlier block must not carry Status: %+v", blocks)
		}
		last := blocks[len(blocks)-1]
		if last.Role != "assistant" || last.Status != "stopped" || last.Message == 0 {
			t.Fatalf("last block = %+v, want assistant stopped with Message != 0", last)
		}
	})
	t.Run("unsaved with text keeps stopped status and ID 0", func(t *testing.T) {
		x := newHistHarness(t, 0, nil)
		x.must("send:hỏi")
		x.expect("send", "")
		chat := x.state().Chat
		file := chatFile(t, x.dir, chat)
		if err := os.Chmod(file, 0o400); err != nil {
			t.Fatal(err)
		}
		defer os.Chmod(file, 0o600)
		x.event("delta", "một phần")
		x.event("cancelled", "")
		_, blocks, _ := x.read()
		var answer *chatBlock
		foundUnsaved := false
		for i := range blocks {
			b := &blocks[i]
			if b.Role == "notice" && b.Text == "[Đã dừng.]" {
				t.Fatalf("unexpected [Đã dừng.] notice row: %+v", blocks)
			}
			if b.Role == "assistant" {
				answer = b
			}
			if b.Role == "notice" && strings.Contains(b.Text, "chưa được lưu") {
				foundUnsaved = true
			}
		}
		if answer == nil || answer.Status != "stopped" || answer.Message != 0 || !foundUnsaved {
			t.Fatalf("unsaved stopped blocks = %+v", blocks)
		}
	})
	t.Run("empty answer keeps one notice line", func(t *testing.T) {
		x := newHistHarness(t, 0, nil)
		x.must("send:hỏi")
		x.expect("send", "")
		x.event("cancelled", "")
		_, blocks, _ := x.read()
		if len(blocks) != 2 || blocks[1].Role != "notice" || blocks[1].Text != "[Đã dừng.]" || blocks[1].Status != "stopped" {
			t.Fatalf("empty stopped blocks = %+v", blocks)
		}
	})
}

func TestSessionIDMustFitTheStore(t *testing.T) {
	for _, c := range []struct {
		size int
		ok   bool
	}{{1024, true}, {1025, false}} {
		x := newHistHarness(t, 0, nil)
		chat := x.old(x.tr.worker, "sess-old", "trước", "rồi")
		x.must("chat-open:" + chat)
		x.turn("nữa")
		x.expect("open", "sess-old")
		if got := x.tr.event(trialEvent{Kind: "opened", Value: strings.Repeat("s", c.size)}); got != c.ok {
			t.Fatalf("%d bytes accepted: %v", c.size, got)
		}
		if c.ok {
			x.expect("send", "")
			continue
		}
		x.silent()
		x.disk(chat, "trước", "done:rồi")
	}
}

func TestEmptyFieldsAreNotSent(t *testing.T) {
	x := newHistHarness(t, 0, nil)
	raw := x.h.mustCall(t, "poll:0:0")
	for _, key := range []string{`"View":`, `"Access":`} {
		if !strings.Contains(raw, key) {
			t.Fatalf("no %s in %s", key, raw)
		}
	}
	for _, key := range []string{`"Chat":`, `"Title":`, `"Live":`, `"Rev":`, `"Turn":`} {
		if strings.Contains(raw, key) {
			t.Fatalf("empty %s in %s", key, raw)
		}
	}
	x.must("send:hỏi")
	x.expect("send", "")
	raw = x.h.mustCall(t, "poll:0:0")
	for _, key := range []string{`"Chat":`, `"Title":"hỏi"`, `"Live":`, `"Rev":`, `"Turn":{"State":"sent"}`} {
		if !strings.Contains(raw, key) {
			t.Fatalf("no %s in %s", key, raw)
		}
	}
}

func TestNothingIsRecordedOnceTheBrokerEnds(t *testing.T) {
	x := newHistHarness(t, 0, nil)
	chat := x.old(x.tr.worker, "sess-old", "trước", "rồi")
	x.must("chat-open:" + chat)
	x.tr.turnStep = func(at string) {
		if at == "opened" {
			over, cancel := context.WithCancel(context.Background())
			cancel()
			x.tr.serveWorker(over, over, func() {}, strings.NewReader(""), func() error { return nil })
		}
	}
	_, token := x.turn("nữa")
	x.expect("open", "sess-old")
	x.event("opened", "sess-old")
	x.refused(token, "worker")
	x.silent()
	x.disk(chat, "trước", "done:rồi")
}

func TestEmptiedDraftsAreForgotten(t *testing.T) {
	x := newHistHarness(t, 0, nil)
	chat := x.old(x.tr.worker, "sess-old", "trước", "rồi")
	x.must("chat-open:" + chat)
	x.attach(x.note("a.txt", "a"))
	x.turn("nữa")
	x.expect("open", "sess-old")
	x.must("chat-new") // the draft waits with its conversation
	x.event("opened", "sess-old")
	x.expect("send", "")
	x.tr.mu.Lock()
	defer x.tr.mu.Unlock()
	if len(x.tr.drafts) != 0 {
		t.Fatalf("drafts: %v", x.tr.drafts)
	}
}

// privateBus starts a bus of its own and returns how to join it.
func privateBus(t *testing.T) func() *dbus.Conn {
	t.Helper()
	if _, err := exec.LookPath("dbus-daemon"); err != nil {
		t.Skip("dbus-daemon is not installed")
	}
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
	dial := func() *dbus.Conn {
		c, err := dbus.Connect(strings.TrimSpace(addr))
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = c.Close() })
		return c
	}
	return dial
}

func TestHistoryIsHeldOnlyWithTheBusName(t *testing.T) {
	dial := privateBus(t)
	broker := func() *trial {
		return newTrial(trialView{State: "login"}, nil, nil, func() {}, "", t.TempDir())
	}
	dir := filepath.Join(t.TempDir(), "history")

	other := dial()
	if _, err := other.RequestName(trialName, dbus.NameFlagDoNotQueue); err != nil {
		t.Fatal(err)
	}
	ran := false
	server := dial()
	if code := broker().hold(context.Background(), server, dir, func() int { ran = true; return 0 }); code != 77 || ran {
		t.Fatalf("name taken: %d, ran %v", code, ran)
	}
	// Nothing answers for the broker that was refused.
	client := dial()
	if _, err := client.RequestName("org.kde.plasmashell", dbus.NameFlagDoNotQueue); err != nil {
		t.Fatal(err)
	}
	refused := client.Object(server.Names()[0], "/Chat").Call(trialName+".Dispatch", 0, "poll:0:0").Err
	var failure dbus.Error
	gone := []string{"org.freedesktop.DBus.Error.NoSuchObject", "org.freedesktop.DBus.Error.UnknownInterface"}
	if !errors.As(refused, &failure) || !slices.Contains(gone, failure.Name) {
		t.Fatal("still exported:", refused)
	}
	if _, err := os.Lstat(dir); !os.IsNotExist(err) {
		t.Fatal("the history was opened without the name:", err)
	}
	if _, err := other.ReleaseName(trialName); err != nil {
		t.Fatal(err)
	}
	code := broker().hold(context.Background(), dial(), dir, func() int {
		if _, err := history.Open(dir, time.Now); err != history.ErrBusy {
			t.Error("not held while running:", err)
		}
		return 78
	})
	if code != 78 {
		t.Fatalf("code %d", code)
	}
	next, err := history.Open(dir, time.Now)
	if err != nil {
		t.Fatal("still held after the way out:", err)
	}
	next.Close()
}

// A panel calls the moment the name appears, while the history is still being
// opened.
func TestCallWaitsForTheHistory(t *testing.T) {
	start := func(t *testing.T) (call chan *dbus.Call, open func(), end func(), code chan int) {
		dial := privateBus(t)
		server, client := dial(), dial()
		if _, err := client.RequestName("org.kde.plasmashell", dbus.NameFlagDoNotQueue); err != nil {
			t.Fatal(err)
		}
		if err := client.AddMatchSignal(dbus.WithMatchMember("NameOwnerChanged"), dbus.WithMatchArg(0, trialName)); err != nil {
			t.Fatal(err)
		}
		owned := make(chan *dbus.Signal, 8)
		client.Signal(owned)
		tr := newTrial(trialView{State: "login"}, server, nil, func() {}, "", t.TempDir())
		slow := make(chan struct{})
		tr.turnStep = func(at string) {
			if at == "history" {
				<-slow
			}
		}
		alive, end := context.WithCancel(context.Background())
		open = sync.OnceFunc(func() { close(slow) })
		ran := make(chan int, 1)
		dir := filepath.Join(t.TempDir(), "history")
		go func() {
			ran <- tr.hold(alive, server, dir, func() int { <-alive.Done(); return 0 })
		}()
		returned, stopped := make(chan int, 1), make(chan struct{})
		go func() {
			defer close(stopped)
			returned <- <-ran
		}()
		t.Cleanup(func() {
			open()
			end()
			wait(t, stopped)
		})
		select {
		case <-owned:
		case <-time.After(5 * time.Second):
			t.Fatal("the name never appeared")
		}
		call = client.Object(trialName, "/Chat").Go(trialName+".Dispatch", 0, make(chan *dbus.Call, 1), "poll:0:0").Done
		select {
		case early := <-call:
			t.Fatalf("answered before the history was open: %v %v", early.Body, early.Err)
		case <-time.After(200 * time.Millisecond):
		}
		return call, open, end, returned
	}
	finish := func(t *testing.T, code chan int) {
		t.Helper()
		select {
		case got := <-code:
			if got != 0 {
				t.Fatalf("code %d", got)
			}
		case <-time.After(5 * time.Second):
			t.Fatal("the broker did not end")
		}
	}
	answer := func(t *testing.T, call chan *dbus.Call) (string, error) {
		t.Helper()
		select {
		case done := <-call:
			var reply string
			if done.Err != nil {
				return "", done.Err
			}
			return reply, done.Store(&reply)
		case <-time.After(5 * time.Second):
			t.Fatal("still waiting")
			return "", nil
		}
	}
	t.Run("answered once it is open", func(t *testing.T) {
		call, open, end, code := start(t)
		open()
		reply, err := answer(t, call)
		if err != nil || !strings.Contains(reply, `"Access":"open"`) {
			t.Fatalf("reply %q, %v", reply, err)
		}
		end()
		finish(t, code)
	})
	t.Run("ended with the broker", func(t *testing.T) {
		call, open, end, code := start(t)
		end()
		var failure dbus.Error
		if _, err := answer(t, call); !errors.As(err, &failure) || failure.Name != "com.macosglass.IslandAI1.Error.Ended" {
			t.Fatal("after the end:", err)
		}
		open()
		finish(t, code)
	})
}

// ---- The end of a session and of a sign-out, continued ----

// unwritable makes the profile refuse writes, so that it cannot be locked.
func unwritable(t *testing.T, dir string) (restore func()) {
	t.Helper()
	folders, _ := filepath.Glob(filepath.Join(dir, "*"))
	var profiles []string
	for _, folder := range folders {
		if st, err := os.Stat(folder); err == nil && st.IsDir() {
			profiles = append(profiles, folder)
		}
	}
	if len(profiles) != 1 {
		t.Fatal("profiles:", profiles)
	}
	restore = func() { _ = os.Chmod(profiles[0], 0o700) }
	t.Cleanup(restore)
	if err := os.Chmod(profiles[0], 0o500); err != nil {
		t.Fatal(err)
	}
	return restore
}

func TestNoNoticeAfterAFailedSignOut(t *testing.T) {
	check := func(t *testing.T, x *histHarness) {
		t.Helper()
		if now := x.state(); now.State != "failed" || now.Live != "" {
			t.Fatalf("after: %+v", now)
		}
		if got := x.notices(); !slices.Equal(got, []string{lockNotice}) {
			t.Fatalf("notices: %q", got)
		}
	}
	// The end of the session was decided first and finishes last.
	t.Run("end overtaken by sign-out", func(t *testing.T) {
		x := newHistHarness(t, 0, nil)
		x.must("send:hỏi")
		x.expect("send", "")
		x.event("delta", "một phần")
		x.tr.mu.Lock()
		then := x.tr.endSessionLocked(endedNotice, false)
		x.tr.mu.Unlock()
		unwritable(t, x.dir)
		x.must("logout")
		then()
		check(t, x)
	})
	// The same, between the writer's look at the state and its last step.
	t.Run("write overtaken by sign-out", func(t *testing.T) {
		x := newHistHarness(t, 0, nil)
		x.tr.turnStep = func(at string) {
			if at == "written" {
				x.tr.signOut()
			}
		}
		x.clog()
		done := x.stuck("send:nữa")
		x.tr.failSession("transport") // left to the writer
		unwritable(t, x.dir)
		_ = x.h.pr.SetReadDeadline(time.Time{})
		go func() { _, _ = io.Copy(io.Discard, x.h.pr) }()
		wait(t, done)
		check(t, x)
	})
}

func TestSignOutNeverLooksCompleteWhenItIsNot(t *testing.T) {
	for _, c := range []struct {
		name     string
		writable bool // by the time the broker ends
		code     int
		line     string
		not      string
	}{
		{"still not locked", false, 82, logMark + "history=not-locked", "history=closed"},
		{"locked at the end", true, 0, logMark + "history=closed", ""},
	} {
		t.Run(c.name, func(t *testing.T) {
			dial := privateBus(t)
			tr := newTrial(trialView{State: "login"}, dial(), nil, func() {}, "", t.TempDir())
			dir := filepath.Join(t.TempDir(), "history")
			var code int
			var last string
			output := captureVoiceOutput(t, func() {
				code = tr.hold(context.Background(), tr.bus, dir, func() int {
					restore := unwritable(t, dir)
					tr.signOut()
					if c.writable {
						restore()
					}
					return 0
				})
				fmt.Println("END")
			})
			_, last, _ = strings.Cut(output, "history=not-locked")
			if code != c.code {
				t.Fatalf("exit code %d, want %d\n%s", code, c.code, output)
			}
			if !strings.Contains(output, c.line) || (c.not != "" && strings.Contains(last, c.not)) {
				t.Fatalf("output:\n%s", output)
			}
		})
	}
}

func TestNoTurnOnceTheWorkerIsGone(t *testing.T) {
	x := newHistHarness(t, 0, nil)
	x.tr.workerEnded() // the broker is ending; the page is still up
	if _, name := x.call("send:hỏi"); name != "InvalidTurn" {
		t.Fatalf("send: %q", name)
	}
	req, _ := x.turnRequest("hỏi", "", nil)
	if _, name := x.call(req); name != "InvalidTurn" {
		t.Fatalf("turn: %q", name)
	}
	x.silent()
	if now := x.state(); now.Used != 0 || len(x.chats()) != 0 {
		t.Fatalf("used %d, chats %v", now.Used, x.chats())
	}
}

// ---- Listing and managing conversations ----

type histListRow struct {
	ID, Title, Model, Time, Group, State string
	Pinned                               bool
}

type histListReply struct {
	Rows     []histListRow
	Next     string
	Archived int
	Total    int
	Rev      int
}

func (u *chatUI) listRaw(query any) (string, histListReply, string) {
	u.t.Helper()
	var body string
	switch v := query.(type) {
	case string:
		body = v
	default:
		b, err := json.Marshal(v)
		if err != nil {
			u.t.Fatal(err)
		}
		body = string(b)
	}
	raw, derr := u.tr.Dispatch(":1.ui", "history:"+body)
	if derr != nil {
		return "", histListReply{}, strings.TrimPrefix(derr.Name, "com.macosglass.IslandAI1.Error.")
	}
	u.mu.Lock()
	u.replies = append(u.replies, raw)
	u.mu.Unlock()
	if len(raw) > replyLimit {
		u.t.Fatalf("history reply of %d bytes", len(raw))
	}
	var out histListReply
	if err := json.Unmarshal([]byte(raw), &out); err != nil {
		u.t.Fatalf("history JSON: %v", err)
	}
	return raw, out, ""
}

func (u *chatUI) mustList(search string, archived bool, cursor string) (string, histListReply) {
	u.t.Helper()
	raw, out, errName := u.listRaw(map[string]any{"Search": search, "Archived": archived, "Cursor": cursor})
	if errName != "" {
		u.t.Fatalf("history: %s", errName)
	}
	return raw, out
}

func (u *chatUI) deleteAll() string { return `chat-delete-all:{"Run":"` + u.tr.run + `"}` }

func (u *chatUI) idsJSON(req string, ids []string, extra map[string]any) string {
	m := map[string]any{"IDs": ids}
	if req == "chat-delete:" {
		m["Run"] = u.tr.run
	}
	for k, v := range extra {
		m[k] = v
	}
	b, err := json.Marshal(m)
	if err != nil {
		u.t.Fatal(err)
	}
	return req + string(b)
}

func (u *chatUI) addAt(cur *time.Time, when time.Time, model, question, answer string) string {
	u.t.Helper()
	*cur = when
	chat, _, err := u.tr.hist.BeginTurn("", model, "medium", question, nil)
	if err == nil {
		_, err = u.tr.hist.EndTurn(chat, history.Message{Text: answer, At: when.UTC(), Status: "done"})
	}
	if err != nil {
		u.t.Fatal(err)
	}
	return chat
}

func TestHistoryPagesFitTheReply(t *testing.T) {
	ict := time.FixedZone("ICT", 7*3600)
	now := time.Date(2026, 12, 23, 14, 32, 0, 0, ict)
	cur := now
	x := newHistHarness(t, 0, func() time.Time { return cur })

	emoji := strings.Repeat("😀", 80)
	var ids []string
	for i := range 55 {
		when := now.Add(-time.Duration(i) * time.Hour)
		if i == 54 {
			when = time.Date(2026, 11, 10, 9, 5, 0, 0, ict)
		} else if i == 53 {
			when = now.AddDate(0, 0, -20)
		} else if i == 52 {
			when = now.AddDate(0, 0, -5)
		} else if i == 51 {
			when = now.AddDate(0, 0, -1)
		}
		id := x.addAt(&cur, when, "gemini-4-hydrogen", emoji, "đáp")
		ids = append(ids, id)
	}
	cur = now
	if err := x.tr.hist.SetPinned(ids[54], true); err != nil {
		t.Fatal(err)
	}
	if err := x.tr.hist.SetArchived([]string{ids[53]}, true); err != nil {
		t.Fatal(err)
	}
	x.must("chat-open:" + ids[0])

	raw1, p1 := x.mustList("", false, "")
	if len(raw1) > replyLimit {
		t.Fatalf("page 1 size %d > %d", len(raw1), replyLimit)
	}
	if len(p1.Rows) != 50 || p1.Next == "" || p1.Total != 55 || p1.Archived != 1 {
		t.Fatalf("page 1: len=%d next=%q total=%d archived=%d", len(p1.Rows), p1.Next, p1.Total, p1.Archived)
	}
	// First row is the pinned November chat; in the open list its group is "pinned".
	if p1.Rows[0].ID != ids[54] || !p1.Rows[0].Pinned || p1.Rows[0].Group != "pinned" || p1.Rows[0].Model != "Hydrogen" || p1.Rows[0].Time != "09:05" {
		t.Fatalf("pinned row: %+v", p1.Rows[0])
	}
	if p1.Rows[1].ID != ids[0] || p1.Rows[1].State != "current" || p1.Rows[1].Group != "today" || p1.Rows[1].Time != "14:32" {
		t.Fatalf("current row: %+v", p1.Rows[1])
	}
	_, p2 := x.mustList("", false, p1.Next)
	if len(p2.Rows) != 4 || p2.Next != "" || p2.Total != 55 || p2.Archived != 1 {
		t.Fatalf("page 2: len=%d next=%q total=%d archived=%d", len(p2.Rows), p2.Next, p2.Total, p2.Archived)
	}
	foundYesterday := false
	for _, row := range p1.Rows {
		if row.ID == ids[51] {
			foundYesterday = true
			if row.Group != "yesterday" {
				t.Fatalf("yesterday row: %+v", row)
			}
		}
	}
	if !foundYesterday {
		t.Fatalf("yesterday chat %s not in page 1", ids[51])
	}
	if p2.Rows[3].ID != ids[52] || p2.Rows[3].Group != "week" {
		t.Fatalf("week row: %+v", p2.Rows[3])
	}
	// Archived list uses date group, never "pinned".
	if err := x.tr.hist.SetPinned(ids[53], true); err != nil {
		t.Fatal(err)
	}
	_, pa := x.mustList("", true, "")
	if len(pa.Rows) != 1 || pa.Rows[0].ID != ids[53] || pa.Rows[0].Group != "month" {
		t.Fatalf("archived row: %+v", pa.Rows)
	}
	// Pinning off turns November back into its YYYY-MM group.
	if err := x.tr.hist.SetPinned(ids[54], false); err != nil {
		t.Fatal(err)
	}
	_, p1 = x.mustList("", false, "")
	if p1.Rev != x.state().Rev {
		t.Fatalf("p1.Rev = %d, want %d", p1.Rev, x.state().Rev)
	}
	_, p2 = x.mustList("", false, p1.Next)
	if p2.Rev != p1.Rev {
		t.Fatalf("p2.Rev = %d, want %d", p2.Rev, p1.Rev)
	}
	if p2.Rows[len(p2.Rows)-1].ID != ids[54] || p2.Rows[len(p2.Rows)-1].Group != "2026-11" {
		t.Fatalf("november row: %+v", p2.Rows[len(p2.Rows)-1])
	}
}

func TestHistoryRevCatalogAndLargePage(t *testing.T) {
	ict := time.FixedZone("ICT", 7*3600)
	now := time.Date(2026, 12, 23, 14, 32, 0, 0, ict)
	cur := now
	x := newHistHarness(t, 0, func() time.Time { return cur })
	longModel := strings.Repeat("M", 500)
	x.tr.mu.Lock()
	x.tr.view.Models = []acp.Choice{
		{Value: "gemini-4-custom", Name: "Gemini 3.5 Turbo"},
		{Value: "gemini-9-wide", Name: "Gemini 4 " + longModel},
	}
	x.tr.mu.Unlock()
	emoji := strings.Repeat("😀", 80)
	want := make(map[string]bool, 55)
	var firstID string
	for i := range 55 {
		model := "gemini-9-wide"
		if i == 0 {
			model = "gemini-4-custom"
		}
		id := x.addAt(&cur, now.Add(-time.Duration(i)*time.Minute), model, emoji, "đáp")
		want[id] = true
		if i == 0 {
			firstID = id
		}
	}
	// Rev matches state and rises after mutation.
	ren, _ := json.Marshal(map[string]any{"ID": firstID, "Title": emoji})
	afterRen := x.must("chat-rename:" + string(ren))
	if afterRen.Rev == 0 {
		t.Fatalf("expected non-zero rev after rename: %+v", afterRen)
	}
	seen := make(map[string]bool, len(want))
	cursor := ""
	pages := 0
	for {
		raw, p := x.mustList("", false, cursor)
		pages++
		if len(raw) > replyLimit {
			t.Fatalf("page %d size %d > %d", pages, len(raw), replyLimit)
		}
		if p.Rev != afterRen.Rev {
			t.Fatalf("page %d Rev = %d, want %d", pages, p.Rev, afterRen.Rev)
		}
		if pages == 1 && len(p.Rows) >= 50 {
			t.Fatalf("page 1 was not shrunk under 32 KiB: %d rows, %d bytes", len(p.Rows), len(raw))
		}
		for _, row := range p.Rows {
			if seen[row.ID] {
				t.Fatalf("duplicate row %s on page %d", row.ID, pages)
			}
			seen[row.ID] = true
			if row.ID == firstID {
				if row.Model != "Turbo" {
					t.Fatalf("catalog model for %s = %q, want Turbo", firstID, row.Model)
				}
			} else if row.Model != longModel {
				t.Fatalf("catalog model len = %d, want %d", len(row.Model), len(longModel))
			}
		}
		if p.Next == "" {
			break
		}
		cursor = p.Next
	}
	if pages < 2 || len(seen) != len(want) {
		t.Fatalf("pages=%d seen=%d want=%d", pages, len(seen), len(want))
	}
}

func TestLiveChatCannotBeArchivedOrDeleted(t *testing.T) {
	a := newScriptAgent(t)
	chunks := gate(a)
	r := newChatRig(t, a)
	other := r.old(r.tr.worker, a.addSession(), "khác", "đáp")
	pinned := r.old(r.tr.worker, a.addSession(), "ghim", "đáp")
	archived := r.old(r.tr.worker, a.addSession(), "lưu trữ", "đáp")
	if err := r.tr.hist.SetPinned(pinned, true); err != nil {
		t.Fatal(err)
	}
	if err := r.tr.hist.SetArchived([]string{archived}, true); err != nil {
		t.Fatal(err)
	}

	r.turn("đang chạy")
	live := r.until("streaming", func(c chatReply) bool { return c.State == "streaming" })
	rev := live.Rev

	// Alone, in a selection, and via delete-all: all refused with ChatBusy.
	for _, req := range []string{
		r.idsJSON("chat-archive:", []string{live.Chat}, map[string]any{"On": true}),
		r.idsJSON("chat-archive:", []string{other, live.Chat}, map[string]any{"On": true}),
		r.idsJSON("chat-delete:", []string{live.Chat}, nil),
		r.idsJSON("chat-delete:", []string{other, live.Chat}, nil),
		r.deleteAll(),
	} {
		if _, errName := r.call(req); errName != "ChatBusy" {
			t.Fatalf("%s: got %q, want ChatBusy", req, errName)
		}
	}
	if got := r.state(); got.Rev != rev {
		t.Fatalf("rev changed on refused ops: %d -> %d", rev, got.Rev)
	}
	_, openList := r.mustList("", false, "")
	if openList.Total != 4 || openList.Archived != 1 || len(openList.Rows) != 3 {
		t.Fatalf("chats changed: %+v", openList)
	}
	for _, row := range openList.Rows {
		if row.ID == other && row.Pinned {
			t.Fatalf("other chat changed unexpectedly: %+v", row)
		}
	}
	// Viewing a new conversation keeps live marked and still refuses archive/delete.
	r.must("chat-new")
	_, list := r.mustList("", false, "")
	foundLive := false
	for _, row := range list.Rows {
		if row.ID == live.Chat {
			foundLive = true
			if row.State != "live" {
				t.Fatalf("live row state = %q", row.State)
			}
		}
	}
	if !foundLive {
		t.Fatal("live chat missing from list")
	}
	if _, errName := r.call(r.idsJSON("chat-archive:", []string{live.Chat}, map[string]any{"On": true})); errName != "ChatBusy" {
		t.Fatalf("archive live while viewing another: %q", errName)
	}
	if _, errName := r.call(r.idsJSON("chat-delete:", []string{live.Chat}, nil)); errName != "ChatBusy" {
		t.Fatalf("delete live while viewing another: %q", errName)
	}
	// Live chat can still be renamed and pinned.
	ren, _ := json.Marshal(map[string]any{"ID": live.Chat, "Title": "Tên mới"})
	if got := r.must("chat-rename:" + string(ren)); got.Rev != rev+1 {
		t.Fatalf("rename live: %+v", got)
	}
	pin, _ := json.Marshal(map[string]any{"ID": live.Chat, "On": true})
	if got := r.must("chat-pin:" + string(pin)); got.Rev != rev+2 {
		t.Fatalf("pin live: %+v", got)
	}
	close(chunks)
	r.idle()
	// A pending opening turn also refuses archive, delete and delete-all.
	x := newHistHarness(t, 0, nil)
	pendingChat := x.old(x.tr.worker, "sess-pend", "chờ", "đáp")
	x.must("chat-open:" + pendingChat)
	x.turn("mở lại")
	x.expect("open", "sess-pend")
	for _, req := range []string{
		x.idsJSON("chat-archive:", []string{pendingChat}, map[string]any{"On": true}),
		x.idsJSON("chat-delete:", []string{pendingChat}, nil),
		x.deleteAll(),
	} {
		if _, errName := x.call(req); errName != "ChatBusy" {
			t.Fatalf("pending %s: got %q, want ChatBusy", req, errName)
		}
	}
	x.must("cancel")
	x.event("opened", "sess-pend")
	x.until("cancelled", func(c chatReply) bool { return c.Turn.State == "refused" })
	// After finishing, archive and delete-all work.
	r.must(r.idsJSON("chat-archive:", []string{live.Chat}, map[string]any{"On": true}))
	r.must(r.deleteAll())
	_, afterDel := r.mustList("", true, "")
	if afterDel.Total != 0 || afterDel.Archived != 0 || len(afterDel.Rows) != 0 {
		t.Fatalf("delete-all left chats: %+v", afterDel)
	}
}

func TestDeletingTheOpenChatShowsAnEmptyOne(t *testing.T) {
	x := newHistHarness(t, 0, nil)
	first := x.old(x.tr.worker, "s1", "câu một", "đáp một")
	second := x.old(x.tr.worker, "s2", "câu hai", "đáp hai")

	opened := x.must("chat-open:" + first)
	// Archiving the viewed conversation leaves it open.
	arch := x.must(x.idsJSON("chat-archive:", []string{first}, map[string]any{"On": true}))
	if arch.View != opened.View || arch.Chat != first || arch.Title != "câu một" || arch.Rev != opened.Rev+1 {
		t.Fatalf("archive viewed: %+v", arch)
	}
	if _, blocks, _ := x.read(); len(blocks) != 2 {
		t.Fatalf("blocks after archive: %+v", blocks)
	}
	// Deleting the viewed conversation opens a new empty one with a new View.
	del := x.must(x.idsJSON("chat-delete:", []string{first}, nil))
	if del.View <= opened.View || del.Chat != "" || del.Title != "" || del.Rev != arch.Rev+1 {
		t.Fatalf("delete viewed: %+v", del)
	}
	if _, blocks, delta := x.read(); len(blocks) != 0 || delta != "" {
		t.Fatalf("blocks after delete: %+v %q", blocks, delta)
	}
	// Opening the second and calling delete-all also shows a new empty one.
	opened2 := x.must("chat-open:" + second)
	delAll := x.must(x.deleteAll())
	if delAll.View <= opened2.View || delAll.Chat != "" || delAll.Title != "" || delAll.Rev != opened2.Rev+1 {
		t.Fatalf("delete-all viewed: %+v", delAll)
	}
	if len(x.chats()) != 0 {
		t.Fatalf("remaining: %+v", x.chats())
	}
}

func TestDeleteFreesStagedItemsAndThumbnails(t *testing.T) {
	thumbOf := func(t *testing.T, items []stagedItem) string {
		t.Helper()
		if len(items) == 0 || items[0].Thumb == "" {
			t.Fatalf("missing thumbnail: %+v", items)
		}
		p, ok := parseFileURL(items[0].Thumb)
		if !ok {
			t.Fatalf("bad thumb url: %q", items[0].Thumb)
		}
		return p
	}
	x := newHistHarness(t, 0, nil)
	chatA := x.old(x.tr.worker, "sA", "A", "đáp")
	chatB := x.old(x.tr.worker, "sB", "B", "đáp")
	chatC := x.old(x.tr.worker, "sC", "C", "đáp")

	x.must("chat-open:" + chatA)
	thumbA := thumbOf(t, x.attach(mustWriteFile(t, t.TempDir(), "a.png", testPNG(t, 8, 8))).Items)
	x.must("chat-open:" + chatB)
	thumbB := thumbOf(t, x.attach(mustWriteFile(t, t.TempDir(), "b.png", testPNG(t, 8, 8))).Items)
	x.must("chat-open:" + chatC)
	thumbC := thumbOf(t, x.attach(mustWriteFile(t, t.TempDir(), "c.png", testPNG(t, 8, 8))).Items)
	x.must("chat-open:" + chatA)

	// Delete unviewed B: B's thumb and draft go, A and C stay.
	x.must(x.idsJSON("chat-delete:", []string{chatB}, nil))
	if _, err := os.Stat(thumbB); !os.IsNotExist(err) {
		t.Fatalf("thumbB still exists: %v", err)
	}
	if _, err := os.Stat(thumbA); err != nil {
		t.Fatalf("thumbA removed: %v", err)
	}
	if _, err := os.Stat(thumbC); err != nil {
		t.Fatalf("thumbC removed: %v", err)
	}
	// Delete viewed A: A's thumb and Items go, C stays.
	afterA := x.must(x.idsJSON("chat-delete:", []string{chatA}, nil))
	if len(afterA.Items) != 0 || afterA.Chat != "" {
		t.Fatalf("after deleting A: %+v", afterA)
	}
	if _, err := os.Stat(thumbA); !os.IsNotExist(err) {
		t.Fatalf("thumbA still exists: %v", err)
	}
	if _, err := os.Stat(thumbC); err != nil {
		t.Fatalf("thumbC removed: %v", err)
	}
	// Delete-all frees C's thumb and draft too.
	x.must(x.deleteAll())
	if _, err := os.Stat(thumbC); !os.IsNotExist(err) {
		t.Fatalf("thumbC still exists: %v", err)
	}
	x.tr.mu.Lock()
	defer x.tr.mu.Unlock()
	if len(x.tr.drafts) != 0 || x.tr.stagedBytesLocked() != 0 {
		t.Fatalf("drafts left: %d, bytes: %d", len(x.tr.drafts), x.tr.stagedBytesLocked())
	}
}

func TestHistoryWorksWhenFailedOrAtTheLimit(t *testing.T) {
	t.Run("before sign-in and after sign-out", func(t *testing.T) {
		h := newComposeHarness(t, "login", 0)
		dir := filepath.Join(t.TempDir(), "history")
		h.tr.openHistory(dir, time.Now)
		t.Cleanup(func() { h.tr.closeHistory() })
		u := &chatUI{t: t, tr: h.tr, dir: dir}
		dummy := strings.Repeat("a", 32)
		blockedReqs := []string{
			`history:{}`,
			`chat-rename:{"ID":"` + dummy + `","Title":"x"}`,
			`chat-pin:{"ID":"` + dummy + `","On":true}`,
			`chat-archive:{"IDs":["` + dummy + `"],"On":true}`,
		}
		deletions := []string{u.idsJSON("chat-delete:", []string{dummy}, nil), u.deleteAll()}
		for _, req := range append(deletions, blockedReqs...) {
			if _, errName := u.call(req); errName != "InvalidAction" {
				t.Fatalf("login %s: %q", req, errName)
			}
		}
		h.tr.event(trialEvent{Kind: "ready", Value: "fixture"})
		u.old(h.tr.worker, "s1", "một", "đáp")
		u.must("logout")
		for _, req := range blockedReqs {
			if _, errName := u.call(req); errName != "InvalidAction" {
				t.Fatalf("signed-out %s: %q", req, errName)
			}
		}
	})
	t.Run("failed during login stays readable", func(t *testing.T) {
		h := newComposeHarness(t, "login", 0)
		dir := filepath.Join(t.TempDir(), "history")
		h.tr.openHistory(dir, time.Now)
		t.Cleanup(func() { h.tr.closeHistory() })
		u := &chatUI{t: t, tr: h.tr, dir: dir}
		chat := u.old("prev", "s1", "một", "đáp")
		h.tr.failSession("transport")
		_, list := u.mustList("", false, "")
		if len(list.Rows) != 1 || list.Rows[0].ID != chat {
			t.Fatalf("list: %+v", list)
		}
	})
	t.Run("failed after worker crash", func(t *testing.T) {
		a := newScriptAgent(t)
		r := newChatRig(t, a)
		chat := r.answered("một").Chat
		r.kill()
		r.ended()
		if got := r.state(); got.State != "failed" || got.Access != "ended" {
			t.Fatalf("state: %+v", got)
		}
		_, list := r.mustList("", false, "")
		if len(list.Rows) != 1 || list.Rows[0].ID != chat {
			t.Fatalf("list: %+v", list)
		}
		ren, _ := json.Marshal(map[string]any{"ID": chat, "Title": "đổi"})
		r.must("chat-rename:" + string(ren))
		pin, _ := json.Marshal(map[string]any{"ID": chat, "On": true})
		r.must("chat-pin:" + string(pin))
		r.must(r.idsJSON("chat-archive:", []string{chat}, map[string]any{"On": true}))
		r.must(r.deleteAll())
		_, empty := r.mustList("", true, "")
		if empty.Total != 0 {
			t.Fatalf("left: %+v", empty)
		}
	})
	t.Run("at turn limit", func(t *testing.T) {
		a := newScriptAgent(t)
		r := newChatRigUsed(t, a, trialLimit-1)
		r.turn("câu cuối")
		chat := r.until("limit", func(c chatReply) bool { return c.State == "limit" }).Chat
		r.ended()
		_, list := r.mustList("", false, "")
		if len(list.Rows) != 1 || list.Rows[0].ID != chat {
			t.Fatalf("list: %+v", list)
		}
		r.must(r.idsJSON("chat-delete:", []string{chat}, nil))
		_, empty := r.mustList("", false, "")
		if empty.Total != 0 {
			t.Fatalf("left: %+v", empty)
		}
	})
}

func TestHistoryStartsNoProcess(t *testing.T) {
	a := newScriptAgent(t)
	chunks := gate(a)
	r := newChatRig(t, a)
	chat := r.old(r.tr.worker, a.addSession(), "cũ", "đáp")
	// Unreadable file proves history: reads no file.
	file := chatFile(t, r.dir, chat)
	if err := os.Chmod(file, 0); err != nil {
		t.Fatal(err)
	}
	defer os.Chmod(file, 0o600)

	// An answer is blocked in the worker; list must not wait for it.
	r.turn("đang chạy")
	r.until("streaming", func(c chatReply) bool { return c.State == "streaming" })
	// The write has returned: the agent may not have logged the prompt yet, and
	// the "send" may not be in posted() yet.
	eventuallyVoice(t, func() bool { return a.count("session/prompt", "") == 1 && strings.Contains(r.kinds(0), "send") })
	before, reqs := len(r.posted()), len(a.requests())
	_, list := r.mustList("", false, "")
	if len(list.Rows) != 2 {
		t.Fatalf("rows: %+v", list.Rows)
	}
	if err := os.Chmod(file, 0o600); err != nil {
		t.Fatal(err)
	}
	ren, _ := json.Marshal(map[string]any{"ID": chat, "Title": "mới"})
	r.must("chat-rename:" + string(ren))
	pin, _ := json.Marshal(map[string]any{"ID": chat, "On": true})
	r.must("chat-pin:" + string(pin))
	r.must(r.idsJSON("chat-archive:", []string{chat}, map[string]any{"On": true}))
	r.must(r.idsJSON("chat-delete:", []string{chat}, nil))
	if len(r.posted()) != before || len(a.requests()) != reqs {
		t.Fatalf("history contacted worker: %q %+v", r.kinds(before), a.requests()[reqs:])
	}
	close(chunks)
	r.idle()
}

func TestHistoryInputValidationAndNoLeaks(t *testing.T) {
	var id string
	output := captureVoiceOutput(t, func() {
		x := newHistHarness(t, 0, nil)
		id = x.old(x.tr.worker, "s1", "Bí mật Tiếng Việt", "đáp")
		unknown := strings.Repeat("0", 32)
		many := make([]string, 1001)
		for i := range many {
			many[i] = unknown
		}
		bad := []string{
			"history:null",
			"history:[]",
			`history:{"Extra":1}`,
			`history:{}{}`,
			`history:{"Cursor":"bad"}`,
			`chat-rename:{"ID":"` + id + `","Title":"   \u202e\n\t  "}`,
			`chat-rename:{"ID":"` + id + `","Title":"` + strings.Repeat("a", 81) + `"}`,
			`chat-rename:{"ID":"bad","Title":"ok"}`,
			`chat-rename:{"ID":"` + id + `","Title":"ok","Extra":1}`,
			`chat-rename:{"ID":"` + unknown + `","Title":"ok"}`,
			`chat-pin:{"ID":"` + id + `"}`,
			`chat-pin:{"ID":"bad","On":true}`,
			`chat-pin:{"ID":"` + unknown + `","On":true}`,
			`chat-archive:{"IDs":["` + id + `"]}`,
			`chat-archive:{"IDs":[],"On":true}`,
			`chat-archive:{"IDs":["bad"],"On":true}`,
			x.idsJSON("chat-archive:", many, map[string]any{"On": true}),
			`chat-delete:{"IDs":[]}`,
			`chat-delete:{"IDs":["bad"]}`,
			x.idsJSON("chat-delete:", many, nil),
			"chat-delete-all:extra",
		}
		for _, req := range bad {
			if _, errName := x.call(req); errName != "InvalidAction" {
				t.Errorf("%.40s: got %q, want InvalidAction", req, errName)
			}
		}
		// Rename cleans the title and updates the viewed title.
		opened := x.must("chat-open:" + id)
		cleanReq, _ := json.Marshal(map[string]any{"ID": id, "Title": "  Bí mật \u202eTiếng Việt\t "})
		renamed := x.must("chat-rename:" + string(cleanReq))
		if renamed.Title != "Bí mật Tiếng Việt" || renamed.Rev != opened.Rev+1 {
			t.Fatalf("rename clean: %+v", renamed)
		}
		emojiReq, _ := json.Marshal(map[string]any{"ID": id, "Title": strings.Repeat("😀", 80)})
		x.must("chat-rename:" + string(emojiReq))
		restoreReq, _ := json.Marshal(map[string]any{"ID": id, "Title": "Bí mật Tiếng Việt"})
		x.must("chat-rename:" + string(restoreReq))
		// Search ignores case and Vietnamese accents.
		_, found := x.mustList("tieng viet", false, "")
		if len(found.Rows) != 1 || found.Rows[0].ID != id {
			t.Fatalf("search: %+v", found.Rows)
		}
		// Unknown ID in a list is skipped cleanly; all-unknown archive leaves Rev alone.
		beforeRev := x.state().Rev
		noop := x.must(x.idsJSON("chat-archive:", []string{unknown}, map[string]any{"On": true}))
		if noop.Rev != beforeRev {
			t.Fatalf("all-unknown archive bumped rev: %d -> %d", beforeRev, noop.Rev)
		}
		// Read-only chat file yields HistoryError with no body.
		file := chatFile(t, x.dir, id)
		if err := os.Chmod(file, 0o400); err != nil {
			t.Fatal(err)
		}
		if _, derr := x.tr.Dispatch(":1.ui", `chat-pin:{"ID":"`+id+`","On":true}`); derr == nil || derr.Name != "com.macosglass.IslandAI1.Error.HistoryError" || len(derr.Body) != 0 {
			_ = os.Chmod(file, 0o600)
			t.Fatalf("read-only pin: %v", derr)
		}
		if err := os.Chmod(file, 0o600); err != nil {
			t.Fatal(err)
		}
		x.must(x.idsJSON("chat-archive:", []string{unknown, id}, map[string]any{"On": true}))
		x.must(x.idsJSON("chat-delete:", []string{unknown, id}, nil))
		// Errors carry no body.
		for _, req := range bad {
			if _, derr := x.tr.Dispatch(":1.ui", req); derr == nil || len(derr.Body) != 0 {
				t.Errorf("%.40s: error body leaked: %v", req, derr)
			}
		}
		_ = x.replies
	})
	for _, needle := range []string{"Bí mật Tiếng Việt", "tieng viet", id} {
		if strings.Contains(output, needle) {
			t.Fatalf("%q leaked into output:\n%s", needle, output)
		}
	}
}

type hookedStore struct {
	histStore
	onRead       func(chat string) (history.Meta, []history.Message, error)
	onMeta       func(chat string) (history.Meta, error)
	onRate       func(chat string, msg int, value string) error
	onSetArchive func(chats []string, on bool) error
	onDelete     func(chats []string) error
	onDeleteAll  func() error
}

func (s *hookedStore) Read(chat string) (history.Meta, []history.Message, error) {
	if s.onRead != nil {
		return s.onRead(chat)
	}
	return s.histStore.Read(chat)
}

func (s *hookedStore) Meta(chat string) (history.Meta, error) {
	if s.onMeta != nil {
		return s.onMeta(chat)
	}
	return s.histStore.Meta(chat)
}

func (s *hookedStore) Rate(chat string, msg int, value string) error {
	if s.onRate != nil {
		return s.onRate(chat, msg, value)
	}
	return s.histStore.Rate(chat, msg, value)
}

func (s *hookedStore) SetArchived(chats []string, on bool) error {
	if s.onSetArchive != nil {
		return s.onSetArchive(chats, on)
	}
	return s.histStore.SetArchived(chats, on)
}

func (s *hookedStore) Delete(chats []string) error {
	if s.onDelete != nil {
		return s.onDelete(chats)
	}
	return s.histStore.Delete(chats)
}

func (s *hookedStore) DeleteAll() error {
	if s.onDeleteAll != nil {
		return s.onDeleteAll()
	}
	return s.histStore.DeleteAll()
}

func thumbPathOf(t *testing.T, item stagedItem) string {
	t.Helper()
	p, ok := parseFileURL(item.Thumb)
	if !ok {
		t.Fatalf("bad thumb url: %q", item.Thumb)
	}
	return p
}

func TestDeletingViewedChatRestoresNewChatDraft(t *testing.T) {
	for _, deleteAll := range []bool{false, true} {
		name := "delete"
		if deleteAll {
			name = "delete-all"
		}
		t.Run(name, func(t *testing.T) {
			x := newHistHarness(t, 0, nil)
			chatA := x.old(x.tr.worker, "sA", "A", "đáp")
			n1 := mustWriteFile(t, t.TempDir(), "n1.png", testPNG(t, 8, 8))
			n2 := mustWriteFile(t, t.TempDir(), "n2.png", testPNG(t, 8, 8))
			attached := x.attach(n1, n2)
			thumb1 := thumbPathOf(t, attached.Items[0])
			thumb2 := thumbPathOf(t, attached.Items[1])
			x.must("chat-open:" + chatA)
			thumbA := thumbPathOf(t, x.attach(mustWriteFile(t, t.TempDir(), "a.png", testPNG(t, 8, 8))).Items[0])

			var del chatReply
			if deleteAll {
				del = x.must(x.deleteAll())
			} else {
				del = x.must(x.idsJSON("chat-delete:", []string{chatA}, nil))
			}
			if del.Chat != "" || len(del.Items) != 2 {
				t.Fatalf("after %s: chat=%q items=%d, want empty chat with 2 new-chat draft items", name, del.Chat, len(del.Items))
			}
			x.tr.mu.Lock()
			_, hasEmpty := x.tr.drafts[""]
			draftCount := len(x.tr.drafts)
			x.tr.mu.Unlock()
			if hasEmpty || draftCount != 0 {
				t.Fatalf("t.drafts invariant broken: hasEmpty=%v count=%d", hasEmpty, draftCount)
			}
			if _, err := os.Stat(thumbA); !os.IsNotExist(err) {
				t.Fatalf("thumbA still exists: %v", err)
			}
			for _, p := range []string{thumb1, thumb2} {
				if _, err := os.Stat(p); err != nil {
					t.Fatalf("new-chat thumb %s missing: %v", p, err)
				}
			}
			// Adding 4 more files must keep total at maxTurnItems (5) and reject the 4th.
			more := make([]string, 4)
			for i := range more {
				more[i] = mustWriteFile(t, t.TempDir(), fmt.Sprintf("m%d.txt", i), []byte("hello"))
			}
			urls := make([]string, len(more))
			for i, f := range more {
				urls[i] = fileURL(f)
			}
			b, _ := json.Marshal(urls)
			raw, derr := x.tr.Dispatch(":1.ui", "attach:"+string(b))
			if derr != nil {
				t.Fatalf("attach: %v", derr)
			}
			var ar attachReply
			if err := json.Unmarshal([]byte(raw), &ar); err != nil {
				t.Fatal(err)
			}
			if len(ar.Items) != 5 || len(ar.Rejected) != 1 || ar.Rejected[0].Reason != "count" {
				t.Fatalf("attach after delete: items=%d rejected=%+v", len(ar.Items), ar.Rejected)
			}
		})
	}
}

func TestPartialDeleteCleansBrokerAndRaisesRev(t *testing.T) {
	t.Run("partial delete", func(t *testing.T) {
		x := newHistHarness(t, 0, nil)
		chatA := x.old(x.tr.worker, "sA", "A", "đáp")
		chatB := x.old(x.tr.worker, "sB", "B", "đáp")
		x.must("chat-open:" + chatA)
		thumbA := thumbPathOf(t, x.attach(mustWriteFile(t, t.TempDir(), "a.png", testPNG(t, 8, 8))).Items[0])
		x.must("chat-open:" + chatB)
		thumbB := thumbPathOf(t, x.attach(mustWriteFile(t, t.TempDir(), "b.png", testPNG(t, 8, 8))).Items[0])
		x.must("chat-open:" + chatA)
		beforeRev := x.state().Rev
		profileDir := filepath.Dir(filepath.Dir(chatFile(t, x.dir, chatA)))
		if err := os.Chmod(profileDir, 0o500); err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = os.Chmod(profileDir, 0o700) })

		if _, errName := x.call(x.idsJSON("chat-delete:", []string{chatA, chatB}, nil)); errName != "HistoryError" {
			t.Fatalf("got %q, want HistoryError", errName)
		}
		got := x.state()
		if got.Rev <= beforeRev {
			t.Fatalf("rev did not rise on partial delete error: %d -> %d", beforeRev, got.Rev)
		}
		if got.Chat != "" || got.Title != "" || len(got.Items) != 0 {
			t.Fatalf("viewed deleted chat left open: %+v", got)
		}
		x.tr.mu.Lock()
		draftsLeft := len(x.tr.drafts)
		x.tr.mu.Unlock()
		if draftsLeft != 0 {
			t.Fatalf("drafts left after partial delete: %d", draftsLeft)
		}
		for _, p := range []string{thumbA, thumbB} {
			if _, err := os.Stat(p); !os.IsNotExist(err) {
				t.Fatalf("thumb %s still exists: %v", p, err)
			}
		}
	})
	t.Run("delete-all partial error", func(t *testing.T) {
		x := newHistHarness(t, 0, nil)
		chatA := x.old(x.tr.worker, "sA", "A", "đáp")
		chatB := x.old(x.tr.worker, "sB", "B", "đáp")
		x.must("chat-open:" + chatA)
		thumbA := thumbPathOf(t, x.attach(mustWriteFile(t, t.TempDir(), "a.png", testPNG(t, 8, 8))).Items[0])
		x.must("chat-open:" + chatB)
		thumbB := thumbPathOf(t, x.attach(mustWriteFile(t, t.TempDir(), "b.png", testPNG(t, 8, 8))).Items[0])
		x.must("chat-open:" + chatA)
		beforeRev := x.state().Rev
		profileDir := filepath.Dir(filepath.Dir(chatFile(t, x.dir, chatA)))
		if err := os.Chmod(profileDir, 0o500); err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = os.Chmod(profileDir, 0o700) })

		if _, errName := x.call(x.deleteAll()); errName != "HistoryError" {
			t.Fatalf("got %q, want HistoryError", errName)
		}
		got := x.state()
		if got.Rev <= beforeRev || got.Chat != "" || len(got.Items) != 0 {
			t.Fatalf("after partial delete-all: %+v (beforeRev=%d)", got, beforeRev)
		}
		x.tr.mu.Lock()
		draftsLeft := len(x.tr.drafts)
		x.tr.mu.Unlock()
		if draftsLeft != 0 {
			t.Fatalf("drafts left after partial delete-all: %d", draftsLeft)
		}
		for _, p := range []string{thumbA, thumbB} {
			if _, err := os.Stat(p); !os.IsNotExist(err) {
				t.Fatalf("thumb %s still exists: %v", p, err)
			}
		}
	})
	t.Run("failed delete clears Playing and raises Rev", func(t *testing.T) {
		x := newHistHarness(t, 0, nil)
		chatC := x.old(x.tr.worker, "sC", "C", "đáp")
		x.must("chat-open:" + chatC)
		x.tr.mu.Lock()
		x.tr.view.Playing = "clip1"
		x.tr.mu.Unlock()
		beforeRev := x.state().Rev
		chatsDir := filepath.Dir(chatFile(t, x.dir, chatC))
		if err := os.Chmod(chatsDir, 0o500); err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = os.Chmod(chatsDir, 0o700) })

		if _, errName := x.call(x.idsJSON("chat-delete:", []string{chatC}, nil)); errName != "HistoryError" {
			t.Fatalf("got %q, want HistoryError", errName)
		}
		got := x.state()
		x.tr.mu.Lock()
		playing := x.tr.view.Playing
		x.tr.mu.Unlock()
		if playing != "" {
			t.Fatalf("Playing still set after StopPlay: %q", playing)
		}
		if got.Chat != chatC {
			t.Fatalf("surviving chat was forgotten: %q", got.Chat)
		}
		if got.Rev <= beforeRev {
			t.Fatalf("rev did not rise on failed delete: %d -> %d", beforeRev, got.Rev)
		}
	})
	t.Run("failed rename and pin raise Rev", func(t *testing.T) {
		x := newHistHarness(t, 0, nil)
		chatD := x.old(x.tr.worker, "sD", "D", "đáp")
		file := chatFile(t, x.dir, chatD)
		if err := os.Chmod(file, 0o400); err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = os.Chmod(file, 0o600) })
		beforeRev := x.state().Rev
		ren, _ := json.Marshal(map[string]any{"ID": chatD, "Title": "khác"})
		if _, errName := x.call("chat-rename:" + string(ren)); errName != "HistoryError" {
			t.Fatalf("rename: %q", errName)
		}
		revAfterRen := x.state().Rev
		if revAfterRen <= beforeRev {
			t.Fatalf("rev did not rise on rename error: %d -> %d", beforeRev, revAfterRen)
		}
		pin, _ := json.Marshal(map[string]any{"ID": chatD, "On": true})
		if _, errName := x.call("chat-pin:" + string(pin)); errName != "HistoryError" {
			t.Fatalf("pin: %q", errName)
		}
		if got := x.state().Rev; got <= revAfterRen {
			t.Fatalf("rev did not rise on pin error: %d -> %d", revAfterRen, got)
		}
	})
}

func TestConcurrentSendRefusedDuringArchiveAndDelete(t *testing.T) {
	cases := []struct {
		name      string
		openChat  bool
		req       func(x *histHarness, chat string) string
		hook      func(hs *hookedStore, entered, release chan struct{})
		wantEmpty bool
	}{
		{
			name:     "archive",
			openChat: true,
			req: func(x *histHarness, chat string) string {
				return x.idsJSON("chat-archive:", []string{chat}, map[string]any{"On": true})
			},
			hook: func(hs *hookedStore, entered, release chan struct{}) {
				hs.onSetArchive = func(chats []string, on bool) error {
					close(entered)
					<-release
					return hs.histStore.SetArchived(chats, on)
				}
			},
		},
		{
			name:     "delete",
			openChat: true,
			req:      func(x *histHarness, chat string) string { return x.idsJSON("chat-delete:", []string{chat}, nil) },
			hook: func(hs *hookedStore, entered, release chan struct{}) {
				hs.onDelete = func(chats []string) error {
					close(entered)
					<-release
					return hs.histStore.Delete(chats)
				}
			},
		},
		{
			name:     "delete-all",
			openChat: false,
			req:      func(x *histHarness, chat string) string { return x.deleteAll() },
			hook: func(hs *hookedStore, entered, release chan struct{}) {
				hs.onDeleteAll = func() error {
					close(entered)
					<-release
					return hs.histStore.DeleteAll()
				}
			},
			wantEmpty: true,
		},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			x := newHistHarness(t, 0, nil)
			chatA := x.old(x.tr.worker, "sA", "A", "đáp")
			if tc.openChat {
				x.must("chat-open:" + chatA)
			}
			entered, release := make(chan struct{}), make(chan struct{})
			base := x.tr.hist
			hs := &hookedStore{histStore: base}
			tc.hook(hs, entered, release)
			x.tr.mu.Lock()
			x.tr.hist = hs
			x.tr.mu.Unlock()

			done := make(chan string, 1)
			go func() {
				_, errName := x.call(tc.req(x, chatA))
				done <- errName
			}()
			select {
			case <-entered:
			case <-time.After(2 * time.Second):
				t.Fatal("store call never entered")
			}

			target := chatA
			if tc.wantEmpty {
				target = ""
			}
			turnReq, _ := x.turnRequest("chặn", target, nil)
			for _, sendReq := range []string{turnReq, "send:chặn"} {
				_, errName := x.call(sendReq)
				if errName != "InvalidTurn" {
					close(release)
					<-done
					t.Fatalf("%s during %s: got %q, want InvalidTurn", sendReq, tc.name, errName)
				}
			}
			close(release)
			if errName := <-done; errName != "" {
				t.Fatalf("%s failed: %q", tc.name, errName)
			}
		})
	}
}

func TestDeleteUnviewedDoesNotWaitForVoiceOrHoldHistMu(t *testing.T) {
	t.Run("unviewed delete skips voiceMu", func(t *testing.T) {
		x := newHistHarness(t, 0, nil)
		chatA := x.old(x.tr.worker, "sA", "A", "đáp")
		chatB := x.old(x.tr.worker, "sB", "B", "đáp")
		x.must("chat-open:" + chatA)

		x.tr.voiceMu.Lock()
		done := make(chan string, 1)
		go func() {
			_, derr := x.tr.Dispatch(":1.ui", x.idsJSON("chat-delete:", []string{chatB}, nil))
			if derr != nil {
				done <- strings.TrimPrefix(derr.Name, "com.macosglass.IslandAI1.Error.")
			} else {
				done <- ""
			}
		}()
		select {
		case errName := <-done:
			x.tr.voiceMu.Unlock()
			if errName != "" {
				t.Fatalf("delete unviewed: %q", errName)
			}
		case <-time.After(500 * time.Millisecond):
			x.tr.voiceMu.Unlock()
			<-done
			t.Fatal("unviewed delete blocked on voiceMu")
		}
	})
	t.Run("viewed delete releases histMu while stopping recording", func(t *testing.T) {
		x := newHistHarness(t, 0, nil)
		chatA := x.old(x.tr.worker, "sA", "A", "đáp")
		x.must("chat-open:" + chatA)
		recDone := make(chan struct{})
		x.tr.mu.Lock()
		x.tr.recDone = recDone
		x.tr.view.Recording = &recView{}
		x.tr.mu.Unlock()

		delDone := make(chan string, 1)
		go func() {
			_, derr := x.tr.Dispatch(":1.ui", x.idsJSON("chat-delete:", []string{chatA}, nil))
			if derr != nil {
				delDone <- strings.TrimPrefix(derr.Name, "com.macosglass.IslandAI1.Error.")
			} else {
				delDone <- ""
			}
		}()
		for deadline := time.Now().Add(time.Second); ; time.Sleep(time.Millisecond) {
			x.tr.mu.Lock()
			waiting := x.tr.discardClip
			x.tr.mu.Unlock()
			if waiting {
				break
			}
			if time.Now().After(deadline) {
				close(recDone)
				t.Fatal("delete never requested recording stop")
			}
		}
		listDone := make(chan string, 1)
		go func() {
			_, _, errName := x.listRaw(map[string]any{})
			listDone <- errName
		}()
		select {
		case errName := <-listDone:
			if errName != "" {
				close(recDone)
				t.Fatalf("history: failed: %q", errName)
			}
		case <-time.After(500 * time.Millisecond):
			close(recDone)
			<-delDone
			<-listDone
			t.Fatal("history: blocked on histMu while delete waited for recording stop")
		}
		close(recDone)
		if errName := <-delDone; errName != "" {
			t.Fatalf("delete viewed: %q", errName)
		}
	})
}

func TestRenameReadsTitleFromMemory(t *testing.T) {
	x := newHistHarness(t, 0, nil)
	chatA := x.old(x.tr.worker, "sA", "Cũ", "đáp")
	x.must("chat-open:" + chatA)
	reads := 0
	x.tr.mu.Lock()
	x.tr.hist = &hookedStore{
		histStore: x.tr.hist,
		onRead: func(chat string) (history.Meta, []history.Message, error) {
			reads++
			return history.Meta{}, nil, history.ErrDamaged
		},
	}
	x.tr.mu.Unlock()
	ren, _ := json.Marshal(map[string]any{"ID": chatA, "Title": "Mới"})
	got := x.must("chat-rename:" + string(ren))
	if reads != 0 || got.Title != "Mới" {
		t.Fatalf("rename called Read %d times, title=%q (want 0, %q)", reads, got.Title, "Mới")
	}
}

func stagePNGCount(t *testing.T, dir string) int {
	t.Helper()
	if dir == "" {
		return 0
	}
	entries, err := os.ReadDir(dir)
	if os.IsNotExist(err) {
		return 0
	}
	if err != nil {
		t.Fatal(err)
	}
	n := 0
	for _, e := range entries {
		if strings.HasSuffix(e.Name(), ".png") {
			n++
		}
	}
	return n
}

func TestInFlightComposeDroppedOnChatDelete(t *testing.T) {
	png := testPNG(t, 8, 8)
	t.Run("paste", func(t *testing.T) {
		x := newHistHarness(t, 0, nil)
		chatA := x.old(x.tr.worker, "sA", "A", "đáp")
		x.must("chat-open:" + chatA)
		entered, release := make(chan struct{}), make(chan struct{})
		x.tr.pasteCmd = func(ctx context.Context) ([]byte, error) {
			close(entered)
			<-release
			return png, nil
		}
		done := make(chan struct{})
		go func() {
			defer close(done)
			x.call("paste")
		}()
		<-entered
		x.must("chat-new")
		x.must(x.idsJSON("chat-delete:", []string{chatA}, nil))
		close(release)
		<-done
		x.tr.mu.Lock()
		_, exists := x.tr.drafts[chatA]
		stageDir := x.tr.stageDir
		x.tr.mu.Unlock()
		if exists {
			t.Fatal("pasted item committed back into deleted chat draft")
		}
		if n := stagePNGCount(t, stageDir); n != 0 {
			t.Fatalf("leftover thumbnails: %d", n)
		}
	})
	t.Run("attach", func(t *testing.T) {
		x := newHistHarness(t, 0, nil)
		chatA := x.old(x.tr.worker, "sA", "A", "đáp")
		x.must("chat-open:" + chatA)
		f := mustWriteFile(t, t.TempDir(), "late.png", png)
		body, _ := json.Marshal([]string{fileURL(f)})
		imageDecodeMu.Lock()
		done := make(chan struct{})
		go func() {
			defer close(done)
			x.call("attach:" + string(body))
		}()
		time.Sleep(50 * time.Millisecond)
		x.must("chat-new")
		x.must(x.idsJSON("chat-delete:", []string{chatA}, nil))
		imageDecodeMu.Unlock()
		<-done
		x.tr.mu.Lock()
		_, exists := x.tr.drafts[chatA]
		stageDir := x.tr.stageDir
		x.tr.mu.Unlock()
		if exists {
			t.Fatal("attached item committed back into deleted chat draft")
		}
		if n := stagePNGCount(t, stageDir); n != 0 {
			t.Fatalf("leftover thumbnails: %d", n)
		}
	})
	t.Run("mention", func(t *testing.T) {
		x := newHistHarness(t, 0, nil)
		chatA := x.old(x.tr.worker, "sA", "A", "đáp")
		dir := t.TempDir()
		mustWriteFile(t, dir, "m.png", png)
		x.must("chat-open:" + chatA)
		raw, derr := x.tr.Dispatch(":1.ui", "folder-add:"+fileURL(dir))
		if derr != nil {
			t.Fatal(derr)
		}
		var fr folderReply
		if err := json.Unmarshal([]byte(raw), &fr); err != nil {
			t.Fatal(err)
		}
		req, _ := json.Marshal(map[string]string{"Folder": fr.Folders[0].ID, "Rel": "m.png"})
		imageDecodeMu.Lock()
		done := make(chan struct{})
		go func() {
			defer close(done)
			x.call("mention:" + string(req))
		}()
		time.Sleep(50 * time.Millisecond)
		x.must("chat-new")
		x.must(x.idsJSON("chat-delete:", []string{chatA}, nil))
		imageDecodeMu.Unlock()
		<-done
		x.tr.mu.Lock()
		_, exists := x.tr.drafts[chatA]
		stageDir := x.tr.stageDir
		x.tr.mu.Unlock()
		if exists {
			t.Fatal("mentioned item committed back into deleted chat draft")
		}
		if n := stagePNGCount(t, stageDir); n != 0 {
			t.Fatalf("leftover thumbnails: %d", n)
		}
	})
	t.Run("delete-all drops in-flight paste for stored chat", func(t *testing.T) {
		x := newHistHarness(t, 0, nil)
		chatA := x.old(x.tr.worker, "sA", "A", "đáp")
		x.must("chat-open:" + chatA)
		entered, release := make(chan struct{}), make(chan struct{})
		x.tr.pasteCmd = func(ctx context.Context) ([]byte, error) {
			close(entered)
			<-release
			return png, nil
		}
		done := make(chan struct{})
		go func() {
			defer close(done)
			x.call("paste")
		}()
		<-entered
		x.must("chat-new")
		x.must(x.deleteAll())
		close(release)
		<-done
		x.tr.mu.Lock()
		_, exists := x.tr.drafts[chatA]
		stageDir := x.tr.stageDir
		x.tr.mu.Unlock()
		if exists {
			t.Fatal("pasted item committed back after delete-all")
		}
		if n := stagePNGCount(t, stageDir); n != 0 {
			t.Fatalf("leftover thumbnails: %d", n)
		}
	})
}

func TestDeleteAllWindowDropsInFlightPaste(t *testing.T) {
	png := testPNG(t, 8, 8)
	x := newHistHarness(t, 0, nil)
	chatA := x.old(x.tr.worker, "sA", "A", "đáp")
	chatB := x.old(x.tr.worker, "sB", "B", "đáp")
	x.must("chat-open:" + chatA)
	enteredPaste, releasePaste := make(chan struct{}), make(chan struct{})
	x.tr.pasteCmd = func(ctx context.Context) ([]byte, error) {
		close(enteredPaste)
		<-releasePaste
		return png, nil
	}
	pasteDone := make(chan struct{})
	go func() {
		defer close(pasteDone)
		x.tr.Dispatch(":1.ui", "paste")
	}()
	<-enteredPaste
	// Switch to chatB so chatA has no draft at lock 1 while reconcileStore checks chatB.
	x.must("chat-open:" + chatB)

	base := x.tr.hist
	var once sync.Once
	t.Cleanup(func() {
		once.Do(func() { close(releasePaste) })
		<-pasteDone
	})
	x.tr.mu.Lock()
	x.tr.hist = &hookedStore{
		histStore: base,
		onMeta: func(chat string) (history.Meta, error) {
			if chat == chatB {
				// Release paste strictly between lock 1 and lock 2 of reconcileStore.
				once.Do(func() {
					close(releasePaste)
					<-pasteDone
				})
			}
			return base.Meta(chat)
		},
	}
	x.tr.mu.Unlock()

	x.must(x.deleteAll())
	x.tr.mu.Lock()
	_, exists := x.tr.drafts[chatA]
	stageDir := x.tr.stageDir
	readsLeft := len(x.tr.reads)
	x.tr.mu.Unlock()
	if exists {
		t.Fatal("pasted item committed into deleted chat draft during delete-all window")
	}
	if n := stagePNGCount(t, stageDir); n != 0 {
		t.Fatalf("leftover thumbnails: %d", n)
	}
	if readsLeft != 0 {
		t.Fatalf("reads left: %d", readsLeft)
	}
}

func testWAV() []byte {
	const pcmLen = 1600
	wav := make([]byte, voice.WAVHeaderBytes+pcmLen)
	copy(wav[0:4], "RIFF")
	binary.LittleEndian.PutUint32(wav[4:8], uint32(36+pcmLen))
	copy(wav[8:12], "WAVE")
	copy(wav[12:16], "fmt ")
	binary.LittleEndian.PutUint32(wav[16:20], 16)
	binary.LittleEndian.PutUint16(wav[20:22], 1)
	binary.LittleEndian.PutUint16(wav[22:24], 1)
	binary.LittleEndian.PutUint32(wav[24:28], voice.SampleRate)
	binary.LittleEndian.PutUint32(wav[28:32], voice.BytesPerSecond)
	binary.LittleEndian.PutUint16(wav[32:34], 2)
	binary.LittleEndian.PutUint16(wav[34:36], 16)
	copy(wav[36:40], "data")
	binary.LittleEndian.PutUint32(wav[40:44], uint32(pcmLen))
	return wav
}

func TestDeleteDoesNotStopOtherChatRecordingOrPlayback(t *testing.T) {
	wav := testWAV()
	setup := func(t *testing.T) (*histHarness, string, string) {
		t.Helper()
		x := newHistHarness(t, 0, nil)
		chatA := x.old(x.tr.worker, "sA", "A", "đáp")
		chatB := x.old(x.tr.worker, "sB", "B", "đáp")
		x.tr.mu.Lock()
		x.tr.lockSubscribed = true
		x.tr.hasAudioCap = true
		x.tr.view.CanRecord = true
		x.tr.microphoneCmd = func(context.Context, []string) string { return "mic" }
		x.tr.recorder = voice.New(fakeVoice(t, halfSecond+voiceHold), fakeVoice(t, "cat >/dev/null"+voiceHold))
		x.tr.mu.Unlock()
		t.Cleanup(func() { x.tr.cancelVoice() })
		x.must("chat-open:" + chatA)
		return x, chatA, chatB
	}
	t.Run("recording kept when switched before voiceMu", func(t *testing.T) {
		x, chatA, chatB := setup(t)
		x.tr.turnStep = func(at string) {
			if at != "delete-voice-wait" {
				return
			}
			defer x.tr.voiceMu.Unlock()
			x.tr.mu.Lock()
			x.tr.switchLocked(chatB)
			x.tr.mu.Unlock()
			if _, derr := x.tr.startRecording(); derr != nil {
				t.Errorf("startRecording on chatB: %v", derr)
				return
			}
			eventuallyVoice(t, func() bool { return x.tr.recorder.Status().Active })
		}
		x.tr.voiceMu.Lock()
		_, errName := x.call(x.idsJSON("chat-delete:", []string{chatA}, nil))
		if errName != "" {
			t.Fatalf("delete chatA: %q", errName)
		}
		x.tr.mu.Lock()
		discard, rec := x.tr.discardClip, x.tr.view.Recording
		x.tr.mu.Unlock()
		if discard || rec == nil || !x.tr.recorder.Status().Active {
			t.Fatalf("chatB recording was stopped: discard=%v rec=%v active=%v", discard, rec != nil, x.tr.recorder.Status().Active)
		}
	})
	t.Run("playback kept when switched before voiceMu", func(t *testing.T) {
		x, chatA, chatB := setup(t)
		x.tr.turnStep = func(at string) {
			if at != "delete-voice-wait" {
				return
			}
			defer x.tr.voiceMu.Unlock()
			x.tr.mu.Lock()
			x.tr.switchLocked(chatB)
			x.tr.view.Playing = "clipB"
			x.tr.mu.Unlock()
			if err := x.tr.recorder.Play(wav); err != nil {
				t.Errorf("Play on chatB: %v", err)
				return
			}
			eventuallyVoice(t, func() bool { return x.tr.recorder.Playing() })
		}
		x.tr.voiceMu.Lock()
		_, errName := x.call(x.idsJSON("chat-delete:", []string{chatA}, nil))
		if errName != "" {
			t.Fatalf("delete chatA: %q", errName)
		}
		x.tr.mu.Lock()
		playing := x.tr.view.Playing
		x.tr.mu.Unlock()
		if playing != "clipB" || !x.tr.recorder.Playing() {
			t.Fatalf("chatB playback was stopped: view.Playing=%q active=%v", playing, x.tr.recorder.Playing())
		}
	})
	t.Run("playback kept when switched before playback stop", func(t *testing.T) {
		x, chatA, chatB := setup(t)
		if _, errName := x.call("rec-start"); errName != "" {
			t.Fatalf("rec-start on chatA: %q", errName)
		}
		eventuallyVoice(t, func() bool { return x.tr.recorder.Status().Active })
		x.tr.turnStep = func(at string) {
			if at != "delete-play-check" {
				return
			}
			x.tr.mu.Lock()
			x.tr.switchLocked(chatB)
			x.tr.view.Playing = "clipB"
			x.tr.mu.Unlock()
			if err := x.tr.recorder.Play(wav); err != nil {
				t.Errorf("Play on chatB: %v", err)
				return
			}
			eventuallyVoice(t, func() bool { return x.tr.recorder.Playing() })
		}
		_, errName := x.call(x.idsJSON("chat-delete:", []string{chatA}, nil))
		if errName != "" {
			t.Fatalf("delete chatA: %q", errName)
		}
		x.tr.mu.Lock()
		playing := x.tr.view.Playing
		x.tr.mu.Unlock()
		if playing != "clipB" || !x.tr.recorder.Playing() {
			t.Fatalf("chatB playback was stopped: view.Playing=%q active=%v", playing, x.tr.recorder.Playing())
		}
	})
}

func TestMutatingChatRefusesNewRead(t *testing.T) {
	png := testPNG(t, 8, 8)
	cases := []struct {
		name      string
		openChat  bool
		req       func(x *histHarness, chat string) string
		hook      func(hs *hookedStore, entered, release chan struct{})
		wantEmpty bool
	}{
		{
			name:     "archive",
			openChat: true,
			req: func(x *histHarness, chat string) string {
				return x.idsJSON("chat-archive:", []string{chat}, map[string]any{"On": true})
			},
			hook: func(hs *hookedStore, entered, release chan struct{}) {
				hs.onSetArchive = func(chats []string, on bool) error {
					close(entered)
					<-release
					return hs.histStore.SetArchived(chats, on)
				}
			},
		},
		{
			name:     "delete",
			openChat: true,
			req:      func(x *histHarness, chat string) string { return x.idsJSON("chat-delete:", []string{chat}, nil) },
			hook: func(hs *hookedStore, entered, release chan struct{}) {
				hs.onDelete = func(chats []string) error {
					close(entered)
					<-release
					return hs.histStore.Delete(chats)
				}
			},
		},
		{
			name:     "delete-all",
			openChat: false,
			req:      func(x *histHarness, chat string) string { return x.deleteAll() },
			hook: func(hs *hookedStore, entered, release chan struct{}) {
				hs.onDeleteAll = func() error {
					close(entered)
					<-release
					return hs.histStore.DeleteAll()
				}
			},
			wantEmpty: true,
		},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			x := newHistHarness(t, 0, nil)
			chatA := x.old(x.tr.worker, "sA", "A", "đáp")
			dir := t.TempDir()
			f := mustWriteFile(t, dir, "a.png", png)
			attachBody, _ := json.Marshal([]string{fileURL(f)})
			x.tr.mu.Lock()
			x.tr.lockSubscribed = true
			x.tr.hasAudioCap = true
			x.tr.view.CanRecord = true
			x.tr.microphoneCmd = func(context.Context, []string) string { return "mic" }
			x.tr.recorder = voice.New(fakeVoice(t, halfSecond+voiceHold), fakeVoice(t, voiceHold))
			x.tr.pasteCmd = func(ctx context.Context) ([]byte, error) { return png, nil }
			x.tr.mu.Unlock()
			t.Cleanup(func() { x.tr.cancelVoice() })
			if tc.openChat {
				x.must("chat-open:" + chatA)
			}
			raw, derr := x.tr.Dispatch(":1.ui", "folder-add:"+fileURL(dir))
			if derr != nil {
				t.Fatal(derr)
			}
			var fr folderReply
			if err := json.Unmarshal([]byte(raw), &fr); err != nil {
				t.Fatal(err)
			}
			mentionBody, _ := json.Marshal(map[string]string{"Folder": fr.Folders[0].ID, "Rel": "a.png"})

			entered, release := make(chan struct{}), make(chan struct{})
			base := x.tr.hist
			hs := &hookedStore{histStore: base}
			tc.hook(hs, entered, release)
			x.tr.mu.Lock()
			x.tr.hist = hs
			x.tr.mu.Unlock()

			done := make(chan string, 1)
			go func() {
				_, errName := x.call(tc.req(x, chatA))
				done <- errName
			}()
			select {
			case <-entered:
			case <-time.After(2 * time.Second):
				t.Fatal("store call never entered")
			}

			reads := []string{"attach:" + string(attachBody), "mention:" + string(mentionBody), "paste"}
			if tc.name != "delete" {
				// Deleting the viewed chat holds voiceMu, so rec-start waits there rather than checking isMutatingLocked.
				reads = append(reads, "rec-start")
			}
			for _, req := range reads {
				_, errName := x.call(req)
				if errName != "InvalidAction" {
					t.Errorf("%s during %s: got %q, want InvalidAction", req, tc.name, errName)
				}
			}
			close(release)
			if errName := <-done; errName != "" {
				t.Fatalf("%s failed: %q", tc.name, errName)
			}
		})
	}
}

func TestFailedDeleteDropsInFlightReadAndKeepsDraft(t *testing.T) {
	png := testPNG(t, 8, 8)
	t.Run("delete", func(t *testing.T) {
		x := newHistHarness(t, 0, nil)
		chatA := x.old(x.tr.worker, "sA", "A", "đáp")
		x.must("chat-open:" + chatA)
		savedThumb := thumbPathOf(t, x.attach(mustWriteFile(t, t.TempDir(), "saved.png", png)).Items[0])
		enteredPaste, releasePaste := make(chan struct{}), make(chan struct{})
		x.tr.pasteCmd = func(ctx context.Context) ([]byte, error) {
			close(enteredPaste)
			<-releasePaste
			return png, nil
		}
		pasteDone := make(chan struct{})
		go func() {
			defer close(pasteDone)
			x.tr.Dispatch(":1.ui", "paste")
		}()
		<-enteredPaste
		x.must("chat-new")

		base := x.tr.hist
		x.tr.mu.Lock()
		x.tr.hist = &hookedStore{
			histStore: base,
			onDelete: func(chats []string) error {
				close(releasePaste)
				<-pasteDone
				return errors.New("disk fault")
			},
		}
		x.tr.mu.Unlock()

		_, errName := x.call(x.idsJSON("chat-delete:", []string{chatA}, nil))
		if errName != "HistoryError" {
			t.Fatalf("got %q, want HistoryError", errName)
		}
		x.tr.mu.Lock()
		gotDraft := len(x.tr.drafts[chatA])
		stageDir := x.tr.stageDir
		x.tr.mu.Unlock()
		if gotDraft != 1 {
			t.Fatalf("draft count = %d, want 1 (in-flight read lost, saved draft kept)", gotDraft)
		}
		if _, err := os.Stat(savedThumb); err != nil {
			t.Fatalf("saved thumb missing: %v", err)
		}
		if n := stagePNGCount(t, stageDir); n != 1 {
			t.Fatalf("stage png count = %d, want 1", n)
		}
	})
	t.Run("delete-all keeps new-chat read and stored draft", func(t *testing.T) {
		x := newHistHarness(t, 0, nil)
		chatA := x.old(x.tr.worker, "sA", "A", "đáp")
		x.must("chat-open:" + chatA)
		savedThumb := thumbPathOf(t, x.attach(mustWriteFile(t, t.TempDir(), "saved.png", png)).Items[0])
		enteredA, releaseA := make(chan struct{}), make(chan struct{})
		x.tr.pasteCmd = func(ctx context.Context) ([]byte, error) {
			close(enteredA)
			<-releaseA
			return png, nil
		}
		doneA := make(chan struct{})
		go func() {
			defer close(doneA)
			x.tr.Dispatch(":1.ui", "paste")
		}()
		<-enteredA
		x.must("chat-new")

		enteredNew, releaseNew := make(chan struct{}), make(chan struct{})
		x.tr.mu.Lock()
		x.tr.pasteCmd = func(ctx context.Context) ([]byte, error) {
			close(enteredNew)
			<-releaseNew
			return png, nil
		}
		x.tr.mu.Unlock()
		doneNew := make(chan struct{})
		go func() {
			defer close(doneNew)
			x.tr.Dispatch(":1.ui", "paste")
		}()
		<-enteredNew

		base := x.tr.hist
		x.tr.mu.Lock()
		x.tr.hist = &hookedStore{
			histStore: base,
			onDeleteAll: func() error {
				close(releaseA)
				<-doneA
				close(releaseNew)
				<-doneNew
				return errors.New("disk fault")
			},
		}
		x.tr.mu.Unlock()

		_, errName := x.call(x.deleteAll())
		if errName != "HistoryError" {
			t.Fatalf("got %q, want HistoryError", errName)
		}
		x.tr.mu.Lock()
		gotDraftA := len(x.tr.drafts[chatA])
		gotNew := len(x.tr.staged)
		stageDir := x.tr.stageDir
		x.tr.mu.Unlock()
		if gotDraftA != 1 || gotNew != 1 {
			t.Fatalf("draftA=%d new=%d, want 1 and 1", gotDraftA, gotNew)
		}
		if _, err := os.Stat(savedThumb); err != nil {
			t.Fatalf("saved thumb missing: %v", err)
		}
		if n := stagePNGCount(t, stageDir); n != 2 {
			t.Fatalf("stage png count = %d, want 2", n)
		}
		x.tr.mu.Lock()
		readsLeft := len(x.tr.reads)
		x.tr.mu.Unlock()
		if readsLeft != 0 {
			t.Fatalf("reads left: %d", readsLeft)
		}
	})
}

func TestInFlightClipDroppedWhenReadTokenRemoved(t *testing.T) {
	x := newHistHarness(t, 0, nil)
	chatA := x.old(x.tr.worker, "sA", "A", "đáp")
	x.tr.mu.Lock()
	x.tr.lockSubscribed = true
	x.tr.hasAudioCap = true
	x.tr.view.CanRecord = true
	x.tr.microphoneCmd = func(context.Context, []string) string { return "mic" }
	x.tr.recorder = voice.New(fakeVoice(t, halfSecond+voiceHold), fakeVoice(t, voiceHold))
	x.tr.mu.Unlock()
	t.Cleanup(func() { x.tr.cancelVoice() })
	x.must("chat-open:" + chatA)

	if _, errName := x.call("rec-start"); errName != "" {
		t.Fatalf("rec-start: %q", errName)
	}
	eventuallyVoice(t, func() bool { return x.tr.recorder.Status().Seconds >= .5 })
	x.tr.mu.Lock()
	readsDuring := len(x.tr.reads)
	var tokChat string
	for _, c := range x.tr.reads {
		tokChat = c
	}
	x.tr.dropReadsLocked([]string{chatA}, false)
	x.tr.mu.Unlock()
	if readsDuring != 1 || tokChat != chatA {
		t.Fatalf("reads during clip = %d chat=%q, want 1 %q", readsDuring, tokChat, chatA)
	}
	if _, errName := x.call("rec-stop"); errName != "" {
		t.Fatalf("rec-stop: %q", errName)
	}
	x.tr.mu.Lock()
	items, rec, readsAfter := len(x.tr.staged), x.tr.view.Recording, len(x.tr.reads)
	x.tr.mu.Unlock()
	if items != 0 || rec != nil || readsAfter != 0 {
		t.Fatalf("after dropped clip: items=%d rec=%v reads=%d", items, rec, readsAfter)
	}
}

type answerResp struct {
	Text   string
	Offset int
	More   bool
}

func rateReq(chat string, msg int, val string) string {
	body, _ := json.Marshal(map[string]any{"Chat": chat, "Message": msg, "Value": val})
	return "rate:" + string(body)
}

func msgRating(t *testing.T, msgs []history.Message, id int) string {
	t.Helper()
	for _, m := range msgs {
		if m.ID == id {
			return m.Rating
		}
	}
	t.Fatalf("message %d not found in %+v", id, msgs)
	return ""
}

func (u *chatUI) callAnswerErr(chat string, msg, offset int) (answerResp, string, error) {
	body, _ := json.Marshal(map[string]any{"Chat": chat, "Message": msg, "Offset": offset})
	raw, derr, err := u.dispatchTimed("answer:" + string(body))
	var resp answerResp
	if err != nil {
		return resp, "", err
	}
	if derr != nil {
		return resp, strings.TrimPrefix(derr.Name, "com.macosglass.IslandAI1.Error."), nil
	}
	if err := json.Unmarshal([]byte(raw), &resp); err != nil {
		return resp, "", fmt.Errorf("answer: %v", err)
	}
	return resp, "", nil
}

func (u *chatUI) callAnswer(chat string, msg, offset int) (answerResp, string) {
	u.t.Helper()
	resp, errName, err := u.callAnswerErr(chat, msg, offset)
	if err != nil {
		u.t.Fatal(err)
	}
	return resp, errName
}

func (u *chatUI) readAllAnswerErr(chat string, msg int) (string, []answerResp, error) {
	var full strings.Builder
	var parts []answerResp
	offset := 0
	for {
		part, errName, err := u.callAnswerErr(chat, msg, offset)
		if err != nil {
			return "", nil, err
		}
		if errName != "" {
			return "", nil, fmt.Errorf("answer(offset=%d): %s", offset, errName)
		}
		if !utf8.ValidString(part.Text) {
			return "", nil, fmt.Errorf("part %d is not valid UTF-8", len(parts))
		}
		if len(part.Text) > 16<<10 {
			return "", nil, fmt.Errorf("part %d has %d bytes > 16 KiB", len(parts), len(part.Text))
		}
		if part.Offset != offset+len(part.Text) {
			return "", nil, fmt.Errorf("part %d offset=%d, want %d", len(parts), part.Offset, offset+len(part.Text))
		}
		if part.More && len(part.Text) == 0 {
			return "", nil, fmt.Errorf("part %d returned empty text with More=true", len(parts))
		}
		full.WriteString(part.Text)
		parts = append(parts, part)
		if !part.More {
			return full.String(), parts, nil
		}
		offset = part.Offset
	}
}

func (u *chatUI) readAllAnswer(chat string, msg int) (string, []answerResp) {
	u.t.Helper()
	full, parts, err := u.readAllAnswerErr(chat, msg)
	if err != nil {
		u.t.Fatal(err)
	}
	return full, parts
}

func (u *chatUI) oldExact(worker, session, question, answer string) (string, int, int) {
	u.t.Helper()
	chat, q, err := u.tr.hist.BeginTurn("", "gemini-4-hydrogen", "medium", question, nil)
	if err != nil {
		u.t.Fatal(err)
	}
	a, err := u.tr.hist.EndTurn(chat, history.Message{Text: answer, Status: "done"})
	if err != nil {
		u.t.Fatal(err)
	}
	if session != "" {
		if err := u.tr.hist.SetSession(chat, history.Session{Worker: worker, ACP: session}); err != nil {
			u.t.Fatal(err)
		}
	}
	return chat, q, a
}

func TestAnswerReturnsOriginalMarkdown(t *testing.T) {
	const partLimit = 16 << 10
	// Place a 4-byte emoji across byte 16384 so cutting must back up to a rune boundary.
	prefix := "  \n# Tiêu đề tiếng Việt\n\n```go\nfmt.Println(\"<ok>&\\\"\")\n```\n"
	pad := strings.Repeat("á", 100) + "😀"
	var b strings.Builder
	b.WriteString(prefix)
	for b.Len()+len(pad) < partLimit-2 {
		b.WriteString(pad)
	}
	for b.Len() < partLimit-2 {
		b.WriteByte('x')
	}
	b.WriteString("😀") // bytes 16382..16385
	tail := "\nTiếng Việt có dấu: ăâđêôơư ệồử 😀🚀\n```md\n# Giữ nguyên khoảng trắng   \n```\n"
	for b.Len()+len(tail) < 32<<10 {
		b.WriteString(tail)
	}
	for b.Len() < 32<<10 {
		b.WriteByte(' ')
	}
	full32k := b.String()
	if len(full32k) != 32<<10 || !utf8.ValidString(full32k) {
		t.Fatalf("fixture len=%d valid=%v", len(full32k), utf8.ValidString(full32k))
	}

	exact16k := strings.Repeat("a", partLimit)
	over16k := strings.Repeat("a", partLimit) + "z"
	escaped16k := strings.Repeat("\x01", partLimit) // 6 bytes each in JSON
	// 5461 * 3 = 16383 bytes; JSON escapes each U+2028 to 6 bytes and halving lands at byte 8191.
	escapedUTF8 := strings.Repeat("\u2028", 5461)

	cases := []struct {
		name     string
		text     string
		minParts int
		maxParts int
	}{
		{"32 KiB Vietnamese emoji code", full32k, 3, 3},
		{"exact 16 KiB", exact16k, 1, 1},
		{"16 KiB plus 1", over16k, 2, 2},
		{"16 KiB control chars within trialOutput", escaped16k, 2, 8},
		{"16 KiB U+2028 straddling shrink", escapedUTF8, 2, 2},
	}

	x := newHistHarness(t, 0, nil)
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			u := &chatUI{t: t, tr: x.tr, dir: x.dir}
			chat, _, msg := u.oldExact(x.tr.worker, "s1", "hỏi", tc.text)
			got, parts := u.readAllAnswer(chat, msg)
			if got != tc.text {
				t.Fatalf("joined len=%d, want %d (equal=%v)", len(got), len(tc.text), got == tc.text)
			}
			if len(parts) < tc.minParts || len(parts) > tc.maxParts {
				t.Fatalf("got %d parts, want [%d,%d]", len(parts), tc.minParts, tc.maxParts)
			}
			if tc.name == "32 KiB Vietnamese emoji code" && parts[0].Offset != partLimit-2 {
				t.Fatalf("first part offset=%d, want %d (cut before straddling emoji)", parts[0].Offset, partLimit-2)
			}
			// Offset at the exact end returns empty text with More=false.
			end, errName := u.callAnswer(chat, msg, len(tc.text))
			if errName != "" || end.Text != "" || end.Offset != len(tc.text) || end.More {
				t.Fatalf("at end: %+v err=%q", end, errName)
			}
		})
	}
}

func TestRatingIsStoredAndExclusive(t *testing.T) {
	x := newHistHarness(t, 0, nil)
	multi := "Đoạn mở đầu\n\n```go\nreturn 1\n```\n\n" + strings.Repeat("dòng cuối ", 10)
	chat, _, msg := x.oldExact(x.tr.worker, "s1", "hỏi", multi)
	opened := x.must("chat-open:" + chat)
	rev := opened.Rev

	// Keep one copy of poll blocks before rating to verify only the last block changes.
	_, beforeBlocks, _ := x.read()
	var answerIdxs []int
	for i, bl := range beforeBlocks {
		if bl.Role == "assistant" && bl.Message == msg {
			answerIdxs = append(answerIdxs, i)
		}
	}
	if len(answerIdxs) < 2 {
		t.Fatalf("expected multi-block answer, got blocks: %+v", beforeBlocks)
	}
	lastIdx := answerIdxs[len(answerIdxs)-1]

	for _, val := range []string{"up", "down", ""} {
		req, _ := json.Marshal(map[string]any{"Chat": chat, "Message": msg, "Value": val})
		got := x.must("rate:" + string(req))
		if got.Rev != rev || got.Chat != chat || got.View != opened.View || got.Access != opened.Access {
			t.Fatalf("rate(%q) view reply=%+v, want rev=%d chat=%s view=%d", val, got, rev, chat, opened.View)
		}
		polled, blocks, _ := x.read()
		if polled.Rev != rev {
			t.Fatalf("poll rev=%d after rate(%q), want %d", polled.Rev, val, rev)
		}
		for _, idx := range answerIdxs {
			want := ""
			if idx == lastIdx {
				want = val
			}
			if blocks[idx].Rating != want {
				t.Fatalf("rate(%q) block %d rating=%q, want %q", val, idx, blocks[idx].Rating, want)
			}
		}
		_, msgs := x.stored(chat)
		if msgs[1].Rating != val {
			t.Fatalf("stored rating=%q, want %q", msgs[1].Rating, val)
		}
	}

	// Rate again and verify persistence after reopening the store.
	req, _ := json.Marshal(map[string]any{"Chat": chat, "Message": msg, "Value": "down"})
	if got := x.must("rate:" + string(req)); got.Rev != rev {
		t.Fatalf("rate(down) rev=%d, want %d", got.Rev, rev)
	}
	x.tr.closeHistory()
	reopened, err := history.Open(x.dir, time.Now)
	if err != nil {
		t.Fatalf("reopen: %v", err)
	}
	defer reopened.Close()
	_, msgs, err := reopened.Read(chat)
	if err != nil {
		t.Fatalf("reopened read: %v", err)
	}
	if msgs[1].Rating != "down" {
		t.Fatalf("reopened rating=%q, want down", msgs[1].Rating)
	}
}

func TestAnswerAndRateRefusedAndErrors(t *testing.T) {
	t.Run("refused requests and no leaks", func(t *testing.T) {
		var chat string
		output := captureVoiceOutput(t, func() {
			x := newHistHarness(t, 0, nil)
			var q, a int
			chat, q, a = x.oldExact(x.tr.worker, "s1", "Bí mật hỏi", "Bí mật đáp 😀")
			unknown := strings.Repeat("0", 32)
			bad := []string{
				"answer:null",
				"answer:[]",
				`answer:{"Chat":"` + chat + `","Message":` + fmt.Sprint(a) + `,"Offset":0,"Extra":1}`,
				`answer:{"Chat":"` + chat + `","Message":` + fmt.Sprint(a) + `,"Offset":0}{}`,
				"answer:" + string([]byte{'{', '"', 0xff, '"', '}'}),
				`answer:{"Chat":"` + chat + `","Message":` + fmt.Sprint(a) + `,"Offset":0}` + strings.Repeat(" ", 300),
				`answer:{"Chat":"bad","Message":` + fmt.Sprint(a) + `,"Offset":0}`,
				`answer:{"Chat":"` + unknown + `","Message":` + fmt.Sprint(a) + `,"Offset":0}`,
				`answer:{"Chat":"` + chat + `","Offset":0}`,
				`answer:{"Chat":"` + chat + `","Message":0,"Offset":0}`,
				`answer:{"Chat":"` + chat + `","Message":-1,"Offset":0}`,
				`answer:{"Chat":"` + chat + `","Message":` + fmt.Sprint(q) + `,"Offset":0}`,
				`answer:{"Chat":"` + chat + `","Message":99,"Offset":0}`,
				`answer:{"Chat":"` + chat + `","Message":` + fmt.Sprint(a) + `,"Offset":-1}`,
				`answer:{"Chat":"` + chat + `","Message":` + fmt.Sprint(a) + `,"Offset":999}`,
				`answer:{"Chat":"` + chat + `","Message":` + fmt.Sprint(a) + `,"Offset":2}`, // inside "í"
				"rate:null",
				"rate:[]",
				`rate:{"Chat":"` + chat + `","Message":` + fmt.Sprint(a) + `,"Value":"up","Extra":1}`,
				`rate:{"Chat":"` + chat + `","Message":` + fmt.Sprint(a) + `,"Value":"up"}{}`,
				"rate:" + string([]byte{'{', '"', 0xff, '"', '}'}),
				`rate:{"Chat":"` + chat + `","Message":` + fmt.Sprint(a) + `,"Value":"up"}` + strings.Repeat(" ", 300),
				`rate:{"Chat":"bad","Message":` + fmt.Sprint(a) + `,"Value":"up"}`,
				`rate:{"Chat":"` + unknown + `","Message":` + fmt.Sprint(a) + `,"Value":"up"}`,
				`rate:{"Chat":"` + chat + `","Value":"up"}`,
				`rate:{"Chat":"` + chat + `","Message":0,"Value":"up"}`,
				`rate:{"Chat":"` + chat + `","Message":-1,"Value":"up"}`,
				`rate:{"Chat":"` + chat + `","Message":` + fmt.Sprint(q) + `,"Value":"up"}`,
				`rate:{"Chat":"` + chat + `","Message":99,"Value":"up"}`,
				`rate:{"Chat":"` + chat + `","Message":` + fmt.Sprint(a) + `}`,
				`rate:{"Chat":"` + chat + `","Message":` + fmt.Sprint(a) + `,"Value":null}`,
				`rate:{"Chat":"` + chat + `","Message":` + fmt.Sprint(a) + `,"Value":"meh"}`,
			}
			for _, req := range bad {
				_, derr := x.tr.Dispatch(":1.ui", req)
				if derr == nil || derr.Name != "com.macosglass.IslandAI1.Error.InvalidAction" || len(derr.Body) != 0 {
					t.Errorf("%.50s: got %v, want InvalidAction with empty body", req, derr)
				}
			}
			// Valid calls must not log text, title or ID either.
			x.readAllAnswer(chat, a)
			okRate, _ := json.Marshal(map[string]any{"Chat": chat, "Message": a, "Value": "up"})
			x.must("rate:" + string(okRate))
		})
		for _, needle := range []string{"Bí mật hỏi", "Bí mật đáp", chat} {
			if strings.Contains(output, needle) {
				t.Fatalf("%q leaked into output:\n%s", needle, output)
			}
		}
	})

	t.Run("before sign-in and locked after sign-out", func(t *testing.T) {
		h := newComposeHarness(t, "login", 0)
		dir := filepath.Join(t.TempDir(), "history")
		h.tr.openHistory(dir, time.Now)
		t.Cleanup(func() { h.tr.closeHistory() })
		u := &chatUI{t: t, tr: h.tr, dir: dir}
		dummy := strings.Repeat("a", 32)
		reqs := []string{
			`answer:{"Chat":"` + dummy + `","Message":3,"Offset":0}`,
			`rate:{"Chat":"` + dummy + `","Message":3,"Value":"up"}`,
		}
		for _, req := range reqs {
			if _, errName := u.call(req); errName != "InvalidAction" {
				t.Fatalf("login %s: %q", req, errName)
			}
		}
		h.tr.event(trialEvent{Kind: "ready", Value: "fixture"})
		chat, _, msg := u.oldExact(h.tr.worker, "s1", "một", "đáp")
		u.must("logout")
		signedOutReqs := []string{
			`answer:{"Chat":"` + chat + `","Message":` + fmt.Sprint(msg) + `,"Offset":0}`,
			`rate:{"Chat":"` + chat + `","Message":` + fmt.Sprint(msg) + `,"Value":"up"}`,
		}
		for _, req := range signedOutReqs {
			if _, errName := u.call(req); errName != "InvalidAction" {
				t.Fatalf("signed-out %s: %q", req, errName)
			}
		}
	})

	t.Run("allowed when failed or at limit", func(t *testing.T) {
		t.Run("failed", func(t *testing.T) {
			a := newScriptAgent(t)
			r := newChatRig(t, a)
			chat := r.answered("một").Chat
			_, msgs := r.stored(chat)
			r.kill()
			r.ended()
			got, _ := r.readAllAnswer(chat, msgs[1].ID)
			if got != msgs[1].Text {
				t.Fatalf("answer when failed: %q, want %q", got, msgs[1].Text)
			}
			req, _ := json.Marshal(map[string]any{"Chat": chat, "Message": msgs[1].ID, "Value": "up"})
			r.must("rate:" + string(req))
		})
		t.Run("limit", func(t *testing.T) {
			a := newScriptAgent(t)
			r := newChatRigUsed(t, a, trialLimit-1)
			r.turn("câu cuối")
			chat := r.until("limit", func(c chatReply) bool { return c.State == "limit" }).Chat
			r.ended()
			_, msgs := r.stored(chat)
			got, _ := r.readAllAnswer(chat, msgs[1].ID)
			if got != msgs[1].Text {
				t.Fatalf("answer at limit: %q, want %q", got, msgs[1].Text)
			}
			req, _ := json.Marshal(map[string]any{"Chat": chat, "Message": msgs[1].ID, "Value": "down"})
			r.must("rate:" + string(req))
		})
	})

	t.Run("store failures", func(t *testing.T) {
		x := newHistHarness(t, 0, nil)
		chat, _, msg := x.oldExact(x.tr.worker, "s1", "hỏi", "đáp")
		x.must("chat-open:" + chat)
		rev := x.state().Rev
		file := chatFile(t, x.dir, chat)
		if err := os.Chmod(file, 0o400); err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = os.Chmod(file, 0o600) })

		rateReq, _ := json.Marshal(map[string]any{"Chat": chat, "Message": msg, "Value": "up"})
		if _, derr := x.tr.Dispatch(":1.ui", "rate:"+string(rateReq)); derr == nil || derr.Name != "com.macosglass.IslandAI1.Error.HistoryError" || len(derr.Body) != 0 {
			t.Fatalf("read-only rate: %v", derr)
		}
		polled, blocks, _ := x.read()
		if polled.Rev != rev || blocks[len(blocks)-1].Rating != "" {
			t.Fatalf("after failed rate: rev=%d (want %d) rating=%q", polled.Rev, rev, blocks[len(blocks)-1].Rating)
		}
		if err := os.Chmod(file, 0); err != nil {
			t.Fatal(err)
		}
		if _, derr := x.tr.Dispatch(":1.ui", fmt.Sprintf(`answer:{"Chat":%q,"Message":%d,"Offset":0}`, chat, msg)); derr == nil || derr.Name != "com.macosglass.IslandAI1.Error.HistoryError" || len(derr.Body) != 0 {
			t.Fatalf("unreadable answer: %v", derr)
		}
	})

	t.Run("rate failure syncs page from store", func(t *testing.T) {
		x := newHistHarness(t, 0, nil)
		chat, _, msg := x.oldExact(x.tr.worker, "s1", "hỏi", "đáp")
		x.must("chat-open:" + chat)
		rev := x.state().Rev
		base := x.tr.hist
		x.tr.mu.Lock()
		x.tr.hist = &hookedStore{
			histStore: base,
			onRate: func(c string, m int, value string) error {
				if err := base.Rate(c, m, value); err != nil {
					return err
				}
				return errors.New("sync failed")
			},
		}
		x.tr.mu.Unlock()
		rateReq, _ := json.Marshal(map[string]any{"Chat": chat, "Message": msg, "Value": "down"})
		if _, errName := x.call("rate:" + string(rateReq)); errName != "HistoryError" {
			t.Fatalf("got %q, want HistoryError", errName)
		}
		polled, blocks, _ := x.read()
		if polled.Rev != rev || blocks[len(blocks)-1].Rating != "down" {
			t.Fatalf("after write-then-fail rate: rev=%d (want %d) rating=%q (want down)", polled.Rev, rev, blocks[len(blocks)-1].Rating)
		}
	})
}

func runGatedPair(t *testing.T, x *histHarness, setup func(hs *hookedStore, base histStore, gate func()), firstReq, secondReq string) (string, string) {
	t.Helper()
	entered, release := make(chan struct{}), make(chan struct{})
	var once sync.Once
	gate := func() {
		once.Do(func() { close(entered) })
		<-release
	}
	base := x.tr.hist
	hs := &hookedStore{histStore: base}
	setup(hs, base, gate)
	x.tr.mu.Lock()
	x.tr.hist = hs
	x.tr.mu.Unlock()

	type res struct {
		errName string
		err     error
	}
	firstDone, secondDone := make(chan res, 1), make(chan res, 1)
	go func() {
		_, e, err := x.callErr(firstReq)
		firstDone <- res{e, err}
	}()
	select {
	case <-entered:
	case <-time.After(2 * time.Second):
		t.Fatal("store hook never entered")
	}
	go func() {
		_, e, err := x.callErr(secondReq)
		secondDone <- res{e, err}
	}()
	time.Sleep(15 * time.Millisecond)
	close(release)
	r1, r2 := <-firstDone, <-secondDone
	if r1.err != nil {
		t.Fatalf("%s: %v", firstReq, r1.err)
	}
	if r2.err != nil {
		t.Fatalf("%s: %v", secondReq, r2.err)
	}
	return r1.errName, r2.errName
}

func TestAnswerAndRateConcurrentOps(t *testing.T) {
	t.Run("logout mid-call", func(t *testing.T) {
		for _, tc := range []struct {
			name string
			req  func(chat string, msg int) string
			hook func(hs *hookedStore, base histStore, gate func())
		}{
			{
				name: "answer",
				req: func(chat string, msg int) string {
					return fmt.Sprintf(`answer:{"Chat":%q,"Message":%d,"Offset":0}`, chat, msg)
				},
				hook: func(hs *hookedStore, base histStore, gate func()) {
					hs.onRead = func(c string) (history.Meta, []history.Message, error) {
						gate()
						return base.Read(c)
					}
				},
			},
			{
				name: "rate",
				req:  func(chat string, msg int) string { return rateReq(chat, msg, "up") },
				hook: func(hs *hookedStore, base histStore, gate func()) {
					hs.onRate = func(c string, m int, value string) error {
						gate()
						return base.Rate(c, m, value)
					}
				},
			},
		} {
			t.Run(tc.name, func(t *testing.T) {
				x := newHistHarness(t, 0, nil)
				chat, _, msg := x.oldExact(x.tr.worker, "s1", "hỏi", "Bí mật đáp")
				x.must("chat-open:" + chat)
				entered, release := make(chan struct{}), make(chan struct{})
				var once sync.Once
				base := x.tr.hist
				hs := &hookedStore{histStore: base}
				tc.hook(hs, base, func() {
					once.Do(func() { close(entered) })
					<-release
				})
				x.tr.mu.Lock()
				x.tr.hist = hs
				x.tr.mu.Unlock()

				type callResult struct {
					raw  string
					derr *dbus.Error
					err  error
				}
				opDone := make(chan callResult, 1)
				go func() {
					raw, derr, err := x.dispatchTimed(tc.req(chat, msg))
					opDone <- callResult{raw, derr, err}
				}()
				select {
				case <-entered:
				case <-time.After(2 * time.Second):
					t.Fatal("store call never entered")
				}

				type logoutResult struct {
					reply   chatReply
					errName string
					err     error
				}
				outDone := make(chan logoutResult, 1)
				go func() {
					reply, errName, err := x.callErr("logout")
					outDone <- logoutResult{reply, errName, err}
				}()
				for deadline := time.Now().Add(2 * time.Second); ; time.Sleep(time.Millisecond) {
					x.tr.mu.Lock()
					out := x.tr.signedOut
					x.tr.mu.Unlock()
					if out {
						break
					}
					if time.Now().After(deadline) {
						close(release)
						t.Fatal("logout never set signedOut")
					}
				}
				close(release)

				op, lo := <-opDone, <-outDone
				if op.err != nil {
					t.Fatalf("%s: %v", tc.name, op.err)
				}
				if op.raw != "" || op.derr == nil || op.derr.Name != "com.macosglass.IslandAI1.Error.InvalidAction" || len(op.derr.Body) != 0 {
					t.Fatalf("%s during logout: raw=%q derr=%v, want empty raw and InvalidAction", tc.name, op.raw, op.derr)
				}
				if lo.err != nil || lo.errName != "" || lo.reply.State != "closed" || lo.reply.Chat != "" || len(lo.reply.Blocks) != 0 {
					t.Fatalf("logout: %+v errName=%q err=%v", lo.reply, lo.errName, lo.err)
				}
				x.tr.mu.Lock()
				chatAfter, blocksAfter := x.tr.chat, len(x.tr.panel.blocks)
				x.tr.mu.Unlock()
				if chatAfter != "" || blocksAfter != 0 {
					t.Fatalf("panel leaked after logout: chat=%q blocks=%d", chatAfter, blocksAfter)
				}
			})
		}
	})

	for _, tc := range []struct {
		name  string
		setup func(hs *hookedStore, base histStore, gate func())
		reqs  func(x *histHarness, chatA, chatB string, msgA, msgB int) (first, second, want1, want2 string)
		check func(t *testing.T, x *histHarness, chatA, chatB string, msgA, msgB int)
	}{
		{
			name: "rate before chat-open",
			setup: func(hs *hookedStore, base histStore, gate func()) {
				hs.onRate = func(c string, m int, value string) error { gate(); return base.Rate(c, m, value) }
			},
			reqs: func(_ *histHarness, chatA, chatB string, msgA, _ int) (string, string, string, string) {
				return rateReq(chatA, msgA, "up"), "chat-open:" + chatB, "", ""
			},
			check: func(t *testing.T, x *histHarness, chatA, chatB string, msgA, msgB int) {
				polled, blocks, _ := x.read()
				if polled.Chat != chatB {
					t.Fatalf("chat=%q, want %q", polled.Chat, chatB)
				}
				for _, bl := range blocks {
					if bl.Role == "assistant" && bl.Message == msgB && bl.Rating != "" {
						t.Fatalf("chatB block leaked rating %q", bl.Rating)
					}
				}
				if _, msgs := x.stored(chatA); msgRating(t, msgs, msgA) != "up" {
					t.Fatalf("chatA rating=%q, want up", msgRating(t, msgs, msgA))
				}
				if _, msgs := x.stored(chatB); msgRating(t, msgs, msgB) != "" {
					t.Fatalf("chatB rating=%q, want empty", msgRating(t, msgs, msgB))
				}
			},
		},
		{
			name: "chat-open before rate",
			setup: func(hs *hookedStore, base histStore, gate func()) {
				hs.onRead = func(c string) (history.Meta, []history.Message, error) { gate(); return base.Read(c) }
			},
			reqs: func(_ *histHarness, _, chatB string, _, msgB int) (string, string, string, string) {
				return "chat-open:" + chatB, rateReq(chatB, msgB, "down"), "", ""
			},
			check: func(t *testing.T, x *histHarness, _, chatB string, _, msgB int) {
				polled, blocks, _ := x.read()
				if polled.Chat != chatB {
					t.Fatalf("chat=%q, want %q", polled.Chat, chatB)
				}
				var sawDown bool
				for _, bl := range blocks {
					if bl.Role == "assistant" && bl.Message == msgB {
						if bl.Rating != "down" {
							t.Fatalf("chatB block rating=%q, want down", bl.Rating)
						}
						sawDown = true
					}
				}
				if !sawDown {
					t.Fatalf("chatB answer block missing: %+v", blocks)
				}
				if _, msgs := x.stored(chatB); msgRating(t, msgs, msgB) != "down" {
					t.Fatalf("chatB stored rating=%q, want down", msgRating(t, msgs, msgB))
				}
			},
		},
		{
			name: "rate before chat-delete viewed",
			setup: func(hs *hookedStore, base histStore, gate func()) {
				hs.onRate = func(c string, m int, value string) error { gate(); return base.Rate(c, m, value) }
			},
			reqs: func(x *histHarness, chatA, _ string, msgA, _ int) (string, string, string, string) {
				return rateReq(chatA, msgA, "down"), x.idsJSON("chat-delete:", []string{chatA}, nil), "", ""
			},
			check: func(t *testing.T, x *histHarness, chatA, _ string, _, _ int) {
				if _, err := x.tr.hist.Meta(chatA); !errors.Is(err, history.ErrNotFound) {
					t.Fatalf("chatA meta after delete: %v, want ErrNotFound", err)
				}
				if polled, blocks, _ := x.read(); polled.Chat != "" || len(blocks) != 0 {
					t.Fatalf("viewed deleted chat lingered: chat=%q blocks=%d", polled.Chat, len(blocks))
				}
			},
		},
		{
			name: "chat-delete unviewed before rate",
			setup: func(hs *hookedStore, base histStore, gate func()) {
				hs.onDelete = func(chats []string) error { gate(); return base.Delete(chats) }
			},
			reqs: func(x *histHarness, _, chatB string, _, msgB int) (string, string, string, string) {
				return x.idsJSON("chat-delete:", []string{chatB}, nil), rateReq(chatB, msgB, "down"), "", "InvalidAction"
			},
			check: func(t *testing.T, x *histHarness, _, chatB string, _, _ int) {
				if _, err := x.tr.hist.Meta(chatB); !errors.Is(err, history.ErrNotFound) {
					t.Fatalf("chatB meta after delete: %v, want ErrNotFound", err)
				}
			},
		},
	} {
		t.Run(tc.name, func(t *testing.T) {
			x := newHistHarness(t, 0, nil)
			chatA, _, msgA := x.oldExact(x.tr.worker, "sA", "hỏi A", "đáp A")
			chatB, _, msgB := x.oldExact(x.tr.worker, "sB", "hỏi B", "đáp B")
			if msgA != msgB {
				t.Fatalf("expected shared message ID: A=%d B=%d", msgA, msgB)
			}
			x.must("chat-open:" + chatA)
			first, second, want1, want2 := tc.reqs(x, chatA, chatB, msgA, msgB)
			got1, got2 := runGatedPair(t, x, tc.setup, first, second)
			if got1 != want1 || got2 != want2 {
				t.Fatalf("errors=(%q,%q), want (%q,%q)", got1, got2, want1, want2)
			}
			tc.check(t, x, chatA, chatB, msgA, msgB)
		})
	}
}

func TestAnswerAndRateWhileAnswering(t *testing.T) {
	a := newScriptAgent(t)
	r := newChatRig(t, a)
	other, _, otherMsg := r.oldExact(r.tr.worker, a.addSession(), "câu cũ", "trả lời cũ của B")

	// First turn finishes inside liveChat so we also test an earlier answer in the same chat.
	liveChat := r.answered("câu đầu của A").Chat
	_, firstMsgs := r.stored(liveChat)
	earlierMsg := firstMsgs[1].ID
	if otherMsg != earlierMsg {
		t.Fatalf("expected shared message ID: other=%d earlier=%d", otherMsg, earlierMsg)
	}

	// Start a second turn in liveChat that stays open while we copy and rate.
	chunks := gate(a)
	r.turn("câu đang chạy của A")
	r.until("streaming", func(c chatReply) bool { return c.State == "streaming" })
	r.tr.mu.Lock()
	runningMsg := r.tr.live.msg + 1
	r.tr.mu.Unlock()
	rev := r.state().Rev

	chunks <- "đang "
	r.received("đang ")
	// Snapshot after the live prompt has reached the worker and streamed back.
	beforePosted, beforeReqs := len(r.posted()), len(a.requests())

	// Running message itself is not a stored answer; rating it must not touch store.Rate.
	var rateRunningCalls atomic.Int32
	base := r.tr.hist
	r.tr.mu.Lock()
	r.tr.hist = &hookedStore{
		histStore: base,
		onRate: func(c string, m int, value string) error {
			if c == liveChat && m == runningMsg {
				rateRunningCalls.Add(1)
				return errors.New("must not call Rate for running message")
			}
			return base.Rate(c, m, value)
		},
	}
	r.tr.mu.Unlock()
	if _, errName := r.callAnswer(liveChat, runningMsg, 0); errName != "InvalidAction" {
		t.Fatalf("answer on running message: %q", errName)
	}
	if _, errName := r.call(rateReq(liveChat, runningMsg, "up")); errName != "InvalidAction" {
		t.Fatalf("rate on running message: %q", errName)
	}
	if got := rateRunningCalls.Load(); got != 0 {
		t.Fatalf("store.Rate called %d times for running message", got)
	}
	r.tr.mu.Lock()
	r.tr.hist = base
	r.tr.mu.Unlock()

	// Copy and rate both the earlier answer of liveChat and the answer of other concurrently.
	var wg sync.WaitGroup
	errs := make(chan error, 4)
	wg.Add(4)
	go func() {
		defer wg.Done()
		got, _, err := r.readAllAnswerErr(other, otherMsg)
		if err != nil {
			errs <- fmt.Errorf("other answer: %w", err)
		} else if got != "trả lời cũ của B" {
			errs <- fmt.Errorf("other answer=%q", got)
		}
	}()
	go func() {
		defer wg.Done()
		got, _, err := r.readAllAnswerErr(liveChat, earlierMsg)
		if err != nil {
			errs <- fmt.Errorf("earlier answer: %w", err)
		} else if got != firstMsgs[1].Text {
			errs <- fmt.Errorf("earlier answer=%q", got)
		}
	}()
	go func() {
		defer wg.Done()
		if _, errName, err := r.callErr(rateReq(other, otherMsg, "down")); err != nil || errName != "" {
			errs <- fmt.Errorf("rate other: errName=%q err=%v", errName, err)
		}
	}()
	go func() {
		defer wg.Done()
		if _, errName, err := r.callErr(rateReq(liveChat, earlierMsg, "up")); err != nil || errName != "" {
			errs <- fmt.Errorf("rate earlier: errName=%q err=%v", errName, err)
		}
	}()
	wg.Wait()
	close(errs)
	for err := range errs {
		t.Fatal(err)
	}
	if _, otherMsgs := r.stored(other); msgRating(t, otherMsgs, otherMsg) != "down" {
		t.Fatalf("other stored rating=%q, want down", msgRating(t, otherMsgs, otherMsg))
	}
	if len(r.posted()) != beforePosted || len(a.requests()) != beforeReqs {
		t.Fatalf("answer/rate contacted worker: %q %+v", r.kinds(beforePosted), a.requests()[beforeReqs:])
	}
	if got := r.state().Rev; got != rev {
		t.Fatalf("rev changed while rating: %d -> %d", rev, got)
	}

	chunks <- "xong."
	close(chunks)
	r.idle()
	_, blocks, _ := r.read()
	var foundEarlier, foundLive bool
	for _, bl := range blocks {
		if bl.Role == "assistant" && bl.Message == earlierMsg {
			if bl.Rating != "up" {
				t.Fatalf("earlier block rating=%q, want up", bl.Rating)
			}
			foundEarlier = true
		}
		if bl.Role == "assistant" && bl.Message == runningMsg {
			if bl.Text != "đang xong." || bl.Rating != "" {
				t.Fatalf("live block=%+v", bl)
			}
			foundLive = true
		}
	}
	if !foundEarlier || !foundLive {
		t.Fatalf("missing blocks: earlier=%v live=%v\n%s", foundEarlier, foundLive, blockText(blocks))
	}

	// Sequentially rate the non-viewed chat sharing earlierMsg's ID: the viewed block must stay "up".
	r.must(rateReq(other, otherMsg, ""))
	if _, otherMsgs := r.stored(other); msgRating(t, otherMsgs, otherMsg) != "" {
		t.Fatalf("other stored rating after clear=%q, want empty", msgRating(t, otherMsgs, otherMsg))
	}
	_, blocksAfter, _ := r.read()
	for _, bl := range blocksAfter {
		if bl.Role == "assistant" && bl.Message == earlierMsg && bl.Rating != "up" {
			t.Fatalf("non-viewed rating overwrote viewed block: %+v", bl)
		}
	}
	if _, liveMsgs := r.stored(liveChat); msgRating(t, liveMsgs, earlierMsg) != "up" {
		t.Fatalf("liveChat stored rating=%q, want up", msgRating(t, liveMsgs, earlierMsg))
	}
}

// ---- Export ----

type exportInfo struct {
	State        string
	Done, Total  int
	Name, Folder string
	Damaged      int
	Left         int
	LeftName     string
}

type exportAnswer struct {
	State  string
	Rev    int
	Export *exportInfo
}

// heldExport is one call of the store that returns when the test says so.
type heldExport struct {
	ctx      context.Context
	format   string
	chats    []string
	path     string
	progress func(done, total int)
	damaged  int // set before the result is sent
	left     []string
	result   chan error
}

type exportStore struct {
	histStore
	calls  chan *heldExport
	quit   chan struct{}
	locked chan struct{}

	onClose func()              // set before the call it is for
	onList  func(history.Query) // the same

	mu    sync.Mutex
	order []string
}

func (s *exportStore) List(q history.Query) (history.Page, error) {
	if s.onList != nil {
		s.onList(q)
	}
	return s.histStore.List(q)
}

func (s *exportStore) note(what string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.order = append(s.order, what)
}

func (s *exportStore) seen() string {
	s.mu.Lock()
	defer s.mu.Unlock()
	return strings.Join(s.order, " ")
}

// hold ignores ctx, as a write to a disk that does not answer would.
func (s *exportStore) hold(c *heldExport) (int, error) {
	c.result = make(chan error, 1)
	s.calls <- c
	select {
	case err := <-c.result:
		s.note("returned")
		return c.damaged, err
	case <-s.quit:
		return 0, context.Canceled
	}
}

func (s *exportStore) ExportMarkdown(ctx context.Context, chat, path string) (int, error) {
	return s.hold(&heldExport{ctx: ctx, format: "md", chats: []string{chat}, path: path})
}

func (s *exportStore) ExportZip(ctx context.Context, chats []string, path string, progress func(done, total int)) (history.ZipReport, error) {
	held := &heldExport{ctx: ctx, format: "zip", chats: chats, path: path, progress: progress}
	damaged, err := s.hold(held)
	return history.ZipReport{Damaged: damaged, Left: held.left}, err
}

func (s *exportStore) LockProfile() error {
	err := s.histStore.LockProfile()
	s.note("locked")
	select {
	case s.locked <- struct{}{}:
	default:
	}
	return err
}

func (s *exportStore) Close() error {
	s.note("closed")
	if s.onClose != nil {
		s.onClose()
	}
	return s.histStore.Close()
}

type exportRig struct {
	*histHarness
	store   *exportStore
	over    chan struct{} // one value for every export that has ended
	waiting chan struct{} // one for every end that waits for an export
}

func exportSteps(tr *trial) (over, waiting chan struct{}) {
	over, waiting = make(chan struct{}, 8), make(chan struct{}, 8)
	tr.turnStep = func(at string) {
		switch at {
		case "export-ended":
			over <- struct{}{}
		case "export-wait":
			waiting <- struct{}{}
		}
	}
	return over, waiting
}

func newExportRig(t *testing.T, used int) *exportRig {
	t.Helper()
	return exportRigOn(t, newHistHarness(t, used, nil))
}

func exportRigOn(t *testing.T, x *histHarness) *exportRig {
	t.Helper()
	s := &exportStore{histStore: x.tr.hist, calls: make(chan *heldExport, 8), quit: make(chan struct{}), locked: make(chan struct{}, 8)}
	x.tr.hist = s
	t.Cleanup(func() { close(s.quit) })
	over, waiting := exportSteps(x.tr)
	return &exportRig{histHarness: x, store: s, over: over, waiting: waiting}
}

// within fails the test instead of hanging it.
func within[T any](t *testing.T, what string, c <-chan T) T {
	t.Helper()
	select {
	case v := <-c:
		return v
	case <-time.After(3 * time.Second):
		t.Fatal("never " + what)
		panic("unreachable")
	}
}

func exportReq(fields map[string]any) string {
	body, _ := json.Marshal(fields)
	return "export:" + string(body)
}

func zipReq(path string, ids ...string) string {
	return exportReq(map[string]any{"IDs": ids, "Format": "zip", "Path": path})
}

func mdReq(path, id string) string {
	return exportReq(map[string]any{"IDs": []string{id}, "Format": "md", "Path": path})
}

func (u *chatUI) export(req string) (exportAnswer, string) {
	u.t.Helper()
	var out exportAnswer
	raw, derr, err := u.dispatchTimed(req)
	if err != nil {
		u.t.Fatal(err)
	}
	if derr != nil {
		if len(derr.Body) != 0 {
			u.t.Fatalf("error with a body: %v", derr.Body)
		}
		return out, strings.TrimPrefix(derr.Name, "com.macosglass.IslandAI1.Error.")
	}
	if err := json.Unmarshal([]byte(raw), &out); err != nil {
		u.t.Fatalf("%.20s: %v", req, err)
	}
	return out, ""
}

func (u *chatUI) exported(req string) exportAnswer {
	u.t.Helper()
	out, errName := u.export(req)
	if errName != "" {
		u.t.Fatalf("%.60s: %s", req, errName)
	}
	return out
}

// shown is the export of a page and of the list, which must agree.
func (u *chatUI) shown() *exportInfo {
	u.t.Helper()
	page := u.exported("poll:0:0").Export
	list := u.exported("history:{}").Export
	if (page == nil) != (list == nil) || page != nil && *page != *list {
		u.t.Fatalf("page says %+v, list says %+v", page, list)
	}
	return page
}

func (u *chatUI) wantExport(want exportInfo) {
	u.t.Helper()
	if got := u.shown(); got == nil || *got != want {
		u.t.Fatalf("export = %+v, want %+v", got, want)
	}
}

func (u *chatUI) noExport() {
	u.t.Helper()
	if got := u.shown(); got != nil {
		u.t.Fatalf("export = %+v, want none", got)
	}
}

func (x *exportRig) begin(req string) *heldExport {
	x.t.Helper()
	x.exported(req)
	return within(x.t, "written", x.store.calls)
}

func (x *exportRig) finish(c *heldExport, err error) {
	x.t.Helper()
	c.result <- err
	within(x.t, "ended", x.over)
}

func (x *exportRig) kept(question string) string {
	x.t.Helper()
	return x.old(x.tr.worker, "s-"+question, question, "đáp "+question)
}

func TestExportRequestIsChecked(t *testing.T) {
	x := newExportRig(t, 0)
	one, two := x.kept("một"), x.kept("hai")
	long := "/" + strings.Repeat("a", 4095)
	many := make([]string, maxChatIDs+1)
	for i := range many {
		many[i] = fmt.Sprintf("%032x", i)
	}
	ok := func(change map[string]any) string {
		fields := map[string]any{"IDs": []string{one}, "Format": "zip", "Path": "/home/u/a.zip"}
		for k, v := range change {
			if v == nil {
				delete(fields, k)
			} else {
				fields[k] = v
			}
		}
		return exportReq(fields)
	}
	for name, req := range map[string]string{
		"nothing":         "export:",
		"not an object":   `export:["md"]`,
		"empty object":    "export:{}",
		"unknown field":   ok(map[string]any{"Extra": 1}),
		"trailing data":   ok(nil) + "{}",
		"both":            ok(map[string]any{"All": true}),
		"both, All false": ok(map[string]any{"All": false}),
		"neither":         ok(map[string]any{"IDs": nil}),
		"All false":       ok(map[string]any{"IDs": nil, "All": false}),
		"no IDs":          ok(map[string]any{"IDs": []string{}}),
		"repeated ID":     ok(map[string]any{"IDs": []string{one, two, one}}),
		"bad ID":          ok(map[string]any{"IDs": []string{"../x"}}),
		"too many IDs":    ok(map[string]any{"IDs": many}),
		"md of all":       ok(map[string]any{"IDs": nil, "All": true, "Format": "md"}),
		"md of two":       ok(map[string]any{"IDs": []string{one, two}, "Format": "md"}),
		"no format":       ok(map[string]any{"Format": nil}),
		"other format":    ok(map[string]any{"Format": "pdf"}),
		"capital format":  ok(map[string]any{"Format": "ZIP"}),
		"no path":         ok(map[string]any{"Path": nil}),
		"relative path":   ok(map[string]any{"Path": "a.zip"}),
		"a URL":           ok(map[string]any{"Path": "file:///home/u/a.zip"}),
		"newline in path": ok(map[string]any{"Path": "/home/u/a\n.zip"}),
		"NUL in path":     ok(map[string]any{"Path": "/home/u/a\x00.zip"}),
		"DEL in path":     ok(map[string]any{"Path": "/home/u/a\x7f.zip"}),
		"C1 in path":      ok(map[string]any{"Path": "/home/u/a\u0085.zip"}),
		"long path":       ok(map[string]any{"Path": long + "a"}),
		"trailing slash":  ok(map[string]any{"Path": "/home/u/dir/"}),
		"the root":        ok(map[string]any{"Path": "/"}),
		"a dot":           ok(map[string]any{"Path": "/home/u/."}),
		"two dots":        ok(map[string]any{"Path": "/home/u/.."}),
		"not UTF-8":       "export:{\"All\":true,\"Format\":\"zip\",\"Path\":\"/home/u/\xff.zip\"}",
		"long request":    ok(nil) + strings.Repeat(" ", 1<<20),
		"null IDs, All":   `export:{"IDs":null,"All":true,"Format":"zip","Path":"/home/u/a.zip"}`,
		"IDs, null All":   `export:{"IDs":["` + one + `"],"All":null,"Format":"zip","Path":"/home/u/a.zip"}`,
		"null IDs":        `export:{"IDs":null,"Format":"zip","Path":"/home/u/a.zip"}`,
		"null All":        `export:{"All":null,"Format":"zip","Path":"/home/u/a.zip"}`,
		"null then All":   `export:{"All":true,"IDs":null,"Format":"zip","Path":"/home/u/a.zip"}`,
		"archive of null": `chat-archive:{"IDs":null,"On":true}`,
		"delete of null":  `chat-delete:{"IDs":null}`,
		"cancel with arg": "export-cancel:x",
		"close with arg":  "export-close:x",
	} {
		if _, errName := x.export(req); errName != "InvalidAction" {
			t.Errorf("%s: %q, want InvalidAction", name, errName)
		}
	}
	if len(x.store.calls) != 0 {
		t.Fatal("the store was asked to write")
	}
	x.noExport()
	x.finish(x.begin(ok(map[string]any{"Path": long})), nil)
}

func TestExportAnswersAtOnceAndReportsProgress(t *testing.T) {
	x := newExportRig(t, 0)
	one, two := x.kept("một"), x.kept("hai")
	rev := x.state().Rev

	reply := x.exported(zipReq("/home/u/Tải xuống/chats.zip", two, one))
	want := exportInfo{State: "running", Total: 2, Name: "chats.zip", Folder: "/home/u/Tải xuống"}
	if reply.Export == nil || *reply.Export != want || reply.Rev != rev {
		t.Fatalf("reply: %+v %+v", reply, reply.Export)
	}
	call := within(t, "written", x.store.calls)
	if call.format != "zip" || !slices.Equal(call.chats, []string{two, one}) || call.path != "/home/u/Tải xuống/chats.zip" {
		t.Fatalf("asked for %s %v %s", call.format, call.chats, call.path)
	}
	x.wantExport(want)
	call.progress(1, 2)
	want.Done = 1
	x.wantExport(want)
	if got := x.state().Rev; got != rev {
		t.Fatalf("Rev %d -> %d", rev, got)
	}

	if _, errName := x.export(mdReq("/home/u/a.md", one)); errName != "ChatBusy" {
		t.Fatalf("a second export: %q", errName)
	}
	x.exported("export-close")
	x.wantExport(want)

	x.finish(call, nil)
	want.State, want.Done = "done", 2
	x.wantExport(want)
	x.exported("export-close")
	x.noExport()
	x.exported("export-close")
	x.exported("export-cancel")
	x.noExport()
	if len(x.store.calls) != 0 {
		t.Fatal("written more than once")
	}
}

func TestExportOfOneConversationAsMarkdown(t *testing.T) {
	x := newExportRig(t, 0)
	one := x.kept("một")
	call := x.begin(mdReq("/home/u/một.md", one))
	if call.format != "md" || !slices.Equal(call.chats, []string{one}) || call.path != "/home/u/một.md" {
		t.Fatalf("asked for %s %v %s", call.format, call.chats, call.path)
	}
	want := exportInfo{State: "running", Total: 1, Name: "một.md", Folder: "/home/u"}
	x.wantExport(want)
	x.finish(call, nil)
	want.State, want.Done = "done", 1
	x.wantExport(want)
}

func TestExportCountsAllConversations(t *testing.T) {
	x := newExportRig(t, 0)
	pinned, archived := x.kept("ghim"), x.kept("cất")
	x.kept("thường")
	if err := errors.Join(x.tr.hist.SetPinned(pinned, true), x.tr.hist.SetArchived([]string{archived}, true)); err != nil {
		t.Fatal(err)
	}
	reply := x.exported(exportReq(map[string]any{"All": true, "Format": "zip", "Path": "/home/u/all.zip"}))
	want := exportInfo{State: "running", Total: 3, Name: "all.zip", Folder: "/home/u"}
	if reply.Export == nil || *reply.Export != want {
		t.Fatalf("reply: %+v", reply.Export)
	}
	call := within(t, "written", x.store.calls)
	if call.chats != nil {
		t.Fatalf("all is asked for as %v", call.chats)
	}
	// One was deleted before the store looked.
	call.progress(1, 2)
	want.Done, want.Total = 1, 2
	x.wantExport(want)
	call.progress(2, 2)
	x.finish(call, nil)
	want.State, want.Done = "done", 2
	x.wantExport(want)
}

func TestExportFailureIsShownAndReplaced(t *testing.T) {
	x := newExportRig(t, 0)
	one, two := x.kept("một"), x.kept("hai")
	call := x.begin(zipReq("/home/u/a.zip", one, two))
	call.progress(1, 2)
	x.finish(call, errors.New("disk trouble"))
	want := exportInfo{State: "failed", Done: 1, Total: 2, Name: "a.zip", Folder: "/home/u"}
	x.wantExport(want)
	x.exported("export-cancel")
	x.wantExport(want)

	// A new export takes the place of a failed one, and of a done one.
	call = x.begin(mdReq("/media/b.md", one))
	x.wantExport(exportInfo{State: "running", Total: 1, Name: "b.md", Folder: "/media"})
	x.finish(call, nil)
	call = x.begin(mdReq("/media/c.md", two))
	x.wantExport(exportInfo{State: "running", Total: 1, Name: "c.md", Folder: "/media"})
	x.finish(call, history.ErrNotFound)
	x.wantExport(exportInfo{State: "failed", Total: 1, Name: "c.md", Folder: "/media"})
	x.exported("export-close")
	x.noExport()
}

// The number is said with "done" only, and not at all when nothing is damaged.
func TestExportReportsTheDamaged(t *testing.T) {
	x := newExportRig(t, 0)
	one, two := x.kept("một"), x.kept("hai")
	wire := func() (string, bool) {
		t.Helper()
		raw, derr, err := x.dispatchTimed("poll:0:0")
		if err != nil || derr != nil {
			t.Fatal(err, derr)
		}
		var page struct{ Export map[string]any }
		if err := json.Unmarshal([]byte(raw), &page); err != nil || page.Export == nil {
			t.Fatalf("no export: %v", err)
		}
		_, there := page.Export["Damaged"]
		return fmt.Sprint(page.Export["State"]), there
	}
	run := func(damaged int, result error) {
		t.Helper()
		c := x.begin(zipReq("/home/u/a.zip", one, two))
		c.damaged = damaged
		if state, there := wire(); state != "running" || there {
			t.Fatalf("while %s the number is there: %t", state, there)
		}
		x.finish(c, result)
	}

	run(2, nil)
	if got := x.shown(); got == nil || got.State != "done" || got.Damaged != 2 {
		t.Fatalf("done: %+v", got)
	}
	run(2, errors.New("disk trouble"))
	if state, there := wire(); state != "failed" || there {
		t.Fatalf("after a failure (%s) the number is there: %t", state, there)
	}
	run(0, nil)
	if state, there := wire(); state != "done" || there {
		t.Fatalf("nothing damaged (%s), yet the number is there: %t", state, there)
	}
}

// A real damaged file, through the real store.
func TestExportOfADamagedFileSaysSo(t *testing.T) {
	x := newHistHarness(t, 0, nil)
	over, _ := exportSteps(x.tr)
	one := x.old(x.tr.worker, "s-1", "câu một", "đáp một")
	files, _ := filepath.Glob(filepath.Join(x.dir, "*", "chats", one+".jsonl"))
	if len(files) != 1 {
		t.Fatal("no file:", files)
	}
	f, err := os.OpenFile(files[0], os.O_WRONLY|os.O_APPEND, 0)
	if err != nil {
		t.Fatal(err)
	}
	_, err = f.WriteString("rác\n")
	if err := errors.Join(err, f.Close()); err != nil {
		t.Fatal(err)
	}
	dir := t.TempDir()
	for _, req := range []string{mdReq(filepath.Join(dir, "a.md"), one),
		exportReq(map[string]any{"All": true, "Format": "zip", "Path": filepath.Join(dir, "a.zip")})} {
		if got := x.exportedFile(req, over); got.State != "done" || got.Damaged != 1 {
			t.Fatalf("%+v", got)
		}
	}
}

func TestExportCancel(t *testing.T) {
	want := exportInfo{State: "running", Total: 1, Name: "a.zip", Folder: "/home/u"}
	stopped := func(t *testing.T) (*exportRig, *heldExport, string) {
		x := newExportRig(t, 0)
		one := x.kept("một")
		call := x.begin(zipReq("/home/u/a.zip", one))
		reply := x.exported("export-cancel")
		within(t, "told to stop", call.ctx.Done())
		// The file may still be there.
		if reply.Export == nil || *reply.Export != want {
			t.Fatalf("reply: %+v", reply.Export)
		}
		x.wantExport(want)
		x.exported("export-cancel")
		x.exported("export-close")
		x.wantExport(want)
		if _, errName := x.export(zipReq("/home/u/b.zip", one)); errName != "ChatBusy" {
			t.Fatalf("a second export: %q", errName)
		}
		return x, call, one
	}
	t.Run("the file is gone", func(t *testing.T) {
		x, call, one := stopped(t)
		x.finish(call, context.Canceled)
		x.noExport()
		x.finish(x.begin(zipReq("/home/u/b.zip", one)), nil)
	})
	t.Run("the file was already renamed", func(t *testing.T) {
		x, call, _ := stopped(t)
		x.finish(call, nil)
		x.wantExport(exportInfo{State: "done", Done: 1, Total: 1, Name: "a.zip", Folder: "/home/u"})
	})
}

func TestExportHoldsNoLockWhileWriting(t *testing.T) {
	x := newExportRig(t, 0)
	one, two := x.kept("một"), x.kept("hai")
	call := x.begin(zipReq("/home/u/a.zip", one, two))

	x.must("chat-open:" + one)
	x.read()
	x.must(`chat-rename:{"ID":"` + one + `","Title":"tên mới"}`)
	x.must(`chat-pin:{"ID":"` + one + `","On":true}`)
	x.must(x.idsJSON("chat-archive:", []string{two}, map[string]any{"On": true}))
	x.must("chat-new")
	x.must("send:hỏi nữa")
	x.expect("send", "")
	x.event("delta", "đáp")
	x.event("done", "")
	x.mustList("", false, "")
	x.must(x.idsJSON("chat-delete:", []string{one}, nil))
	x.must(x.deleteAll())

	x.wantExport(exportInfo{State: "running", Total: 2, Name: "a.zip", Folder: "/home/u"})
	x.finish(call, nil)
}

func TestExportAllowedWheneverTheListIs(t *testing.T) {
	try := func(t *testing.T, x *exportRig) {
		t.Helper()
		x.mustList("", false, "")
		call := x.begin(exportReq(map[string]any{"All": true, "Format": "zip", "Path": "/home/u/a.zip"}))
		x.exported("export-cancel")
		x.finish(call, context.Canceled)
		x.noExport()
	}
	t.Run("an answer is running", func(t *testing.T) {
		x := newExportRig(t, 0)
		x.must("send:hỏi")
		x.expect("send", "")
		try(t, x)
	})
	t.Run("the worker has ended", func(t *testing.T) {
		x := newExportRig(t, 0)
		x.kept("một")
		x.tr.failSession("transport")
		try(t, x)
	})
	t.Run("the turns are used up", func(t *testing.T) {
		x := newExportRig(t, trialLimit-1)
		x.must("send:hỏi")
		x.expect("send", "")
		x.event("done", "")
		if got := x.state().State; got != "limit" {
			t.Fatalf("state %q", got)
		}
		try(t, x)
	})
	t.Run("signed out", func(t *testing.T) {
		x := newExportRig(t, 0)
		x.must("logout")
		for _, req := range []string{exportReq(map[string]any{"All": true, "Format": "zip", "Path": "/home/u/a.zip"}), "export-cancel", "export-close"} {
			if _, errName := x.export(req); errName != "InvalidAction" {
				t.Fatalf("%.14s: %q", req, errName)
			}
		}
	})
	t.Run("no history", func(t *testing.T) {
		h := newComposeHarness(t, "ready", 0)
		for _, req := range []string{exportReq(map[string]any{"All": true, "Format": "zip", "Path": "/home/u/a.zip"}), "export-cancel", "export-close"} {
			if _, derr := h.call(t, req); derr == nil || derr.Name != "com.macosglass.IslandAI1.Error.InvalidAction" {
				t.Fatalf("%.14s: %v", req, derr)
			}
		}
	})
}

func TestExportEndsWithSignOut(t *testing.T) {
	for name, late := range map[string]error{"stopped": context.Canceled, "renamed just before": nil} {
		t.Run(name, func(t *testing.T) {
			x := newExportRig(t, 0)
			call := x.begin(zipReq("/home/u/a.zip", x.kept("một")))
			replied := make(chan string, 1)
			go func() {
				raw, _ := x.tr.Dispatch(":1.ui", "logout")
				x.store.note("replied")
				replied <- raw
			}()
			within(t, "told to stop", call.ctx.Done())
			// The lock does not wait for the target disk.
			within(t, "locked", x.store.locked)
			if got := x.exported("poll:0:0"); got.Export != nil || got.State != "closed" {
				t.Fatalf("shown after sign-out: %+v %+v", got, got.Export)
			}
			call.result <- late
			if raw := within(t, "replied", replied); strings.Contains(raw, "Export") {
				t.Fatal(raw)
			}
			if got := x.store.seen(); got != "locked returned replied" {
				t.Fatalf("order: %s", got)
			}
			if got := x.exported("poll:0:0").Export; got != nil {
				t.Fatalf("shown after sign-out: %+v", got)
			}
		})
	}
	t.Run("a finished one, and a lock that fails", func(t *testing.T) {
		x := newExportRig(t, 0)
		x.finish(x.begin(zipReq("/home/u/a.zip", x.kept("một"))), nil)
		profiles, _ := filepath.Glob(filepath.Join(x.dir, "*", "chats"))
		profile := filepath.Dir(profiles[0])
		if err := os.Chmod(profile, 0o500); err != nil {
			t.Fatal(err)
		}
		defer os.Chmod(profile, 0o700)
		if out := x.exported("logout"); out.State != "failed" || out.Export != nil {
			t.Fatalf("logout: %+v %+v", out, out.Export)
		}
		if got := x.exported("poll:0:0").Export; got != nil {
			t.Fatalf("shown after sign-out: %+v", got)
		}
	})
}

func TestExportEndsBeforeTheHistoryDoes(t *testing.T) {
	for name, end := range map[string]struct {
		do    func(*trial)
		order string
	}{
		"lockHistory":  {func(tr *trial) { tr.lockHistory() }, "locked returned ended"},
		"closeHistory": {func(tr *trial) { tr.closeHistory() }, "returned closed ended"},
	} {
		t.Run(name, func(t *testing.T) {
			x := newExportRig(t, 0)
			call := x.begin(zipReq("/home/u/a.zip", x.kept("một")))
			done := make(chan struct{})
			go func() {
				end.do(x.tr)
				x.store.note("ended")
				close(done)
			}()
			select {
			case <-x.waiting:
			case <-done:
				t.Fatal("did not wait:", x.store.seen())
			case <-time.After(3 * time.Second):
				t.Fatal("never waited")
			}
			within(t, "told to stop", call.ctx.Done())
			call.result <- context.Canceled
			within(t, "ended", done)
			if got := x.store.seen(); got != end.order {
				t.Fatalf("order: %s, want %s", got, end.order)
			}
		})
	}
}

// export returns the reply's export object of a real store once it has ended.
func (u *chatUI) exportedFile(req string, over <-chan struct{}) exportInfo {
	u.t.Helper()
	u.exported(req)
	within(u.t, "ended", over)
	got := u.shown()
	if got == nil {
		u.t.Fatal("nothing to show")
	}
	return *got
}

func TestExportWritesTheRealFiles(t *testing.T) {
	x := newHistHarness(t, 0, nil)
	over, _ := exportSteps(x.tr)
	one := x.old(x.tr.worker, "s-1", "câu một", "```go\nx := 1\n```")
	x.old(x.tr.worker, "s-2", "câu hai", "đáp hai")
	dir := t.TempDir()

	md := filepath.Join(dir, "một.md")
	if got := x.exportedFile(mdReq(md, one), over); got != (exportInfo{State: "done", Done: 1, Total: 1, Name: "một.md", Folder: dir}) {
		t.Fatalf("md: %+v", got)
	}
	data, err := os.ReadFile(md)
	if err != nil || !strings.HasPrefix(string(data), "# câu một\n") || !strings.Contains(string(data), "```go\nx := 1\n```") {
		t.Fatalf("md: %v\n%s", err, data)
	}

	all := filepath.Join(dir, "all.zip")
	got := x.exportedFile(exportReq(map[string]any{"All": true, "Format": "zip", "Path": all}), over)
	if got != (exportInfo{State: "done", Done: 2, Total: 2, Name: "all.zip", Folder: dir}) {
		t.Fatalf("zip: %+v", got)
	}
	archive, err := zip.OpenReader(all)
	if err != nil {
		t.Fatal(err)
	}
	defer archive.Close()
	var bodies strings.Builder
	for _, f := range archive.File {
		r, err := f.Open()
		if err != nil {
			t.Fatal(err)
		}
		body, err := io.ReadAll(r)
		r.Close()
		if err != nil {
			t.Fatal(err)
		}
		bodies.Write(body)
	}
	if len(archive.File) != 2 || !strings.Contains(bodies.String(), "# câu một") || !strings.Contains(bodies.String(), "đáp hai") {
		t.Fatalf("zip of %d files:\n%s", len(archive.File), bodies.String())
	}

	// A link is refused and what it points at stays.
	kept := mustWriteFile(t, dir, "kept", []byte("giữ"))
	link := filepath.Join(dir, "link.md")
	if err := os.Symlink(kept, link); err != nil {
		t.Fatal(err)
	}
	for name, req := range map[string]string{
		"a link":    mdReq(link, one),
		"a folder":  mdReq(dir, one),
		"no folder": mdReq(filepath.Join(dir, "none", "a.md"), one),
		"no chat":   mdReq(filepath.Join(dir, "b.md"), strings.Repeat("0", 32)),
	} {
		if got := x.exportedFile(req, over); got.State != "failed" {
			t.Fatalf("%s: %+v", name, got)
		}
	}
	if data, err := os.ReadFile(kept); err != nil || string(data) != "giữ" {
		t.Fatalf("behind the link: %q %v", data, err)
	}
	if files, _ := os.ReadDir(dir); len(files) != 4 {
		t.Fatalf("left in the folder: %v", files)
	}
}

func TestExportSaysNothingOfPathsOrIDs(t *testing.T) {
	var secrets []string
	output := captureVoiceOutput(t, func() {
		x := newHistHarness(t, 0, nil)
		over, _ := exportSteps(x.tr)
		chat := x.old(x.tr.worker, "s-1", "tiêu đề kín", "đáp")
		dir := t.TempDir()
		secrets = []string{chat, dir, "tiêu đề kín", "tên-tệp"}
		x.exportedFile(mdReq(filepath.Join(dir, "tên-tệp.md"), chat), over)
		x.exportedFile(mdReq(filepath.Join(dir, "none", "tên-tệp.md"), chat), over)
		if _, errName := x.export(mdReq("tên-tệp.md", chat)); errName != "InvalidAction" {
			t.Errorf("relative path: %q", errName)
		}
		x.must("logout")
		fmt.Println("captured")
	})
	if !strings.Contains(output, "captured") {
		t.Fatal("nothing to check")
	}
	for _, secret := range secrets {
		if strings.Contains(output, secret) {
			t.Fatalf("%q in the output:\n%s", secret, output)
		}
	}
}

// A long folder beside a block of text that grows in JSON.
func TestExportNeverMakesAPageFail(t *testing.T) {
	x := newExportRig(t, 0)
	x.must("send:hỏi")
	x.expect("send", "")
	x.event("delta", strings.Repeat("\x01", trialRowLimit))
	x.event("done", "")
	want := x.exportedIntoLongFolder(x.state().Chat)

	// From the start, and as a panel that has the question already.
	for _, cursor := range []string{"0:0", "1:0"} {
		if page := x.follow(cursor); page.Export == nil || *page.Export != want {
			t.Fatalf("from %s: the last page has no export", cursor)
		}
	}
}

// A target disk that no longer answers must not keep the broker or a sign-out.
func TestExportThatHangsDoesNotHoldTheEnd(t *testing.T) {
	for name, end := range map[string]struct {
		do    func(*exportRig)
		order string
	}{
		"sign-out":     {func(x *exportRig) { x.tr.Dispatch(":1.ui", "logout") }, "locked"},
		"closeHistory": {func(x *exportRig) { x.tr.closeHistory() }, "closed"},
	} {
		t.Run(name, func(t *testing.T) {
			x := newExportRig(t, 0)
			grace := func(d time.Duration) {
				x.tr.mu.Lock()
				defer x.tr.mu.Unlock()
				x.tr.exportGrace = d
			}
			grace(time.Millisecond)
			call := x.begin(zipReq("/home/u/a.zip", x.kept("một")))
			after := func(what string, do func(*exportRig)) {
				t.Helper()
				done := make(chan struct{})
				go func() {
					do(x)
					close(done)
				}()
				within(t, what, done)
			}
			after("ended", end.do)
			within(t, "told to stop", call.ctx.Done())
			if got := x.store.seen(); got != end.order {
				t.Fatalf("order: %s, want %s", got, end.order)
			}
			// It was waited for once: the next end does not wait again.
			grace(time.Hour)
			after("closed a second time", func(x *exportRig) { x.tr.closeHistory() })
		})
	}
}

// worstCatalog is the largest catalog the broker takes: every field as long as
// allowed, in the rune that grows most on the wire.
func worstCatalog(t *testing.T) (worst string) {
	t.Helper()
	long := func(start string) string { return start + strings.Repeat("a", maxModelValueBytes-len(start)) }
	for _, r := range []string{"\u2028", "\u2029", "😀", `"`} {
		name := "a" + strings.Repeat(r, maxModelNameRunes-1) // not blank
		var models, efforts []acp.Choice
		for i := range maxCatalogModels {
			models = append(models, acp.Choice{Value: long(fmt.Sprintf("gemini-%02d-", i)), Name: name, Current: i == 0})
		}
		for i := range maxCatalogEfforts {
			efforts = append(efforts, acp.Choice{Value: long(fmt.Sprintf("%d-", i)), Name: name, Current: i == 0})
		}
		raw, err := encodeCatalog(models, efforts)
		if err != nil {
			t.Fatal(err)
		}
		if _, _, ok := validateCatalog(raw); ok && len(raw) > len(worst) {
			worst = raw
		}
	}
	if worst == "" {
		t.Fatal("no catalog is taken")
	}
	return worst
}

func TestExportCatalogNameHasNoLineSeparator(t *testing.T) {
	for _, name := range []string{"Gemini\u2028Pro", "Gemini\u2029Pro"} {
		raw, err := encodeCatalog([]acp.Choice{{Value: "gemini-x", Name: name, Current: true}}, nil)
		if err != nil {
			t.Fatal(err)
		}
		if _, _, ok := validateCatalog(raw); ok {
			t.Errorf("%q is taken", name)
		}
	}
}

// catalogRig is an exportRig whose session offers a catalog.
func catalogRig(t *testing.T, catalog string) *exportRig {
	t.Helper()
	h := newComposeHarness(t, "login", 0)
	dir := filepath.Join(t.TempDir(), "history")
	h.tr.openHistory(dir, time.Now)
	t.Cleanup(func() { h.tr.closeHistory() })
	x := &histHarness{chatUI: &chatUI{t: t, tr: h.tr, dir: dir}, h: h, out: bufio.NewReader(h.pr)}
	x.event("catalog", catalog)
	models, _, _ := validateCatalog(catalog)
	x.event("ready", currentChoice(models))
	x.expect("open", "")
	x.event("opened", "sess-first")
	return exportRigOn(t, x)
}

// stageFive attaches five images whose names grow as much as a name can.
func (u *chatUI) stageFive(grows string) {
	u.t.Helper()
	dir := u.t.TempDir()
	var files []string
	for i := range maxTurnItems {
		name := strings.Repeat(grows, maxNameBytes-5) + fmt.Sprint(i) + ".png"
		files = append(files, mustWriteFile(u.t, dir, name, testPNG(u.t, 8, 8)))
	}
	if got := u.attach(files...); len(got.Items) != maxTurnItems || len(got.Items[0].Name) != maxNameBytes {
		u.t.Fatalf("staged: %+v", got.Items)
	}
}

type exportPage struct {
	Next   string
	More   bool
	Items  []stagedItem
	Models []acp.Choice
	Export *exportInfo
	size   int
}

// follow polls from cursor as the panel does, until a page without More.
func (u *chatUI) follow(cursor string) exportPage {
	u.t.Helper()
	for range 64 {
		raw, derr, err := u.dispatchTimed("poll:" + cursor)
		if err != nil || derr != nil {
			u.t.Fatalf("page %s: %v %v", cursor, derr, err)
		}
		page := exportPage{size: len(raw)}
		if err := json.Unmarshal([]byte(raw), &page); err != nil {
			u.t.Fatal(err)
		}
		if !page.More {
			return page
		}
		if page.Next == cursor {
			u.t.Fatalf("page %s says More with the same cursor, export %t, %d bytes", cursor, page.Export != nil, len(raw))
		}
		cursor = page.Next
	}
	u.t.Fatalf("no end from %s", cursor)
	return exportPage{}
}

// The folder that grows most in a page.
var longFolder = "/" + strings.Repeat(`"`, 4085)

func (x *exportRig) exportedIntoLongFolder(chat string) exportInfo {
	x.t.Helper()
	x.finish(x.begin(mdReq(longFolder+"/a.md", chat)), nil)
	return exportInfo{State: "done", Done: 1, Total: 1, Name: "a.md", Folder: longFolder}
}

func TestExportReachesThePanelOnAFullEmptyPage(t *testing.T) {
	x := catalogRig(t, worstCatalog(t))
	kept := x.kept("một")
	x.stageFive(`"`)
	want := x.exportedIntoLongFolder(kept)

	page := x.follow("0:0")
	if page.Export == nil || *page.Export != want || len(page.Items) != maxTurnItems || len(page.Models) != maxCatalogModels {
		t.Fatalf("export %t, %d items, %d models", page.Export != nil, len(page.Items), len(page.Models))
	}
	t.Logf("the empty page is %d of %d bytes, catalog %d", page.size, replyLimit, len(worstCatalog(t)))
}

func TestExportReachesThePanelFromEveryCursor(t *testing.T) {
	catalog := worstCatalog(t)
	x := catalogRig(t, catalog)
	ask := func(chat, token, question string) {
		t.Helper()
		body, _ := json.Marshal(map[string]any{"Text": question, "Items": []string{}, "Confirm": false, "Token": token, "Chat": chat})
		x.must("turn:" + string(body))
		x.expect("send", "")
	}
	ask("", strings.Repeat("t", maxToken), strings.Repeat("😀", 80))
	x.event("delta", strings.Repeat("\x01", trialRowLimit))
	x.event("done", "")
	chat := x.state().Chat
	x.stageFive(`"`)
	want := x.exportedIntoLongFolder(chat)
	arrives := func(cursor string) {
		t.Helper()
		if page := x.follow(cursor); page.Export == nil || *page.Export != want {
			t.Fatalf("from %s: the export never came", cursor)
		}
	}

	_, blocks, _ := x.read()
	if len(blocks) < 2 {
		t.Fatal("blocks:", len(blocks))
	}
	for n := range len(blocks) + 1 {
		// A new list makes the next page carry it once more.
		x.event("catalog", catalog)
		arrives(formatCursor(n, 0))
	}

	// While an answer is arriving, with a list that no page has carried yet.
	for _, item := range x.state().Items {
		x.must("detach:" + item.ID)
	}
	x.event("catalog", catalog)
	ask(chat, "t2", "nữa")
	x.event("delta", strings.Repeat("\x01", 2*trialInput))
	arrives(formatCursor(len(blocks)+1, 0))
	arrives("0:0")
}

func TestExportRepliesStayWithinTheLimit(t *testing.T) {
	x := newExportRig(t, 0)
	kept := x.kept("một")
	x.stageFive("<")
	path := "/" + strings.Repeat("<", 4095)
	call := x.begin(mdReq(path, kept))
	// dispatchTimed fails on a reply above the limit.
	x.exported("export-close")
	x.exported("export-cancel")
	x.finish(call, nil)
	if got := x.exported("export-cancel").Export; got == nil || got.Name != path[1:] {
		t.Fatal("no export in the reply")
	}
	x.shown()
}

// holdAt stops whoever reaches the step until release is called.
func holdAt(x *exportRig, step string) (reached chan struct{}, release func()) {
	reached, gate := make(chan struct{}, 8), make(chan struct{})
	next := x.tr.turnStep
	x.tr.turnStep = func(at string) {
		if at == step {
			reached <- struct{}{}
			<-gate
		}
		next(at)
	}
	release = sync.OnceFunc(func() { close(gate) })
	x.t.Cleanup(release)
	return reached, release
}

type dispatched struct {
	reply exportAnswer
	err   string
}

// later dispatches a request that the test expects to wait.
func (u *chatUI) later(request string) chan dispatched {
	done := make(chan dispatched, 1)
	go func() {
		var out dispatched
		raw, derr := u.tr.Dispatch(":1.ui", request)
		if derr != nil {
			out.err = strings.TrimPrefix(derr.Name, "com.macosglass.IslandAI1.Error.")
		} else if err := json.Unmarshal([]byte(raw), &out.reply); err != nil {
			out.err = err.Error()
		}
		done <- out
	}()
	return done
}

// nextLogin is how many conversations the next login would be shown.
func nextLogin(t *testing.T, dir string) int {
	t.Helper()
	next, err := history.Open(dir, time.Now)
	if err != nil {
		t.Fatal("the next login:", err)
	}
	defer next.Close()
	page, err := next.List(history.Query{})
	if err != nil {
		t.Fatal(err)
	}
	return len(page.Rows)
}

// A sign-out that comes while the end waits for an export must not be lost.
func TestExportSignOutDuringTheEndIsNotLost(t *testing.T) {
	for name, writable := range map[string]bool{"locked": true, "the lock cannot be written": false} {
		t.Run(name, func(t *testing.T) {
			x := newExportRig(t, 0)
			x.tr.exportGrace = time.Millisecond
			// It never returns, so the end waits for all of the grace.
			x.begin(zipReq("/home/u/a.zip", x.kept("bí mật")))
			ending, resume := holdAt(x, "export-wait")
			accepted, goOn := holdAt(x, "signed-out")
			closed := make(chan bool, 1)
			go func() { closed <- x.tr.closeHistory() }()
			within(t, "waiting", ending)
			logout := x.later("logout")
			within(t, "accepted", accepted)
			if !writable {
				profiles, _ := filepath.Glob(filepath.Join(x.dir, "*", "chats"))
				profile := filepath.Dir(profiles[0])
				if err := os.Chmod(profile, 0o500); err != nil {
					t.Fatal(err)
				}
				t.Cleanup(func() { os.Chmod(profile, 0o700) })
			}
			resume()
			// The sign-out is still held: what is on disk now is what the end left.
			if complete := within(t, "closed", closed); complete != writable {
				t.Fatalf("the end says complete=%t, store: %s", complete, x.store.seen())
			}
			if got := x.store.seen(); got != "locked closed" {
				t.Fatalf("order: %s", got)
			}
			want := "closed"
			if !writable {
				want = "failed"
			} else if shown := nextLogin(t, x.dir); shown != 0 {
				t.Fatalf("%d conversations shown to the next login", shown)
			}
			goOn()
			if got := within(t, "replied", logout); got.err != "" || got.reply.State != want || got.reply.Export != nil {
				t.Fatalf("logout: %q %+v", got.err, got.reply)
			}
			if got := x.store.seen(); got != "locked closed" {
				t.Fatalf("the history was touched again: %s", got)
			}
			if writable {
				nextLogin(t, x.dir) // nothing holds the profile
			}
		})
	}
}

// Once the end has given the history up, a sign-out is refused.
func TestExportSignOutAfterTheEndIsRefused(t *testing.T) {
	x := newExportRig(t, 0)
	x.kept("một")
	releasing, gate := make(chan struct{}), make(chan struct{})
	x.store.onClose = func() {
		close(releasing)
		<-gate
	}
	release := sync.OnceFunc(func() { close(gate) })
	t.Cleanup(release)
	closed := make(chan bool, 1)
	go func() { closed <- x.tr.closeHistory() }()
	within(t, "releasing", releasing)
	for _, request := range []string{"logout", "stop"} {
		if got := within(t, "refused", x.later(request)); got.err != "Ended" {
			t.Fatalf("%s: %q %+v", request, got.err, got.reply)
		}
	}
	release()
	if !within(t, "closed", closed) {
		t.Fatal("not complete")
	}
	if got := within(t, "refused", x.later("logout")); got.err != "Ended" {
		t.Fatalf("logout after the end: %q %+v", got.err, got.reply)
	}
	if shown := nextLogin(t, x.dir); shown != 1 {
		t.Fatalf("%d conversations: a refused sign-out changes nothing", shown)
	}
}

// The list reads the store again when its rows do not fit, and a sign-out may
// come meanwhile.
func TestExportListIsNotSentAfterSignOut(t *testing.T) {
	x := newExportRig(t, 0)
	var first string
	for i := range 50 {
		chat, _, err := x.tr.hist.BeginTurn("", strings.Repeat("😀", 32), "medium", fmt.Sprintf("%02d", i)+strings.Repeat("😀", 78), nil)
		if err != nil {
			t.Fatal(err)
		}
		first = chat
	}
	x.exportedIntoLongFolder(first)
	listing, gate := make(chan struct{}), make(chan struct{})
	x.store.onList = func(q history.Query) {
		if q.Limit > 0 {
			close(listing)
			<-gate
		}
	}
	release := sync.OnceFunc(func() { close(gate) })
	t.Cleanup(release)
	accepted, goOn := holdAt(x, "signed-out")
	list := x.later("history:{}")
	within(t, "read again", listing)
	logout := x.later("logout")
	within(t, "accepted", accepted)
	goOn()
	release()
	if got := within(t, "listed", list); got.err != "InvalidAction" {
		t.Fatalf("the list after sign-out: %q, export %t", got.err, got.reply.Export != nil)
	}
	within(t, "signed out", logout)
}

// "export-cancel" that is accepted while the store is failing counts.
func TestExportCancelledAsItEnds(t *testing.T) {
	for name, end := range map[string]struct {
		err  error
		want *exportInfo
	}{
		"it failed":          {errors.New("disk trouble"), nil},
		"it was renamed yet": {nil, &exportInfo{State: "done", Done: 1, Total: 1, Name: "a.zip", Folder: "/home/u"}},
	} {
		t.Run(name, func(t *testing.T) {
			x := newExportRig(t, 0)
			call := x.begin(zipReq("/home/u/a.zip", x.kept("một")))
			written, goOn := holdAt(x, "export-written")
			call.result <- end.err
			within(t, "written", written)
			if got := x.exported("export-cancel").Export; got == nil || got.State != "running" {
				t.Fatalf("reply: %+v", got)
			}
			goOn()
			within(t, "ended", x.over)
			if end.want == nil {
				x.noExport()
				return
			}
			x.wantExport(*end.want)
		})
	}
}
