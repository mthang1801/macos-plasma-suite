package broker

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"slices"
	"strings"
	"testing"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/attach"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/history"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/voice"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/worker"
)

func editRequest(chat string, message int) string {
	return fmt.Sprintf(`edit:{"Chat":%q,"Message":%d}`, chat, message)
}

type editReply struct {
	chatReply
	Editing *struct {
		Message int
		Text    *string
		Files   bool
	}
}

func (x *histHarness) editView(req string) editReply {
	x.t.Helper()
	raw, derr, err := x.dispatchTimed(req)
	if derr != nil || err != nil {
		x.t.Fatalf("%.50s: %v %v", req, derr, err)
	}
	var v editReply
	if err := json.Unmarshal([]byte(raw), &v); err != nil {
		x.t.Fatal(err)
	}
	return v
}

func TestEditTakesTheTextAsTyped(t *testing.T) {
	x := newHistHarness(t, 0, nil)
	text := "  📎 as typed\n" + strings.Repeat("a", 4070) + "\n  "
	store := x.tr.hist
	chat, q, err := store.BeginTurn("", "m", "", text, []history.Item{{Name: "a-long-file-name-on-the-next-block.txt", Kind: "text"}})
	if err != nil {
		t.Fatal(err)
	}
	if err := store.SetSession(chat, history.Session{Worker: x.tr.worker, ACP: "sess-first"}); err != nil {
		t.Fatal(err)
	}
	x.must("chat-open:" + chat)
	if blocks := x.state().Blocks; len(blocks) < 2 || blocks[1].Message != q {
		t.Fatal("expected split question")
	}
	e := x.editView(editRequest(chat, q)).Editing
	if e == nil || e.Message != q || !e.Files || e.Text == nil || *e.Text != text {
		t.Fatalf("edit: %+v", e)
	}
	for _, req := range []string{"poll:0:0", "folders", "cancel"} {
		e := x.editView(req).Editing
		if e == nil || e.Message != q || !e.Files || e.Text != nil {
			t.Fatalf("%s: %+v", req, e)
		}
	}
}

func editChat(t *testing.T) (*histHarness, string, int) {
	t.Helper()
	x := newHistHarness(t, 0, nil)
	chat, q, _ := x.oldExact(x.tr.worker, "sess-first", "old", "answer")
	x.must("chat-open:" + chat)
	return x, chat, q
}

func TestEditPutsFilesAside(t *testing.T) {
	x, chat, q := editChat(t)
	draft := x.draft()
	if v := x.editView(editRequest(chat, q)); len(v.Items) != 0 || v.Editing == nil || v.Editing.Files {
		t.Fatalf("edit includes draft: %+v", v)
	}
	extra := x.attach(x.note("new.txt", "extra")).Items
	if len(extra) != 1 {
		t.Fatal(extra)
	}
	want := append(draft, extra...)
	for range 2 {
		v := x.editView("edit-end")
		if v.Editing != nil || !slices.Equal(v.Items, want) {
			t.Fatalf("cancel: %+v", v)
		}
	}
}

func TestSecondEditKeepsWhatIsAside(t *testing.T) {
	x, chat, q := editChat(t)
	_, second, err := x.tr.hist.BeginTurn(chat, "m", "", "another", nil)
	if err != nil {
		t.Fatal(err)
	}
	x.must("chat-open:" + chat)
	draft := x.draft()
	x.must(editRequest(chat, q))
	extra := x.attach(x.note("extra.txt", "new")).Items
	v := x.editView(editRequest(chat, second))
	if v.Editing == nil || v.Editing.Message != second || v.Editing.Text == nil || *v.Editing.Text != "another" || !slices.Equal(v.Items, extra) {
		t.Errorf("second edit: %+v", v)
	}
	if got := x.must("edit-end").Items; !slices.Equal(got, append(draft, extra...)) {
		t.Fatalf("restored: %+v", got)
	}
}

func TestEditCountsFilesAside(t *testing.T) {
	for _, reason := range []string{"count", "total"} {
		t.Run(reason, func(t *testing.T) {
			x, chat, q := editChat(t)
			n, size := worker.MaxItems, 1
			if reason == "total" {
				n, size = 1, maxTurnBytes
			}
			x.tr.mu.Lock()
			x.tr.staged = make([]internalStaged, n)
			x.tr.staged[0].att.Data = make([]byte, size)
			x.tr.rebuildItemsLocked()
			x.tr.mu.Unlock()
			x.must(editRequest(chat, q))
			req := fmt.Sprintf("attach:[%q]", fileURL(x.note("extra.txt", "x")))
			var r attachReply
			if err := json.Unmarshal([]byte(x.h.mustCall(t, req)), &r); err != nil || len(r.Items) != 0 || len(r.Rejected) != 1 || r.Rejected[0].Reason != reason {
				t.Fatalf("attach: %+v %v", r, err)
			}
		})
	}
}

func TestLeavingEndsTheEdit(t *testing.T) {
	for _, action := range []string{"chat-open", "chat-new", "chat-carry", "delete", "delete-all", "logout"} {
		t.Run(action, func(t *testing.T) {
			x, chat, q := editChat(t)
			draft := x.draft()
			thumb := thumbPathOf(t, draft[0])
			x.must(editRequest(chat, q))
			req := action
			switch action {
			case "chat-open":
				req += ":" + x.old(x.tr.worker, "other", "other", "answer")
			case "delete":
				req = x.idsJSON("chat-delete:", []string{chat}, nil)
			case "delete-all":
				req = x.deleteAll()
			}
			v := x.editView(req)
			if v.Editing != nil || v.Carried || len(v.Items) != 0 || v.Chat == chat {
				t.Errorf("left: %+v", v)
			}
			if action == "logout" || strings.HasPrefix(action, "delete") {
				x.tr.mu.Lock()
				bytes := x.tr.stagedBytesLocked()
				x.tr.mu.Unlock()
				if _, err := os.Stat(thumb); !os.IsNotExist(err) || bytes != 0 {
					t.Fatalf("draft retained: %v, %d bytes", err, bytes)
				}
				return
			}
			if got := x.editView("chat-open:" + chat); got.Editing != nil || !slices.Equal(got.Items, draft) {
				t.Fatalf("back: %+v", got)
			}
		})
	}
}

func TestEditRefusals(t *testing.T) {
	x, chat, q := editChat(t)
	other := x.old(x.tr.worker, "other", "other", "answer")
	locked := x.old("gone", "bad", "locked", "answer")
	_, voice, err := x.tr.hist.BeginTurn(chat, "m", "", "", []history.Item{{Name: "v.wav", Kind: "audio"}})
	if err != nil {
		t.Fatal(err)
	}
	x.must("chat-open:" + chat)
	draft := x.draft()
	refuse := func(req string) {
		t.Helper()
		before := x.state()
		if _, name := x.call(req); name != "InvalidEdit" {
			t.Errorf("%s: %q", req, name)
		}
		after := x.editView("poll:0:0")
		if after.Editing != nil || !slices.Equal(after.Items, before.Items) || after.Rev <= before.Rev {
			t.Errorf("bad refusal for %s", req)
		}
	}
	for _, req := range []string{"edit:{}", editRequest(chat, q+1), editRequest(chat, voice), editRequest(other, q), editRequest(chat, 999)} {
		refuse(req)
	}
	if !slices.Equal(x.state().Items, draft) {
		t.Error("lost draft")
	}
	x.must(x.idsJSON("chat-archive:", []string{chat}, map[string]any{"On": true}))
	refuse(editRequest(chat, q))
	x.must("chat-open:" + locked)
	refuse(editRequest(locked, q))
	x.silent()
}

func TestEditIsOneTurn(t *testing.T) {
	x, chat, q := editChat(t)
	draft := x.draft()
	x.must(editRequest(chat, q))
	x.attach(x.note("send.txt", "new"))
	text := "  corrected\n📎 words  "
	token := x.sendEdit(q, text)
	if m := x.expect("send", ""); m.Text != text || len(m.Items) != 1 || m.Items[0].Name != "send.txt" {
		t.Fatalf("worker: %+v", m)
	}
	v := x.editView("poll:0:0")
	if v.Editing != nil || v.Turn.Token != token || v.Turn.State != "sent" || v.Used != 1 || !slices.Equal(v.Items, draft) {
		t.Errorf("sent: %+v", v)
	}
	x.event("delta", "ok")
	x.event("done", "")
	_, ms := x.stored(chat)
	if len(ms) != 4 || !ms[0].Edited || ms[2].Edited || ms[2].Text != text || ms[3].Text != "ok" {
		t.Errorf("history: %+v", ms)
	}
	if !slices.Equal(x.must("edit-end").Items, draft) {
		t.Error("restored twice")
	}
	x.silent()
}

type fullEditStore struct{ histStore }

func (fullEditStore) BeginEdit(string, string, string, string, []history.Item, int) (string, int, error) {
	return "", 0, history.ErrFull
}

func TestRefusedEditLeavesNoMark(t *testing.T) {
	for _, cause := range []string{"cancel", "worker", "write", "vanished", "full", "open"} {
		t.Run(cause, func(t *testing.T) {
			x, chat, q := editChat(t)
			draft := x.draft()
			before := x.must(editRequest(chat, q))
			reason := "worker"
			switch cause {
			case "cancel", "worker":
				if cause == "cancel" {
					reason = "cancelled"
				}
				x.tr.turnStep = func(step string) {
					if step == "recorded" {
						if cause == "cancel" {
							x.tr.handleCancel()
						} else {
							x.tr.failSession("transport")
						}
					}
				}
			case "write":
				x.h.pr.Close()
			case "vanished":
				reason = "history"
				if err := os.Remove(chatFile(t, x.dir, chat)); err != nil {
					t.Fatal(err)
				}
			case "full":
				reason = "full"
				x.tr.hist = fullEditStore{x.tr.hist}
			case "open":
				reason = "open"
				x.tr.held = ""
			}
			token := x.sendEdit(q, "correction")
			if cause == "open" {
				x.expect("open", "sess-first")
				x.event("open-failed", "gone")
			}
			x.refused(token, reason)
			x.tr.histMu.Lock()
			x.tr.histMu.Unlock()
			v := x.editView("poll:0:0")
			if v.Used != 0 || v.Editing == nil || v.Editing.Message != q || len(v.Items) != 0 || v.Rev <= before.Rev {
				t.Errorf("refusal: %+v", v)
			}
			if cause != "vanished" {
				_, ms := x.stored(chat)
				if ms[0].Edited {
					t.Error("refusal left a mark on disk")
				}
			}
			if got := x.must("edit-end").Items; !slices.Equal(got, draft) {
				t.Errorf("restored: %+v", got)
			}
			x.silent()
		})
	}
}

type editPage struct {
	CanEdit bool
	Next    string
	Reset   bool
	Blocks  []struct {
		Message, Edits   int
		Editable, Edited bool
	}
}

func (x *histHarness) editPage(cursor string) editPage {
	x.t.Helper()
	var p editPage
	raw := x.h.mustCall(x.t, "poll:"+cursor)
	if err := json.Unmarshal([]byte(raw), &p); err != nil {
		x.t.Fatal(err)
	}
	return p
}

func TestMarkReachesAPageAlreadyShown(t *testing.T) {
	x, chat, q := editChat(t)
	before := x.state()
	x.must(editRequest(chat, q))
	x.sendEdit(q, "new")
	x.expect("send", "")
	x.event("done", "")
	for range 2 {
		p := x.editPage(fmt.Sprintf("%d:%s", before.View, before.Next))
		if p.Reset || len(p.Blocks) != 2 || p.Blocks[0].Edits != q || p.Blocks[0].Edited || p.Blocks[0].Message == q {
			t.Errorf("increment: %+v", p)
		}
	}
	for range 2 {
		p := x.editPage("0:0")
		if len(p.Blocks) != 4 || !p.Blocks[0].Edited || p.Blocks[2].Edited {
			t.Errorf("full: %+v", p)
		}
		x.must("chat-open:" + chat)
	}
}

func TestEditableAndLegacyBytes(t *testing.T) {
	x := newHistHarness(t, 0, nil)
	x.must("send:typed")
	x.expect("send", "")
	v := x.state()
	want := fmt.Sprintf(`{"State":"streaming","Model":"fixture","Used":1,"Items":[],"ShareAccepted":false,"View":1,"Chat":%q,"Title":"typed","Live":%q,"Access":"open","Rev":1,"Turn":{"State":"sent"},"Run":%q,"Next":"1:0","More":false,"Blocks":[{"ID":1,"Conversation":1,"Role":"user","Kind":"text","Text":"typed","Message":2}]}`, v.Chat, v.Chat, v.Run)
	for range 2 {
		for _, req := range []string{"poll:0:0", "poll:1:0:0"} {
			if got := x.h.mustCall(t, req); got != want {
				t.Fatalf("legacy page changed: %s", got)
			}
		}
		if p := x.editPage("edit:1:0:0"); len(p.Blocks) != 1 || !p.Blocks[0].Editable || !p.CanEdit {
			t.Fatalf("live question: %+v", p)
		}
	}
	x.must(editRequest(v.Chat, 2))
	for _, req := range []string{"send:wait", fmt.Sprintf(`turn:{"Text":"wait","Chat":%q,"Edits":2}`, v.Chat)} {
		if _, err := x.call(req); err != "InvalidTurn" {
			t.Fatal("sent during answer")
		}
	}
	x.event("done", "")
	if x.editView("poll:0:0").Editing == nil {
		t.Fatal("answer ended the edit")
	}
	x.must("edit-end")
	x.must(x.idsJSON("chat-archive:", []string{v.Chat}, map[string]any{"On": true}))
	if p := x.editPage("edit:0:0"); !p.Blocks[0].Editable || p.CanEdit {
		t.Error("archived")
	}
	x.must("chat-open:" + v.Chat)
	if p := x.editPage("edit:0:0"); !p.Blocks[0].Editable || p.CanEdit {
		t.Error("reopened archived")
	}
	x.must(x.idsJSON("chat-archive:", []string{v.Chat}, map[string]any{"On": false}))
	if p := x.editPage("edit:0:0"); !p.Blocks[0].Editable || !p.CanEdit {
		t.Error("unarchived")
	}
	locked := x.old("gone", "other", "old", "answer")
	x.must("chat-open:" + locked)
	if p := x.editPage("edit:0:0"); !p.Blocks[0].Editable || p.CanEdit {
		t.Error("read-only")
	}
}

func TestEditableOnlyOnLastTextBlock(t *testing.T) {
	x, chat, _ := editChat(t)
	for _, text := range []string{strings.Repeat("x", trialRowLimit), ""} {
		if _, _, err := x.tr.hist.BeginTurn(chat, "m", "", text, []history.Item{{Kind: "audio", Name: "v.wav"}}); err != nil {
			t.Fatal(err)
		}
	}
	x.must("chat-open:" + chat)
	p := x.editPage("edit:0:0")
	for i, b := range p.Blocks {
		if b.Editable != (i == 0 || i == 3) {
			t.Errorf("block %d: %+v", i, b)
		}
	}
}

func TestEditWhileWorkerChanges(t *testing.T) {
	for _, phase := range []string{"idle", "writing", "sent", "reset"} {
		t.Run(phase, func(t *testing.T) {
			x, chat, q := editChat(t)
			draft := x.draft()
			x.must(editRequest(chat, q))
			switch phase {
			case "idle":
				x.tr.failSession("transport")
				if v := x.editView("poll:0:0"); v.Editing == nil || len(v.Items) != 0 {
					t.Fatalf("lost edit: %+v", v)
				}
			case "writing":
				x.clog()
				x.sendEdit(q, "new")
				x.writing()
				x.must("chat-new")
				x.must("chat-open:" + chat)
				if x.editPage("0:0").Blocks[0].Edited {
					t.Error("marked before delivery")
				}
				x.h.pr.Close()
				x.until("failed", func(v chatReply) bool { return v.Live == "" })
				if x.editPage("0:0").Blocks[0].Edited {
					t.Error("marked after failed write")
				}
			case "sent":
				x.sendEdit(q, "new")
				x.expect("send", "")
				x.tr.failSession("transport")
				if v := x.editView("poll:0:0"); v.Editing != nil || v.Used != 1 || !x.editPage("0:0").Blocks[0].Edited {
					t.Errorf("lost sent edit: %+v", v)
				}
			case "reset":
				x.must("edit-end")
				x.must("detach:" + draft[0].ID)
				x.must("detach:" + draft[1].ID)
				x.must("send:different")
				x.expect("send", "")
				draft = x.draft()
				x.must(editRequest(chat, q))
				x.event("interrupted", "session")
				before := x.state()
				if v := x.editView("reset"); v.Editing != nil || len(v.Items) != 0 {
					t.Error("reset kept edit or carried draft")
				}
				x.expect("reset", "")
				x.event("ready", "fixture")
				x.expect("open", "")
				x.event("opened", "next")
				after := x.state()
				if before.View != after.View || len(after.Blocks) != len(before.Blocks)+1 || !slices.Equal(before.Blocks, after.Blocks[:len(before.Blocks)]) || !strings.Contains(after.Blocks[len(before.Blocks)].Text, "Phiên mới") {
					t.Errorf("page reset: %+v", after)
				}
				x.must("chat-open:" + chat)
			}
			if got := x.must("edit-end").Items; !slices.Equal(got, draft) {
				t.Error("lost draft")
			}
		})
	}
}

func TestEditMovesWithTheTurn(t *testing.T) {
	x, chat, q := editChat(t)
	draft := x.draft()
	x.tr.sup = newSupervisor(ReleaseAfter)
	x.tr.sup.state, x.tr.sup.run, x.tr.pipeRun = runOn, 1, 1
	x.must(editRequest(chat, q))
	x.tr.mu.Lock()
	held := x.tr.inUseLocked()
	x.tr.mu.Unlock()
	if !held {
		t.Error("putting a draft aside released its run")
	}
	before := x.state()
	token := x.sendEdit(q, "corrected")
	x.expect("send", "")
	x.event("cli-gone", "")
	x.tr.mu.Lock()
	x.tr.sup.state, x.tr.sup.run, x.tr.opening.run = runOn, 2, 2
	x.tr.mu.Unlock()
	x.tr.pipeMu.Lock()
	x.tr.pipeRun = 2
	x.tr.pipeMu.Unlock()
	x.event("opened", "sess-first")
	if m := x.expect("send", ""); m.Text != "corrected" || len(m.Items) != 0 {
		t.Fatal("wrong replacement")
	}
	x.event("done", "")
	v := x.editView("poll:0:0")
	_, ms := x.stored(chat)
	if v.Used != 1 || v.Turn.Token != token || v.Editing != nil || !slices.Equal(v.Items, draft) || len(ms) != 4 || !ms[0].Edited || x.editPage(before.Next).Blocks[0].Edits != q {
		t.Fatalf("after move: %+v %+v", v, ms)
	}
	x.silent()
}

func TestEditSurvivesReloadAndRespectsArchive(t *testing.T) {
	x, chat, q := editChat(t)
	draft := x.draft()
	x.must(editRequest(chat, q))
	if v := x.editView("chat-open:" + chat); v.Editing == nil || v.Editing.Message != q || v.Editing.Text != nil || len(v.Items) != 0 {
		t.Error("reopening the same chat lost the edit")
	}
	x.must(editRequest(chat, q))
	x.must(x.idsJSON("chat-archive:", []string{chat}, map[string]any{"On": true}))
	for _, req := range []string{"send:edited", fmt.Sprintf(`turn:{"Text":"edited","Chat":%q,"Edits":%d}`, chat, q)} {
		if _, name := x.call(req); name != "InvalidTurn" {
			t.Errorf("sent to archive: %s", name)
		}
	}
	if v := x.editView("poll:0:0"); v.Editing == nil || v.Used != 0 {
		t.Error("archive refusal lost edit")
	}
	if got := x.must("edit-end").Items; !slices.Equal(got, draft) {
		t.Fatal("lost draft")
	}
}

func TestEditSignOutDuringWrite(t *testing.T) {
	x, chat, q := editChat(t)
	draft := x.draft()
	thumb := thumbPathOf(t, draft[0])
	x.must(editRequest(chat, q))
	x.clog()
	x.sendEdit(q, "replacement")
	x.writing()
	v := x.editView("logout")
	x.h.pr.Close()
	if v.Editing != nil || v.Turn.State != turnRefused || !strings.Contains(onDisk(t, x.dir), `"unsent":true`) {
		t.Errorf("sign-out left an edit in history: %+v", v)
	}
	if _, err := os.Stat(thumb); !os.IsNotExist(err) {
		t.Errorf("thumbnail retained: %v", err)
	}
}

func TestEditDraftOrderWhenWriteFailsAfterLeaving(t *testing.T) {
	x, chat, q := editChat(t)
	draft := x.draft()
	x.must(editRequest(chat, q))
	extra := x.attach(x.note("correction.txt", "new")).Items
	x.clog()
	x.sendEdit(q, "replacement")
	x.writing()
	x.must("chat-new")
	x.h.pr.Close()
	x.until("failed", func(v chatReply) bool { return v.Live == "" })
	if got := x.must("chat-open:" + chat).Items; !slices.Equal(got, append(draft, extra...)) {
		t.Fatalf("draft reordered: %+v", got)
	}
}

func TestEditParkedBeforeFirstWrite(t *testing.T) {
	for _, outcome := range []string{"sent", "cancel", "broken"} {
		t.Run(outcome, func(t *testing.T) {
			x, chat, q := editChat(t)
			draft := x.draft()
			x.tr.sup = newSupervisor(ReleaseAfter)
			x.tr.sup.state, x.tr.sup.run, x.tr.pipeRun = runOn, 1, 1
			x.tr.turnStep = func(step string) {
				if step == "recorded" {
					x.event("cli-gone", "")
				}
			}
			x.must(editRequest(chat, q))
			v := x.editView(fmt.Sprintf(`turn:{"Chat":%q,"Edits":%d,"Text":"again"}`, chat, q))
			if v.Editing == nil || v.Used != 0 || v.Turn.State != turnOpening || len(v.Items) != 0 || x.editPage("0:0").Blocks[0].Edited {
				t.Error("published before a worker had the message")
			}
			if outcome == "cancel" {
				x.must("cancel")
			} else {
				x.tr.mu.Lock()
				x.tr.sup.state, x.tr.sup.run, x.tr.opening.run = runOn, 2, 2
				x.tr.mu.Unlock()
				x.tr.pipeMu.Lock()
				x.tr.pipeRun = 2
				x.tr.pipeMu.Unlock()
				if outcome == "broken" {
					x.h.pr.Close()
				}
				x.event("opened", "sess-second")
				if outcome == "sent" {
					if m := x.expect("send", ""); m.Text != "again" || len(m.Items) != 0 {
						t.Fatal(m)
					}
					x.event("done", "")
				}
			}
			x.until("settled", func(v chatReply) bool { return v.Live == "" })
			v = x.editView("poll:0:0")
			_, ms := x.stored(chat)
			sent := outcome == "sent"
			wantUsed := 0
			if sent {
				wantUsed = 1
				x.tr.mu.Lock()
				session := x.tr.session.ACP
				x.tr.mu.Unlock()
				if session != "sess-second" {
					t.Errorf("published in %q", session)
				}
			} else {
				reason := reasonWorker
				if outcome == "cancel" {
					reason = reasonCancelled
				}
				if v.Turn.State != turnRefused || v.Turn.Reason != reason {
					t.Errorf("parked refusal: %+v", v.Turn)
				}
			}
			if len(ms) != 4 || ms[0].Edited != sent || (v.Editing == nil) != sent || (v.Turn.State == turnSent) != sent || v.Used != wantUsed {
				t.Errorf("settled: %+v %+v", v, ms)
			}
			if !slices.Equal(x.must("edit-end").Items, draft) {
				t.Fatal("lost draft")
			}
		})
	}
}

func TestEditKeepsPendingAttachmentWithDraft(t *testing.T) {
	x, chat, q := editChat(t)
	x.tr.mu.Lock()
	tok := x.tr.beginReadLocked(chat)
	gen := x.tr.gen
	x.tr.mu.Unlock()
	defer x.tr.endRead(tok)
	x.must(editRequest(chat, q))
	var file attach.Item
	file.Name, file.Kind, file.Data = "draft.txt", "text", []byte("draft")
	if dropped, rej := x.tr.commitItem(gen, chat, tok, file, file.Name); dropped || rej != nil {
		t.Fatal("lost attachment")
	}
	if len(x.state().Items) != 0 {
		t.Error("file started before editing joined the correction")
	}
	if got := x.must("edit-end").Items; len(got) != 1 || got[0].Name != file.Name {
		t.Fatal("missing draft file")
	}
}

func TestInvalidEditTurnRefreshesList(t *testing.T) {
	x, chat, q := editChat(t)
	x.must(editRequest(chat, q))
	for req, want := range map[string]string{"send:": "InvalidTurn", fmt.Sprintf(`turn:{"Chat":%q,"Edits":%d,"Text":"new","Items":["missing"]}`, chat, q): "ItemsChanged"} {
		before := x.state()
		if _, name := x.call(req); name != want {
			t.Fatalf("error: %s", name)
		}
		if after := x.editView("poll:0:0"); after.Rev <= before.Rev || after.Editing == nil {
			t.Fatalf("refusal: %+v", after)
		}
	}
}

func TestCanEditFollowsAccessAtOldCursor(t *testing.T) {
	x, chat, q := editChat(t)
	first := x.editPage("edit:0:0")
	if !first.CanEdit || !first.Blocks[0].Editable {
		t.Error("initial pencil missing")
	}
	for _, archived := range []bool{true, false} {
		x.must(x.idsJSON("chat-archive:", []string{chat}, map[string]any{"On": archived}))
		page := x.editPage("edit:" + first.Next)
		if page.CanEdit == archived || len(page.Blocks) != 0 || page.Reset {
			t.Errorf("archived %t: %+v", archived, page)
		}
	}
	for _, req := range []string{"poll:0:0", editRequest(chat, q), "edit-end"} {
		raw := x.h.mustCall(t, req)
		if strings.Contains(raw, `"CanEdit"`) || strings.Contains(raw, `"Editable"`) {
			t.Errorf("leaked into %s: %s", req, raw)
		}
	}
}

func (x *histHarness) sendEdit(q int, text string) string {
	x.t.Helper()
	v := x.state()
	ids := make([]string, len(v.Items))
	for i, item := range v.Items {
		ids[i] = item.ID
	}
	req, token := x.turnRequest(text, v.Chat, ids)
	req = strings.TrimSuffix(req, "}") + fmt.Sprintf(`,"Edits":%d}`, q)
	if got := x.must(req); got.Turn.Token != token {
		x.t.Fatalf("wrong turn: %+v", got)
	}
	return token
}

func TestEditChecksBothScreens(t *testing.T) {
	for _, scenario := range []string{"switched", "cancelled", "other screen", "legacy send"} {
		t.Run(scenario, func(t *testing.T) {
			x, chat, q := editChat(t)
			_, second, err := x.tr.hist.BeginTurn(chat, "m", "", "another", nil)
			if err != nil {
				t.Fatal(err)
			}
			x.must("chat-open:" + chat)
			draft := x.draft()
			x.must(editRequest(chat, q))
			want := q
			switch scenario {
			case "switched":
				x.must(editRequest(chat, second))
				want = second
			case "cancelled":
				x.must("edit-end")
				want = 0
			}
			before := x.attach(x.note("new.txt", "new"))
			ids := make([]string, len(before.Items))
			for i, file := range before.Items {
				ids[i] = file.ID
			}
			req, _ := x.turnRequest("stale text", chat, ids)
			switch scenario {
			case "switched", "cancelled":
				req = strings.TrimSuffix(req, "}") + fmt.Sprintf(`,"Edits":%d}`, q)
			case "legacy send":
				req = "send:stale text"
			}
			if _, name := x.call(req); name != "InvalidTurn" {
				t.Fatalf("stale request returned %q", name)
			}
			after := x.editView("poll:edit:0:0")
			if after.Rev <= before.Rev {
				t.Error("stale edit did not refresh list")
			}
			if (want == 0) != (after.Editing == nil) || want != 0 && after.Editing.Message != want || !slices.Equal(after.Items, before.Items) || after.Used != 0 || after.Turn != before.Turn {
				t.Fatalf("draft changed: %+v", after)
			}
			if _, ms := x.stored(chat); len(ms) != 4 || ms[0].Edited || ms[2].Edited {
				t.Fatal(ms)
			}
			if got := x.must("edit-end").Items; !slices.Equal(got, append(draft, before.Items[len(before.Items)-1])) {
				t.Fatalf("restored: %+v", got)
			}
			x.silent()
		})
	}
}

func TestEditResetKeepsDraftThroughCarry(t *testing.T) {
	x, chat, q := editChat(t)
	draft := x.draft()
	x.must(editRequest(chat, q))
	x.tr.mu.Lock()
	x.tr.view.State = "interrupted"
	x.tr.mu.Unlock()
	x.must("reset")
	x.expect("reset", "")
	x.must("chat-carry")
	if got := x.must("chat-open:" + chat).Items; !slices.Equal(got, draft) {
		t.Fatalf("lost reset draft: %+v", got)
	}
}

func (x *histHarness) enableRecording() {
	x.tr.hasAudioCap, x.tr.view.CanRecord = true, true
	x.tr.microphoneCmd = func(context.Context, []string) string { return "mic" }
	x.tr.recorder = voice.New(fakeVoice(x.t, halfSecond+voiceHold), nil)
	x.t.Cleanup(x.tr.cancelVoice)
}

func TestEditRestoresRecordingStartedBeforeEdit(t *testing.T) {
	for _, action := range []string{"edit-end", "send", "reopen"} {
		t.Run(action, func(t *testing.T) {
			x, chat, q := editChat(t)
			x.enableRecording()
			voiceStart(t, x.h, .5)
			x.must(editRequest(chat, q))
			if got := x.must("rec-stop").Items; len(got) != 0 {
				t.Fatalf("recording joined edit: %+v", got)
			}
			x.tr.mu.Lock()
			x.tr.sup = newSupervisor(ReleaseAfter)
			x.tr.sup.state, x.tr.sup.run, x.tr.pipeRun = runOn, 1, 1
			x.tr.hearsLocked()
			x.tr.mu.Unlock()
			if v := x.state(); v.VoiceNotice != "" {
				t.Fatal("hidden clip warning")
			}
			switch action {
			case "edit-end":
				x.must("edit-end")
			case "send":
				x.sendEdit(q, "corrected")
				x.expect("send", "")
				x.event("done", "")
			case "reopen":
				x.must("chat-new")
				x.must("chat-open:" + chat)
			}
			if v := x.state(); len(v.Items) != 1 || v.Items[0].Kind != "audio" || v.VoiceNotice != "audio" {
				t.Fatalf("restored: %+v, warning %q", v.Items, v.VoiceNotice)
			}
		})
	}
}

func TestEditAsideFillsAllSlots(t *testing.T) {
	x, chat, q := editChat(t)
	x.enableRecording()
	x.tr.staged = make([]internalStaged, worker.MaxItems)
	x.tr.pasteCmd = func(context.Context) ([]byte, error) { return nil, os.ErrInvalid }
	x.must(editRequest(chat, q))
	for _, req := range []string{`mention:{"Folder":"missing","Rel":"a"}`, "paste"} {
		var v attachReply
		if err := json.Unmarshal([]byte(x.h.mustCall(t, req)), &v); err != nil || len(v.Rejected) != 1 || v.Rejected[0].Reason != "count" {
			t.Errorf("%s: %+v %v", req, v.Rejected, err)
		}
	}
	if _, name := x.call("rec-start"); name != "InvalidAction" {
		t.Errorf("recording: %q", name)
	}
}

func TestEditTakenBeforeCLIGone(t *testing.T) {
	x, chat, q := editChat(t)
	draft := x.draft()
	x.tr.sup = newSupervisor(ReleaseAfter)
	x.tr.sup.state, x.tr.sup.run, x.tr.pipeRun = runOn, 1, 1
	x.must(editRequest(chat, q))
	token := x.sendEdit(q, "correction")
	x.expect("send", "")
	x.event("cli-gone", "")
	x.tr.mu.Lock()
	x.tr.sup.state, x.tr.sup.run, x.tr.opening.run = runOn, 2, 2
	x.tr.mu.Unlock()
	x.event("open-failed", "gone")
	v := x.editView("poll:0:0")
	_, ms := x.stored(chat)
	if v.Editing != nil || v.Used != 1 || v.Turn.State != turnSent || v.Turn.Token != token || !slices.Equal(v.Items, draft) || v.Live != "" || !x.editPage("0:0").Blocks[0].Edited || len(ms) != 4 || !ms[0].Edited || ms[2].Text != "correction" || ms[3].Status != "interrupted" || ms[3].Unsent {
		t.Fatalf("lost sent edit: %+v %+v", v, ms)
	}
	x.silent()
}

func TestEditLeavesDuringWrite(t *testing.T) {
	x, chat, q := editChat(t)
	other, otherQ, _ := x.oldExact(x.tr.worker, "other", "other", "answer")
	if q != otherQ {
		t.Fatal("need matching message numbers")
	}
	x.must(editRequest(chat, q))
	x.clog()
	x.sendEdit(q, "correction")
	x.writing()
	x.must("chat-open:" + other)
	x.drain()
	x.until("sent", func(v chatReply) bool { return v.Turn.State == turnSent })
	x.event("done", "")
	p := x.editPage("0:0")
	if len(p.Blocks) != 2 || p.Blocks[0].Edited || p.Blocks[1].Edits != 0 {
		t.Errorf("marked other chat: %+v", p)
	}
	x.must("chat-open:" + chat)
	if !x.editPage("0:0").Blocks[0].Edited {
		t.Error("lost original mark")
	}
}

func TestEditPendingTurn(t *testing.T) {
	x, chat, q := editChat(t)
	x.tr.held = ""
	_, token := x.turn("new")
	x.expect("open", "sess-first")
	if _, name := x.call(editRequest(chat, q)); name != "InvalidEdit" {
		t.Errorf("edit during open: %q", name)
	}
	if v := x.editView("poll:0:0"); v.Editing != nil || v.Turn.Token != token || v.Turn.State != turnOpening {
		t.Errorf("pending: %+v", v)
	}
	x.must("cancel")
	x.event("opened", "sess-first")
}

func TestEditReopenDuringSecondWrite(t *testing.T) {
	x, chat, q := editChat(t)
	x.must(editRequest(chat, q))
	x.sendEdit(q, "first")
	x.expect("send", "")
	x.event("done", "")
	x.must(editRequest(chat, q))
	x.clog()
	x.sendEdit(q, "second")
	x.writing()
	x.must("chat-open:" + chat)
	if !x.editPage("0:0").Blocks[0].Edited {
		t.Error("hid earlier mark")
	}
	x.h.pr.Close()
	x.until("failed", func(v chatReply) bool { return v.Live == "" })
}

func TestEditAvailability(t *testing.T) {
	for _, why := range []string{"stopped", "full", "startAfresh", "workerGone"} {
		t.Run(why, func(t *testing.T) {
			x, chat, q := editChat(t)
			x.tr.sup = newSupervisor(ReleaseAfter)
			switch why {
			case "stopped":
				x.tr.sup.stopped = true
			case "full":
				x.tr.limit, x.tr.view.Used = 1, 1
			case "startAfresh":
				x.tr.startAfresh = true
			case "workerGone":
				x.tr.workerGone = true
			}
			if x.editPage("edit:0:0").CanEdit {
				t.Error("pencil enabled")
			}
			if _, name := x.call(editRequest(chat, q)); name != "InvalidEdit" {
				t.Errorf("edit: %q", name)
			}
		})
	}
}

func TestEditRejectsDamagedOrBlank(t *testing.T) {
	for _, why := range []string{"damaged", "blank"} {
		t.Run(why, func(t *testing.T) {
			x, chat, q := editChat(t)
			if why == "damaged" {
				f, err := os.OpenFile(chatFile(t, x.dir, chat), os.O_APPEND|os.O_WRONLY, 0)
				if err != nil {
					t.Fatal(err)
				}
				_, err = f.WriteString("broken\n")
				if closeErr := f.Close(); err != nil || closeErr != nil {
					t.Fatal(err, closeErr)
				}
				if meta, _ := x.stored(chat); !meta.Damaged {
					t.Fatal("expected damage")
				}
			} else {
				var err error
				_, q, err = x.tr.hist.BeginTurn(chat, "m", "", " \t ", []history.Item{{Name: "clip.wav", Kind: "audio"}})
				if err != nil {
					t.Fatal(err)
				}
			}
			if _, name := x.call(editRequest(chat, q)); name != "InvalidEdit" {
				t.Errorf("edit: %q", name)
			}
		})
	}
}

func TestEditAudioNotice(t *testing.T) {
	for _, action := range []string{"aside", "logout"} {
		t.Run(action, func(t *testing.T) {
			x, chat, q := editChat(t)
			x.enableRecording()
			voiceStart(t, x.h, .5)
			x.must("rec-stop")
			x.tr.mu.Lock()
			x.tr.sup = newSupervisor(ReleaseAfter)
			x.tr.sup.state, x.tr.sup.run, x.tr.pipeRun = runOn, 1, 1
			x.tr.hearsLocked()
			x.tr.mu.Unlock()
			if v := x.state(); v.VoiceNotice != "audio" || len(v.Items) != 1 {
				t.Fatalf("missing initial warning: %+v", v)
			}
			v := x.must(editRequest(chat, q))
			if action == "logout" {
				v = x.must("logout")
			}
			if v.VoiceNotice != "" || len(v.Items) != 0 {
				t.Fatalf("warning without clip: %q", v.VoiceNotice)
			}
		})
	}
}

func TestEditRefusedDuringWrite(t *testing.T) {
	x, chat, q := editChat(t)
	x.clog()
	_, token := x.turn("next")
	x.writing()
	_, name := x.call(editRequest(chat, q))
	x.drain()
	x.until("sent", func(v chatReply) bool { return v.Turn.Token == token && v.Turn.State == turnSent })
	x.event("done", "")
	if name != "InvalidEdit" || x.editView("poll:0:0").Editing != nil {
		t.Fatalf("edit while writing: %q", name)
	}
}

func TestEditsWithoutEdit(t *testing.T) {
	x, chat, q := editChat(t)
	req, _ := x.turnRequest("stale", chat, nil)
	req = strings.TrimSuffix(req, "}") + fmt.Sprintf(`,"Edits":%d}`, q)
	if _, name := x.call(req); name != "InvalidTurn" {
		t.Fatalf("turn without an edit: %q", name)
	}
}
