package broker

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/godbus/dbus/v5"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/pref"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/worker"
)

type rsWire struct {
	Kind   string
	Prompt string `json:",omitempty"`
}

type rsReply struct {
	Chat  string
	Style *rsWire
}

func rsGet(chat string) string {
	b, _ := json.Marshal(map[string]any{"Chat": chat})
	return "style-get:" + string(b)
}

func rsSet(chat string, style any) string {
	b, _ := json.Marshal(map[string]any{"Chat": chat, "Style": style})
	return "style-set:" + string(b)
}

func rsParse(t *testing.T, raw string) rsReply {
	t.Helper()
	if len(raw) == 0 || len(raw) > replyLimit {
		t.Fatalf("reply-style reply size out of bounds: %d", len(raw))
	}
	var out rsReply
	dec := json.NewDecoder(strings.NewReader(raw))
	dec.DisallowUnknownFields()
	if err := dec.Decode(&out); err != nil || dec.Decode(&struct{}{}) != io.EOF || out.Style == nil {
		t.Fatalf("bad reply-style reply %q: err=%v out=%+v", raw, err, out)
	}
	return out
}

func rsReq(prefix string, c chatReply, tok, text, qa string, style any, edits int, confirm bool) string {
	ids := make([]string, len(c.Items))
	for i, s := range c.Items {
		ids[i] = s.ID
	}
	msg := map[string]any{
		"Text":  text,
		"Items": ids,
		"Token": tok,
		"Chat":  c.Chat,
	}
	if prefix == "queue:" {
		msg["After"] = c.Turn.Token
	}
	if qa != "" {
		msg["QuickAction"] = qa
	}
	if style != nil {
		msg["ReplyStyle"] = style
	}
	if edits != 0 {
		msg["Edits"] = edits
	}
	if confirm {
		msg["Confirm"] = true
	}
	b, _ := json.Marshal(msg)
	return prefix + string(b)
}

func rsTurn(r *cliRig, text, qa string, style any, edits int) (string, string) {
	r.tokens++
	tok := fmt.Sprintf("rs-%d", r.tokens)
	return rsReq("turn:", r.state_(), tok, text, qa, style, edits, false), tok
}

func rsTurnReq(r *cliRig, text, qa string, style any) string {
	req, _ := rsTurn(r, text, qa, style, 0)
	return req
}

func rsSend(r *cliRig, text, qa string, style any, edits int) chatReply {
	req, tok := rsTurn(r, text, qa, style, edits)
	r.must(req)
	return r.sent(tok)
}

func rsHang(r *cliRig, text, qa string, style any) (chatReply, string, func()) {
	arr, rel := r.agent.hang("session/prompt")
	req, tok := rsTurn(r, text, qa, style, 0)
	r.must(req)
	r.arrive(arr)
	return r.state_(), tok, rel
}

func hasVietnameseDiacritic(s string) bool {
	const vi = "ăâđêôơưàáảãạằắẳẵặầấẩẫậèéẻẽẹềếểễệìíỉĩịòóỏõọồốổỗộờớởỡợùúủũụừứửữựỳýỷỹỵ" +
		"ĂÂĐÊÔƠƯÀÁẢÃẠẰẮẲẴẶẦẤẨẪẬÈÉẺẼẸỀẾỂỄỆÌÍỈĨỊÒÓỎÕỌỒỐỔỖỘỜỚỞỠỢÙÚỦŨỤỪỨỬỮỰỲÝỶỸỴ"
	return strings.ContainsAny(s, vi)
}

// extractPresetInstruction validates a worker prompt produced for a preset and returns its resolved prefix.
func extractPresetInstruction(t *testing.T, kind, text, prompt string) string {
	t.Helper()
	suffix := "\n\n" + text
	if !strings.HasSuffix(prompt, suffix) {
		t.Fatalf("preset %q prompt = %q, want resolved prefix + %q", kind, prompt, suffix)
	}
	resolved := strings.TrimSuffix(prompt, suffix)
	if !pref.ValidQuickActionPrompt(resolved) || resolved == kind || !hasVietnameseDiacritic(resolved) {
		t.Fatalf("preset %q resolved instruction invalid or non-Vietnamese: %q", kind, resolved)
	}
	return resolved
}

// snapshotTree captures every regular file under dir for byte-for-byte format checks.
func snapshotTree(t *testing.T, dir string) map[string][]byte {
	t.Helper()
	files := map[string][]byte{}
	if _, err := os.Stat(dir); os.IsNotExist(err) {
		return files
	}
	err := filepath.WalkDir(dir, func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if d.IsDir() {
			return nil
		}
		rel, err := filepath.Rel(dir, path)
		if err != nil {
			return err
		}
		data, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		files[rel] = data
		return nil
	})
	if err != nil {
		t.Fatalf("snapshot %s: %v", dir, err)
	}
	return files
}

func assertTreesEqual(t *testing.T, what string, before, after map[string][]byte) {
	t.Helper()
	if len(before) != len(after) {
		t.Fatalf("%s file count changed: before=%d after=%d", what, len(before), len(after))
	}
	for k, bv := range before {
		av, ok := after[k]
		if !ok || !bytes.Equal(bv, av) {
			t.Fatalf("%s file %q changed", what, k)
		}
	}
}

// nonHistoryFiles lists existing file paths under stateDir/island-ai outside history/.
func nonHistoryFiles(t *testing.T, stateDir string) map[string]bool {
	t.Helper()
	sub := filepath.Join(stateDir, "island-ai")
	out := map[string]bool{}
	if _, err := os.Stat(sub); os.IsNotExist(err) {
		return out
	}
	err := filepath.WalkDir(sub, func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if path != sub && d.IsDir() && d.Name() == "history" {
			return filepath.SkipDir
		}
		if !d.IsDir() {
			out[path] = true
		}
		return nil
	})
	if err != nil {
		t.Fatalf("walk %s: %v", sub, err)
	}
	return out
}

// styleFilesOnDisk inspects style storage files created under stateDir/island-ai (excluding history/ and baseline),
// checking 0600 regular files (and 0700 subdirectories) with no stray hidden temp files.
func styleFilesOnDisk(t *testing.T, stateDir string, baseline map[string]bool) (paths []string, body string) {
	t.Helper()
	sub := filepath.Join(stateDir, "island-ai")
	if _, err := os.Stat(sub); os.IsNotExist(err) {
		return nil, ""
	}
	var all strings.Builder
	err := filepath.WalkDir(sub, func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if path == sub {
			return nil
		}
		if d.IsDir() && d.Name() == "history" {
			return filepath.SkipDir
		}
		if baseline[path] {
			return nil
		}
		fi, err := os.Lstat(path)
		if err != nil {
			return err
		}
		if d.IsDir() {
			if fi.Mode().Perm() != 0o700 {
				t.Fatalf("style dir %s mode = %#o, want 0700", path, fi.Mode().Perm())
			}
			return nil
		}
		if strings.HasPrefix(d.Name(), ".") {
			t.Fatalf("leftover temp file in style storage: %s", path)
		}
		if !fi.Mode().IsRegular() || fi.Mode().Perm() != 0o600 {
			t.Fatalf("style file %s mode = %v, want regular 0600", path, fi.Mode())
		}
		data, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		paths = append(paths, path)
		all.Write(data)
		all.WriteByte('\n')
		return nil
	})
	if err != nil {
		t.Fatalf("inspect style files in %s: %v", sub, err)
	}
	return paths, all.String()
}

func TestReplyStyleTurnPresetsCompositionEditAndNoLeak(t *testing.T) {
	r := newCLIRig(t, newScriptAgent(t), "", onDesktop)
	presets := []string{"concise", "detailed", "professional", "developer"}
	resolved := map[string]string{}
	seenResolved := map[string]string{}
	var wantPrompts, wantUsers []string
	var chat string

	// All 4 non-default presets resolve deterministically to distinct Vietnamese instructions.
	for _, kind := range presets {
		text := "Question for " + kind
		got := rsSend(r, text, "", rsWire{Kind: kind}, 0)
		if chat == "" {
			chat = got.Chat
		}
		all := r.agent.allPrompts()
		res := extractPresetInstruction(t, kind, text, all[len(all)-1])
		if prev, dup := seenResolved[res]; dup {
			t.Fatalf("presets %q and %q resolved to identical instruction %q", prev, kind, res)
		}
		seenResolved[res] = kind
		resolved[kind] = res
		wantPrompts = append(wantPrompts, res+"\n\n"+text)
		wantUsers = append(wantUsers, text)
	}

	// Deterministic repeat, preset + distinct QuickAction, preset + identical QuickAction (deduplicated).
	qa1 := "Giải thích bằng ví dụ ngắn"
	rsSend(r, "Repeat concise", "", rsWire{Kind: "concise"}, 0)
	wantPrompts = append(wantPrompts, resolved["concise"]+"\n\nRepeat concise")
	wantUsers = append(wantUsers, "Repeat concise")

	rsSend(r, "With QA", qa1, rsWire{Kind: "concise"}, 0)
	wantPrompts = append(wantPrompts, resolved["concise"]+"\n\n"+qa1+"\n\nWith QA")
	wantUsers = append(wantUsers, "With QA")

	rsSend(r, "Dedup preset QA", resolved["concise"], rsWire{Kind: "concise"}, 0)
	wantPrompts = append(wantPrompts, resolved["concise"]+"\n\nDedup preset QA")
	wantUsers = append(wantUsers, "Dedup preset QA")

	// Custom style (with multiline/tab/HTML chars) + distinct QuickAction, deduplicated QuickAction, default, omitted.
	custom1 := "Phong cách riêng:\n\tưu tiên \"code\" & <ví dụ>"
	customDup := "STYLE_DEDUP_SAME"
	rsSend(r, "Custom + QA", qa1, rsWire{Kind: "custom", Prompt: custom1}, 0)
	wantPrompts = append(wantPrompts, custom1+"\n\n"+qa1+"\n\nCustom + QA")
	wantUsers = append(wantUsers, "Custom + QA")

	rsSend(r, "Custom dedup", customDup, rsWire{Kind: "custom", Prompt: customDup}, 0)
	wantPrompts = append(wantPrompts, customDup+"\n\nCustom dedup")
	wantUsers = append(wantUsers, "Custom dedup")

	rsSend(r, "Explicit default", "", rsWire{Kind: "default"}, 0)
	wantPrompts = append(wantPrompts, "Explicit default")
	wantUsers = append(wantUsers, "Explicit default")

	rsSend(r, "Omitted style", "", nil, 0)
	wantPrompts = append(wantPrompts, "Omitted style")
	wantUsers = append(wantUsers, "Omitted style")

	// File-only sends join non-empty parts without trailing separator and keep stored text empty (non-editable).
	r.must("share-accept")
	customFile, qaFile := "STYLE_FILE_ONLY", "QA_FILE_ONLY"
	for _, tc := range []struct {
		name  string
		qa    string
		style rsWire
		want  string
	}{
		{"custom-only", "", rsWire{Kind: "custom", Prompt: customFile}, customFile},
		{"custom-and-qa", qaFile, rsWire{Kind: "custom", Prompt: customFile}, customFile + "\n\n" + qaFile},
		{"custom-dedup-qa", customFile, rsWire{Kind: "custom", Prompt: customFile}, customFile},
		{"preset-only", "", rsWire{Kind: "detailed"}, resolved["detailed"]},
	} {
		r.attach(t.TempDir(), tc.name+".png", string(testPNG(t, 4, 4)))
		rsSend(r, "", tc.qa, tc.style, 0)
		wantPrompts = append(wantPrompts, tc.want)
		wantUsers = append(wantUsers, "")
	}
	var page trialPage
	_ = json.Unmarshal([]byte(qaRaw(t, r, "poll:edit:0:0")), &page)
	for _, b := range page.Blocks {
		if b.Role == "user" && strings.Contains(b.Text, ".png") && b.Editable {
			t.Fatalf("file-only styled message became editable: %+v", b)
		}
	}

	// Edits read original text and apply ONLY the current explicit selection (never prior or stored style).
	storedEdit := "STYLE_STORED_NOT_FOR_EDIT"
	qaRaw(t, r, rsSet(chat, rsWire{Kind: "custom", Prompt: storedEdit}))
	_, _, firstID := qaUsers(r, chat)
	var er editReply
	if _ = json.Unmarshal([]byte(qaRaw(t, r, editRequest(chat, firstID))), &er); er.Editing == nil || er.Editing.Text == nil || *er.Editing.Text != "Question for concise" {
		t.Fatalf("edit readback = %+v, want original text", er.Editing)
	}
	rsSend(r, "Revised plain", "", nil, firstID)
	wantPrompts = append(wantPrompts, "Revised plain")
	wantUsers = append(wantUsers, "Revised plain")

	qaRaw(t, r, editRequest(chat, firstID))
	editStyle := "STYLE_EDIT_EXPLICIT"
	rsSend(r, "Revised styled", "", rsWire{Kind: "custom", Prompt: editStyle}, firstID)
	wantPrompts = append(wantPrompts, editStyle+"\n\nRevised styled")
	wantUsers = append(wantUsers, "Revised styled")

	qaRaw(t, r, editRequest(chat, firstID))
	editBothStyle, editBothQA := "STYLE_EDIT_BOTH", "QA_EDIT_BOTH"
	rsSend(r, "Revised both", editBothQA, rsWire{Kind: "custom", Prompt: editBothStyle}, firstID)
	wantPrompts = append(wantPrompts, editBothStyle+"\n\n"+editBothQA+"\n\nRevised both")
	wantUsers = append(wantUsers, "Revised both")

	if p := r.agent.allPrompts(); !slices.Equal(p, wantPrompts) {
		t.Fatalf("worker prompts mismatch:\ngot:  %q\nwant: %q", p, wantPrompts)
	}

	// Polls, desktop locks, history, disk, logs, recall, and export never leak style or QuickAction prompts.
	pollRaw := qaRaw(t, r, "poll:0:0")
	assertDesktopLocksMap(t, pollRaw, decodeJSONMap(t, pollRaw))
	secrets := []string{
		"Phong cách riêng", custom1, customDup, customFile, qa1, qaFile, storedEdit, editStyle, editBothStyle, editBothQA,
		resolved["concise"], resolved["detailed"], resolved["professional"], resolved["developer"],
		"ReplyStyle",
	}
	qaNoLeak(t, "poll/history", pollRaw+"\n"+qaRaw(t, r, "poll:edit:0:0")+"\n"+qaRaw(t, r, "history:{}"), secrets...)

	r.must("chat-new")
	r.must("chat-open:" + chat)
	title, users, _ := qaUsers(r, chat)
	if !slices.Equal(users, wantUsers) {
		t.Fatalf("stored user texts mutated:\ngot:  %q\nwant: %q", users, wantUsers)
	}
	qaNoLeak(t, "recall/disk/log", qaRaw(t, r, "poll:edit:0:0")+"\n"+title+"\n"+onDisk(t, r.dir)+"\n"+strings.Join(r.log(), "\n"), secrets...)

	mdPath := filepath.Join(t.TempDir(), "chat.md")
	r.exported(mdReq(mdPath, chat))
	r.until("exported", func(chatReply) bool { return r.exportState() == "done" })
	exp, err := os.ReadFile(mdPath)
	if err != nil || !strings.Contains(string(exp), "Question for concise") || !strings.Contains(string(exp), "Revised both") {
		t.Fatalf("export missing original text: err=%v", err)
	}
	qaNoLeak(t, "export", string(exp), secrets...)

	// Non-desktop plain send stays unchanged.
	nd := newCLIRig(t, newScriptAgent(t), "")
	if nd.answer("Plain non-desktop"); !slices.Equal(nd.agent.allPrompts(), []string{"Plain non-desktop"}) {
		t.Fatalf("non-desktop plain send = %q", nd.agent.allPrompts())
	}
}

func TestReplyStyleFirstTurnPersistenceAndLegacyIndependence(t *testing.T) {
	stateDir, agent := t.TempDir(), newScriptAgent(t)
	r := newCLIRig(t, agent, stateDir, onDesktop)
	baseline := nonHistoryFiles(t, stateDir)

	// 1. New chat (no Chat ID yet): first turn with non-default custom ReplyStyle persists for newly created ID.
	firstStyle := "STYLE_FIRST_CUSTOM\n\tgiữ cấu trúc"
	chat1 := rsSend(r, "First custom chat", "", rsWire{Kind: "custom", Prompt: firstStyle}, 0).Chat
	got1 := rsParse(t, qaRaw(t, r, rsGet(chat1)))
	if got1.Chat != chat1 || got1.Style.Kind != "custom" || got1.Style.Prompt != firstStyle {
		t.Fatalf("first-turn custom not persisted: %+v", got1)
	}

	// 2. Existing chat with stored style: legacy send:, omitted ReplyStyle, and explicit default do NOT implicitly apply it.
	r.must("send:Legacy bare send")
	r.until("legacy done", func(c chatReply) bool { return c.State == "ready" && c.Live == "" && c.Used == 2 })
	rsSend(r, "Omitted turn on styled chat", "", nil, 0)
	rsSend(r, "Explicit default on styled chat", "", rsWire{Kind: "default"}, 0)
	override := "STYLE_EXPLICIT_ONCE"
	rsSend(r, "Explicit override turn", "", rsWire{Kind: "custom", Prompt: override}, 0)

	// Existing chat's explicit setting stays unchanged by subsequent turn snapshots.
	got1After := rsParse(t, qaRaw(t, r, rsGet(chat1)))
	if got1After.Chat != chat1 || got1After.Style.Kind != "custom" || got1After.Style.Prompt != firstStyle {
		t.Fatalf("existing chat stored style drifted after turns: %+v", got1After)
	}
	wantP1 := []string{
		firstStyle + "\n\nFirst custom chat",
		"Legacy bare send",
		"Omitted turn on styled chat",
		"Explicit default on styled chat",
		override + "\n\nExplicit override turn",
	}
	if p := agent.allPrompts(); !slices.Equal(p, wantP1) {
		t.Fatalf("existing-chat independence prompts:\ngot:  %q\nwant: %q", p, wantP1)
	}

	// 3. New chat with preset persists preset; new chat with default/omitted returns default without storing non-default.
	r.must("chat-new")
	chat2 := rsSend(r, "Preset new chat", "", rsWire{Kind: "concise"}, 0).Chat
	got2 := rsParse(t, qaRaw(t, r, rsGet(chat2)))
	if got2.Chat != chat2 || got2.Style.Kind != "concise" || got2.Style.Prompt != "" {
		t.Fatalf("first-turn preset not persisted: %+v", got2)
	}

	r.must("chat-new")
	chat3 := rsSend(r, "Default new chat", "", rsWire{Kind: "default"}, 0).Chat
	got3 := rsParse(t, qaRaw(t, r, rsGet(chat3)))
	if got3.Chat != chat3 || got3.Style.Kind != "default" || got3.Style.Prompt != "" {
		t.Fatalf("first-turn default = %+v, want default", got3)
	}

	// 4. Switching viewed chat while first turn opens must persist under the new chat ID, never polluting the viewed chat.
	r.must("chat-new")
	arrNew, relNew := agent.hang("session/new")
	reqRace, tokRace := rsTurn(r, "Race new chat", "", rsWire{Kind: "professional"}, 0)
	r.must(reqRace)
	r.arrive(arrNew)
	r.must("chat-open:" + chat1)
	relNew()
	r.sent(tokRace)
	if r.state_().Chat != chat1 {
		t.Fatalf("viewed chat changed unexpectedly: %q", r.state_().Chat)
	}
	still1 := rsParse(t, qaRaw(t, r, rsGet(chat1)))
	if still1.Style.Kind != "custom" || still1.Style.Prompt != firstStyle {
		t.Fatalf("viewed chat1 polluted by concurrent new chat: %+v", still1)
	}
	var chat4 string
	for _, m := range r.chats() {
		if m.ID != chat1 && m.ID != chat2 && m.ID != chat3 {
			chat4 = m.ID
		}
	}
	if chat4 == "" {
		t.Fatalf("concurrent new chat was not created")
	}
	r.must("chat-open:" + chat4)
	got4 := rsParse(t, qaRaw(t, r, rsGet(chat4)))
	if got4.Chat != chat4 || got4.Style.Kind != "professional" || got4.Style.Prompt != "" {
		t.Fatalf("concurrent new chat style = %+v, want professional", got4)
	}

	// 5. Refused first turn on new chat (before chat creation) persists nothing.
	r.must("chat-new")
	chatsBefore := len(r.chats())
	agent.fail("session/new", -32603)
	reqFail, tokFail := rsTurn(r, "Should fail", "", rsWire{Kind: "custom", Prompt: "STYLE_FAILED_NEW"}, 0)
	r.must(reqFail)
	r.until("refused", func(c chatReply) bool { return c.Turn.Token == tokFail && c.Turn.State == "refused" })
	r.waitRun(runOff)
	if len(r.chats()) != chatsBefore {
		t.Fatalf("refused first turn created a chat: before=%d after=%d", chatsBefore, len(r.chats()))
	}
	_, diskBody := styleFilesOnDisk(t, stateDir, baseline)
	qaNoLeak(t, "failed first turn disk", diskBody, "STYLE_FAILED_NEW", chat3)

	// 6. Restart confirms first-turn styles persisted with zero worker starts.
	r.quit()
	<-r.code
	r2 := newCLIRig(t, agent, stateDir, onDesktop)
	for _, tc := range []struct {
		chat, kind, prompt string
	}{
		{chat1, "custom", firstStyle},
		{chat2, "concise", ""},
		{chat3, "default", ""},
		{chat4, "professional", ""},
	} {
		r2.must("chat-open:" + tc.chat)
		got := rsParse(t, qaRaw(t, r2, rsGet(tc.chat)))
		if got.Chat != tc.chat || got.Style.Kind != tc.kind || got.Style.Prompt != tc.prompt {
			t.Fatalf("after restart %s: got %+v, want (%s, %q)", tc.chat, got, tc.kind, tc.prompt)
		}
	}
	if r2.started() != 0 {
		t.Fatalf("restart style reads started worker %d times", r2.started())
	}
}

func TestReplyStyleQueueAutoHeldDropAndSwitch(t *testing.T) {
	r := newCLIRig(t, newScriptAgent(t), "", onDesktop)
	chat := r.answer("Seed").Chat

	// Automatic release: queued items keep their own snapshotted ReplyStyle+QuickAction even after style-set switch.
	cur, _, rel := rsHang(r, "T1", "", rsWire{Kind: "custom", Prompt: "STYLE_T1"})
	defer rel()
	q1Raw := qaRaw(t, r, rsReq("queue:", cur, "q1", "Q1", "QA_Q1", rsWire{Kind: "custom", Prompt: "STYLE_Q1"}, 0, false))
	q2Raw := qaRaw(t, r, rsReq("queue:", cur, "q2", "Q2", "", rsWire{Kind: "concise"}, 0, false))
	q3Raw := qaRaw(t, r, rsReq("queue:", cur, "q3", "Q3", "", rsWire{Kind: "default"}, 0, false))
	q4Raw := qaRaw(t, r, rsReq("queue:", cur, "q4", "Q4", "", rsWire{Kind: "custom", Prompt: "STYLE_DROP"}, 0, false))
	dropRaw := qaRaw(t, r, "queue-drop:q4")
	queueWires := q1Raw + q2Raw + q3Raw + q4Raw + qaRaw(t, r, "poll:edit:0:0") + dropRaw
	qaNoLeak(t, "queue/poll/drop", queueWires, "STYLE_T1", "STYLE_Q1", "QA_Q1", "STYLE_DROP", "ReplyStyle")
	var dropped queueReply
	if _ = json.Unmarshal([]byte(dropRaw), &dropped); dropped.Dropped == nil || dropped.Dropped.Text != "Q4" {
		t.Fatalf("queue-drop = %s, want original Q4", dropRaw)
	}

	// Switch persisted style BEFORE releasing turn 1; auto-released items must not adopt STYLE_SWITCHED_AUTO.
	qaRaw(t, r, rsSet(chat, rsWire{Kind: "custom", Prompt: "STYLE_SWITCHED_AUTO"}))
	rel()
	r.sent("q3")

	// Held queue after cancel: switch persisted style while held, then release via queue-send.
	cur2, _, rel2 := rsHang(r, "Stop", "", nil)
	defer rel2()
	r.must(rsReq("queue:", cur2, "h1", "H1", "QA_H1", rsWire{Kind: "custom", Prompt: "STYLE_H1"}, 0, false))
	r.must(rsReq("queue:", cur2, "h2", "H2", "", rsWire{Kind: "developer"}, 0, false))
	r.must(rsReq("queue:", cur2, "h3", "H3", "", nil, 0, false))
	r.must("cancel")
	rel2()
	r.until("queue held", func(c chatReply) bool { return c.State == "ready" && r.queueView("poll:edit:0:0").QueueHeld })
	if len(r.agent.allPrompts()) != 6 {
		t.Fatalf("held queue sent early: %q", r.agent.allPrompts())
	}
	qaRaw(t, r, rsSet(chat, rsWire{Kind: "custom", Prompt: "STYLE_SWITCHED_HELD"}))
	r.must("queue-send")
	r.sent("h3")

	p := r.agent.allPrompts()
	if len(p) != 9 {
		t.Fatalf("queued prompt count = %d (%q), want 9", len(p), p)
	}
	conciseResolved := extractPresetInstruction(t, "concise", "Q2", p[3])
	devResolved := extractPresetInstruction(t, "developer", "H2", p[7])
	if conciseResolved == devResolved {
		t.Fatalf("concise and developer presets resolved identically: %q", conciseResolved)
	}
	wantPrompts := []string{
		"Seed",
		"STYLE_T1\n\nT1",
		"STYLE_Q1\n\nQA_Q1\n\nQ1",
		conciseResolved + "\n\nQ2",
		"Q3",
		"Stop",
		"STYLE_H1\n\nQA_H1\n\nH1",
		devResolved + "\n\nH2",
		"H3",
	}
	if !slices.Equal(p, wantPrompts) {
		t.Fatalf("queued prompts after style switch:\ngot:  %q\nwant: %q", p, wantPrompts)
	}
	// Stored style remains the last explicit style-set, and no style prompts leak to queue wires, history, or logs.
	got := rsParse(t, qaRaw(t, r, rsGet(chat)))
	if got.Chat != chat || got.Style.Kind != "custom" || got.Style.Prompt != "STYLE_SWITCHED_HELD" {
		t.Fatalf("stored style after held release = %+v", got)
	}
	qaNoLeak(t, "queue/disk/log", queueWires+"\n"+onDisk(t, r.dir)+"\n"+strings.Join(r.log(), "\n"),
		"STYLE_T1", "STYLE_Q1", "QA_Q1", "STYLE_DROP", "STYLE_SWITCHED_AUTO", "STYLE_H1", "QA_H1", "STYLE_SWITCHED_HELD", conciseResolved, devResolved)
	if _, users, _ := qaUsers(r, chat); !slices.Equal(users, []string{"Seed", "T1", "Q1", "Q2", "Q3", "Stop", "H1", "H2", "H3"}) {
		t.Fatalf("stored user messages = %q", users)
	}
}

func TestReplyStyleValidationBoundariesSafetyAndNonDesktop(t *testing.T) {
	r := newCLIRig(t, newScriptAgent(t), "", onDesktop)

	// Blank text without files is rejected even with valid ReplyStyle.
	qaReject(t, r, "InvalidTurn",
		[2]string{"blank-preset", rsTurnReq(r, "", "", rsWire{Kind: "concise"})},
		[2]string{"ws-preset", rsTurnReq(r, " \t\n ", "", rsWire{Kind: "concise"})},
		[2]string{"blank-custom", rsTurnReq(r, "", "", rsWire{Kind: "custom", Prompt: "Ngắn gọn"})},
	)

	// Stage one item before share-accept to verify safety checks and invalid-before-accept preservation.
	r.attach(t.TempDir(), "keep.png", string(testPNG(t, 4, 4)))
	itemID := r.state_().Items[0].ID

	// Existing safety checks remain enforced with valid ReplyStyle.
	mismatchReq := fmt.Sprintf(`turn:{"Text":"ok","Items":[],"Token":"rs-mm","Chat":"","ReplyStyle":{"Kind":"concise"}}`)
	qaReject(t, r, "ItemsChanged", [2]string{"items-changed", mismatchReq})
	qaReject(t, r, "ConsentRequired", [2]string{"consent-required", rsTurnReq(r, "ok", "", rsWire{Kind: "concise"})})

	r.must("share-accept")
	r.tr.mu.Lock()
	r.tr.staged[0].meta.Warn = "secret"
	r.tr.mu.Unlock()
	qaReject(t, r, "SecretWarning", [2]string{"secret-warning", rsTurnReq(r, "ok", "", rsWire{Kind: "concise"})})

	// Invalid ReplyStyle payloads and combined >4096 UTF-8 bytes are rejected BEFORE accepting (even with secret warn).
	maxPrompt := strings.Repeat("á", 512) // 1024 UTF-8 bytes
	halfPrompt := strings.Repeat("á", 256)
	qaDistinct := strings.Repeat("é", 256) // 512 UTF-8 bytes, distinct from halfPrompt
	maxTextWithPrompt := strings.Repeat("x", worker.InputLimit-len(maxPrompt)-2)
	maxTextWithBoth := strings.Repeat("x", worker.InputLimit-len(halfPrompt)-2-len(qaDistinct)-2)

	badTurns := [][2]string{
		{"null-style", rsTurnReq(r, "ok", "", json.RawMessage("null"))},
		{"string-style", rsTurnReq(r, "ok", "", "concise")},
		{"array-style", rsTurnReq(r, "ok", "", []string{"concise"})},
		{"empty-obj", rsTurnReq(r, "ok", "", map[string]any{})},
		{"empty-kind", rsTurnReq(r, "ok", "", map[string]any{"Kind": ""})},
		{"unknown-kind", rsTurnReq(r, "ok", "", map[string]any{"Kind": "formal"})},
		{"upper-concise", rsTurnReq(r, "ok", "", map[string]any{"Kind": "Concise"})},
		{"upper-default", rsTurnReq(r, "ok", "", map[string]any{"Kind": "DEFAULT"})},
		{"upper-custom", rsTurnReq(r, "ok", "", map[string]any{"Kind": "CUSTOM", "Prompt": "ok"})},
		{"extra-preset", rsTurnReq(r, "ok", "", map[string]any{"Kind": "concise", "Extra": 1})},
		{"extra-custom", rsTurnReq(r, "ok", "", map[string]any{"Kind": "custom", "Prompt": "ok", "Role": "system"})},
		{"prompt-on-default", rsTurnReq(r, "ok", "", map[string]any{"Kind": "default", "Prompt": "nope"})},
		{"prompt-on-concise", rsTurnReq(r, "ok", "", map[string]any{"Kind": "concise", "Prompt": "nope"})},
		{"ws-prompt-on-dev", rsTurnReq(r, "ok", "", map[string]any{"Kind": "developer", "Prompt": "   "})},
		{"custom-no-prompt", rsTurnReq(r, "ok", "", map[string]any{"Kind": "custom"})},
		{"custom-empty", rsTurnReq(r, "ok", "", map[string]any{"Kind": "custom", "Prompt": ""})},
		{"custom-blank", rsTurnReq(r, "ok", "", map[string]any{"Kind": "custom", "Prompt": "   "})},
		{"custom-ws", rsTurnReq(r, "ok", "", map[string]any{"Kind": "custom", "Prompt": "\t\n "})},
		{"custom-nul", rsTurnReq(r, "ok", "", map[string]any{"Kind": "custom", "Prompt": "a\x00b"})},
		{"custom-cr", rsTurnReq(r, "ok", "", map[string]any{"Kind": "custom", "Prompt": "a\rb"})},
		{"custom-esc", rsTurnReq(r, "ok", "", map[string]any{"Kind": "custom", "Prompt": "a\x1bb"})},
		{"custom-bad-utf8", fmt.Sprintf(`turn:{"Text":"ok","Items":[%q],"Token":"rs-utf8","Chat":"","ReplyStyle":{"Kind":"custom","Prompt":"bad`+"\xff"+`"}}`, itemID)},
		{"custom-1025", rsTurnReq(r, "ok", "", rsWire{Kind: "custom", Prompt: maxPrompt + "a"})},
		{"combined-4097-custom", rsTurnReq(r, maxTextWithPrompt+"x", "", rsWire{Kind: "custom", Prompt: maxPrompt})},
		{"combined-4097-both", rsTurnReq(r, maxTextWithBoth+"x", qaDistinct, rsWire{Kind: "custom", Prompt: halfPrompt})},
	}
	qaReject(t, r, "InvalidTurn", badTurns...)
	if r.started() != 0 || len(r.chats()) != 0 || len(r.state_().Items) != 1 || r.state_().Items[0].ID != itemID {
		t.Fatalf("rejected turns mutated state: starts=%d chats=%d items=%+v", r.started(), len(r.chats()), r.state_().Items)
	}

	// Exact 4096-byte boundaries succeed (including Confirm:true on the secret item).
	r.must(rsReq("turn:", r.state_(), "rs-exact-custom", maxTextWithPrompt, "", rsWire{Kind: "custom", Prompt: maxPrompt}, 0, true))
	r.sent("rs-exact-custom")
	rsSend(r, maxTextWithBoth, qaDistinct, rsWire{Kind: "custom", Prompt: halfPrompt}, 0)
	if p := r.agent.allPrompts(); len(p) != 2 || len(p[0]) != worker.InputLimit || len(p[1]) != worker.InputLimit {
		t.Fatalf("exact 4096 combined prompts failed: count=%d", len(p))
	}

	// Measure preset length dynamically and verify exact 4096 / 4097 preset boundary without pinning wording.
	rsSend(r, "probe", "", rsWire{Kind: "concise"}, 0)
	presetLen := len(extractPresetInstruction(t, "concise", "probe", r.agent.allPrompts()[2]))
	maxTextPreset := strings.Repeat("p", worker.InputLimit-presetLen-2)
	r.attach(t.TempDir(), "pkeep.png", string(testPNG(t, 4, 4)))
	qaReject(t, r, "InvalidTurn", [2]string{"preset-4097", rsTurnReq(r, maxTextPreset+"x", "", rsWire{Kind: "concise"})})
	if len(r.state_().Items) != 1 {
		t.Fatalf("preset 4097 rejection lost staged item")
	}
	rsSend(r, maxTextPreset, "", rsWire{Kind: "concise"}, 0)
	if gotLen := len(r.agent.allPrompts()[3]); gotLen != worker.InputLimit {
		t.Fatalf("exact 4096 preset prompt len = %d, want %d", gotLen, worker.InputLimit)
	}

	// Queue enforces validation, byte limits, and existing safety checks without consuming staged items.
	_, tokHold, rel := rsHang(r, "hold", "", nil)
	r.attach(t.TempDir(), "qkeep.png", string(testPNG(t, 4, 4)))
	cur := r.state_()
	qaReject(t, r, "InvalidTurn",
		[2]string{"q-null", rsReq("queue:", cur, "qb1", "ok", "", json.RawMessage("null"), 0, false)},
		[2]string{"q-unknown", rsReq("queue:", cur, "qb2", "ok", "", map[string]any{"Kind": "bad"}, 0, false)},
		[2]string{"q-extra", rsReq("queue:", cur, "qb3", "ok", "", map[string]any{"Kind": "concise", "Extra": 1}, 0, false)},
		[2]string{"q-preset-prompt", rsReq("queue:", cur, "qb4", "ok", "", map[string]any{"Kind": "concise", "Prompt": "x"}, 0, false)},
		[2]string{"q-custom-blank", rsReq("queue:", cur, "qb5", "ok", "", rsWire{Kind: "custom", Prompt: "  "}, 0, false)},
		[2]string{"q-custom-nul", rsReq("queue:", cur, "qb6", "ok", "", rsWire{Kind: "custom", Prompt: "a\x00b"}, 0, false)},
		[2]string{"q-custom-1025", rsReq("queue:", cur, "qb7", "ok", "", rsWire{Kind: "custom", Prompt: maxPrompt + "a"}, 0, false)},
		[2]string{"q-4097-custom", rsReq("queue:", cur, "qb8", maxTextWithPrompt+"x", "", rsWire{Kind: "custom", Prompt: maxPrompt}, 0, false)},
		[2]string{"q-4097-both", rsReq("queue:", cur, "qb9", maxTextWithBoth+"x", qaDistinct, rsWire{Kind: "custom", Prompt: halfPrompt}, 0, false)},
		[2]string{"q-4097-preset", rsReq("queue:", cur, "qb10", maxTextPreset+"x", "", rsWire{Kind: "concise"}, 0, false)},
	)
	r.tr.mu.Lock()
	r.tr.pref.ShareAccepted = false
	r.tr.staged[0].meta.Warn = "secret"
	r.tr.mu.Unlock()
	qaReject(t, r, "ItemsChanged", [2]string{"q-mismatch", fmt.Sprintf(`queue:{"After":%q,"Text":"ok","Items":[],"Token":"qm1","Chat":%q,"ReplyStyle":{"Kind":"concise"}}`, cur.Turn.Token, cur.Chat)})
	qaReject(t, r, "ConsentRequired", [2]string{"q-consent", rsReq("queue:", cur, "qc1", "ok", "", rsWire{Kind: "concise"}, 0, false)})
	r.must("share-accept")
	qaReject(t, r, "SecretWarning", [2]string{"q-secret", rsReq("queue:", cur, "qs1", "ok", "", rsWire{Kind: "concise"}, 0, false)})
	if got := r.queueView("poll:edit:0:0"); len(got.Items) != 1 || len(got.Queue) != 0 {
		t.Fatalf("rejected queue requests mutated state: items=%d queue=%d", len(got.Items), len(got.Queue))
	}
	r.must(rsReq("queue:", cur, "qok", "confirmed-q", "", rsWire{Kind: "custom", Prompt: "STYLE_Q_OK"}, 0, true))
	rel()
	r.sent("qok")
	if p := r.agent.allPrompts(); p[len(p)-1] != "STYLE_Q_OK\n\nconfirmed-q" {
		t.Fatalf("confirmed queued prompt = %q, want styled", p[len(p)-1])
	}
	_ = tokHold

	// Non-desktop rejects style verbs and ReplyStyle on turn/queue without mutating state or starting worker.
	nd := newCLIRig(t, newScriptAgent(t), "")
	dummy := strings.Repeat("a", 32)
	qaReject(t, nd, "InvalidAction",
		[2]string{"nd-get", rsGet(dummy)},
		[2]string{"nd-set", rsSet(dummy, rsWire{Kind: "concise"})},
	)
	nd.must("share-accept")
	nd.attach(t.TempDir(), "nd.png", string(testPNG(t, 4, 4)))
	qaReject(t, nd, "InvalidTurn",
		[2]string{"nd-turn-preset", rsTurnReq(nd, "ok", "", rsWire{Kind: "concise"})},
		[2]string{"nd-turn-custom", rsTurnReq(nd, "ok", "", rsWire{Kind: "custom", Prompt: "Ngắn"})},
		[2]string{"nd-turn-null", rsTurnReq(nd, "ok", "", json.RawMessage("null"))},
	)
	if nd.started() != 0 || len(nd.chats()) != 0 || len(nd.state_().Items) != 1 {
		t.Fatalf("non-desktop rejected turn mutated state: starts=%d chats=%d items=%d", nd.started(), len(nd.chats()), len(nd.state_().Items))
	}
	ndCur, ndTok, ndRel := rsHang(nd, "plain", "", nil)
	qaReject(t, nd, "InvalidTurn",
		[2]string{"nd-queue-preset", rsReq("queue:", ndCur, "ndq1", "ok", "", rsWire{Kind: "concise"}, 0, false)},
		[2]string{"nd-queue-custom", rsReq("queue:", ndCur, "ndq2", "ok", "", rsWire{Kind: "custom", Prompt: "Ngắn"}, 0, false)},
	)
	ndRel()
	nd.sent(ndTok)
}

func TestReplyStylePersistenceStorageScopeCleanupAndSecurity(t *testing.T) {
	stateDir, agent := t.TempDir(), newScriptAgent(t)
	open := func() *cliRig {
		return newCLIRig(t, agent, stateDir, onDesktop, func(c *Config) {
			c.Owner = func(s dbus.Sender) bool { return s == ":1.ui" }
		})
	}
	r1 := open()
	chatA := r1.answer("Chat A").Chat
	r1.must("chat-new")
	chatB := r1.answer("Chat B").Chat
	r1.must("chat-open:" + chatA)
	r1.must("share-accept")

	// Owner gate: untrusted D-Bus sender receives AccessDenied and empty reply.
	for _, req := range []string{rsGet(chatA), rsSet(chatA, rsWire{Kind: "concise"})} {
		if raw, derr := r1.tr.Dispatch(":1.other", req); derr == nil || derr.Name != "org.freedesktop.DBus.Error.AccessDenied" || raw != "" {
			t.Fatalf("untrusted %s: raw=%q derr=%v, want AccessDenied", req, raw, derr)
		}
	}

	// Missing setting defaults to default; snapshot history and trial.json before touching styles.
	sub := filepath.Join(stateDir, "island-ai")
	trialBefore, _ := os.ReadFile(filepath.Join(sub, "trial.json"))
	histBefore := snapshotTree(t, r1.dir)
	baseline := nonHistoryFiles(t, stateDir)

	if def := rsParse(t, qaRaw(t, r1, rsGet(chatA))); def.Chat != chatA || def.Style.Kind != "default" || def.Style.Prompt != "" {
		t.Fatalf("missing style = %+v, want default", def)
	}

	// Persist custom style on chatA and preset on chatB in private 0600 file(s) without touching history or trial.json.
	secretA := "STYLE_SECRET_A\n\t\"\\<>"
	savedA := rsParse(t, qaRaw(t, r1, rsSet(chatA, rsWire{Kind: "custom", Prompt: secretA})))
	if savedA.Chat != chatA || savedA.Style.Kind != "custom" || savedA.Style.Prompt != secretA {
		t.Fatalf("style-set A = %+v", savedA)
	}
	if gotA := rsParse(t, qaRaw(t, r1, rsGet(chatA))); gotA.Chat != chatA || gotA.Style.Kind != "custom" || gotA.Style.Prompt != secretA {
		t.Fatalf("style-get A = %+v", gotA)
	}
	r1.must("chat-open:" + chatB)
	savedB := rsParse(t, qaRaw(t, r1, rsSet(chatB, rsWire{Kind: "detailed"})))
	if savedB.Chat != chatB || savedB.Style.Kind != "detailed" || savedB.Style.Prompt != "" {
		t.Fatalf("style-set B = %+v", savedB)
	}
	r1.must("chat-open:" + chatA)

	stylePaths, styleBody := styleFilesOnDisk(t, stateDir, baseline)
	if len(stylePaths) == 0 || !strings.Contains(styleBody, "STYLE_SECRET_A") {
		t.Fatalf("style not persisted in separate 0600 file(s): paths=%v", stylePaths)
	}
	assertTreesEqual(t, "history format", histBefore, snapshotTree(t, r1.dir))
	if trialAfter, _ := os.ReadFile(filepath.Join(sub, "trial.json")); !bytes.Equal(trialAfter, trialBefore) {
		t.Fatalf("trial.json modified by style-set")
	}
	qaNoLeak(t, "poll/history/log", qaRaw(t, r1, "poll:0:0")+"\n"+qaRaw(t, r1, "poll:edit:0:0")+"\n"+qaRaw(t, r1, "history:{}")+"\n"+strings.Join(r1.log(), "\n"), "STYLE_SECRET_A", secretA, "ReplyStyle")

	// Reject non-viewed chat, non-existent ID, arbitrary paths, and malformed/invalid payloads without altering prior style.
	missingID := strings.Repeat("f", 32)
	maxPrompt := strings.Repeat("á", 512)
	badVerbs := [][2]string{
		{"bare-get", "style-get"},
		{"bare-set", "style-set"},
		{"empty-get", "style-get:"},
		{"empty-set", "style-set:"},
		{"bad-json-get", "style-get:{"},
		{"bad-json-set", "style-set:{"},
		{"array-get", "style-get:[]"},
		{"array-set", "style-set:[]"},
		{"empty-obj-get", "style-get:{}"},
		{"empty-obj-set", "style-set:{}"},
		{"trailing-get", rsGet(chatA) + " x"},
		{"trailing-set", rsSet(chatA, rsWire{Kind: "concise"}) + " x"},
		{"extra-top-get", fmt.Sprintf(`style-get:{"Chat":%q,"Extra":1}`, chatA)},
		{"extra-top-set", fmt.Sprintf(`style-set:{"Chat":%q,"Style":{"Kind":"concise"},"Extra":1}`, chatA)},
		{"extra-style", rsSet(chatA, map[string]any{"Kind": "concise", "Extra": 1})},
		{"extra-custom", rsSet(chatA, map[string]any{"Kind": "custom", "Prompt": "ok", "Role": "system"})},
		{"missing-style", fmt.Sprintf(`style-set:{"Chat":%q}`, chatA)},
		{"null-style", rsSet(chatA, nil)},
		{"empty-style", rsSet(chatA, map[string]any{})},
		{"unknown-kind", rsSet(chatA, map[string]any{"Kind": "casual"})},
		{"upper-kind", rsSet(chatA, map[string]any{"Kind": "Concise"})},
		{"prompt-on-default", rsSet(chatA, map[string]any{"Kind": "default", "Prompt": "x"})},
		{"prompt-on-preset", rsSet(chatA, map[string]any{"Kind": "developer", "Prompt": "x"})},
		{"custom-missing", rsSet(chatA, map[string]any{"Kind": "custom"})},
		{"custom-blank", rsSet(chatA, map[string]any{"Kind": "custom", "Prompt": " \t\n "})},
		{"custom-nul", rsSet(chatA, map[string]any{"Kind": "custom", "Prompt": "a\x00b"})},
		{"custom-cr", rsSet(chatA, map[string]any{"Kind": "custom", "Prompt": "a\rb"})},
		{"custom-esc", rsSet(chatA, map[string]any{"Kind": "custom", "Prompt": "a\x1bb"})},
		{"custom-bad-utf8", fmt.Sprintf(`style-set:{"Chat":%q,"Style":{"Kind":"custom","Prompt":"x`+"\xff"+`"}}`, chatA)},
		{"custom-1025", rsSet(chatA, rsWire{Kind: "custom", Prompt: maxPrompt + "a"})},
		{"oversized-set", fmt.Sprintf(`style-set:{"Chat":%q,"Style":{"Kind":"concise"}`+strings.Repeat(" ", replyLimit+100)+`}`, chatA)},
		{"empty-chat-get", rsGet("")},
		{"empty-chat-set", rsSet("", rsWire{Kind: "concise"})},
		{"missing-chat-get", rsGet(missingID)},
		{"missing-chat-set", rsSet(missingID, rsWire{Kind: "concise"})},
		{"wrong-chat-get", rsGet(chatB)},
		{"wrong-chat-set", rsSet(chatB, rsWire{Kind: "concise"})},
		{"upper-chat-get", rsGet(strings.ToUpper(chatA))},
		{"path-rel-get", rsGet("../trial.json")},
		{"path-rel-set", rsSet("../trial.json", rsWire{Kind: "concise"})},
		{"path-abs-get", rsGet("/etc/passwd")},
		{"path-slash-set", rsSet("a/b", rsWire{Kind: "concise"})},
		{"path-dotdot-set", rsSet("..", rsWire{Kind: "concise"})},
	}
	qaReject(t, r1, "InvalidAction", badVerbs...)

	// While viewing an unsent new chat, style-get/set for any existing chat ID is also rejected.
	r1.must("chat-new")
	qaReject(t, r1, "InvalidAction",
		[2]string{"new-chat-empty-get", rsGet("")},
		[2]string{"new-chat-empty-set", rsSet("", rsWire{Kind: "concise"})},
		[2]string{"new-chat-other-get", rsGet(chatA)},
		[2]string{"new-chat-other-set", rsSet(chatA, rsWire{Kind: "concise"})},
	)
	r1.must("chat-open:" + chatA)
	if stillA := rsParse(t, qaRaw(t, r1, rsGet(chatA))); stillA.Style.Kind != "custom" || stillA.Style.Prompt != secretA {
		t.Fatalf("prior style A changed after rejected verbs: %+v", stillA)
	}
	r1.must("chat-open:" + chatB)
	if stillB := rsParse(t, qaRaw(t, r1, rsGet(chatB))); stillB.Style.Kind != "detailed" {
		t.Fatalf("prior style B changed after wrong-chat set: %+v", stillB)
	}
	r1.quit()
	<-r1.code

	// Restart: styles persist, setting default removes entry, and settings alone start NO worker.
	promptsBefore := len(agent.allPrompts())
	r2 := open()
	r2.must("chat-open:" + chatA)
	if gotA := rsParse(t, qaRaw(t, r2, rsGet(chatA))); gotA.Chat != chatA || gotA.Style.Kind != "custom" || gotA.Style.Prompt != secretA {
		t.Fatalf("restarted style A = %+v", gotA)
	}
	r2.must("chat-open:" + chatB)
	if gotB := rsParse(t, qaRaw(t, r2, rsGet(chatB))); gotB.Chat != chatB || gotB.Style.Kind != "detailed" {
		t.Fatalf("restarted style B = %+v", gotB)
	}
	// Setting chatA back to default removes its persisted style from disk while keeping chatB intact.
	r2.must("chat-open:" + chatA)
	if cleared := rsParse(t, qaRaw(t, r2, rsSet(chatA, rsWire{Kind: "default"}))); cleared.Chat != chatA || cleared.Style.Kind != "default" || cleared.Style.Prompt != "" {
		t.Fatalf("set default A = %+v", cleared)
	}
	_, afterClear := styleFilesOnDisk(t, stateDir, baseline)
	qaNoLeak(t, "after set default", afterClear, "STYLE_SECRET_A", secretA, chatA)
	// Restore custom styles on both chats for delete/symlink tests (while both remain open).
	qaRaw(t, r2, rsSet(chatA, rsWire{Kind: "custom", Prompt: secretA}))
	r2.must("chat-open:" + chatB)
	secretB := "STYLE_SECRET_B"
	qaRaw(t, r2, rsSet(chatB, rsWire{Kind: "custom", Prompt: secretB}))
	if r2.started() != 0 || len(agent.allPrompts()) != promptsBefore {
		t.Fatalf("settings alone started worker: starts=%d prompts=%d->%d", r2.started(), promptsBefore, len(agent.allPrompts()))
	}

	// Delete chatA removes only chatA's style; surviving chatB style stays intact.
	r2.must(r2.idsJSON("chat-delete:", []string{chatA}, nil))
	_, afterDelA := styleFilesOnDisk(t, stateDir, baseline)
	qaNoLeak(t, "after chat-delete A", afterDelA, "STYLE_SECRET_A", secretA, chatA)
	if !strings.Contains(afterDelA, secretB) {
		t.Fatalf("chat-delete A removed surviving chat B style")
	}
	qaReject(t, r2, "InvalidAction", [2]string{"deleted-get", rsGet(chatA)})

	// Symlink refusal on the discovered style file: never leak or overwrite symlink target.
	pathsB, _ := styleFilesOnDisk(t, stateDir, baseline)
	var targetStyleFile string
	for _, p := range pathsB {
		data, err := os.ReadFile(p)
		if err == nil && bytes.Contains(data, []byte(secretB)) {
			targetStyleFile = p
			break
		}
	}
	if targetStyleFile == "" {
		t.Fatalf("could not locate style file containing %q", secretB)
	}
	origBytes, err := os.ReadFile(targetStyleFile)
	if err != nil {
		t.Fatal(err)
	}
	r2.quit()
	<-r2.code

	outside := filepath.Join(t.TempDir(), "secret-style.json")
	outsideBody := bytes.ReplaceAll(origBytes, []byte(secretB), []byte("SYMLINK_STYLE_SECRET"))
	if err := os.WriteFile(outside, outsideBody, 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(targetStyleFile); err != nil || os.Symlink(outside, targetStyleFile) != nil {
		t.Fatalf("setup symlink on %s: %v", targetStyleFile, err)
	}
	r3 := open()
	r3.must("chat-open:" + chatB)
	if raw, derr, err := r3.dispatchTimed(rsGet(chatB)); err != nil {
		t.Fatalf("symlink style-get err=%v", err)
	} else if derr == nil {
		if got := rsParse(t, raw); got.Style.Kind != "default" {
			t.Fatalf("symlink style-get leaked non-default: %s", raw)
		}
		qaNoLeak(t, "symlink style-get", raw, "SYMLINK_STYLE_SECRET")
	}
	_, _, _ = r3.dispatchTimed(rsSet(chatB, rsWire{Kind: "concise"}))
	afterOut, _ := os.ReadFile(outside)
	trialAfter, _ := os.ReadFile(filepath.Join(sub, "trial.json"))
	if p, err := pref.Load(stateDir); err != nil || !p.ShareAccepted || !bytes.Equal(trialAfter, trialBefore) || !bytes.Equal(afterOut, outsideBody) {
		t.Fatalf("prefs or symlink target damaged: pref=%+v err=%v", p, err)
	}
	// Restore real file and test delete-all cleanup.
	_ = os.Remove(targetStyleFile)
	r3.must("chat-open:" + chatB)
	qaRaw(t, r3, rsSet(chatB, rsWire{Kind: "custom", Prompt: secretB}))
	r3.must(r3.deleteAll())
	_, afterDelAll := styleFilesOnDisk(t, stateDir, baseline)
	qaNoLeak(t, "after delete-all", afterDelAll, secretB, chatB)
	r3.quit()
	<-r3.code

	// Disconnect/reconnect preserves persisted styles while blocking verbs during disconnect;
	// signed-out purge (single chat-delete and chat-delete-all) removes persisted styles.
	stateDir4 := t.TempDir()
	r4 := newCLIRig(t, newScriptAgent(t), stateDir4, onDesktop)
	chatX := r4.answer("Purge X").Chat
	r4.must("chat-new")
	chatY := r4.answer("Purge Y").Chat
	base4 := nonHistoryFiles(t, stateDir4)
	r4.must("chat-open:" + chatX)
	qaRaw(t, r4, rsSet(chatX, rsWire{Kind: "custom", Prompt: "STYLE_PURGE_X"}))
	r4.must("chat-open:" + chatY)
	qaRaw(t, r4, rsSet(chatY, rsWire{Kind: "custom", Prompt: "STYLE_PURGE_Y"}))

	r4.must("logout")
	qaReject(t, r4, "InvalidAction",
		[2]string{"off-get", rsGet(chatY)},
		[2]string{"off-set", rsSet(chatY, rsWire{Kind: "concise"})},
	)
	r4.must("connect")
	r4.must("chat-open:" + chatY)
	if gotY := rsParse(t, qaRaw(t, r4, rsGet(chatY))); gotY.Chat != chatY || gotY.Style.Kind != "custom" || gotY.Style.Prompt != "STYLE_PURGE_Y" {
		t.Fatalf("style Y lost across disconnect/connect: %+v", gotY)
	}

	arrOut, relOut := r4.hold("signed-out")
	outDone := make(chan struct{})
	go func() {
		defer close(outDone)
		_, _ = r4.tr.signOut()
	}()
	r4.arrive(arrOut)
	qaReject(t, r4, "InvalidAction",
		[2]string{"signedout-get", rsGet(chatY)},
		[2]string{"signedout-set", rsSet(chatY, rsWire{Kind: "concise"})},
	)
	qaRaw(t, r4, r4.idsJSON("chat-delete:", []string{chatX}, nil))
	_, afterPurgeX := styleFilesOnDisk(t, stateDir4, base4)
	qaNoLeak(t, "signed-out purge X", afterPurgeX, "STYLE_PURGE_X", chatX)
	if !strings.Contains(afterPurgeX, "STYLE_PURGE_Y") {
		t.Fatalf("signed-out single purge removed surviving chat Y style")
	}
	qaRaw(t, r4, r4.deleteAll())
	_, afterPurgeAll := styleFilesOnDisk(t, stateDir4, base4)
	qaNoLeak(t, "signed-out purge all", afterPurgeAll, "STYLE_PURGE_Y", chatY)
	relOut()
	<-outDone
	<-r4.code
}

func rsProfileDir(t *testing.T, histDir string) string {
	t.Helper()
	entries, err := os.ReadDir(histDir)
	if err != nil {
		t.Fatalf("read history dir %s: %v", histDir, err)
	}
	for _, de := range entries {
		if de.IsDir() && validChatID(de.Name()) {
			return filepath.Join(histDir, de.Name())
		}
	}
	t.Fatalf("no profile dir found in %s", histDir)
	return ""
}

func rsBlockAsDir(t *testing.T, p string) {
	t.Helper()
	_ = os.Remove(p)
	if err := os.Mkdir(p, 0o700); err != nil {
		t.Fatalf("mkdir blocker %s: %v", p, err)
	}
	if err := os.WriteFile(filepath.Join(p, "keep"), []byte("x"), 0o600); err != nil {
		t.Fatalf("write blocker %s: %v", p, err)
	}
}

func rsPlaceUnrelatedAndSymlink(t *testing.T, stateDir string) (unrelated, symPath, outside string, outsideBody []byte) {
	t.Helper()
	stylesDir := filepath.Join(stateDir, "island-ai", "reply-styles")
	unrelated = filepath.Join(stylesDir, "notes.txt")
	if err := os.WriteFile(unrelated, []byte("unrelated-keep"), 0o600); err != nil {
		t.Fatal(err)
	}
	outside = filepath.Join(t.TempDir(), "outside-style.json")
	outsideBody = []byte(`{"Kind":"custom","Prompt":"SYMLINK_KEEP"}`)
	if err := os.WriteFile(outside, outsideBody, 0o600); err != nil {
		t.Fatal(err)
	}
	symPath = filepath.Join(stylesDir, strings.Repeat("d", 32)+".json")
	if err := os.Symlink(outside, symPath); err != nil {
		t.Fatal(err)
	}
	return unrelated, symPath, outside, outsideBody
}

func rsCheckUnrelatedAndSymlink(t *testing.T, unrelated, symPath, outside string, outsideBody []byte) {
	t.Helper()
	if got, err := os.ReadFile(unrelated); err != nil || string(got) != "unrelated-keep" {
		t.Fatalf("unrelated file touched: err=%v got=%q", err, got)
	}
	if fi, err := os.Lstat(symPath); err != nil || fi.Mode()&os.ModeSymlink == 0 {
		t.Fatalf("symlink entry touched: err=%v fi=%v", err, fi)
	}
	if got, err := os.ReadFile(outside); err != nil || !bytes.Equal(got, outsideBody) {
		t.Fatalf("symlink target touched: err=%v", err)
	}
}

func rsStylePath(stateDir, chat string) string {
	return filepath.Join(stateDir, "island-ai", "reply-styles", chat+".json")
}

func TestReplyStylePartialAndFailedDeletion(t *testing.T) {
	// 1. Signed-in partial chat-delete-all (chatA unlinked, chatB blocked by non-empty dir -> EISDIR).
	t.Run("signed-in-partial-delete-all", func(t *testing.T) {
		stateDir := t.TempDir()
		r := newCLIRig(t, newScriptAgent(t), stateDir, onDesktop)
		chatA := r.answer("DelAll A").Chat
		r.must("chat-new")
		chatB := r.answer("DelAll B").Chat
		r.must("chat-open:" + chatA)
		qaRaw(t, r, rsSet(chatA, rsWire{Kind: "custom", Prompt: "STYLE_DELALL_A"}))
		r.must("chat-open:" + chatB)
		qaRaw(t, r, rsSet(chatB, rsWire{Kind: "custom", Prompt: "STYLE_DELALL_B"}))
		unrelated, symPath, outside, outsideBody := rsPlaceUnrelatedAndSymlink(t, stateDir)

		profile := rsProfileDir(t, r.dir)
		rsBlockAsDir(t, filepath.Join(profile, "chats", chatB+".jsonl"))
		if _, name := r.call(r.deleteAll()); name != "HistoryError" {
			t.Fatalf("partial delete-all = %q, want HistoryError", name)
		}
		if _, err := os.Lstat(rsStylePath(stateDir, chatA)); !os.IsNotExist(err) {
			t.Fatalf("deleted chatA style silently remained after partial delete-all: err=%v", err)
		}
		if _, err := os.Lstat(rsStylePath(stateDir, chatB)); err != nil {
			t.Fatalf("surviving chatB style lost after partial delete-all: err=%v", err)
		}
		rsCheckUnrelatedAndSymlink(t, unrelated, symPath, outside, outsideBody)
	})

	// 2. Signed-in chat-delete-all where all chats unlink but saveIndex fails.
	t.Run("signed-in-delete-all-index-failure", func(t *testing.T) {
		stateDir := t.TempDir()
		r := newCLIRig(t, newScriptAgent(t), stateDir, onDesktop)
		chatA := r.answer("Idx A").Chat
		r.must("chat-open:" + chatA)
		qaRaw(t, r, rsSet(chatA, rsWire{Kind: "custom", Prompt: "STYLE_IDX_A"}))
		unrelated, symPath, outside, outsideBody := rsPlaceUnrelatedAndSymlink(t, stateDir)

		profile := rsProfileDir(t, r.dir)
		rsBlockAsDir(t, filepath.Join(profile, "index.json"))
		if _, name := r.call(r.deleteAll()); name != "HistoryError" {
			t.Fatalf("index-fail delete-all = %q, want HistoryError", name)
		}
		if _, err := os.Lstat(rsStylePath(stateDir, chatA)); !os.IsNotExist(err) {
			t.Fatalf("deleted chatA style silently remained after index failure: err=%v", err)
		}
		rsCheckUnrelatedAndSymlink(t, unrelated, symPath, outside, outsideBody)
	})

	// 3. Signed-out partial purge (both chat-delete and chat-delete-all) before LockProfile.
	t.Run("signed-out-partial-purge-unlocked", func(t *testing.T) {
		stateDir := t.TempDir()
		r := newCLIRig(t, newScriptAgent(t), stateDir, onDesktop)
		chatA := r.answer("SO A").Chat
		r.must("chat-new")
		chatB := r.answer("SO B").Chat
		r.must("chat-new")
		chatC := r.answer("SO C").Chat
		r.must("chat-open:" + chatA)
		qaRaw(t, r, rsSet(chatA, rsWire{Kind: "custom", Prompt: "STYLE_SO_A"}))
		r.must("chat-open:" + chatB)
		qaRaw(t, r, rsSet(chatB, rsWire{Kind: "custom", Prompt: "STYLE_SO_B"}))
		r.must("chat-open:" + chatC)
		qaRaw(t, r, rsSet(chatC, rsWire{Kind: "custom", Prompt: "STYLE_SO_C"}))
		unrelated, symPath, outside, outsideBody := rsPlaceUnrelatedAndSymlink(t, stateDir)

		profile := rsProfileDir(t, r.dir)
		rsBlockAsDir(t, filepath.Join(profile, "chats", chatB+".jsonl"))

		arrOut, relOut := r.hold("signed-out")
		outDone := make(chan struct{})
		go func() {
			defer close(outDone)
			_, _ = r.tr.signOut()
		}()
		r.arrive(arrOut)

		if _, name := r.call(r.idsJSON("chat-delete:", []string{chatA, chatB}, nil)); name != "HistoryError" {
			t.Fatalf("signed-out partial chat-delete = %q, want HistoryError", name)
		}
		if _, err := os.Lstat(rsStylePath(stateDir, chatA)); !os.IsNotExist(err) {
			t.Fatalf("signed-out deleted chatA style silently remained: err=%v", err)
		}
		if _, err := os.Lstat(rsStylePath(stateDir, chatB)); err != nil {
			t.Fatalf("signed-out surviving chatB style lost: err=%v", err)
		}
		if _, err := os.Lstat(rsStylePath(stateDir, chatC)); err != nil {
			t.Fatalf("signed-out untouched chatC style lost: err=%v", err)
		}

		if _, name := r.call(r.deleteAll()); name != "HistoryError" {
			t.Fatalf("signed-out partial delete-all = %q, want HistoryError", name)
		}
		if _, err := os.Lstat(rsStylePath(stateDir, chatC)); !os.IsNotExist(err) {
			t.Fatalf("signed-out deleted chatC style silently remained after delete-all: err=%v", err)
		}
		if _, err := os.Lstat(rsStylePath(stateDir, chatB)); err != nil {
			t.Fatalf("signed-out surviving chatB style lost after delete-all: err=%v", err)
		}
		rsCheckUnrelatedAndSymlink(t, unrelated, symPath, outside, outsideBody)
		relOut()
		<-outDone
		<-r.code
	})

	// 4. Signed-out partial and totally-failed purge AFTER LockProfile set s.locked=true (profile dir 0500).
	t.Run("signed-out-partial-and-failed-purge-locked", func(t *testing.T) {
		stateDir := t.TempDir()
		r := newCLIRig(t, newScriptAgent(t), stateDir, onDesktop)
		chatX := r.answer("LK X").Chat
		r.must("chat-new")
		chatY := r.answer("LK Y").Chat
		r.must("chat-new")
		chatZ := r.answer("LK Z").Chat
		r.must("chat-open:" + chatX)
		qaRaw(t, r, rsSet(chatX, rsWire{Kind: "custom", Prompt: "STYLE_LK_X"}))
		r.must("chat-open:" + chatY)
		qaRaw(t, r, rsSet(chatY, rsWire{Kind: "custom", Prompt: "STYLE_LK_Y"}))
		r.must("chat-open:" + chatZ)
		qaRaw(t, r, rsSet(chatZ, rsWire{Kind: "custom", Prompt: "STYLE_LK_Z"}))
		unrelated, symPath, outside, outsideBody := rsPlaceUnrelatedAndSymlink(t, stateDir)

		profile := rsProfileDir(t, r.dir)
		chatsDir := filepath.Join(profile, "chats")
		rsBlockAsDir(t, filepath.Join(chatsDir, chatY+".jsonl"))
		if err := os.Chmod(profile, 0o500); err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() {
			_ = os.Chmod(chatsDir, 0o700)
			_ = os.Chmod(profile, 0o700)
		})

		// signOut fails to write profile.json -> broker stays alive with s.locked == true.
		if _, derr := r.tr.signOut(); derr != nil {
			t.Fatalf("signOut derr=%v", derr)
		}
		if _, name := r.call(r.idsJSON("chat-delete:", []string{chatX, chatY}, nil)); name != "HistoryError" {
			t.Fatalf("locked signed-out partial purge = %q, want HistoryError", name)
		}
		if _, err := os.Lstat(rsStylePath(stateDir, chatX)); !os.IsNotExist(err) {
			t.Fatalf("locked signed-out deleted chatX style silently remained: err=%v", err)
		}
		if _, err := os.Lstat(rsStylePath(stateDir, chatY)); err != nil {
			t.Fatalf("locked signed-out surviving chatY style lost: err=%v", err)
		}
		if _, err := os.Lstat(rsStylePath(stateDir, chatZ)); err != nil {
			t.Fatalf("locked signed-out untouched chatZ style lost: err=%v", err)
		}

		// Now make chats/ itself read-only so delete-all deletes nothing; chatY and chatZ styles must survive.
		if err := os.Chmod(chatsDir, 0o500); err != nil {
			t.Fatal(err)
		}
		if _, name := r.call(r.deleteAll()); name != "HistoryError" {
			t.Fatalf("locked signed-out failed delete-all = %q, want HistoryError", name)
		}
		if _, err := os.Lstat(rsStylePath(stateDir, chatY)); err != nil {
			t.Fatalf("locked failed delete-all removed surviving chatY style: err=%v", err)
		}
		if _, err := os.Lstat(rsStylePath(stateDir, chatZ)); err != nil {
			t.Fatalf("locked failed delete-all removed surviving chatZ style: err=%v", err)
		}
		// Make chats/ writable again so delete-all unlinks chatZ while chatY still blocks and saveIndex still fails.
		if err := os.Chmod(chatsDir, 0o700); err != nil {
			t.Fatal(err)
		}
		if _, name := r.call(r.deleteAll()); name != "HistoryError" {
			t.Fatalf("locked signed-out partial delete-all = %q, want HistoryError", name)
		}
		if _, err := os.Lstat(rsStylePath(stateDir, chatZ)); !os.IsNotExist(err) {
			t.Fatalf("locked signed-out deleted chatZ style silently remained: err=%v", err)
		}
		if _, err := os.Lstat(rsStylePath(stateDir, chatY)); err != nil {
			t.Fatalf("locked signed-out surviving chatY style lost after delete-all: err=%v", err)
		}
		rsCheckUnrelatedAndSymlink(t, unrelated, symPath, outside, outsideBody)
	})
}

func TestReplyStyleFirstTurnFailureQueueAndNonBlocking(t *testing.T) {
	// 1. Style persistence failure on first turn must NOT block live turn, logs fixed code, and is not misleading.
	t.Run("first-turn-style-save-failure-non-blocking", func(t *testing.T) {
		stateDir := t.TempDir()
		r := newCLIRig(t, newScriptAgent(t), stateDir, onDesktop)
		blocker := filepath.Join(stateDir, "island-ai", "reply-styles")
		if err := os.MkdirAll(filepath.Dir(blocker), 0o700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(blocker, []byte("not-a-dir"), 0o600); err != nil {
			t.Fatal(err)
		}

		stylePrompt := "STYLE_UNWRITABLE_FIRST"
		got := rsSend(r, "Hello live turn", "", rsWire{Kind: "custom", Prompt: stylePrompt}, 0)
		if got.Chat == "" {
			t.Fatalf("first turn did not create chat when style save failed")
		}
		if p := r.agent.allPrompts(); !slices.Equal(p, []string{stylePrompt + "\n\nHello live turn"}) {
			t.Fatalf("worker prompt mismatch on style save failure: %q", p)
		}
		if !slices.Contains(r.log(), "reply-style=save-failed") {
			t.Fatalf("expected fixed diagnostic log reply-style=save-failed, got %v", r.log())
		}
		qaNoLeak(t, "first-turn save-failed log", strings.Join(r.log(), "\n"), stylePrompt, got.Chat)
		qaReject(t, r, "InvalidAction", [2]string{"get-blocked-storage", rsGet(got.Chat)})
		if data, err := os.ReadFile(blocker); err != nil || string(data) != "not-a-dir" {
			t.Fatalf("blocker file altered: err=%v data=%q", err, data)
		}
	})

	// 2. Refused/unsent first turn (worker write fails after recorded) must NOT persist a misleading style.
	t.Run("first-turn-unsent-does-not-persist-style", func(t *testing.T) {
		stateDir := t.TempDir()
		r := newCLIRig(t, newScriptAgent(t), stateDir, onDesktop)
		arr, rel := r.hold("recorded")
		req, tok := rsTurn(r, "Broken pipe first", "", rsWire{Kind: "custom", Prompt: "STYLE_UNSENT_FIRST"}, 0)
		r.must(req)
		r.arrive(arr)
		r.lastRun().deaf()
		rel()
		got := r.until("refused", func(c chatReply) bool {
			return c.Turn.Token == tok && c.Turn.State == "refused" && c.State == "idle"
		})
		r.waitRun(runOff)
		if got.Turn.Reason != "worker" || got.Chat == "" {
			t.Fatalf("unexpected refused first turn state: %+v", got)
		}
		cur := rsParse(t, qaRaw(t, r, rsGet(got.Chat)))
		if cur.Style.Kind != "default" || cur.Style.Prompt != "" {
			t.Fatalf("unsent refused first turn misleadingly persisted style: %+v", cur)
		}
		if _, err := os.Lstat(rsStylePath(stateDir, got.Chat)); !os.IsNotExist(err) {
			t.Fatalf("style file written for refused first turn: err=%v", err)
		}
	})

	// 3. Queued first turn creating a new chat (after initial opening turn cancelled) persists its non-default style.
	t.Run("queued-first-turn-persists-style", func(t *testing.T) {
		stateDir, agent := t.TempDir(), newScriptAgent(t)
		r := newCLIRig(t, agent, stateDir, onDesktop)
		arr, rel := agent.hang("session/new")
		req1, _ := rsTurn(r, "Cancelled first", "", nil, 0)
		r.must(req1)
		r.arrive(arr)
		cur := r.state_()
		r.must(rsReq("queue:", cur, "q-first", "Queued becomes first", "", rsWire{Kind: "custom", Prompt: "STYLE_QUEUED_FIRST"}, 0, false))
		r.must("cancel")
		rel()
		r.until("queue held on new chat", func(c chatReply) bool {
			return c.State == "ready" && c.Chat == "" && r.queueView("poll:edit:0:0").QueueHeld
		})
		r.must("queue-send")
		got := r.sent("q-first")
		if got.Chat == "" {
			t.Fatalf("queued first turn did not create chat")
		}
		if p := agent.allPrompts(); !slices.Equal(p, []string{"STYLE_QUEUED_FIRST\n\nQueued becomes first"}) {
			t.Fatalf("queued first prompt = %q", p)
		}
		saved := rsParse(t, qaRaw(t, r, rsGet(got.Chat)))
		if saved.Style.Kind != "custom" || saved.Style.Prompt != "STYLE_QUEUED_FIRST" {
			t.Fatalf("queued first turn did not persist style: %+v", saved)
		}
	})
}

func TestReplyStyleStrictValidationNestedDuplicateAndCase(t *testing.T) {
	r := newCLIRig(t, newScriptAgent(t), "", onDesktop)
	chat := r.answer("Seed").Chat
	r.must("share-accept")
	r.attach(t.TempDir(), "keep.png", string(testPNG(t, 4, 4)))
	itemID := r.state_().Items[0].ID

	qaRaw(t, r, rsSet(chat, rsWire{Kind: "concise"}))

	qaReject(t, r, "InvalidAction",
		[2]string{"get-lower-key", fmt.Sprintf(`style-get:{"chat":%q}`, chat)},
		[2]string{"get-dup-key", fmt.Sprintf(`style-get:{"Chat":"bad","Chat":%q}`, chat)},
		[2]string{"get-nested-chat", `style-get:{"Chat":{"nested":1}}`},
		[2]string{"get-nested-extra", fmt.Sprintf(`style-get:{"Chat":%q,"Extra":{"nested":1}}`, chat)},
		[2]string{"set-lower-keys", fmt.Sprintf(`style-set:{"chat":%q,"style":{"Kind":"detailed"}}`, chat)},
		[2]string{"set-lower-kind", fmt.Sprintf(`style-set:{"Chat":%q,"Style":{"kind":"detailed"}}`, chat)},
		[2]string{"set-lower-prompt", fmt.Sprintf(`style-set:{"Chat":%q,"Style":{"Kind":"custom","prompt":"ok"}}`, chat)},
		[2]string{"set-dup-style-nested", fmt.Sprintf(`style-set:{"Chat":%q,"Style":{"Kind":"bad","Nested":{"x":1}},"Style":{"Kind":"detailed"}}`, chat)},
		[2]string{"set-dup-prompt-nested", fmt.Sprintf(`style-set:{"Chat":%q,"Style":{"Kind":"custom","Prompt":{"nested":1},"Prompt":"ok"}}`, chat)},
		[2]string{"set-nested-kind", fmt.Sprintf(`style-set:{"Chat":%q,"Style":{"Kind":{"nested":1}}}`, chat)},
		[2]string{"set-nested-prompt", fmt.Sprintf(`style-set:{"Chat":%q,"Style":{"Kind":"custom","Prompt":{"nested":1}}}`, chat)},
		[2]string{"set-nested-extra", fmt.Sprintf(`style-set:{"Chat":%q,"Style":{"Kind":"detailed","Extra":{"nested":1}}}`, chat)},
		[2]string{"set-null-prompt-preset", fmt.Sprintf(`style-set:{"Chat":%q,"Style":{"Kind":"detailed","Prompt":null}}`, chat)},
		[2]string{"set-empty-prompt-default", fmt.Sprintf(`style-set:{"Chat":%q,"Style":{"Kind":"default","Prompt":""}}`, chat)},
	)
	if still := rsParse(t, qaRaw(t, r, rsGet(chat))); still.Style.Kind != "concise" {
		t.Fatalf("prior style changed after invalid style-set: %+v", still)
	}

	qaReject(t, r, "InvalidTurn",
		[2]string{"turn-lower-field", fmt.Sprintf(`turn:{"Text":"ok","Items":[%q],"Token":"st1","Chat":%q,"replyStyle":{"Kind":"concise"}}`, itemID, chat)},
		[2]string{"turn-lower-kind", fmt.Sprintf(`turn:{"Text":"ok","Items":[%q],"Token":"st2","Chat":%q,"ReplyStyle":{"kind":"concise"}}`, itemID, chat)},
		[2]string{"turn-lower-prompt", fmt.Sprintf(`turn:{"Text":"ok","Items":[%q],"Token":"st3","Chat":%q,"ReplyStyle":{"Kind":"custom","prompt":"ok"}}`, itemID, chat)},
		[2]string{"turn-dup-style-null", fmt.Sprintf(`turn:{"Text":"ok","Items":[%q],"Token":"st4","Chat":%q,"ReplyStyle":null,"ReplyStyle":{"Kind":"concise"}}`, itemID, chat)},
		[2]string{"turn-dup-style-nested", fmt.Sprintf(`turn:{"Text":"ok","Items":[%q],"Token":"st5","Chat":%q,"ReplyStyle":{"Kind":"bad","Nested":{"x":1}},"ReplyStyle":{"Kind":"concise"}}`, itemID, chat)},
		[2]string{"turn-dup-prompt-nested", fmt.Sprintf(`turn:{"Text":"ok","Items":[%q],"Token":"st6","Chat":%q,"ReplyStyle":{"Kind":"custom","Prompt":{"nested":1},"Prompt":"ok"}}`, itemID, chat)},
		[2]string{"turn-nested-extra-top", fmt.Sprintf(`turn:{"Text":"ok","Items":[%q],"Token":"st7","Chat":%q,"ReplyStyle":{"Kind":"concise"},"Extra":{"nested":1}}`, itemID, chat)},
		[2]string{"turn-nested-kind", fmt.Sprintf(`turn:{"Text":"ok","Items":[%q],"Token":"st8","Chat":%q,"ReplyStyle":{"Kind":{"nested":1}}}`, itemID, chat)},
		[2]string{"turn-nested-prompt", fmt.Sprintf(`turn:{"Text":"ok","Items":[%q],"Token":"st9","Chat":%q,"ReplyStyle":{"Kind":"custom","Prompt":{"nested":1}}}`, itemID, chat)},
	)
	if len(r.state_().Items) != 1 || r.state_().Items[0].ID != itemID {
		t.Fatalf("rejected strict turns lost staged item: %+v", r.state_().Items)
	}

	cur, tokHold, rel := rsHang(r, "hold", "", nil)
	defer rel()
	qaReject(t, r, "InvalidTurn",
		[2]string{"q-lower-field", fmt.Sprintf(`queue:{"After":%q,"Text":"ok","Items":[],"Token":"sq1","Chat":%q,"replyStyle":{"Kind":"concise"}}`, cur.Turn.Token, chat)},
		[2]string{"q-dup-style-nested", fmt.Sprintf(`queue:{"After":%q,"Text":"ok","Items":[],"Token":"sq2","Chat":%q,"ReplyStyle":{"Kind":"bad","Nested":{"x":1}},"ReplyStyle":{"Kind":"concise"}}`, cur.Turn.Token, chat)},
		[2]string{"q-nested-extra-top", fmt.Sprintf(`queue:{"After":%q,"Text":"ok","Items":[],"Token":"sq3","Chat":%q,"ReplyStyle":{"Kind":"concise"},"Extra":{"nested":1}}`, cur.Turn.Token, chat)},
		[2]string{"q-nested-prompt", fmt.Sprintf(`queue:{"After":%q,"Text":"ok","Items":[],"Token":"sq4","Chat":%q,"ReplyStyle":{"Kind":"custom","Prompt":{"nested":1}}}`, cur.Turn.Token, chat)},
	)
	if len(r.queueView("poll:edit:0:0").Queue) != 0 {
		t.Fatalf("rejected strict queue requests mutated queue")
	}
	rel()
	r.sent(tokHold)
}

func rsProfileDirForChat(t *testing.T, histDir, chat string) string {
	t.Helper()
	found, err := filepath.Glob(filepath.Join(histDir, "*", "chats", chat+".jsonl"))
	if err != nil || len(found) != 1 {
		t.Fatalf("locate chat %s in %s: found=%v err=%v", chat, histDir, found, err)
	}
	return filepath.Dir(filepath.Dir(found[0]))
}

func rsAssertStyleFile(t *testing.T, path string, want []byte) {
	t.Helper()
	got, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("style file %s missing or unreadable: %v", path, err)
	}
	if !bytes.Equal(got, want) {
		t.Fatalf("style file %s mutated: got=%q want=%q", path, got, want)
	}
}

func TestReplyStyleProfileIsolationAndCleanupFailure(t *testing.T) {
	seedLockedProfile := func(t *testing.T, stateDir, prompt string) (chatID, stylePath string, styleBody []byte) {
		t.Helper()
		r := newCLIRig(t, newScriptAgent(t), stateDir, onDesktop)
		chatID = r.answer("Other profile").Chat
		r.must("chat-open:" + chatID)
		qaRaw(t, r, rsSet(chatID, rsWire{Kind: "custom", Prompt: prompt}))
		stylePath = rsStylePath(stateDir, chatID)
		var err error
		styleBody, err = os.ReadFile(stylePath)
		if err != nil {
			t.Fatalf("read profile 1 style: %v", err)
		}
		if _, derr := r.tr.signOut(); derr != nil {
			t.Fatalf("signOut profile 1: %v", derr)
		}
		<-r.code
		return chatID, stylePath, styleBody
	}

	t.Run("signed-in-targeted-delete-all-and-partial", func(t *testing.T) {
		stateDir := t.TempDir()
		chatP1, p1Path, p1Body := seedLockedProfile(t, stateDir, "STYLE_OTHER_PROFILE_IN")
		orphanID := strings.Repeat("e", 32)
		orphanPath := rsStylePath(stateDir, orphanID)
		orphanBody := []byte(`{"Kind":"concise"}`)
		if err := os.WriteFile(orphanPath, orphanBody, 0o600); err != nil {
			t.Fatal(err)
		}

		r := newCLIRig(t, newScriptAgent(t), stateDir, onDesktop)
		_ = r.state_()
		if len(r.chats()) != 0 {
			t.Fatalf("new profile after sign-out saw prior chats: %+v", r.chats())
		}
		chatA := r.answer("P2 A").Chat
		r.must("chat-new")
		chatB := r.answer("P2 B").Chat
		r.must("chat-new")
		chatC := r.answer("P2 C").Chat
		for _, tc := range [][2]string{{chatA, "STYLE_P2_A"}, {chatB, "STYLE_P2_B"}, {chatC, "STYLE_P2_C"}} {
			r.must("chat-open:" + tc[0])
			qaRaw(t, r, rsSet(tc[0], rsWire{Kind: "custom", Prompt: tc[1]}))
		}
		p2Chats := filepath.Join(rsProfileDirForChat(t, r.dir, chatA), "chats")

		// Targeted delete naming another profile's ID or never-present ID must keep those styles.
		r.must(r.idsJSON("chat-delete:", []string{chatP1, orphanID}, nil))
		rsAssertStyleFile(t, p1Path, p1Body)
		rsAssertStyleFile(t, orphanPath, orphanBody)

		// Mixed targeted delete removes only the active profile's deleted chat style.
		r.must(r.idsJSON("chat-delete:", []string{chatP1, chatA}, nil))
		if _, err := os.Lstat(rsStylePath(stateDir, chatA)); !os.IsNotExist(err) {
			t.Fatalf("active deleted chatA style remained: err=%v", err)
		}
		rsAssertStyleFile(t, p1Path, p1Body)
		rsAssertStyleFile(t, orphanPath, orphanBody)

		// Partial delete-all removes only the active chat actually unlinked, never other profiles.
		blockerC := filepath.Join(p2Chats, chatC+".jsonl")
		rsBlockAsDir(t, blockerC)
		if _, name := r.call(r.deleteAll()); name != "HistoryError" {
			t.Fatalf("partial delete-all = %q, want HistoryError", name)
		}
		if _, err := os.Lstat(rsStylePath(stateDir, chatB)); !os.IsNotExist(err) {
			t.Fatalf("active deleted chatB style remained after partial delete-all: err=%v", err)
		}
		if _, err := os.Lstat(rsStylePath(stateDir, chatC)); err != nil {
			t.Fatalf("surviving chatC style lost after partial delete-all: err=%v", err)
		}
		rsAssertStyleFile(t, p1Path, p1Body)
		rsAssertStyleFile(t, orphanPath, orphanBody)

		// Successful delete-all (including when profile becomes empty) keeps other profiles intact.
		if err := os.RemoveAll(blockerC); err != nil {
			t.Fatal(err)
		}
		r.must("chat-new")
		chatD := r.answer("P2 D").Chat
		r.must("chat-open:" + chatD)
		qaRaw(t, r, rsSet(chatD, rsWire{Kind: "custom", Prompt: "STYLE_P2_D"}))
		r.must(r.deleteAll())
		for _, gone := range []string{chatC, chatD} {
			if _, err := os.Lstat(rsStylePath(stateDir, gone)); !os.IsNotExist(err) {
				t.Fatalf("active deleted %s style remained after delete-all: err=%v", gone, err)
			}
		}
		rsAssertStyleFile(t, p1Path, p1Body)
		rsAssertStyleFile(t, orphanPath, orphanBody)
		r.must(r.deleteAll())
		rsAssertStyleFile(t, p1Path, p1Body)
		rsAssertStyleFile(t, orphanPath, orphanBody)
	})

	t.Run("signed-out-purge-unlocked-and-locked", func(t *testing.T) {
		stateDir := t.TempDir()
		chatP1, p1Path, p1Body := seedLockedProfile(t, stateDir, "STYLE_OTHER_PROFILE_OUT")
		orphanID := strings.Repeat("e", 32)
		orphanPath := rsStylePath(stateDir, orphanID)
		orphanBody := []byte(`{"Kind":"detailed"}`)
		if err := os.WriteFile(orphanPath, orphanBody, 0o600); err != nil {
			t.Fatal(err)
		}

		// Unlocked signed-out purge (targeted + delete-all).
		r2 := newCLIRig(t, newScriptAgent(t), stateDir, onDesktop)
		chatA := r2.answer("SO2 A").Chat
		r2.must("chat-new")
		chatB := r2.answer("SO2 B").Chat
		r2.must("chat-open:" + chatA)
		qaRaw(t, r2, rsSet(chatA, rsWire{Kind: "custom", Prompt: "STYLE_SO2_A"}))
		r2.must("chat-open:" + chatB)
		qaRaw(t, r2, rsSet(chatB, rsWire{Kind: "custom", Prompt: "STYLE_SO2_B"}))

		arrOut, relOut := r2.hold("signed-out")
		outDone := make(chan struct{})
		go func() {
			defer close(outDone)
			_, _ = r2.tr.signOut()
		}()
		r2.arrive(arrOut)

		qaRaw(t, r2, r2.idsJSON("chat-delete:", []string{chatP1, orphanID, chatA}, nil))
		if _, err := os.Lstat(rsStylePath(stateDir, chatA)); !os.IsNotExist(err) {
			t.Fatalf("signed-out purged chatA style remained: err=%v", err)
		}
		if _, err := os.Lstat(rsStylePath(stateDir, chatB)); err != nil {
			t.Fatalf("signed-out untouched chatB style lost: err=%v", err)
		}
		rsAssertStyleFile(t, p1Path, p1Body)
		rsAssertStyleFile(t, orphanPath, orphanBody)

		qaRaw(t, r2, r2.deleteAll())
		if _, err := os.Lstat(rsStylePath(stateDir, chatB)); !os.IsNotExist(err) {
			t.Fatalf("signed-out purge-all chatB style remained: err=%v", err)
		}
		rsAssertStyleFile(t, p1Path, p1Body)
		rsAssertStyleFile(t, orphanPath, orphanBody)
		relOut()
		<-outDone
		<-r2.code

		// Locked signed-out purge (after LockProfile set s.locked=true).
		r3 := newCLIRig(t, newScriptAgent(t), stateDir, onDesktop)
		chatX := r3.answer("LK3 X").Chat
		r3.must("chat-new")
		chatY := r3.answer("LK3 Y").Chat
		r3.must("chat-new")
		chatZ := r3.answer("LK3 Z").Chat
		for _, tc := range [][2]string{{chatX, "STYLE_LK3_X"}, {chatY, "STYLE_LK3_Y"}, {chatZ, "STYLE_LK3_Z"}} {
			r3.must("chat-open:" + tc[0])
			qaRaw(t, r3, rsSet(tc[0], rsWire{Kind: "custom", Prompt: tc[1]}))
		}
		p3Dir := rsProfileDirForChat(t, r3.dir, chatX)
		rsBlockAsDir(t, filepath.Join(p3Dir, "chats", chatY+".jsonl"))
		if err := os.Chmod(p3Dir, 0o500); err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = os.Chmod(p3Dir, 0o700) })

		if _, derr := r3.tr.signOut(); derr != nil {
			t.Fatalf("locked signOut: %v", derr)
		}
		if _, name := r3.call(r3.idsJSON("chat-delete:", []string{chatP1, orphanID, chatX, chatY}, nil)); name != "HistoryError" {
			t.Fatalf("locked targeted purge = %q, want HistoryError", name)
		}
		if _, err := os.Lstat(rsStylePath(stateDir, chatX)); !os.IsNotExist(err) {
			t.Fatalf("locked purged chatX style remained: err=%v", err)
		}
		if _, err := os.Lstat(rsStylePath(stateDir, chatY)); err != nil {
			t.Fatalf("locked surviving chatY style lost: err=%v", err)
		}
		rsAssertStyleFile(t, p1Path, p1Body)
		rsAssertStyleFile(t, orphanPath, orphanBody)

		if _, name := r3.call(r3.deleteAll()); name != "HistoryError" {
			t.Fatalf("locked partial purge-all = %q, want HistoryError", name)
		}
		if _, err := os.Lstat(rsStylePath(stateDir, chatZ)); !os.IsNotExist(err) {
			t.Fatalf("locked purged chatZ style remained: err=%v", err)
		}
		if _, err := os.Lstat(rsStylePath(stateDir, chatY)); err != nil {
			t.Fatalf("locked surviving chatY style lost after purge-all: err=%v", err)
		}
		rsAssertStyleFile(t, p1Path, p1Body)
		rsAssertStyleFile(t, orphanPath, orphanBody)
	})

	t.Run("cleanup-failure-own-regular-style-logged", func(t *testing.T) {
		checkMode := func(t *testing.T, mode string) {
			stateDir := t.TempDir()
			r := newCLIRig(t, newScriptAgent(t), stateDir, onDesktop)
			plain := r.answer("Plain").Chat
			r.must("chat-new")
			styled := r.answer("Styled").Chat
			prompt := "STYLE_UNWRITABLE_CLEANUP_" + mode
			r.must("chat-open:" + styled)
			qaRaw(t, r, rsSet(styled, rsWire{Kind: "custom", Prompt: prompt}))
			stylesDir := filepath.Join(stateDir, "island-ai", "reply-styles")
			if err := os.Chmod(stylesDir, 0o500); err != nil {
				t.Fatal(err)
			}
			t.Cleanup(func() { _ = os.Chmod(stylesDir, 0o700) })

			// Deleting an active chat without a style file must not emit a false cleanup error.
			r.must(r.idsJSON("chat-delete:", []string{plain}, nil))
			if slices.Contains(r.log(), "reply-style=cleanup-failed") {
				t.Fatalf("%s: unexpected cleanup-failed log for chat without style: %v", mode, r.log())
			}

			switch mode {
			case "targeted":
				r.must(r.idsJSON("chat-delete:", []string{styled}, nil))
			case "delete-all":
				r.must(r.deleteAll())
			case "signed-out-purge":
				arrOut, relOut := r.hold("signed-out")
				outDone := make(chan struct{})
				go func() {
					defer close(outDone)
					_, _ = r.tr.signOut()
				}()
				r.arrive(arrOut)
				qaRaw(t, r, r.deleteAll())
				relOut()
				<-outDone
				<-r.code
			}

			if _, err := os.Lstat(rsStylePath(stateDir, styled)); err != nil {
				t.Fatalf("%s: expected unwritable style file to remain on disk: %v", mode, err)
			}
			if !slices.Contains(r.log(), "reply-style=cleanup-failed") {
				t.Fatalf("%s: missing fixed log reply-style=cleanup-failed, got %v", mode, r.log())
			}
			qaNoLeak(t, mode+" cleanup-failed log", strings.Join(r.log(), "\n"), prompt, styled, stateDir)
		}
		for _, mode := range []string{"targeted", "delete-all", "signed-out-purge"} {
			t.Run(mode, func(t *testing.T) { checkMode(t, mode) })
		}
	})
}
