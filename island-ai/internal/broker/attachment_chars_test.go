package broker

import (
	"encoding/json"
	"fmt"
	"strings"
	"testing"
	"unicode/utf16"
	"unicode/utf8"
)

type rawPollBlock struct {
	ID, Conversation, Message int
	Role, Kind, Text          string
	Editable, Edited, Unsent  bool
	Edits                     int
	AttachmentChars           int
	hasAttachmentChars        bool
	hasUnsent                 bool
}

func utf16Len(s string) int {
	return len(utf16.Encode([]rune(s)))
}

func attachmentSuffix(text string, names []string) string {
	var b strings.Builder
	for i, name := range names {
		if text != "" || i > 0 {
			b.WriteByte('\n')
		}
		b.WriteString("📎 ")
		b.WriteString(name)
	}
	return b.String()
}

func stripUTF16Suffix(display string, n int) string {
	u := utf16.Encode([]rune(display))
	return string(utf16.Decode(u[:len(u)-n]))
}

func pollRawBlocks(t *testing.T, call func(string) string, prefix string) []rawPollBlock {
	t.Helper()
	var out []rawPollBlock
	for cur := "0:0"; ; {
		raw := call(prefix + cur)
		if len(raw) > replyLimit {
			t.Fatalf("%s%s: reply %d > %d", prefix, cur, len(raw), replyLimit)
		}
		var page struct {
			Next   string
			More   bool
			Blocks []json.RawMessage
		}
		if err := json.Unmarshal([]byte(raw), &page); err != nil {
			t.Fatalf("%s%s: unmarshal page: %v", prefix, cur, err)
		}
		for _, rb := range page.Blocks {
			var b rawPollBlock
			if err := json.Unmarshal(rb, &b); err != nil {
				t.Fatalf("%s%s: unmarshal block: %v", prefix, cur, err)
			}
			var fields map[string]json.RawMessage
			if err := json.Unmarshal(rb, &fields); err != nil {
				t.Fatalf("%s%s: unmarshal block fields: %v", prefix, cur, err)
			}
			_, b.hasAttachmentChars = fields["AttachmentChars"]
			_, b.hasUnsent = fields["Unsent"]
			out = append(out, b)
		}
		if !page.More {
			return out
		}
		if page.Next == cur {
			t.Fatalf("%s%s: stalled cursor", prefix, cur)
		}
		cur = page.Next
	}
}

func groupUserBlocks(blocks []rawPollBlock) [][]rawPollBlock {
	var groups [][]rawPollBlock
	for _, b := range blocks {
		if b.Role != "user" {
			continue
		}
		n := len(groups)
		if n > 0 {
			prev := groups[n-1][0]
			if prev.ID == b.ID && prev.Conversation == b.Conversation && prev.Message == b.Message {
				groups[n-1] = append(groups[n-1], b)
				continue
			}
		}
		groups = append(groups, []rawPollBlock{b})
	}
	return groups
}

func assertUserAttachmentJSON(t *testing.T, label string, group []rawPollBlock, origText string, names []string) {
	t.Helper()
	if len(group) == 0 {
		t.Fatalf("%s: empty user block group", label)
	}
	wantDisplay := questionText(origText, names)
	wantSuffix := attachmentSuffix(origText, names)
	if origText+wantSuffix != wantDisplay {
		t.Fatalf("%s: suffix mismatch: %q + %q != %q", label, origText, wantSuffix, wantDisplay)
	}
	wantUTF16 := utf16Len(wantSuffix)

	var got strings.Builder
	for _, b := range group {
		got.WriteString(b.Text)
	}
	if got.String() != wantDisplay {
		t.Fatalf("%s: display text changed: got %q, want %q", label, got.String(), wantDisplay)
	}
	for i, b := range group[:len(group)-1] {
		if b.hasAttachmentChars || b.AttachmentChars != 0 {
			t.Errorf("%s: non-final user block %d has AttachmentChars=%d (present=%t), want omitted/0",
				label, i, b.AttachmentChars, b.hasAttachmentChars)
		}
	}
	last := group[len(group)-1]
	if len(names) == 0 {
		if last.hasAttachmentChars || last.AttachmentChars != 0 {
			t.Errorf("%s: no-file user block has AttachmentChars=%d (present=%t), want omitted/0",
				label, last.AttachmentChars, last.hasAttachmentChars)
		}
		return
	}
	if !last.hasAttachmentChars || last.AttachmentChars != wantUTF16 {
		t.Errorf("%s: final user block AttachmentChars=%d (present=%t), want %d (suffix %q: utf8=%d runes=%d utf16=%d)",
			label, last.AttachmentChars, last.hasAttachmentChars, wantUTF16, wantSuffix,
			len(wantSuffix), utf8.RuneCountInString(wantSuffix), wantUTF16)
		return
	}
	if stripped := stripUTF16Suffix(got.String(), last.AttachmentChars); stripped != origText {
		t.Errorf("%s: UTF-16 slice(%d) = %q, want %q", label, last.AttachmentChars, stripped, origText)
	}
}

func assertNonUserNoAttachmentChars(t *testing.T, label string, blocks []rawPollBlock) {
	t.Helper()
	for i, b := range blocks {
		if b.Role != "user" && (b.hasAttachmentChars || b.AttachmentChars != 0) {
			t.Errorf("%s: non-user block %d (%s/%s) has AttachmentChars=%d (present=%t), want omitted/0",
				label, i, b.Role, b.Kind, b.AttachmentChars, b.hasAttachmentChars)
		}
	}
}

func TestUserBlockAttachmentCharsLiveAndStored(t *testing.T) {
	type fileSpec struct {
		name string
		data []byte
	}
	type turnSpec struct {
		text      string
		files     []fileSpec
		reply     string
		wantSplit bool
	}

	// Build a user text whose byte length forces a split right across the "\n📎 ..." separator boundary.
	splitPrefix := "Tiền tố 📎 "
	splitText := splitPrefix + strings.Repeat("a", trialRowLimit-len(splitPrefix)-2)
	if len(splitText) != trialRowLimit-2 {
		t.Fatalf("splitText bytes = %d, want %d", len(splitText), trialRowLimit-2)
	}

	pngBytes := testPNG(t, 2, 2)
	cases := []struct {
		name  string
		turns []turnSpec
	}{
		{
			name:  "no-files-plain",
			turns: []turnSpec{{text: "Xin chào", reply: "Chào bạn"}},
		},
		{
			name: "literal-clip-no-files",
			turns: []turnSpec{{
				text:  "Đừng cắt dòng này\n📎 giả.txt\n📎 báo cáo 🚀.pdf",
				reply: "Đã hiểu 📎\n📎 giả.txt",
			}},
		},
		{
			name: "literal-clip-unicode-and-files",
			turns: []turnSpec{{
				text: "Xem 📎 mẫu này 🚀\n📎 giả.md",
				files: []fileSpec{
					{name: "báo cáo tiếng Việt.txt", data: []byte("nội dung")},
					{name: "ảnh 🚀.png", data: pngBytes},
				},
				reply: "Nhận 📎 rồi\n📎 file.txt",
			}},
		},
		{
			name: "files-only-single-and-multi",
			turns: []turnSpec{
				{
					text:  "",
					files: []fileSpec{{name: "tệp 🚀.txt", data: []byte("1")}},
					reply: "ok 1",
				},
				{
					text: "",
					files: []fileSpec{
						{name: "một.txt", data: []byte("a")},
						{name: "hai 🚀.txt", data: []byte("b")},
					},
					reply: "ok 2",
				},
			},
		},
		{
			name: "whitespace-text-with-file",
			turns: []turnSpec{{
				text:  "   ",
				files: []fileSpec{{name: "khoảng trắng.txt", data: []byte("x")}},
				reply: "ok",
			}},
		},
		{
			name: "split-user-blocks-with-file",
			turns: []turnSpec{{
				text:      splitText,
				files:     []fileSpec{{name: "tệp-cuối-🚀.txt", data: []byte("tail")}},
				reply:     "done",
				wantSplit: true,
			}},
		},
	}

	// Ensure the Unicode+emoji fixture truly distinguishes UTF-16 code units from UTF-8 bytes and runes.
	sampleSuffix := attachmentSuffix("Xem 📎 mẫu này 🚀\n📎 giả.md", []string{"báo cáo tiếng Việt.txt", "ảnh 🚀.png"})
	if len(sampleSuffix) == utf16Len(sampleSuffix) || utf8.RuneCountInString(sampleSuffix) == utf16Len(sampleSuffix) {
		t.Fatalf("fixture suffix %q must distinguish UTF-8 (%d), runes (%d), and UTF-16 (%d)",
			sampleSuffix, len(sampleSuffix), utf8.RuneCountInString(sampleSuffix), utf16Len(sampleSuffix))
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			x := newHistHarness(t, 0, nil)
			call := func(req string) string { return x.h.mustCall(t, req) }
			var chat string
			for idx, tr := range tc.turns {
				var paths []string
				var names []string
				dir := t.TempDir()
				for _, f := range tr.files {
					paths = append(paths, mustWriteFile(t, dir, f.name, f.data))
					names = append(names, f.name)
				}
				if len(paths) > 0 {
					x.attach(paths...)
				}
				x.turn(tr.text)
				x.expect("send", "")
				if tr.reply != "" {
					x.event("delta", tr.reply)
				}
				x.event("done", "")
				chat = x.idle().Chat

				for _, prefix := range []string{"poll:edit:", "poll:"} {
					blocks := pollRawBlocks(t, call, prefix)
					assertNonUserNoAttachmentChars(t, "live/"+prefix, blocks)
					groups := groupUserBlocks(blocks)
					if len(groups) != idx+1 {
						t.Fatalf("live/%s: got %d user groups, want %d", prefix, len(groups), idx+1)
					}
					if tr.wantSplit && len(groups[idx]) < 2 {
						t.Fatalf("live/%s: expected split user blocks, got %d", prefix, len(groups[idx]))
					}
					assertUserAttachmentJSON(t, "live/"+prefix, groups[idx], tr.text, names)
				}
			}

			// Reopen from stored history and verify identical AttachmentChars on stored user blocks.
			x.must("chat-new")
			x.must("chat-open:" + chat)
			for _, prefix := range []string{"poll:edit:", "poll:"} {
				blocks := pollRawBlocks(t, call, prefix)
				assertNonUserNoAttachmentChars(t, "stored/"+prefix, blocks)
				groups := groupUserBlocks(blocks)
				if len(groups) != len(tc.turns) {
					t.Fatalf("stored/%s: got %d user groups, want %d", prefix, len(groups), len(tc.turns))
				}
				for idx, tr := range tc.turns {
					names := make([]string, len(tr.files))
					for i, f := range tr.files {
						names[i] = f.name
					}
					if tr.wantSplit && len(groups[idx]) < 2 {
						t.Fatalf("stored/%s turn %d: expected split user blocks, got %d", prefix, idx, len(groups[idx]))
					}
					assertUserAttachmentJSON(t, "stored/"+prefix, groups[idx], tr.text, names)
				}
			}
		})
	}
}

func TestUserBlockAttachmentCharsEditedWithFile(t *testing.T) {
	x, chat, q := editChat(t)
	call := func(req string) string { return x.h.mustCall(t, req) }

	x.must(editRequest(chat, q))
	x.attach(x.note("sửa 🚀.txt", "updated"))
	editText := "Bản sửa 📎 mới\n📎 giả.txt"
	x.sendEdit(q, editText)
	x.expect("send", "")
	x.event("delta", "đã sửa")
	x.event("done", "")
	x.idle()

	check := func(stage string) {
		t.Helper()
		for _, prefix := range []string{"poll:edit:", "poll:"} {
			blocks := pollRawBlocks(t, call, prefix)
			assertNonUserNoAttachmentChars(t, stage+"/"+prefix, blocks)
			groups := groupUserBlocks(blocks)
			if len(groups) != 2 {
				t.Fatalf("%s/%s: got %d user groups, want 2", stage, prefix, len(groups))
			}
			assertUserAttachmentJSON(t, stage+"/"+prefix+"/orig", groups[0], "old", nil)
			assertUserAttachmentJSON(t, stage+"/"+prefix+"/edited", groups[1], editText, []string{"sửa 🚀.txt"})
		}
	}

	check("live")
	x.must("chat-new")
	x.must("chat-open:" + chat)
	check("stored")
}

func TestUserBlockAttachmentCharsLiveWithoutHistory(t *testing.T) {
	h := newComposeHarness(t, "ready", 0)
	h.mustCall(t, "share-accept")
	call := func(req string) string { return h.mustCall(t, req) }

	dir := t.TempDir()
	sendOne := func(text string, fileName string) {
		t.Helper()
		var ids []string
		if fileName != "" {
			p := mustWriteFile(t, dir, fileName, []byte("payload"))
			rep := mustAttach(t, h, p)
			ids = []string{rep.Items[0].ID}
		}
		h.mustCall(t, mustTurnJSON(text, ids, false))
		_ = readWorkerMsg(t, h.pr)
		if !h.tr.event(trialEvent{Kind: "done"}) {
			t.Fatal("done event rejected")
		}
	}

	sendOne("Hỏi nhanh 📎", "note 🚀.txt")
	sendOne("", "solo 🚀.txt")
	sendOne("Chỉ có 📎 chữ\n📎 fake.txt", "")

	blocks := pollRawBlocks(t, call, "poll:")
	assertNonUserNoAttachmentChars(t, "no-history", blocks)
	groups := groupUserBlocks(blocks)
	if len(groups) != 3 {
		t.Fatalf("got %d user groups, want 3", len(groups))
	}
	assertUserAttachmentJSON(t, "no-history/text+file", groups[0], "Hỏi nhanh 📎", []string{"note 🚀.txt"})
	assertUserAttachmentJSON(t, "no-history/file-only", groups[1], "", []string{"solo 🚀.txt"})
	assertUserAttachmentJSON(t, "no-history/literal-clip", groups[2], "Chỉ có 📎 chữ\n📎 fake.txt", nil)
}

func TestUserBlockUnsentForCancelledAbandonedAndWriteFailedTurns(t *testing.T) {
	assertUnsent := func(t *testing.T, label string, group []rawPollBlock, wantUnsent bool) {
		t.Helper()
		if len(group) == 0 {
			t.Fatalf("%s: empty user group", label)
		}
		for i, b := range group[:len(group)-1] {
			if b.hasUnsent || b.Unsent {
				t.Errorf("%s: non-final user block %d has Unsent=%t (present=%t), want omitted/false",
					label, i, b.Unsent, b.hasUnsent)
			}
		}
		last := group[len(group)-1]
		if wantUnsent {
			if !last.hasUnsent || !last.Unsent {
				t.Errorf("%s: final user block Unsent=%t (present=%t), want true", label, last.Unsent, last.hasUnsent)
			}
		} else if last.hasUnsent || last.Unsent {
			t.Errorf("%s: confirmed user block Unsent=%t (present=%t), want omitted/false", label, last.Unsent, last.hasUnsent)
		}
	}

	t.Run("cancelled-during-recording-abandonTurn", func(t *testing.T) {
		x := newHistHarness(t, 0, nil)
		call := func(req string) string { return x.h.mustCall(t, req) }

		// Confirmed turn first (including stopped-after-delivery turn: still confirmed sent!).
		x.turn("Confirmed one")
		x.expect("send", "")
		x.event("delta", "ok")
		x.event("done", "")
		chat := x.idle().Chat

		x.turn("Confirmed stopped")
		x.expect("send", "")
		x.event("cancelled", "")
		x.idle()

		// Cancel right after BeginTurn recorded on disk -> triggers abandonTurn(reasonCancelled).
		cancelled := false
		x.tr.turnStep = func(at string) {
			if at == "recorded" && !cancelled {
				cancelled = true
				x.must("cancel")
			}
		}
		_, tok := x.turn("Cancelled before send")
		x.refused(tok, reasonCancelled)
		x.tr.turnStep = nil

		check := func(stage string) {
			t.Helper()
			blocks := pollRawBlocks(t, call, "poll:edit:")
			groups := groupUserBlocks(blocks)
			if len(groups) != 3 {
				t.Fatalf("%s: got %d user groups, want 3", stage, len(groups))
			}
			assertUnsent(t, stage+"/confirmed-done", groups[0], false)
			assertUnsent(t, stage+"/confirmed-stopped", groups[1], false)
			assertUnsent(t, stage+"/cancelled-abandon", groups[2], true)
		}
		check("live")
		x.must("chat-new")
		x.must("chat-open:" + chat)
		check("stored")
	})

	t.Run("worker-write-failed-unsentTurn", func(t *testing.T) {
		x := newHistHarness(t, 0, nil)
		call := func(req string) string { return x.h.mustCall(t, req) }

		x.turn("Confirmed one")
		x.expect("send", "")
		x.event("done", "")
		chat := x.idle().Chat

		x.clog()
		x.turn("Write failed turn")
		x.writing()
		x.h.pr.Close()
		x.until("failed", func(v chatReply) bool { return v.State == "failed" && v.Live == "" })

		check := func(stage string) {
			t.Helper()
			blocks := pollRawBlocks(t, call, "poll:edit:")
			groups := groupUserBlocks(blocks)
			if len(groups) != 2 {
				t.Fatalf("%s: got %d user groups, want 2", stage, len(groups))
			}
			assertUnsent(t, stage+"/confirmed", groups[0], false)
			assertUnsent(t, stage+"/write-failed", groups[1], true)
		}
		check("live")
		x.must("chat-new")
		x.must("chat-open:" + chat)
		check("stored")
	})

	t.Run("parked-cancelled-unsent-edit", func(t *testing.T) {
		x, chat, q := editChat(t)
		call := func(req string) string { return x.h.mustCall(t, req) }
		x.tr.sup = newSupervisor(ReleaseAfter)
		x.tr.sup.state, x.tr.sup.run, x.tr.pipeRun = runOn, 1, 1
		x.tr.turnStep = func(step string) {
			if step == "recorded" {
				x.event("cli-gone", "")
			}
		}
		x.must(editRequest(chat, q))
		x.editView(fmt.Sprintf(`turn:{"Chat":%q,"Edits":%d,"Text":"cancelled edit"}`, chat, q))
		x.must("cancel")
		x.until("settled", func(v chatReply) bool { return v.Live == "" })
		x.tr.turnStep = nil

		check := func(stage string) {
			t.Helper()
			blocks := pollRawBlocks(t, call, "poll:edit:")
			groups := groupUserBlocks(blocks)
			if len(groups) != 2 {
				t.Fatalf("%s: got %d user groups, want 2", stage, len(groups))
			}
			assertUnsent(t, stage+"/original", groups[0], false)
			assertUnsent(t, stage+"/cancelled-edit", groups[1], true)
		}
		check("live")
		x.must("chat-new")
		x.must("chat-open:" + chat)
		check("stored")
	})
}
