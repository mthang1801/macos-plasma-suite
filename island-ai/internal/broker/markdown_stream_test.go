package broker

import (
	"encoding/json"
	"math/rand"
	"regexp"
	"runtime/debug"
	"slices"
	"strings"
	"testing"
	"time"
	"unicode/utf8"
)

var allowedStyledTags = regexp.MustCompile(`</?(?:b|i)>|<br>|<font face="monospace">|</font>`)

func isSafeStyled(s string) bool {
	return !strings.Contains(allowedStyledTags.ReplaceAllString(s, ""), "<")
}

func referenceMarkdown(text string) []trialBlock {
	var p trialPanel
	p.appendAssistantMarkdown(text)
	return p.blocks
}

func checkStreamBlocks(t *testing.T, label string, blocks []trialBlock) {
	t.Helper()
	if len(blocks) > mdMaxRows+64 {
		t.Fatalf("%s: unbounded rows %d", label, len(blocks))
	}
	for i, b := range blocks {
		if len(b.Text) > trialRowLimit {
			t.Fatalf("%s: row %d oversized (%d > %d)", label, i, len(b.Text), trialRowLimit)
		}
		if !utf8.ValidString(b.Text) {
			t.Fatalf("%s: row %d invalid UTF-8: %q", label, i, b.Text)
		}
		if b.Role == "assistant" && (b.Kind == "text" || b.Kind == "heading" || b.Kind == "list") {
			if !isSafeStyled(b.Text) {
				t.Fatalf("%s: row %d unescaped markup: %q", label, i, b.Text)
			}
		}
	}
}

func TestMarkdownStreamEveryCut(t *testing.T) {
	cases := []struct {
		name string
		text string
	}{
		{"diff-table", "@@ a | b\n|---|---|\n| c | d |\n\nDone"},
		{"git-table", "diff --git a | b\n---|---\n1|2\n\nDone"},
		{"recording", "- **Thời gian:** **03:06:51** ngày **26/12/2026**"},
		{"vietnamese-rich", "# Tiêu đề tiếng Việt\n\nĐoạn **đậm**, *nghiêng*, `mã <x>&\"'` và dấu ăâđêôơư ệồử 😀.\n\n- Mục **một**\n- Mục *hai* `tok`\n\n1. Bước một\n2. Bước hai"},
		{"fenced-code", "Mở đầu\n\n```go\nfunc f() bool { return 1 < 2 && a > 0 }\n```\n\nKết thúc"},
		{"fenced-diff", "```diff\n-old <x>\n+new &y\n```\n"},
		{"unclosed-fence", "Trước\n\n```py\nx = 1 < 2\nprint(\"ệ\")"},
		{"nested-inline", "**See `**` here** and ***bold italic*** and *em **bold** em*"},
		{"literal-unclosed", "2 * 3 = 6\nlone ` backtick\n**unclosed bold\n**unclosed *italic*\n`` empty\n***"},
		{"table", "| Cột A | Cột B |\n|---|---|\n| 1 < 2 | **đậm** |\n| 3 | 4 |\n\nSau bảng"},
		{"not-table", "| chỉ có gạch\nkhông phải bảng\n"},
		{"unfenced-diff", "diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -1 +1 @@\n-cũ\n+mới\n\nXong"},
		{"not-diff", "--- không phải diff\nvăn bản thường"},
		{"html-specials", `<script>alert("x")</script> & <a href='y'>z</a> **<a>&'"** ` + "`<tag>&`"},
		{"crlf", "# A\r\n\r\n- **B**\r\n- C\r\nDòng 1\rDòng 2"},
		{"empty-space", "   \n\t\n"},
		{"empty-fence", "```go\n```"},
		{"empty-heading", "#  "},
		{"empty-list", "- "},
		{"ordered-decimal", "1.5 giá trị\n1. mục đầu"},
		{"heading-inline", "### **Tiêu đề** `code` *nghiêng*\nĐoạn tiếp theo"},
		{"backtick-in-line", "```word```\n# Heading\n**See `**` here**"},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			want := referenceMarkdown(tc.text)

			// Byte-by-byte cut (splits inside UTF-8 multibyte chars and HTML specials).
			s := newMDStream(1, 1)
			prevSettled := 0
			var prevPublished []trialBlock
			for i := 0; i < len(tc.text); i++ {
				s.Feed(tc.text[i : i+1])
				pub := s.Published()
				if len(pub) < prevSettled {
					t.Fatalf("byte %d: published shrank %d -> %d", i, prevSettled, len(pub))
				}
				if !slices.Equal(pub[:prevSettled], prevPublished) {
					t.Fatalf("byte %d: settled prefix mutated", i)
				}
				prevSettled = len(pub)
				prevPublished = append(prevPublished[:0], pub...)
				all := append(append([]trialBlock(nil), pub...), s.Tail()...)
				checkStreamBlocks(t, tc.name+"/byte", all)
			}
			got := s.Finish()
			if !slices.Equal(got, want) {
				t.Fatalf("byte-by-byte mismatch:\ngot:  %+v\nwant: %+v", got, want)
			}

			// Every 2-piece split point.
			for cut := 0; cut <= len(tc.text); cut++ {
				s2 := newMDStream(1, 1)
				s2.Feed(tc.text[:cut])
				all := append(append([]trialBlock(nil), s2.Published()...), s2.Tail()...)
				checkStreamBlocks(t, tc.name+"/cut", all)
				s2.Feed(tc.text[cut:])
				got2 := s2.Finish()
				if !slices.Equal(got2, want) {
					t.Fatalf("cut %d mismatch:\ngot:  %+v\nwant: %+v", cut, got2, want)
				}
			}
		})
	}
}

func TestMarkdownStreamOpenMarksNotRaw(t *testing.T) {
	snap := func(input string) []trialBlock {
		s := newMDStream(1, 1)
		s.Feed(input)
		return append(append([]trialBlock(nil), s.Published()...), s.Tail()...)
	}

	if got := snap("x **b *i"); len(got) != 1 || got[0].Text != "x <b>b <i>i</i></b>" {
		t.Fatalf("nested: %+v", got)
	}
	// Open bold in list item: formatted as list + bold, no raw ** or -.
	if got := snap("- **Thờ"); len(got) != 1 || got[0].Kind != "list" || got[0].Text != "<b>Thờ</b>" {
		t.Fatalf("- **Thờ: got %+v", got)
	}
	// Trailing * inside open bold held back instead of flashing literal *.
	if got := snap("- **Thời gian:*"); len(got) != 1 || got[0].Kind != "list" || got[0].Text != "<b>Thời gian:</b>" {
		t.Fatalf("- **Thời gian:*: got %+v", got)
	}
	// Lone backtick held back; open code span rendered formatted.
	if got := snap("Chạy `"); len(got) != 1 || got[0].Kind != "text" || got[0].Text != "Chạy " {
		t.Fatalf("Chạy `: got %+v", got)
	}
	if got := snap("Chạy `ls"); len(got) != 1 || got[0].Kind != "text" || got[0].Text != `Chạy <font face="monospace">ls</font>` {
		t.Fatalf("Chạy `ls: got %+v", got)
	}
	// Bullet "- " or ordered "1." just begun held back.
	for _, just := range []string{"-", "- ", "1.", "1. ", "#", "## "} {
		if got := snap(just); len(got) != 0 {
			t.Fatalf("%q just begun must be held back, got %+v", just, got)
		}
	}
	// Unclosed code fence shown as code block, no raw ```go or partial closing ``.
	if got := snap("```go\nfmt.Println(1)"); len(got) != 1 || got[0].Kind != "code" || got[0].Language != "go" || got[0].Text != "fmt.Println(1)" {
		t.Fatalf("unclosed fence: got %+v", got)
	}
	if got := snap("```go\nfmt.Println(1)\n``"); len(got) != 1 || got[0].Kind != "code" || got[0].Text != "fmt.Println(1)" {
		t.Fatalf("partial closing fence: got %+v", got)
	}
	if got := snap("a|b\n---|---\nc|d\ne|"); len(got) != 1 || got[0].Text != "a|b\n---|---\nc|d" {
		t.Fatalf("partial table: %+v", got)
	}
	// Half a table row held back until complete.
	if got := snap("| A | B |\n|---|---|\n| 1 | 2 |\n| 3 "); len(got) != 1 || got[0].Kind != "table" || got[0].Text != "| A | B |\n|---|---|\n| 1 | 2 |" {
		t.Fatalf("half table row: got %+v", got)
	}
	// A sign that turns out literal appears as such on finish.
	s := newMDStream(1, 1)
	s.Feed("2 * 3")
	got := s.Finish()
	if len(got) != 1 || got[0].Kind != "text" || got[0].Text != "2 * 3" {
		t.Fatalf("literal *: got %+v", got)
	}
}

func TestMarkdownStreamPerformance100KiB(t *testing.T) {
	limit := 300 * time.Millisecond
	if info, ok := debug.ReadBuildInfo(); ok {
		for _, setting := range info.Settings {
			if setting.Key == "-race" && setting.Value == "true" {
				limit *= 3
			}
		}
	}
	t.Logf("limit per case: %s", limit)
	cases := []struct {
		name string
		text string
	}{
		{"rich-100KiB", markdownAnswer(100 << 10)},
		{"plain-line-100KiB", strings.Repeat("a", 100<<10)},
		{"unclosed-bold-100KiB", "**" + strings.Repeat("a", 100<<10)},
		{"unclosed-fence-100KiB", "```go\n" + strings.Repeat("fmt.Println(1)\n", 6827)},
		{"paragraph", strings.Repeat("ab\n", 34134)},
		{"bold-code", "**" + strings.Repeat("a `b` ", 17067)},
		{"pipe-line", strings.Repeat("a|", 51200)},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			want := referenceMarkdown(tc.text)
			start := time.Now()
			s := newMDStream(1, 1)
			for i := 0; i < len(tc.text); i += 40 {
				end := min(len(tc.text), i+40)
				s.Feed(tc.text[i:end])
				_ = s.Tail()
			}
			got := s.Finish()
			took := time.Since(start)
			t.Logf("%s (%d bytes in 40B pieces): %v (%d blocks)", tc.name, len(tc.text), took, len(got))
			if took >= limit {
				t.Fatalf("%s took %v, want < %v", tc.name, took, limit)
			}
			if !slices.Equal(got, want) {
				t.Fatalf("%s mismatch (got %d blocks, want %d blocks)", tc.name, len(got), len(want))
			}
		})
	}
}

// applyTail mirrors what AgentPanel.qml does with Tail patches.
func applyTail(tail []trialBlock, p *tailPatch) []trialBlock {
	if p == nil {
		return tail
	}
	if p.Keep < 0 || p.Keep > len(tail) {
		return nil
	}
	out := append([]trialBlock(nil), tail[:p.Keep]...)
	if p.Append != "" && len(out) > 0 {
		out[len(out)-1].Text += p.Append
	}
	out = append(out, p.Blocks...)
	return out
}

func TestPanelLiveFormattedStreaming(t *testing.T) {
	tr, dispatch := openPanel(t)
	type pageResp struct {
		State, Next, Delta string
		More               bool
		Blocks             []trialBlock
		Tail               *tailPatch
	}
	cur := "0:0"
	var committed, tail []trialBlock
	pollAll := func() pageResp {
		t.Helper()
		var r pageResp
		for r.More = true; r.More; cur = r.Next {
			raw := dispatch("poll:" + cur)
			if len(raw) > replyLimit {
				t.Fatalf("oversized page: %d", len(raw))
			}
			r = pageResp{}
			if err := json.Unmarshal([]byte(raw), &r); err != nil {
				t.Fatal(err)
			}
			if len(r.Blocks) > 0 {
				committed = append(committed, r.Blocks...)
				tail = nil
			}
			if r.Tail != nil {
				tail = applyTail(tail, r.Tail)
			}
			if r.Delta != "" {
				t.Fatalf("unexpected raw Delta during formatted streaming: %q", r.Delta)
			}
		}
		return r
	}

	dispatch("send:Mấy giờ")
	pollAll()

	tr.event(trialEvent{Kind: "delta", Value: "- **Thờ"})
	pollAll()
	live := append(append([]trialBlock(nil), committed...), tail...)
	if len(live) != 2 || live[1].Kind != "list" || live[1].Text != "<b>Thờ</b>" {
		t.Fatalf("live partial list+bold: %+v", live)
	}

	tr.event(trialEvent{Kind: "delta", Value: "i gian:** **03:06:51** ngày **26/12/2026**\n\nĐoạn **hai**"})
	pollAll()
	live = append(append([]trialBlock(nil), committed...), tail...)
	if len(live) != 3 || live[1].Kind != "list" || live[1].Text != "<b>Thời gian:</b> <b>03:06:51</b> ngày <b>26/12/2026</b>" ||
		live[2].Kind != "text" || live[2].Text != "Đoạn <b>hai</b>" {
		t.Fatalf("live formatted multi-block: %+v", live)
	}

	// Remount mid-stream from 0:0 reconstructs the exact same live view.
	var reCommitted, reTail []trialBlock
	for c, more := "0:0", true; more; {
		raw := dispatch("poll:" + c)
		var r pageResp
		if err := json.Unmarshal([]byte(raw), &r); err != nil {
			t.Fatal(err)
		}
		if len(r.Blocks) > 0 {
			reCommitted = append(reCommitted, r.Blocks...)
			reTail = nil
		}
		if r.Tail != nil {
			reTail = applyTail(reTail, r.Tail)
		}
		c, more = r.Next, r.More
	}
	reLive := append(append([]trialBlock(nil), reCommitted...), reTail...)
	if !slices.Equal(reLive, live) {
		t.Fatalf("mid-stream remount mismatch:\ngot:  %+v\nwant: %+v", reLive, live)
	}

	tr.event(trialEvent{Kind: "done"})
	pollAll()
	if len(tail) != 0 {
		t.Fatalf("tail left after done: %+v", tail)
	}
	want := referenceMarkdown("- **Thời gian:** **03:06:51** ngày **26/12/2026**\n\nĐoạn **hai**")
	for i := range want {
		want[i].ID = committed[1].ID
	}
	if !slices.Equal(committed[1:], want) {
		t.Fatalf("final mismatch:\ngot:  %+v\nwant: %+v", committed[1:], want)
	}

	// Multi-block single line (>10 KiB) and >40 KiB unclosed code fence paginate Tail cleanly under replyLimit.
	dispatch("send:dài")
	pollAll()
	bigFence := "```go\n" + strings.Repeat("fmt.Println(\"x\")\n", 2600)
	for i := 0; i < len(bigFence); i += 512 {
		tr.event(trialEvent{Kind: "delta", Value: bigFence[i:min(len(bigFence), i+512)]})
	}
	pollAll()
	var reC2, reT2 []trialBlock
	pages := 0
	for c, more := "0:0", true; more; pages++ {
		raw := dispatch("poll:" + c)
		if len(raw) > replyLimit {
			t.Fatalf("remount page %d oversized: %d", pages, len(raw))
		}
		var r pageResp
		if err := json.Unmarshal([]byte(raw), &r); err != nil {
			t.Fatal(err)
		}
		if len(r.Blocks) > 0 {
			reC2 = append(reC2, r.Blocks...)
			reT2 = nil
		}
		if r.Tail != nil {
			reT2 = applyTail(reT2, r.Tail)
		}
		c, more = r.Next, r.More
	}
	if pages < 2 || len(reT2) < 10 {
		t.Fatalf("expected paginated live code tail, got pages=%d tail=%d", pages, len(reT2))
	}
	if !slices.Equal(reT2, tail) {
		t.Fatalf("paginated tail remount mismatch: %d vs %d", len(reT2), len(tail))
	}
	tr.event(trialEvent{Kind: "done"})
	pollAll()
}

func TestMarkdownStreamRowCapMatchesReference(t *testing.T) {
	raw := strings.Repeat("- **mục**\n", mdMaxRows+80)
	want := referenceMarkdown(raw)
	s := newMDStream(1, 1)
	checked := 0
	for i := 0; i < len(raw); i += 40 {
		s.Feed(raw[i:min(len(raw), i+40)])
		pub := s.Published()
		if len(pub) > checked {
			checkStreamBlocks(t, "rowcap/pub", pub[checked:])
			checked = len(pub)
		}
		checkStreamBlocks(t, "rowcap/tail", s.Tail())
	}
	got := s.Finish()
	if !slices.Equal(got, want) {
		t.Fatalf("row cap mismatch: got %d blocks, want %d blocks", len(got), len(want))
	}
}

func TestMarkdownStoppedFence(t *testing.T) {
	rows := referenceMarkdown("before\n```go\nif a < b {\n\treturn")
	if len(rows) != 2 || rows[1].Kind != "code" || rows[1].Language != "go" || rows[1].Text != "if a < b {\n\treturn" {
		t.Fatalf("stopped: %+v", rows)
	}
}

func TestPollBeyondEndReplays(t *testing.T) {
	var b Broker
	b.panel.appendMessage("user", "text", "first", "")
	for _, cursor := range [][2]int{{2, 0}, {1, 9}} {
		data, ok := b.pollPage(cursor[0], cursor[1], false)
		var r struct {
			Reset  bool
			Blocks []trialBlock
			Next   string
		}
		if !ok || json.Unmarshal(data, &r) != nil || !r.Reset || r.Next != "1:0" || !slices.Equal(r.Blocks, b.panel.blocks) {
			t.Errorf("%v: %s", cursor, data)
		}
	}
}

var styledToken = regexp.MustCompile(`<br>|</?(?:b|i)>|<font face="monospace">|</font>|&(?:lt|gt|amp|#34|#39);|[<>&"']`)

func checkBalanced(t *testing.T, rows []trialBlock) {
	for _, b := range rows {
		if b.Role != "assistant" || (b.Kind != "heading" && b.Kind != "text" && b.Kind != "list") {
			continue
		}
		var stack []string
		for _, tok := range styledToken.FindAllString(b.Text, -1) {
			switch {
			case len(tok) == 1:
				t.Fatalf("unescaped %s in %q", tok, b.Text)
			case tok == "<br>" || tok[0] == '&':
			case strings.HasPrefix(tok, "</"):
				if len(stack) == 0 || stack[len(stack)-1] != tok {
					t.Fatalf("unexpected %s in %q", tok, b.Text)
				}
				stack = stack[:len(stack)-1]
			default:
				stack = append(stack, mdCloseTag(tok))
			}
		}
		if len(stack) > 0 {
			t.Fatalf("unclosed %v in %q", stack, b.Text)
		}
	}
}

func TestMarkdownRandomCuts(t *testing.T) {
	rng := rand.New(rand.NewSource(20261226))
	pieces := []string{"@@ a|b", "diff --git x|y", "|---|---|", "--- a", "+++ b", "- x", "|x|y|", "x", "\n", "\r", "\r\n", "\n\n", "\n", "\n", "\n", "\n", "**", "*", "`", "```go", "```", "<a&b>\"'", "đệ😀", "\xff", "\xc3", "\x80", "# H", "\t", " "}
	for run := 0; run < 16000; run++ {
		var input strings.Builder
		for i := 0; i < 60; i++ {
			input.WriteString(pieces[rng.Intn(len(pieces))])
		}
		raw := input.String()
		want := referenceMarkdown(raw)
		s := newMDStream(1, 1)
		checked := 0
		for i := 0; i < len(raw); {
			j := min(len(raw), i+1+rng.Intn(19))
			s.Feed(raw[i:j])
			pub := s.Published()
			if len(pub) < checked || len(pub) > len(want) || !slices.Equal(pub, want[:len(pub)]) {
				t.Fatalf("run %d cut %d: %q\npub=%+v\nwant=%+v", run, j, raw, pub, want)
			}
			checkBalanced(t, pub[checked:])
			checkStreamBlocks(t, "published", pub[checked:])
			checked = len(pub)
			checkStreamBlocks(t, "tail", s.Tail())
			checkBalanced(t, s.Tail())
			i = j
		}
		got := s.Finish()
		if !slices.Equal(got, want) {
			t.Fatalf("run %d: %q\ngot=%+v\nwant=%+v", run, raw, got, want)
		}
		checkBalanced(t, got)
		checkStreamBlocks(t, "final", got)
	}
}

func TestStoppedFenceMatchesPreview(t *testing.T) {
	for name, suffix := range map[string]string{"newline": "\n", "partial": "\n``"} {
		t.Run(name, func(t *testing.T) {
			text := "```go\nx := 1" + suffix
			s := newMDStream(1, 1)
			s.Feed(text)
			live := slices.Clone(s.Tail())
			if len(live) != 1 || live[0].Kind != "code" || live[0].Text != "x := 1" {
				t.Fatalf("preview: %+v", live)
			}
			if got := s.Finish(); !slices.Equal(live, got) || !slices.Equal(live, referenceMarkdown(text)) {
				t.Fatalf("stopped: %+v, preview: %+v", got, live)
			}
		})
	}
}
