package broker

import (
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/godbus/dbus/v5"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/pref"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/worker"
)

type qaTpl struct{ Name, Prompt string }

func qaReq(prefix string, c chatReply, tok, text, qa string, edits int) string {
	ids := make([]string, len(c.Items))
	for i, s := range c.Items {
		ids[i] = s.ID
	}
	msg := struct {
		After, QuickAction string `json:",omitempty"`
		Text, Token, Chat  string
		Items              []string
		Edits              int `json:",omitempty"`
	}{Text: text, Items: ids, Token: tok, Chat: c.Chat, Edits: edits, QuickAction: qa}
	if prefix == "queue:" {
		msg.After = c.Turn.Token
	}
	b, _ := json.Marshal(msg)
	return prefix + string(b)
}
func qaTurn(r *cliRig, text, qa string, edits int) (string, string) {
	r.tokens++
	tok := fmt.Sprintf("qa-%d", r.tokens)
	return qaReq("turn:", r.state_(), tok, text, qa, edits), tok
}
func qaTurnReq(r *cliRig, text, qa string) string {
	req, _ := qaTurn(r, text, qa, 0)
	return req
}
func qaSend(r *cliRig, text, qa string, edits int) chatReply {
	req, tok := qaTurn(r, text, qa, edits)
	r.must(req)
	return r.sent(tok)
}
func qaHang(r *cliRig, text, qa string) (chatReply, string, func()) {
	arr, rel := r.agent.hang("session/prompt")
	req, tok := qaTurn(r, text, qa, 0)
	r.must(req)
	r.arrive(arr)
	return r.state_(), tok, rel
}
func qaSave(list ...qaTpl) string {
	b, _ := json.Marshal(map[string]any{"Templates": append([]qaTpl{}, list...)})
	return "quick-save:" + string(b)
}
func qaRaw(t *testing.T, r *cliRig, req string) string {
	t.Helper()
	raw, derr, err := r.dispatchTimed(req)
	if err != nil || derr != nil {
		t.Fatalf("%.40s: err=%v derr=%v", req, err, derr)
	}
	return raw
}
func qaTpls(t *testing.T, raw string) []qaTpl {
	t.Helper()
	var obj struct{ Templates *[]qaTpl }
	if err := json.Unmarshal([]byte(raw), &obj); err != nil || obj.Templates == nil {
		t.Fatalf("bad quick-action reply %q: err=%v", raw, err)
	}
	return *obj.Templates
}
func qaReject(t *testing.T, r *cliRig, want string, cases ...[2]string) {
	t.Helper()
	for _, tc := range cases {
		if _, name := r.call(tc[1]); name != want {
			t.Fatalf("%s: got %q, want %s", tc[0], name, want)
		}
	}
}
func qaNoLeak(t *testing.T, where, body string, secrets ...string) {
	t.Helper()
	for _, s := range secrets {
		if strings.Contains(body, s) {
			t.Fatalf("%s leaked %q", where, s)
		}
	}
}
func qaUsers(r *cliRig, chat string) (title string, users []string, firstID int) {
	meta, msgs := r.chatUI.stored(chat)
	for _, m := range msgs {
		if m.Role == "user" {
			users = append(users, m.Text)
			if firstID == 0 {
				firstID = m.ID
			}
		}
	}
	return meta.Title, users, firstID
}

func TestQuickActionTurnFileEditExportAndPlain(t *testing.T) {
	r := newCLIRig(t, newScriptAgent(t), "", onDesktop)
	qa1, qa2 := "Dịch sang tiếng Việt:\n\tgiữ nguyên thuật ngữ", "Phân tích ảnh"
	// Prefix worker once with QuickAction+"\n\n"+Text; keep title, poll, history, and desktop locks unchanged.
	got1 := qaSend(r, "Hello world", qa1, 0)
	if p := r.agent.allPrompts(); !slices.Equal(p, []string{qa1 + "\n\nHello world"}) {
		t.Fatalf("worker prompt = %q, want prefixed once", p)
	}
	chat, pollRaw := got1.Chat, qaRaw(t, r, "poll:0:0")
	assertDesktopLocksMap(t, pollRaw, decodeJSONMap(t, pollRaw))
	qaNoLeak(t, "poll/title/history", got1.Title+"\n"+pollRaw+"\n"+qaRaw(t, r, "poll:edit:0:0")+"\n"+qaRaw(t, r, "history:{}"), qa1, "Dịch sang", "Templates")
	// File-only sends instruction without trailing separator and keeps stored text empty (non-editable).
	r.must("share-accept")
	r.attach(t.TempDir(), "photo.png", string(testPNG(t, 4, 4)))
	qaSend(r, "", qa2, 0)
	var page trialPage
	_ = json.Unmarshal([]byte(qaRaw(t, r, "poll:edit:0:0")), &page)
	for _, b := range page.Blocks {
		if b.Role == "user" && strings.Contains(b.Text, "photo.png") && b.Editable {
			t.Fatalf("file-only quick-action message became editable")
		}
	}
	// Edit reads original text and never reapplies qa1; empty QuickAction and non-desktop stay plain.
	_, _, q1 := qaUsers(r, chat)
	var er editReply
	if _ = json.Unmarshal([]byte(qaRaw(t, r, editRequest(chat, q1))), &er); er.Editing == nil || er.Editing.Text == nil || *er.Editing.Text != "Hello world" {
		t.Fatalf("edit readback = %+v", er.Editing)
	}
	qaSend(r, "Hello revised", "", q1)
	r.must(fmt.Sprintf(`turn:{"Text":"Plain note","Items":[],"Token":"qa-plain","Chat":%q,"QuickAction":""}`, chat))
	r.sent("qa-plain")
	if p, want := r.agent.allPrompts(), []string{qa1 + "\n\nHello world", qa2, "Hello revised", "Plain note"}; !slices.Equal(p, want) {
		t.Fatalf("worker prompts = %q, want %q", p, want)
	}
	// Recall reopen, stored history/disk/log, Markdown export, and non-desktop plain send stay unmutated.
	r.must("chat-new")
	r.must("chat-open:" + chat)
	title, users, _ := qaUsers(r, chat)
	qaNoLeak(t, "recall/disk/log", qaRaw(t, r, "poll:edit:0:0")+"\n"+title+"\n"+onDisk(t, r.dir)+"\n"+strings.Join(r.log(), "\n"), qa1, qa2)
	if !slices.Equal(users, []string{"Hello world", "", "Hello revised", "Plain note"}) {
		t.Fatalf("stored user texts mutated: %q", users)
	}
	mdPath := filepath.Join(t.TempDir(), "chat.md")
	r.exported(mdReq(mdPath, chat))
	r.until("exported", func(chatReply) bool { return r.exportState() == "done" })
	exp, err := os.ReadFile(mdPath)
	if err != nil || !strings.Contains(string(exp), "Hello world") || !strings.Contains(string(exp), "Hello revised") {
		t.Fatalf("export missing original text: err=%v", err)
	}
	qaNoLeak(t, "export", string(exp), qa1, qa2)
	nd := newCLIRig(t, newScriptAgent(t), "")
	if nd.answer("Plain non-desktop"); !slices.Equal(nd.agent.allPrompts(), []string{"Plain non-desktop"}) {
		t.Fatalf("non-desktop plain send = %q", nd.agent.allPrompts())
	}
}

func TestQuickActionQueueAutoHeldAndDrop(t *testing.T) {
	r := newCLIRig(t, newScriptAgent(t), "", onDesktop)
	// Automatic release snapshots per-item instructions; drop restores original text only.
	cur, _, rel := qaHang(r, "T1", "QA-1")
	qRaw := qaRaw(t, r, qaReq("queue:", cur, "q1", "Q1", "QA-2", 0)) + qaRaw(t, r, qaReq("queue:", cur, "q2", "Q2", "", 0)) + qaRaw(t, r, qaReq("queue:", cur, "q3", "Q3", "QA-DROP", 0))
	dropRaw := qaRaw(t, r, "queue-drop:q3")
	qaNoLeak(t, "queue/poll/drop", qRaw+qaRaw(t, r, "poll:edit:0:0")+dropRaw, "QA-1", "QA-2", "QA-DROP")
	var dropped queueReply
	if _ = json.Unmarshal([]byte(dropRaw), &dropped); dropped.Dropped == nil || dropped.Dropped.Text != "Q3" {
		t.Fatalf("queue-drop = %s, want original Q3", dropRaw)
	}
	rel()
	chat := r.sent("q2").Chat
	// Held queue after cancel keeps distinct snapshotted instructions across queue-send.
	cur2, _, rel2 := qaHang(r, "Stop", "")
	r.must(qaReq("queue:", cur2, "h1", "H1", "QA-H1", 0))
	r.must(qaReq("queue:", cur2, "h2", "H2", "QA-H2", 0))
	r.must("cancel")
	rel2()
	r.until("queue held", func(c chatReply) bool { return c.State == "ready" && r.queueView("poll:edit:0:0").QueueHeld })
	if len(r.agent.allPrompts()) != 4 {
		t.Fatalf("held queue sent early: %q", r.agent.allPrompts())
	}
	r.must("queue-send")
	r.sent("h2")
	if p, want := r.agent.allPrompts(), []string{"QA-1\n\nT1", "QA-2\n\nQ1", "Q2", "Stop", "QA-H1\n\nH1", "QA-H2\n\nH2"}; !slices.Equal(p, want) {
		t.Fatalf("queued worker prompts = %q, want %q", p, want)
	}
	qaNoLeak(t, "queued disk/log", onDisk(t, r.dir)+"\n"+strings.Join(r.log(), "\n"), "QA-1", "QA-2", "QA-DROP", "QA-H1", "QA-H2")
	if _, users, _ := qaUsers(r, chat); !slices.Equal(users, []string{"T1", "Q1", "Q2", "Stop", "H1", "H2"}) {
		t.Fatalf("stored user messages = %q", users)
	}
}

func TestQuickActionTurnValidationAndBoundaries(t *testing.T) {
	// Reject blank text w/o file, bad QuickAction, or combined > InputLimit BEFORE accepting/history/consuming items.
	r := newCLIRig(t, newScriptAgent(t), "", onDesktop)
	qaReject(t, r, "InvalidTurn", [2]string{"blank-empty", qaTurnReq(r, "", "Tóm tắt")}, [2]string{"blank-ws", qaTurnReq(r, " \t\n ", "Tóm tắt")})
	r.must("share-accept")
	r.attach(t.TempDir(), "keep.png", string(testPNG(t, 4, 4)))
	maxQA, maxText := strings.Repeat("á", 512), strings.Repeat("x", worker.InputLimit-1026)
	badTurns := [][2]string{{"turn-utf8", fmt.Sprintf(`turn:{"QuickAction":"bad`+"\xff"+`","Text":"ok","Items":[%q],"Token":"qa-utf8","Chat":""}`, r.state_().Items[0].ID)}}
	for _, tc := range [][3]string{{"qa-blank", "ok", "   "}, {"qa-ws", "ok", "\t\n "}, {"qa-nul", "ok", "a\x00b"}, {"qa-cr", "ok", "a\rb"}, {"qa-esc", "ok", "a\x1bb"}, {"qa-1025", "ok", maxQA + "a"}, {"combined-4097", maxText + "x", maxQA}} {
		badTurns = append(badTurns, [2]string{tc[0], qaTurnReq(r, tc[1], tc[2])})
	}
	qaReject(t, r, "InvalidTurn", badTurns...)
	if r.started() != 0 || len(r.chats()) != 0 || len(r.state_().Items) != 1 {
		t.Fatalf("rejected turns mutated state: starts=%d chats=%d items=%d", r.started(), len(r.chats()), len(r.state_().Items))
	}
	qaSend(r, maxText, maxQA, 0)
	if p := r.agent.allPrompts(); len(p) != 1 || p[0] != maxQA+"\n\n"+maxText || len(p[0]) != worker.InputLimit {
		t.Fatalf("exact 4096 combined prompt failed: %d prompts", len(p))
	}
	// Queue enforces limits without consuming staged items; non-desktop rejects QuickAction on turn/queue.
	_, tokHold, rel := qaHang(r, "hold", "")
	r.attach(t.TempDir(), "qkeep.png", string(testPNG(t, 4, 4)))
	cur := r.state_()
	qaReject(t, r, "InvalidTurn", [2]string{"q-blank", qaReq("queue:", cur, "qb1", "ok", "  ", 0)}, [2]string{"q-nul", qaReq("queue:", cur, "qb2", "ok", "a\x00b", 0)}, [2]string{"q-4097", qaReq("queue:", cur, "qb3", maxText+"x", maxQA, 0)})
	if got := r.queueView("poll:edit:0:0"); len(got.Items) != 1 || len(got.Queue) != 0 {
		t.Fatalf("bad queue mutated state: items=%d queue=%d", len(got.Items), len(got.Queue))
	}
	rel()
	r.sent(tokHold)
	nd := newCLIRig(t, newScriptAgent(t), "")
	qaReject(t, nd, "InvalidTurn", [2]string{"nd-turn", qaTurnReq(nd, "ok", "Tóm tắt")})
	ndCur, ndTok, ndRel := qaHang(nd, "plain", "")
	qaReject(t, nd, "InvalidTurn", [2]string{"nd-queue", qaReq("queue:", ndCur, "ndq", "ok", "Tóm tắt", 0)})
	ndRel()
	nd.sent(ndTok)
}

func TestQuickActionTemplatesLibraryAndLimits(t *testing.T) {
	// Non-desktop refuses template verbs; untrusted D-Bus sender gets AccessDenied.
	qaReject(t, newCLIRig(t, newScriptAgent(t), ""), "InvalidAction", [2]string{"nd-list", "quick-list"}, [2]string{"nd-save", qaSave()})
	stateDir, agent := t.TempDir(), newScriptAgent(t)
	open := func() *cliRig {
		return newCLIRig(t, agent, stateDir, onDesktop, func(c *Config) { c.Owner = func(s dbus.Sender) bool { return s == ":1.ui" } })
	}
	r1 := open()
	for _, req := range []string{"quick-list", qaSave(qaTpl{"X", "Y"})} {
		if raw, derr := r1.tr.Dispatch(":1.other", req); derr == nil || derr.Name != "org.freedesktop.DBus.Error.AccessDenied" || raw != "" {
			t.Fatalf("untrusted %s: raw=%q derr=%v, want AccessDenied", req, raw, derr)
		}
	}
	// Separate 0600 file under stateDir/island-ai, trial.json intact, no CLI start or poll/log leak.
	r1.must("share-accept")
	sub := filepath.Join(stateDir, "island-ai")
	trialBefore, _ := os.ReadFile(filepath.Join(sub, "trial.json"))
	before, _ := filepath.Glob(filepath.Join(sub, "*"))
	initRaw, savedRaw, listedRaw := qaRaw(t, r1, "quick-list"), qaRaw(t, r1, qaSave(qaTpl{"  Dịch nhanh  ", "QA_TPL_1\n\tgiữ"}, qaTpl{"Tóm tắt", "QA_TPL_2"})), qaRaw(t, r1, "quick-list")
	wantCreated := []qaTpl{{"Dịch nhanh", "QA_TPL_1\n\tgiữ"}, {"Tóm tắt", "QA_TPL_2"}}
	if len(qaTpls(t, initRaw)) != 0 || !slices.Equal(qaTpls(t, savedRaw), wantCreated) || savedRaw != listedRaw || r1.started() != 0 || len(agent.allPrompts()) != 0 {
		t.Fatalf("save/list mismatch or side effect: init=%s saved=%s listed=%s starts=%d", initRaw, savedRaw, listedRaw, r1.started())
	}
	qaNoLeak(t, "poll/log", qaRaw(t, r1, "poll:0:0")+qaRaw(t, r1, "poll:edit:0:0")+strings.Join(r1.log(), "\n"), "Dịch nhanh", "QA_TPL_1", "QA_TPL_2", "Templates")
	after, _ := filepath.Glob(filepath.Join(sub, "*"))
	var tplPath string
	for _, p := range after {
		if !slices.Contains(before, p) {
			tplPath = p
		}
	}
	if fi, err := os.Lstat(tplPath); len(after) != len(before)+1 || err != nil || !fi.Mode().IsRegular() || fi.Mode().Perm() != 0o600 {
		t.Fatalf("separate 0600 template file missing: path=%q err=%v fi=%v", tplPath, err, fi)
	}
	// Max 12 templates (48 codepoints Name, 1024 UTF-8 bytes Prompt) fit bus; bad saves preserve prior data.
	full := make([]qaTpl, 12)
	for i := range full {
		full[i] = qaTpl{fmt.Sprintf("Mẫu %02d ", i) + strings.Repeat("ế", 41), strings.Repeat("a", 1018) + "\n\t\"\\<>"}
	}
	full[0] = qaTpl{strings.Repeat("ế", 48), strings.Repeat("á", 512)}
	edited := []qaTpl{{"Tóm tắt ngắn", "QA_TPL_2B"}, {"Dịch nhanh", "QA_TPL_1"}}
	if !slices.Equal(qaTpls(t, qaRaw(t, r1, qaSave(full...))), full) || !slices.Equal(qaTpls(t, qaRaw(t, r1, qaSave(edited...))), edited) {
		t.Fatalf("12 max templates or edit mismatch")
	}
	bad := [][2]string{
		{"list-extra", "quick-list:extra"}, {"bad-json", "quick-save:{"}, {"array", "quick-save:[]"}, {"empty-obj", "quick-save:{}"},
		{"null-list", `quick-save:{"Templates":null}`}, {"trailing", `quick-save:{"Templates":[]} x`}, {"extra-top", `quick-save:{"Templates":[],"Extra":1}`},
		{"extra-item", `quick-save:{"Templates":[{"Name":"A","Prompt":"B","Role":"system"}]}`}, {"bad-utf8", `quick-save:{"Templates":[{"Name":"Bad","Prompt":"x` + "\xff" + `"}]}`},
		{"oversized", `quick-save:{"Templates":[]` + strings.Repeat(" ", replyLimit+100) + `}`}, {"over-12", qaSave(append(slices.Clone(full), qaTpl{"Extra", "p"})...)},
		{"dup-trim", qaSave(qaTpl{"Dup", "a"}, qaTpl{"  Dup  ", "b"})},
	}
	for i, x := range []qaTpl{{"", "a"}, {"   ", "a"}, {"A\nB", "a"}, {"A\rB", "a"}, {"A\tB", "a"}, {"A\x00B", "a"}, {strings.Repeat("ế", 49), "a"}, {"OK", ""}, {"OK", " \t\n "}, {"OK", "a\x00b"}, {"OK", "a\rb"}, {"OK", "a\x1bb"}, {"OK", strings.Repeat("á", 512) + "a"}} {
		bad = append(bad, [2]string{fmt.Sprintf("bad-item-%d", i), qaSave(x)})
	}
	qaReject(t, r1, "InvalidAction", bad...)
	if !slices.Equal(qaTpls(t, qaRaw(t, r1, "quick-list")), edited) {
		t.Fatalf("prior templates changed after failed saves")
	}
	r1.quit()
	<-r1.code
	// Restart keeps prior list, delete-all works, symlink reads are refused, existing prefs stay intact.
	r2 := open()
	if got := qaTpls(t, qaRaw(t, r2, "quick-list")); !slices.Equal(got, edited) || r2.started() != 0 || len(qaTpls(t, qaRaw(t, r2, qaSave()))) != 0 {
		t.Fatalf("restart/delete-all failed: got=%+v starts=%d", got, r2.started())
	}
	r2.quit()
	<-r2.code
	outside, outsideBody := filepath.Join(t.TempDir(), "secret.json"), []byte(`{"Templates":[{"Name":"SymlinkLeak","Prompt":"secret"}]}`)
	_ = os.Remove(tplPath)
	if err := os.WriteFile(outside, outsideBody, 0o600); err != nil || os.Symlink(outside, tplPath) != nil {
		t.Fatalf("setup symlink: %v", err)
	}
	r3 := open()
	if raw, derr, err := r3.dispatchTimed("quick-list"); err != nil || (derr == nil && len(qaTpls(t, raw)) != 0) {
		t.Fatalf("symlink quick-list: err=%v derr=%v raw=%s", err, derr, raw)
	} else {
		qaNoLeak(t, "symlink quick-list", raw, "SymlinkLeak", "secret")
	}
	_, _, _ = r3.dispatchTimed(qaSave(qaTpl{"After", "safe"}))
	afterOut, _ := os.ReadFile(outside)
	trialAfter, _ := os.ReadFile(filepath.Join(sub, "trial.json"))
	if p, err := pref.Load(stateDir); err != nil || !p.ShareAccepted || !bytes.Equal(trialAfter, trialBefore) || !bytes.Equal(afterOut, outsideBody) {
		t.Fatalf("prefs or symlink target damaged: pref=%+v err=%v", p, err)
	}
}

func TestQuickActionRejectsUnicodeLineSeparatorsInName(t *testing.T) {
	stateDir := t.TempDir()
	r := newCLIRig(t, newScriptAgent(t), stateDir, onDesktop)
	want := []qaTpl{{"Giữ lại", "Prompt hợp lệ"}}
	if !slices.Equal(qaTpls(t, qaRaw(t, r, qaSave(want...))), want) {
		t.Fatalf("seed save failed")
	}
	qaReject(t, r, "InvalidAction",
		[2]string{"name-ls", qaSave(qaTpl{"A\u2028B", "ok"})},
		[2]string{"name-ps", qaSave(qaTpl{"A\u2029B", "ok"})},
		[2]string{"name-lead-ls", qaSave(qaTpl{"\u2028A", "ok"})},
		[2]string{"name-trail-ps", qaSave(qaTpl{"A\u2029", "ok"})},
	)
	if got := qaTpls(t, qaRaw(t, r, "quick-list")); !slices.Equal(got, want) {
		t.Fatalf("prior templates changed after bad line-separator saves: %+v", got)
	}
	// On-disk template files with U+2028 or U+2029 in Name must also be rejected on load.
	tplPath := filepath.Join(stateDir, "island-ai", "quick-actions.json")
	for _, tc := range [][2]string{
		{"disk-ls", `{"Templates":[{"Name":"A\u2028B","Prompt":"ok"}]}`},
		{"disk-ps", `{"Templates":[{"Name":"A\u2029B","Prompt":"ok"}]}`},
	} {
		if err := os.WriteFile(tplPath, []byte(tc[1]), 0o600); err != nil {
			t.Fatal(err)
		}
		qaReject(t, r, "InvalidAction", [2]string{tc[0], "quick-list"})
	}
}
