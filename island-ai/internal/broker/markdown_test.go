package broker

import (
	"encoding/json"
	"strings"
	"testing"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/worker"
)

func mdDrainTail(t *testing.T, dispatch func(string) string, cur string) (string, string, []testBlock, []trialBlock) {
	t.Helper()
	var all []testBlock
	var tail []trialBlock
	for i := 0; i < 1024; i++ {
		raw := dispatch("poll:" + cur)
		if len(raw) > 32<<10 {
			t.Fatalf("page %d > 32KiB: %d", i, len(raw))
		}
		var r testResp
		if err := json.Unmarshal([]byte(raw), &r); err != nil {
			t.Fatalf("bad json: %v", err)
		}
		if len(r.Blocks) > 0 {
			all = append(all, r.Blocks...)
			tail = nil
		}
		if r.Tail != nil {
			tail = applyTail(tail, r.Tail)
		}
		if !r.More {
			return r.Next, r.Delta, all, tail
		}
		if r.Next == cur {
			t.Fatalf("cursor stalled at %q", cur)
		}
		cur = r.Next
	}
	t.Fatalf("poll did not terminate from %q", cur)
	return cur, "", all, tail
}

func mdDrain(t *testing.T, dispatch func(string) string, cur string) (string, string, []testBlock) {
	t.Helper()
	next, delta, all, _ := mdDrainTail(t, dispatch, cur)
	return next, delta, all
}

func mdAsst(blks []testBlock) (string, int) {
	var sb strings.Builder
	n := 0
	for _, b := range blks {
		if b.Role == "assistant" {
			sb.WriteString(b.Text)
			n++
		}
	}
	return sb.String(), n
}

func TestMarkdownChunkedAndSafety(t *testing.T) {
	w, dispatch := openPanel(t)
	cur, _, _ := mdDrain(t, dispatch, "0:0")
	dispatch("send:hello")
	chunks := []string{
		"# Hea", "ding **bo", "ld** `in", "line`\n\n", "- it", "em *em", "* `tok`\n\n",
		"``", "`go\nfunc f() bool { return 1 < 2 }\n`", "``\n\n", "| A | B |\n|---|---|\n| 1 | 2 |\n\n",
		"```diff\n-old\n+new\n```\n\n", `safe <img src="https://x.test/a.png"><script>x()</script>[lk](https://x.test/u)<a href="https://x.test/h">h</a>`,
	}
	for _, c := range chunks[:2] {
		w.event(trialEvent{Kind: "delta", Value: c})
	}
	streamCur, d, pre, liveTail := mdDrainTail(t, dispatch, cur)
	if d != "" {
		t.Fatalf("unexpected raw preview delta: %q", d)
	}
	if len(liveTail) != 1 || liveTail[0].Kind != "heading" || liveTail[0].Text != "Heading <b>bo</b>" {
		t.Fatalf("bad live formatted tail: %+v", liveTail)
	}
	if _, n := mdAsst(pre); n != 0 {
		t.Fatalf("open heading committed early: %+v", pre)
	}
	for _, c := range chunks[2:] {
		w.event(trialEvent{Kind: "delta", Value: c})
	}
	w.event(trialEvent{Kind: "done", Value: ""})
	cur, d, blks := mdDrain(t, dispatch, streamCur)
	if d != "" {
		t.Fatalf("stale delta after done: %q", d)
	}
	got, msgID, has := map[string]bool{}, 0, strings.Contains
	for _, b := range blks {
		if b.Role != "assistant" {
			continue
		}
		if msgID == 0 {
			msgID = b.ID
		} else if b.ID != msgID {
			t.Fatalf("ID mismatch: %d != %d", msgID, b.ID)
		}
		low := strings.ToLower(b.Text)
		for _, bad := range []string{"<img", "<script", "<a ", "</a>", "<iframe"} {
			if has(low, bad) {
				t.Fatalf("unsafe %q in %+v", bad, b)
			}
		}
		switch b.Kind {
		case "heading":
			got["heading"] = got["heading"] || (!has(b.Text, "# ") && has(b.Text, "Heading") && has(b.Text, "<b>bold</b>") && has(b.Text, "inline") && !has(b.Text, "`inline`"))
		case "list":
			got["list"] = got["list"] || (!strings.HasPrefix(strings.TrimSpace(b.Text), "-") && has(b.Text, "item") && has(b.Text, "<i>em</i>") && has(b.Text, "tok") && !has(b.Text, "`tok`"))
		case "code":
			got["code"] = got["code"] || (b.Language == "go" && has(b.Text, "func f() bool { return 1 < 2 }") && !has(b.Text, "```"))
		case "table":
			got["table"] = got["table"] || (has(b.Text, "A") && has(b.Text, "2"))
		case "diff":
			got["diff"] = got["diff"] || (has(b.Text, "-old") && has(b.Text, "+new"))
		case "text":
			got["safe"] = got["safe"] || has(b.Text, "safe")
		}
	}
	if msgID == 0 {
		t.Fatal("missing assistant ID")
	}
	for _, k := range []string{"heading", "list", "code", "table", "diff", "safe"} {
		if !got[k] {
			t.Errorf("missing %s in %+v", k, blks)
		}
	}
	if next, d2, b2 := mdDrain(t, dispatch, cur); next != cur || d2 != "" || len(b2) != 0 {
		t.Fatalf("replayed at %q", cur)
	}
}

func TestMarkdownIncompleteFenceAndBounded(t *testing.T) {
	w, dispatch := openPanel(t)
	cur, _, _ := mdDrain(t, dispatch, "0:0")
	dispatch("send:fence")
	w.event(trialEvent{Kind: "delta", Value: "```py\n"})
	w.event(trialEvent{Kind: "delta", Value: "x = 42\nprint(x)"})
	w.event(trialEvent{Kind: "done", Value: ""})
	cur, d, blks := mdDrain(t, dispatch, cur)
	if txt, n := mdAsst(blks); d != "" || n == 0 || !strings.Contains(txt, "x = 42") || !strings.Contains(txt, "print(x)") {
		t.Fatalf("incomplete fence: d=%q blks=%+v", d, blks)
	}
	dispatch("send:big")
	big := strings.Repeat("<x&>", 8<<10)
	for i := 0; i < 256; i++ {
		w.event(trialEvent{Kind: "delta", Value: big[i : i+1]})
	}
	for i := 256; i < len(big); i += 256 {
		w.event(trialEvent{Kind: "delta", Value: big[i : i+256]})
	}
	w.event(trialEvent{Kind: "done", Value: ""})
	cur, d, blks = mdDrain(t, dispatch, cur)
	if _, n := mdAsst(blks); d != "" || n == 0 {
		t.Fatalf("big reply failed: d=%q n=%d", d, n)
	}
	for _, b := range blks {
		if b.Role == "assistant" && b.Kind == "text" && strings.Contains(b.Text, "<x&>") {
			t.Fatal("unescaped html")
		}
	}
	dispatch("send:lines")
	for i := 0; i < 400; i++ {
		w.event(trialEvent{Kind: "delta", Value: "- <p>\n"})
	}
	w.event(trialEvent{Kind: "done", Value: ""})
	cur, d, blks = mdDrain(t, dispatch, cur)
	if _, n := mdAsst(blks); d != "" || n == 0 {
		t.Fatalf("many lines failed: d=%q n=%d", d, n)
	}
	if rem, _, all := mdDrain(t, dispatch, "0:0"); rem != cur || len(all) < 6 {
		t.Fatalf("remount mismatch: %q vs %q (%d)", rem, cur, len(all))
	}
}

// Consuming a preview must always advance the block cursor, even for
// whitespace or Markdown which has no visible content.
func TestPanelEmptyMarkupAfterPreview(t *testing.T) {
	w, dispatch := openPanel(t)
	next := "0:0"
	for _, raw := range []string{"  \n", "```go\n```", "#  "} {
		dispatch("send:hello")
		w.event(trialEvent{Kind: "delta", Value: raw})
		cursor, delta, _, liveTail := mdDrainTail(t, dispatch, next)
		if delta != "" || len(liveTail) != 0 {
			t.Fatalf("empty markup %q must not emit premature tail: delta=%q tail=%+v", raw, delta, liveTail)
		}
		w.event(trialEvent{Kind: "done", Value: ""})
		var blocks []testBlock
		next, delta, blocks = mdDrain(t, dispatch, cursor)
		if len(blocks) != 1 || delta != "" || blocks[0].Text == "" {
			t.Fatalf("missing replacement: %+v", blocks)
		}
	}
}

func TestPanelListAndFallback(t *testing.T) {
	w, dispatch := openPanel(t)
	dispatch("send:list")
	w.event(trialEvent{Kind: "delta", Value: "- one\n- two"})
	w.event(trialEvent{Kind: "done", Value: ""})
	next, _, blocks := mdDrain(t, dispatch, "0:0")
	if len(blocks) != 3 || blocks[1].Kind != "list" || blocks[2].Kind != "list" || blocks[1].Text != "one" || blocks[2].Text != "two" {
		t.Fatalf("need a bullet per list item: %+v", blocks)
	}
	// More rows than one answer may make.
	dispatch("send:many")
	raw := strings.Repeat("# <img>\n", mdMaxRows+500)
	for _, chunk := range splitUTF8(raw, worker.InputLimit) {
		w.event(trialEvent{Kind: "delta", Value: chunk})
	}
	w.event(trialEvent{Kind: "done", Value: ""})
	_, _, blocks = mdDrain(t, dispatch, next)
	var plain strings.Builder
	headings := 0
	for _, b := range blocks[1:] {
		switch {
		case b.Kind == "heading" && b.Text == "&lt;img&gt;":
			headings++
		case b.Kind == "plain":
			plain.WriteString(b.Text)
		default:
			t.Fatalf("untrusted text must be literal: %s %q", b.Kind, b.Text)
		}
	}
	if headings != mdMaxRows || plain.String() != strings.Repeat("# <img>\n", 500) {
		t.Fatalf("unbounded or lossy fallback: %d rows, %d bytes", headings, plain.Len())
	}
}

func TestPanelMixedMarkup(t *testing.T) {
	tr, dispatch := openPanel(t)
	dispatch("send:hello")
	tr.event(trialEvent{Kind: "delta", Value: "```word```\n# Heading\n**See `**` here**\n\ndiff --git a/a b/a\nnew file mode 100644\n--- /dev/null\n+++ b/a\n@@ -0,0 +1 @@\n+line"})
	tr.event(trialEvent{Kind: "done", Value: ""})
	_, _, blocks := mdDrain(t, dispatch, "0:0")
	if len(blocks) != 5 || blocks[2].Kind != "heading" || blocks[3].Text != "<b>See <font face=\"monospace\">**</font> here</b>" || blocks[4].Kind != "diff" || !strings.Contains(blocks[4].Text, "+line") {
		t.Fatalf("bad mixed markup: %+v", blocks)
	}
}
