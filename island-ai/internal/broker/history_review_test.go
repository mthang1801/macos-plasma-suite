package broker

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"regexp"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/history"
)

// sessionStore fails chosen writes of a session.
type sessionStore struct {
	histStore
	set func(chat string, v history.Session, write func() error) error
}

func (s *sessionStore) SetSession(chat string, v history.Session) error {
	return s.set(chat, v, func() error { return s.histStore.SetSession(chat, v) })
}

func TestSessionOfAnUnsentTurnIsNotGivenToAnotherConversation(t *testing.T) {
	fail := errors.New("disk")
	for name, set := range map[string]func(string, history.Session, func() error) error{
		"rollback fails": func(_ string, v history.Session, write func() error) error {
			if v.ACP == "" {
				return fail
			}
			return write()
		},
		// The line is on disk although the write is reported as failed.
		"first write fails": func(_ string, v history.Session, write func() error) error {
			if err := write(); err != nil {
				return err
			}
			return fail
		},
	} {
		t.Run(name, func(t *testing.T) {
			a := newScriptAgent(t)
			r := newChatRig(t, a)
			real := r.tr.hist
			r.tr.hist = &sessionStore{histStore: real, set: set}
			if name == "rollback fails" {
				r.tr.turnStep = func(at string) {
					if at == "recorded" {
						_, _, _ = r.callErr("cancel")
					}
				}
			}
			_, token := r.turn("không được gửi")
			r.until("refused", func(c chatReply) bool { return c.Turn.Token == token && c.Turn.State == "refused" })
			r.tr.turnStep, r.tr.hist = nil, real
			first := r.chats()[0].ID
			spent, err := real.Session(first)
			if err != nil || spent.ACP == "" {
				t.Fatalf("no session on disk, nothing to check: %+v %v", spent, err)
			}

			r.must("chat-new")
			second := r.answered("của cuộc khác").Chat
			got, err := real.Session(second)
			if err != nil {
				t.Fatal(err)
			}
			if got.ACP == spent.ACP {
				t.Fatalf("two conversations hold session %q", got.ACP)
			}
			if prompts := a.prompts(spent.ACP); len(prompts) != 0 {
				t.Fatalf("the other conversation was sent into it: %q", prompts)
			}
		})
	}
}

// ---- Deleting: the broker's run, and a sign-out that overtakes ----

func deleteRequest(run string, ids ...string) string {
	if len(ids) == 0 {
		body, _ := json.Marshal(map[string]any{"Run": run})
		return "chat-delete-all:" + string(body)
	}
	body, _ := json.Marshal(map[string]any{"IDs": ids, "Run": run})
	return "chat-delete:" + string(body)
}

func TestViewAndListNameTheBrokerRun(t *testing.T) {
	var runs []string
	output := captureVoiceOutput(t, func() {
		for range 2 {
			x := newHistHarness(t, 0, nil)
			view := x.state()
			var list struct{ Run string }
			raw, derr, err := x.dispatchTimed("history:{}")
			if err != nil || derr != nil || json.Unmarshal([]byte(raw), &list) != nil {
				t.Fatal(err, derr)
			}
			if !regexp.MustCompile(`^[0-9a-f]{32}$`).MatchString(view.Run) || list.Run != view.Run {
				t.Fatalf("Run = %q, in the list %q", view.Run, list.Run)
			}
			if view.Run == x.tr.worker || view.Run == x.tr.held {
				t.Fatal("Run is the worker's or the session's ID")
			}
			runs = append(runs, view.Run)
			x.must(deleteRequest(view.Run))
		}
	})
	if len(runs) != 2 || runs[0] == runs[1] {
		t.Fatalf("runs: %q", runs)
	}
	if strings.Contains(output, runs[0]) || strings.Contains(output, runs[1]) {
		t.Fatalf("Run in the output:\n%s", output)
	}
}

func TestDeleteForAnotherRunDeletesNothing(t *testing.T) {
	x := newHistHarness(t, 0, nil)
	chat := x.old(x.tr.worker, "s", "giữ", "lại")
	other := strings.Repeat("0", 32)
	for _, req := range []string{
		`chat-delete:{"IDs":["` + chat + `"]}`, deleteRequest("", chat), deleteRequest(other, chat),
		"chat-delete-all", deleteRequest(""), deleteRequest(other),
	} {
		if _, errName := x.call(req); errName != "OtherRun" {
			t.Errorf("%.30s: %q, want OtherRun", req, errName)
		}
	}
	if len(x.chats()) != 1 {
		t.Fatal("deleted for another run")
	}
}

// afterSignOut counts what the profile signed out of still holds.
func afterSignOut(t *testing.T, dir string) int {
	t.Helper()
	return len(chatFiles(t, dir))
}

func TestConfirmedDeletionSurvivesASignOutThatOvertakesIt(t *testing.T) {
	signedOut := func(t *testing.T, raw string) {
		t.Helper()
		var reply chatReply
		if err := json.Unmarshal([]byte(raw), &reply); err != nil {
			t.Fatalf("reply %q: %v", raw, err)
		}
		if reply.State != "closed" || reply.Chat != "" || reply.Title != "" || len(reply.Items) != 0 || len(reply.Blocks) != 0 {
			t.Fatalf("not the signed-out view: %s", raw)
		}
	}
	setup := func(t *testing.T) (x *histHarness, first, second string) {
		x = newHistHarness(t, 0, nil)
		first = x.old(x.tr.worker, "s1", "một", "1")
		second = x.old(x.tr.worker, "s2", "hai", "2")
		return x, first, second
	}
	dispatch := func(x *histHarness, req string) string {
		raw, derr := x.tr.Dispatch(":1.ui", req)
		if derr != nil {
			return derr.Name
		}
		return raw
	}
	for name, left := range map[string]int{"one": 1, "all": 0} {
		request := func(run, first string) string {
			if name == "all" {
				return deleteRequest(run)
			}
			return deleteRequest(run, first)
		}
		t.Run(name+"/taken after the sign-out", func(t *testing.T) {
			x, first, _ := setup(t)
			req := request(x.state().Run, first)
			x.must("logout")
			signedOut(t, dispatch(x, req))
			if got := afterSignOut(t, x.dir); got != left {
				t.Fatalf("%d conversations left, want %d", got, left)
			}
		})
		t.Run(name+"/taken before the profile is locked", func(t *testing.T) {
			x, first, _ := setup(t)
			req := request(x.state().Run, first)
			var got string
			x.tr.turnStep = func(at string) {
				if at == "signed-out" {
					got = dispatch(x, req)
				}
			}
			x.must("logout")
			signedOut(t, got)
			if n := afterSignOut(t, x.dir); n != left {
				t.Fatalf("%d conversations left, want %d", n, left)
			}
		})
		t.Run(name+"/waiting for the voice", func(t *testing.T) {
			x, first, _ := setup(t)
			x.must("chat-open:" + first)
			req := request(x.state().Run, first)
			x.tr.turnStep = func(at string) {
				if at == "delete-voice-wait" {
					x.must("logout")
				}
			}
			signedOut(t, dispatch(x, req))
			if got := afterSignOut(t, x.dir); got != left {
				t.Fatalf("%d conversations left, want %d", got, left)
			}
		})
		t.Run(name+"/in the store", func(t *testing.T) {
			x, first, _ := setup(t)
			req := request(x.state().Run, first)
			out := make(chan struct{})
			overtake := func() {
				go func() {
					defer close(out)
					dispatch(x, "logout")
				}()
				for deadline := time.Now().Add(2 * time.Second); ; time.Sleep(time.Millisecond) {
					x.tr.mu.Lock()
					done := x.tr.signedOut
					x.tr.mu.Unlock()
					if done || time.Now().After(deadline) {
						return
					}
				}
			}
			base := x.tr.hist
			x.tr.hist = &hookedStore{histStore: base,
				onDelete:    func(ids []string) error { overtake(); return base.Delete(ids) },
				onDeleteAll: func() error { overtake(); return base.DeleteAll() },
			}
			signedOut(t, dispatch(x, req))
			wait(t, out)
			if got := afterSignOut(t, x.dir); got != left {
				t.Fatalf("%d conversations left, want %d", got, left)
			}
		})
	}
	t.Run("nothing else is allowed", func(t *testing.T) {
		x, first, _ := setup(t)
		run := x.state().Run
		x.must("logout")
		for _, req := range []string{
			"history:{}", "chat-open:" + first, "chat-new", "chat-carry",
			`chat-rename:{"ID":"` + first + `","Title":"x"}`, `chat-pin:{"ID":"` + first + `","On":true}`,
			`chat-archive:{"IDs":["` + first + `"],"On":true}`, `rate:{"Chat":"` + first + `","Message":3,"Value":"up"}`,
			`answer:{"Chat":"` + first + `","Message":3,"Offset":0}`, `export:{"All":true,"Format":"zip","Path":"/tmp/x.zip"}`,
		} {
			if _, errName := x.call(req); errName != "InvalidAction" {
				t.Errorf("%.30s after the sign-out: %q", req, errName)
			}
		}
		if _, errName := x.call(deleteRequest(strings.Repeat("0", 32), first)); errName != "OtherRun" {
			t.Errorf("delete of another run after the sign-out: %q", errName)
		}
		if got := afterSignOut(t, x.dir); got != 2 {
			t.Fatalf("%d conversations left", got)
		}
		x.tr.closeHistory()
		if _, errName := x.call(deleteRequest(run, first)); errName != "InvalidAction" {
			t.Errorf("delete after the store is closed: %q", errName)
		}
	})
}

func chatFiles(t *testing.T, dir string) []string {
	t.Helper()
	entries, err := os.ReadDir(dir)
	if err != nil {
		t.Fatal(err)
	}
	var files []string
	for _, e := range entries {
		chats, _ := os.ReadDir(dir + "/" + e.Name() + "/chats")
		for _, c := range chats {
			if strings.HasSuffix(c.Name(), ".jsonl") {
				files = append(files, c.Name())
			}
		}
	}
	return files
}

// ---- A message on its way to the worker ----

// awaitWriting returns once the broker is inside the write of a message, which a
// large attachment and a test that does not read keep blocked.
func awaitWriting(t *testing.T, tr *trial) {
	t.Helper()
	for deadline := time.Now().Add(2 * time.Second); ; time.Sleep(time.Millisecond) {
		tr.mu.Lock()
		got := tr.live != nil && tr.live.writing
		tr.mu.Unlock()
		if got {
			if !tr.pipeMu.TryLock() {
				return
			}
			tr.pipeMu.Unlock()
		}
		if time.Now().After(deadline) {
			t.Fatal("never wrote")
		}
	}
}

func (x *histHarness) writing() {
	x.t.Helper()
	awaitWriting(x.t, x.tr)
}

// drain lets the blocked write finish.
func (x *histHarness) drain() {
	x.t.Helper()
	_ = x.h.pr.SetReadDeadline(time.Now().Add(2 * time.Second))
	if _, err := x.out.ReadString('\n'); err != nil {
		x.t.Fatal(err)
	}
}

// before checks that the view says nothing of a turn that is being written.
func (x *histHarness) before(token, chat string, draft []stagedItem, blocks int) chatReply {
	x.t.Helper()
	now, shown, delta := x.read()
	if now.State != "connecting" || now.Turn.Token != token || now.Turn.State != "opening" || now.Used != 0 ||
		now.Chat != chat || now.Live != chat || !slices.Equal(now.Items, draft) || len(shown) != blocks || delta != "" {
		x.t.Fatalf("while writing: %+v\n%s", now, blockText(shown))
	}
	return now
}

func (x *histHarness) sending() (token string, draft []stagedItem) {
	x.t.Helper()
	draft = x.draft()
	_, token = x.turn("đang gửi")
	x.writing()
	return token, draft
}

func TestSentIsSaidOnlyWhenTheWorkerHasTheMessage(t *testing.T) {
	check := func(t *testing.T, x *histHarness, token string, draft []stagedItem) {
		t.Helper()
		now := x.until("sent", func(c chatReply) bool { return c.Turn.State == "sent" })
		_, blocks, _ := x.read()
		if now.Turn.Token != token || now.State != "streaming" || now.Used != 1 || now.Chat == "" || now.Live != now.Chat ||
			len(now.Items) != 0 || strings.Count(blockText(blocks), "user: đang gửi") != 1 {
			t.Fatalf("sent: %+v\n%s", now, blockText(blocks))
		}
		for _, item := range draft {
			if path, ok := parseFileURL(item.Thumb); ok {
				for deadline := time.Now().Add(time.Second); ; time.Sleep(time.Millisecond) {
					if _, err := os.Stat(path); errors.Is(err, os.ErrNotExist) {
						break
					}
					if time.Now().After(deadline) {
						t.Fatal("the thumbnail stayed")
					}
				}
			}
		}
	}
	t.Run("written", func(t *testing.T) {
		x := newHistHarness(t, 0, nil)
		rev := x.state().Rev
		token, draft := x.sending()
		if got := x.before(token, "", draft, 0); got.Rev != rev {
			t.Fatalf("rev %d -> %d", rev, got.Rev)
		}
		x.drain()
		check(t, x, token, draft)
	})
	t.Run("answered before the write returned", func(t *testing.T) {
		x := newHistHarness(t, 0, nil)
		token, draft := x.sending()
		x.event("delta", "đáp")
		check(t, x, token, draft)
		x.drain()
		x.event("done", "")
		now := x.until("done", func(c chatReply) bool { return c.State == "ready" && c.Live == "" })
		x.disk(now.Chat, "đang gửi", "done:đáp")
	})
	t.Run("write fails", func(t *testing.T) {
		x := newHistHarness(t, 0, nil)
		token, draft := x.sending()
		x.before(token, "", draft, 0)
		x.h.pr.Close()
		now := x.settled("failed", 0, draft, unsentNotice)
		if now.Turn.Token != token || now.Turn.State != "refused" || now.Chat == "" {
			t.Fatalf("turn: %+v", now)
		}
		x.disk(now.Chat, "đang gửi", "interrupted:")
		for _, reply := range x.replies {
			if strings.Contains(reply, `"State":"sent"`) {
				t.Fatalf("said sent, then refused: %.300s", reply)
			}
		}
	})
	t.Run("opened while writing", func(t *testing.T) {
		x := newHistHarness(t, 0, nil)
		chat := x.old(x.tr.worker, "sess-first", "trước", "rồi")
		x.must("chat-open:" + chat)
		x.tr.mu.Lock()
		x.tr.held, x.tr.heldFresh = "sess-first", false
		x.tr.mu.Unlock()
		token, draft := x.sending()
		x.before(token, chat, draft, 2)
		x.must("chat-new")
		x.must("chat-open:" + chat)
		x.before(token, chat, draft, 2)
		x.drain()
		check(t, x, token, draft)
	})
	t.Run("new conversation opened from the list while writing", func(t *testing.T) {
		x := newHistHarness(t, 0, nil)
		token, _ := x.sending()
		chat := x.chats()[0].ID
		x.must("chat-open:" + chat)
		if _, blocks, _ := x.read(); len(blocks) != 0 {
			t.Fatalf("shown while writing:\n%s", blockText(blocks))
		}
		x.drain()
		now := x.until("sent", func(c chatReply) bool { return c.Turn.State == "sent" })
		if _, blocks, _ := x.read(); now.Turn.Token != token || now.Chat != chat || blockText(blocks) == "" ||
			strings.Count(blockText(blocks), "user: đang gửi") != 1 {
			t.Fatalf("sent: %+v\n%s", now, blockText(blocks))
		}
	})
	t.Run("stopped while writing", func(t *testing.T) {
		x := newHistHarness(t, 0, nil)
		token, draft := x.sending()
		x.must("cancel")
		x.before(token, "", draft, 0)
		x.drain()
		x.expect("cancel", "")
		x.event("cancelled", "")
		now := x.until("stopped", func(c chatReply) bool { return c.State == "ready" && c.Live == "" })
		x.disk(now.Chat, "đang gửi", "stopped:")
	})
}

func TestThumbnailOfAMessageOnItsWayDoesNotOutliveASignOut(t *testing.T) {
	for name, end := range map[string]func(*histHarness){
		"write fails":    func(x *histHarness) { x.h.pr.Close() },
		"write succeeds": func(x *histHarness) { _, _ = io.Copy(io.Discard, x.h.pr) },
	} {
		t.Run(name, func(t *testing.T) {
			x := newHistHarness(t, 0, nil)
			_, draft := x.sending()
			path, ok := parseFileURL(draft[0].Thumb)
			if !ok {
				t.Fatal("no thumbnail")
			}
			_ = x.h.pr.SetReadDeadline(time.Now().Add(time.Second))
			x.must("logout")
			if _, err := os.Stat(path); !errors.Is(err, os.ErrNotExist) {
				t.Errorf("after the sign-out: %v", err)
			}
			end(x)
		})
	}
}

// ---- An answer that could not be saved ----

const unsavedMark = "notice: Câu trả lời này chưa được lưu vào lịch sử.\n"

// unsaved sends a question whose answer cannot be written and returns the
// conversation and a way to let it be written again.
func (x *histHarness) unsavedTurn(text, answer string, away string) (chat string, repair func()) {
	x.t.Helper()
	x.must("send:" + text)
	x.expect("send", "")
	chat = x.state().Chat
	file := chatFile(x.t, x.dir, chat)
	if err := os.Chmod(file, 0o400); err != nil {
		x.t.Fatal(err)
	}
	repair = func() { _ = os.Chmod(file, 0o600) }
	x.t.Cleanup(repair)
	x.event("delta", answer)
	if away != "" {
		x.must("chat-open:" + away)
	}
	x.event("done", "")
	return chat, repair
}

func (x *histHarness) page() string {
	x.t.Helper()
	_, blocks, _ := x.read()
	return blockText(blocks)
}

func (x *histHarness) kept() int {
	x.tr.mu.Lock()
	defer x.tr.mu.Unlock()
	return len(x.tr.kept)
}

func TestUnsavedAnswerStaysUntilTheConversationGoes(t *testing.T) {
	want := "user: hỏi\nassistant: câu trả lời\n" + unsavedMark
	for _, ended := range []string{"while away", "while viewed"} {
		t.Run(ended, func(t *testing.T) {
			x := newHistHarness(t, 0, nil)
			other := x.old(x.tr.worker, "sess-first", "khác", "rồi")
			away := ""
			if ended == "while away" {
				away = other
			}
			chat, repair := x.unsavedTurn("hỏi", "câu trả lời", away)
			for range 2 {
				x.must("chat-open:" + other)
				if got := x.page(); got != "user: khác\nassistant: rồi\n" {
					t.Fatalf("the other one:\n%s", got)
				}
				x.must("chat-new")
				x.must("chat-open:" + chat)
				if got := x.page(); got != want {
					t.Fatalf("back:\n%s", got)
				}
			}
			// A later turn of the same conversation does not take its place.
			repair()
			x.must("send:nữa")
			x.expect("send", "")
			x.event("delta", "thêm")
			x.event("done", "")
			x.must("chat-new")
			x.must("chat-open:" + chat)
			if got := x.page(); got != want+"user: nữa\nassistant: thêm\n" {
				t.Fatalf("after a saved turn:\n%s", got)
			}
		})
	}
	for _, end := range []string{"delete", "delete-all", "sign-out"} {
		t.Run(end, func(t *testing.T) {
			x := newHistHarness(t, 0, nil)
			other := x.old(x.tr.worker, "sess-first", "khác", "rồi")
			chat, repair := x.unsavedTurn("hỏi", "câu trả lời", other)
			repair()
			if x.kept() != 1 {
				t.Fatal("not kept")
			}
			switch end {
			case "delete":
				x.must(x.idsJSON("chat-delete:", []string{chat}, nil))
			case "delete-all":
				x.must("chat-new")
				x.must(x.deleteAll())
			default:
				x.must("logout")
			}
			if n := x.kept(); n != 0 {
				t.Fatalf("%d kept after %s", n, end)
			}
		})
	}
}

// ---- A stored conversation without its session ----

func TestConversationWithoutItsSessionIsReadOnly(t *testing.T) {
	for name, v := range map[string]func(worker string) history.Session{
		"no session": nil, // as a crash between the question and the session leaves it
		"no worker":  func(string) history.Session { return history.Session{ACP: "sess-first"} },
		"no ACP":     func(worker string) history.Session { return history.Session{Worker: worker} },
	} {
		t.Run(name, func(t *testing.T) {
			x := newHistHarness(t, 0, nil)
			chat, _, err := x.tr.hist.BeginTurn("", "m", "e", "hỏi", nil)
			if err == nil && v != nil {
				err = x.tr.hist.SetSession(chat, v(x.tr.worker))
			}
			if err != nil {
				t.Fatal(err)
			}
			if got := x.must("chat-open:" + chat); got.Access != "ended" {
				t.Fatalf("access %q", got.Access)
			}
			if _, errName := x.call("send:nữa"); errName != "InvalidTurn" {
				t.Fatalf("send: %q", errName)
			}
			x.silent()
		})
	}
	t.Run("first turn being set up", func(t *testing.T) {
		x := newHistHarness(t, 0, nil)
		x.tr.mu.Lock()
		x.tr.heldFresh = false // so that the turn has to open a session
		x.tr.mu.Unlock()
		reply, _ := x.turn("đầu tiên")
		if reply.Access != "open" || reply.Turn.State != "opening" {
			t.Fatalf("while opening: %+v", reply)
		}
		x.expect("open", "")
		x.event("opened", "sess-new")
		x.expect("send", "")
		if now := x.state(); now.Access != "open" || now.Turn.State != "sent" || now.Chat == "" {
			t.Fatalf("sent: %+v", now)
		}
	})
}

// A writer that comes back late must not speak for the turn that followed.
func TestLateWriterDoesNotPublishTheNextTurn(t *testing.T) {
	x := newHistHarness(t, 0, nil)
	wrote, goOn := make(chan struct{}), make(chan struct{})
	var once sync.Once
	x.tr.turnStep = func(at string) {
		if at == "wrote" {
			once.Do(func() {
				close(wrote)
				<-goOn
			})
		}
	}
	first := make(chan struct{})
	go func() {
		defer close(first)
		_, _ = x.tr.Dispatch(":1.ui", "send:một")
	}()
	if msg, ok := x.next(2 * time.Second); !ok || msg.Kind != "send" {
		t.Fatal("not sent")
	}
	wait(t, wrote)
	x.event("done", "") // the worker has answered all the same
	draft := x.draft()
	_, token := x.turn("hai")
	x.writing()
	close(goOn)
	wait(t, first)
	if now := x.state(); now.Turn.Token != token || now.Turn.State != "opening" || !slices.Equal(now.Items, draft) {
		t.Fatalf("published before it was written: %+v", now)
	}
	x.drain()
	x.until("sent", func(c chatReply) bool { return c.Turn.State == "sent" })
}

func TestRenameDuringTheFirstWriteStaysOnThePage(t *testing.T) {
	for name, end := range map[string]func(*histHarness){
		"written":     func(x *histHarness) { x.drain() },
		"write fails": func(x *histHarness) { x.h.pr.Close() },
	} {
		for _, opened := range []bool{false, true} {
			t.Run(fmt.Sprintf("%s, opened from the list %v", name, opened), func(t *testing.T) {
				x := newHistHarness(t, 0, nil)
				x.sending()
				chat := x.chats()[0].ID
				if opened {
					x.must("chat-open:" + chat)
				}
				x.must(`chat-rename:{"ID":"` + chat + `","Title":"Tên mới"}`)
				end(x)
				now := x.until("settled", func(c chatReply) bool { return c.Turn.State != "opening" })
				if now.Chat != chat || now.Title != "Tên mới" {
					t.Fatalf("page: %q %q", now.Chat, now.Title)
				}
			})
		}
	}
}

// Today's worker answers only what it has read whole, so its write has
// succeeded. A turn published by an event must end all the same.
func TestPublishedTurnWhoseWriteFailsIsEnded(t *testing.T) {
	x := newHistHarness(t, 0, nil)
	x.sending()
	x.event("delta", "đáp")
	x.h.pr.Close()
	now := x.until("ended", func(c chatReply) bool { return c.State == "failed" && c.Live == "" })
	x.disk(now.Chat, "đang gửi", "interrupted:đáp")
	x.must(x.deleteAll())
}
