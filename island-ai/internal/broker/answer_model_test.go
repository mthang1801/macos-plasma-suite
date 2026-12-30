package broker

import (
	"bufio"
	"encoding/json"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/history"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/worker"
)

type answerModelBlock struct {
	ID, Conversation, Message int
	Role, Kind, Text, Status  string
	Model                     string
	hasModel                  bool
}

func pollAnswerModelBlocks(t *testing.T, u *chatUI, prefix string) (string, []answerModelBlock) {
	t.Helper()
	var out []answerModelBlock
	pageModel := ""
	for cur := "0:0"; ; {
		raw, derr, err := u.dispatchTimed(prefix + cur)
		if err != nil || derr != nil {
			t.Fatalf("%s%s: err=%v derr=%v", prefix, cur, err, derr)
		}
		if len(raw) > replyLimit {
			t.Fatalf("%s%s: reply %d > %d", prefix, cur, len(raw), replyLimit)
		}
		var page struct {
			Model  string
			Next   string
			More   bool
			Blocks []json.RawMessage
		}
		if err := json.Unmarshal([]byte(raw), &page); err != nil {
			t.Fatalf("%s%s: unmarshal page: %v", prefix, cur, err)
		}
		pageModel = page.Model
		for _, rb := range page.Blocks {
			var b answerModelBlock
			if err := json.Unmarshal(rb, &b); err != nil {
				t.Fatalf("%s%s: unmarshal block: %v", prefix, cur, err)
			}
			var fields map[string]json.RawMessage
			if err := json.Unmarshal(rb, &fields); err != nil {
				t.Fatalf("%s%s: unmarshal block fields: %v", prefix, cur, err)
			}
			_, b.hasModel = fields["Model"]
			out = append(out, b)
		}
		if !page.More {
			return pageModel, out
		}
		if page.Next == cur {
			t.Fatalf("%s%s: cursor stalled", prefix, cur)
		}
		cur = page.Next
	}
}

func assertAnswerModels(t *testing.T, label string, blocks []answerModelBlock, want []string) [][]answerModelBlock {
	t.Helper()
	var groups [][]answerModelBlock
	for i, b := range blocks {
		if b.Role != "assistant" {
			if b.hasModel || b.Model != "" {
				t.Errorf("%s: non-assistant block %d (%s/%s) has Model=%q (present=%t), want omitted",
					label, i, b.Role, b.Kind, b.Model, b.hasModel)
			}
			continue
		}
		if n := len(groups); n > 0 && groups[n-1][0].ID == b.ID && groups[n-1][0].Conversation == b.Conversation {
			groups[n-1] = append(groups[n-1], b)
		} else {
			groups = append(groups, []answerModelBlock{b})
		}
	}
	if len(groups) != len(want) {
		t.Fatalf("%s: got %d assistant answers, want %d", label, len(groups), len(want))
	}
	for i, g := range groups {
		first := g[0]
		if want[i] == "" {
			if first.hasModel || first.Model != "" {
				t.Errorf("%s: answer[%d] first block has Model=%q (present=%t), want omitted for legacy missing ID",
					label, i, first.Model, first.hasModel)
			}
		} else if !first.hasModel || first.Model != want[i] {
			t.Errorf("%s: answer[%d] first block (%s) Model=%q (present=%t), want %q",
				label, i, first.Kind, first.Model, first.hasModel, want[i])
		}
		for j, cont := range g[1:] {
			if cont.hasModel || cont.Model != "" {
				t.Errorf("%s: answer[%d] continuation block %d (%s) has Model=%q (present=%t), want omitted",
					label, i, j+1, cont.Kind, cont.Model, cont.hasModel)
			}
		}
	}
	return groups
}

func TestAnswerModelHistoricalMixedAndLegacy(t *testing.T) {
	a := newScriptAgent(t)
	a.setModels("gemini-4-hydrogen-medium", "gemini-4-neon-high", "claude-sonnet-4.6-medium", "claude-opus-5.1-high")
	r := newChatRig(t, a)

	// Move current picker to Claude Opus so it differs from every historical turn below.
	r.must("model:claude-opus-5.1")
	r.until("opus", func(c chatReply) bool { return c.State == "ready" && c.Model == "claude-opus-5.1" })

	st := r.tr.hist
	chat, _, err := st.BeginTurn("", "", "", "câu cũ không model", nil)
	if err != nil {
		t.Fatalf("BeginTurn legacy: %v", err)
	}
	if _, err := st.EndTurn(chat, history.Message{Text: "đáp cũ", Status: "done"}); err != nil {
		t.Fatalf("EndTurn legacy: %v", err)
	}
	if _, _, err := st.BeginTurn(chat, "claude-sonnet-4.6", "high", "hỏi claude", nil); err != nil {
		t.Fatalf("BeginTurn claude: %v", err)
	}
	mdReply := "# Tiêu đề\n\nĐoạn **đậm**\n\n```go\nprintln(1)\n```"
	if _, err := st.EndTurn(chat, history.Message{Text: mdReply, Status: "done"}); err != nil {
		t.Fatalf("EndTurn claude: %v", err)
	}
	if _, _, err := st.BeginTurn(chat, "gemini-4-neon", "medium", "hỏi neon", nil); err != nil {
		t.Fatalf("BeginTurn neon: %v", err)
	}
	if _, err := st.EndTurn(chat, history.Message{Text: "đáp neon", Status: "done"}); err != nil {
		t.Fatalf("EndTurn neon: %v", err)
	}
	if _, _, err := st.BeginTurn(chat, "claude-sonnet-4.6", "medium", "hỏi dừng", nil); err != nil {
		t.Fatalf("BeginTurn stopped: %v", err)
	}
	if _, err := st.EndTurn(chat, history.Message{Text: "đáp dừng", Status: "stopped"}); err != nil {
		t.Fatalf("EndTurn stopped: %v", err)
	}

	r.must("chat-open:" + chat)
	want := []string{"", "claude-sonnet-4.6", "gemini-4-neon", "claude-sonnet-4.6"}
	for _, prefix := range []string{"poll:edit:", "poll:"} {
		pageModel, blocks := pollAnswerModelBlocks(t, r.chatUI, prefix)
		if pageModel != "claude-opus-5.1" {
			t.Fatalf("%s: pageModel = %q, want claude-opus-5.1", prefix, pageModel)
		}
		groups := assertAnswerModels(t, "historical/"+prefix, blocks, want)
		if len(groups[1]) < 3 || groups[1][0].Kind != "heading" {
			t.Fatalf("%s: expected multi-block markdown for claude answer, got %+v", prefix, groups[1])
		}
	}

	// Changing picker while viewing historical chat must not relabel any stored answer.
	r.must("model:default")
	r.until("default", func(c chatReply) bool { return c.State == "ready" && c.Model == "gemini-4-hydrogen" })
	pageModel, blocks := pollAnswerModelBlocks(t, r.chatUI, "poll:edit:")
	if pageModel != "gemini-4-hydrogen" {
		t.Fatalf("after picker change: pageModel = %q, want gemini-4-hydrogen", pageModel)
	}
	assertAnswerModels(t, "historical-after-picker-change", blocks, want)
}

func TestAnswerModelActiveConversationAndPickerSwitch(t *testing.T) {
	a := newScriptAgent(t)
	a.setModels("gemini-4-hydrogen-medium", "gemini-4-neon-high", "claude-sonnet-4.6-medium", "claude-opus-5.1-high")
	a.answer = func(text string, send func(string), _ <-chan struct{}) {
		if text == "hỏi claude" {
			send("# Mục\n\n")
			send("Đoạn **chính**\n\n")
			send("```go\nfmt.Println(1)\n```\n")
			return
		}
		send("đáp " + text)
	}
	r := newChatRig(t, a)
	waitModel := func(m string) {
		t.Helper()
		r.until(m, func(c chatReply) bool { return c.State == "ready" && c.Model == m })
	}

	// Turn 1 on default Gemini Hydrogen.
	chat := r.answered("hỏi hydrogen").Chat
	_, blocks := pollAnswerModelBlocks(t, r.chatUI, "poll:edit:")
	assertAnswerModels(t, "active-turn1", blocks, []string{"gemini-4-hydrogen"})

	// Switch picker to Claude Sonnet; finished Turn 1 must stay Gemini Hydrogen.
	r.must("model:claude-sonnet-4.6")
	waitModel("claude-sonnet-4.6")
	_, blocks = pollAnswerModelBlocks(t, r.chatUI, "poll:edit:")
	assertAnswerModels(t, "after-switch-before-turn2", blocks, []string{"gemini-4-hydrogen"})

	// Turn 2 streams mixed markdown on Claude Sonnet and finishes actively.
	r.answered("hỏi claude")
	_, blocks = pollAnswerModelBlocks(t, r.chatUI, "poll:edit:")
	groups := assertAnswerModels(t, "active-turn2-markdown", blocks, []string{"gemini-4-hydrogen", "claude-sonnet-4.6"})
	if len(groups[1]) < 3 || groups[1][0].Kind != "heading" {
		t.Fatalf("active claude answer expected >=3 markdown blocks starting with heading, got %+v", groups[1])
	}

	// Switch picker to Gemini Neon and run Turn 3.
	r.must("model:gemini-4-neon")
	waitModel("gemini-4-neon")
	r.answered("hỏi neon")
	wantAll := []string{"gemini-4-hydrogen", "claude-sonnet-4.6", "gemini-4-neon"}
	_, blocks = pollAnswerModelBlocks(t, r.chatUI, "poll:edit:")
	assertAnswerModels(t, "active-turn3", blocks, wantAll)

	// Refused model switch (429 -> choose) must not disturb existing answer models.
	a.fail("session/set_config_option", 429)
	r.must("model:claude-opus-5.1")
	r.until("choose failed", func(c chatReply) bool { return c.State == "choose" && c.ModelNotice == "failed" })
	_, blocks = pollAnswerModelBlocks(t, r.chatUI, "poll:edit:")
	assertAnswerModels(t, "during-choose-failed", blocks, wantAll)

	// Recover picker to Claude Opus, leave and reopen from disk: per-turn models persist.
	r.must("model:claude-opus-5.1")
	waitModel("claude-opus-5.1")
	r.must("chat-new")
	r.must("chat-open:" + chat)
	pageModel, blocks := pollAnswerModelBlocks(t, r.chatUI, "poll:edit:")
	if pageModel != "claude-opus-5.1" {
		t.Fatalf("reopened pageModel = %q, want claude-opus-5.1", pageModel)
	}
	assertAnswerModels(t, "reopened-mixed", blocks, wantAll)
}

func TestAnswerModelClaudeEmptyRefusalAndLegacyPreserved(t *testing.T) {
	h := newComposeHarness(t, "login", 0)
	dir := filepath.Join(t.TempDir(), "history")
	h.tr.openHistory(dir, time.Now)
	t.Cleanup(func() { h.tr.closeHistory() })
	x := &histHarness{chatUI: &chatUI{t: t, tr: h.tr, dir: dir}, h: h, out: bufio.NewReader(h.pr)}
	cat, err := worker.EncodeCatalog([]acp.Choice{
		{Value: "gemini-4-hydrogen", Name: "Gemini 4 Hydrogen", Current: false},
		{Value: "claude-sonnet-4.6", Name: "Claude Sonnet 4.6", Current: true},
	}, nil)
	if err != nil {
		t.Fatalf("EncodeCatalog: %v", err)
	}
	x.event("catalog", cat)
	x.event("ready", "claude-sonnet-4.6")
	if h.tr.snapshotView().State == "connecting" {
		x.expect("open", "")
		x.event("opened", "sess-claude")
	}

	// 1. Live Claude empty answer: no Gemini attribution, no Model on notice block.
	x.must("send:hỏi rỗng")
	x.expect("send", "")
	x.event("empty", "")
	now := x.until("empty ready", func(c chatReply) bool { return c.State == "ready" && c.Live == "" })
	chat := now.Chat
	_, blocks := pollAnswerModelBlocks(t, x.chatUI, "poll:edit:")
	last := blocks[len(blocks)-1]
	if last.Role != "notice" || last.Text != "[Claude không trả về văn bản.]" || last.hasModel {
		t.Errorf("live claude empty = %+v, want notice \"[Claude không trả về văn bản.]\" without Model", last)
	}

	// 2. Live Claude refusal without text: no Gemini attribution, no Model on notice block.
	x.must("send:hỏi từ chối không chữ")
	x.expect("send", "")
	x.event("refused", "")
	x.until("refused empty ready", func(c chatReply) bool { return c.State == "ready" && c.Live == "" })
	_, blocks = pollAnswerModelBlocks(t, x.chatUI, "poll:edit:")
	last = blocks[len(blocks)-1]
	if last.Role != "notice" || last.Text != "[Claude từ chối trả lời.]" || last.Status != "refused" || last.hasModel {
		t.Errorf("live claude refused(no text) = %+v, want notice \"[Claude từ chối trả lời.]\" status=refused without Model", last)
	}

	// 3. Live Claude refusal with text: assistant block carries Claude model + status=refused.
	x.must("send:hỏi từ chối có chữ")
	x.expect("send", "")
	x.event("delta", "Xin lỗi, tôi không thể.")
	x.event("refused", "")
	x.until("refused text ready", func(c chatReply) bool { return c.State == "ready" && c.Live == "" })
	_, blocks = pollAnswerModelBlocks(t, x.chatUI, "poll:edit:")
	last = blocks[len(blocks)-1]
	if last.Role != "assistant" || last.Model != "claude-sonnet-4.6" || last.Status != "refused" {
		t.Errorf("live claude refused(with text) = %+v, want assistant claude-sonnet-4.6 status=refused", last)
	}

	// Append stored Gemini and legacy empty/refused turns, then reopen from disk.
	st := x.tr.hist
	for _, tc := range []struct{ model, q, status string }{
		{"gemini-4-hydrogen", "gemini rỗng", "empty"},
		{"gemini-4-hydrogen", "gemini từ chối", "refused"},
		{"", "cũ rỗng", "empty"},
		{"", "cũ từ chối", "refused"},
	} {
		if _, _, err := st.BeginTurn(chat, tc.model, "", tc.q, nil); err != nil {
			t.Fatalf("BeginTurn %s: %v", tc.q, err)
		}
		if _, err := st.EndTurn(chat, history.Message{Status: tc.status}); err != nil {
			t.Fatalf("EndTurn %s: %v", tc.q, err)
		}
	}

	x.must("chat-new")
	x.must("chat-open:" + chat)
	x.until("reopened", func(c chatReply) bool { return c.Chat == chat && c.State == "ready" })
	_, blocks = pollAnswerModelBlocks(t, x.chatUI, "poll:edit:")
	var notices []string
	for _, b := range blocks {
		if b.Role == "notice" {
			if b.hasModel {
				t.Errorf("reopened notice block %+v must omit Model", b)
			}
			notices = append(notices, b.Text)
		}
	}
	wantNotices := []string{
		"Claude không trả về văn bản.",
		"Claude từ chối trả lời.",
		"Gemini không trả về văn bản.",
		"Gemini từ chối trả lời.",
		"Gemini không trả về văn bản.",
		"Gemini từ chối trả lời.",
	}
	if len(notices) != len(wantNotices) {
		t.Fatalf("reopened notices = %q, want %q", notices, wantNotices)
	}
	for i := range wantNotices {
		if notices[i] != wantNotices[i] {
			t.Errorf("reopened notice[%d] = %q, want %q", i, notices[i], wantNotices[i])
		}
	}
}

func TestAnswerModelClaudeNotifyGenericAndGeminiPreserved(t *testing.T) {
	agent := newScriptAgent(t)
	agent.setModels("gemini-4-hydrogen-medium", "claude-sonnet-4.6-medium")
	r := newCLIRig(t, agent, "", onDesktop)
	srv := newNoteServer(t, r.dial)
	r.must("seen:0")

	// Gemini completion keeps existing notification text.
	r.answer("hỏi gemini")
	if c := srv.got(); c.summary != "Gemini đã trả lời xong" || c.body != "" {
		t.Fatalf("gemini notify = %+v, want summary=%q body=\"\"", c, "Gemini đã trả lời xong")
	}

	// Switch to Claude: completion notification uses fixed generic wording with no content/id/model.
	r.must("model:claude-sonnet-4.6")
	r.until("claude ready", func(c chatReply) bool { return c.State == "ready" && c.Model == "claude-sonnet-4.6" })
	secret := "bí mật riêng tư"
	reply := r.answer(secret)
	c := srv.got()
	if c.summary != "Đã có câu trả lời" || c.body != "" {
		t.Errorf("claude done notify = %+v, want summary=%q body=\"\"", c, "Đã có câu trả lời")
	}
	low := strings.ToLower(c.summary + " " + c.body)
	for _, leak := range []string{"gemini", "claude", "sonnet", "bí mật", strings.ToLower(reply.Chat)} {
		if leak != "" && strings.Contains(low, leak) {
			t.Errorf("claude notify leaked %q in summary=%q body=%q", leak, c.summary, c.body)
		}
	}

	// Claude empty answer completion also uses the generic notification.
	agent.answer = func(string, func(string), <-chan struct{}) {}
	r.answer("hỏi rỗng")
	if c := srv.got(); c.summary != "Đã có câu trả lời" || c.body != "" {
		t.Errorf("claude empty notify = %+v, want summary=%q body=\"\"", c, "Đã có câu trả lời")
	}
}
