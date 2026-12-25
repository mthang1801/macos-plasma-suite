package broker

import (
	"encoding/json"
	"strings"
	"testing"
	"time"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/worker"
)

// markdownAnswer is ordinary markdown of about size bytes: headings,
// paragraphs, lists, tables and code.
func markdownAnswer(size int) string {
	const section = "## Phần tiếp theo\n\n" +
		"Đây là đoạn giải thích **quan trọng** về cách làm, kèm `lệnh` và *ghi chú* để bạn dễ theo dõi từng bước.\n\n" +
		"- Bước một: **chuẩn bị** môi trường\n- Bước hai: chạy `make test`\n- Bước ba: đọc *kết quả*\n\n" +
		"| Cột | Giá trị |\n|---|---|\n| một | 1 |\n| hai | 2 |\n\n" +
		"```go\nfunc main() {\n\tprintln(\"xin chào\")\n}\n```\n\n"
	return strings.Repeat(section, size/len(section))
}

// allRows reads the transcript from its start, and counts the pages.
func allRows(t *testing.T, x *histHarness) (rows []chatBlock, pages int) {
	t.Helper()
	for cursor, more := "0:0", true; more; pages++ {
		raw, derr := x.tr.Dispatch(":1.ui", "poll:"+cursor)
		var page chatReply
		if derr != nil || len(raw) > replyLimit || json.Unmarshal([]byte(raw), &page) != nil {
			t.Fatal("page", len(raw), derr)
		}
		if page.More && page.Next == cursor {
			t.Fatal("a page that goes nowhere", cursor)
		}
		rows, cursor, more = append(rows, page.Blocks...), page.Next, page.More
	}
	return rows, pages
}

func formatted(t *testing.T, when string, rows []chatBlock) {
	t.Helper()
	seen := map[string]int{}
	for _, b := range rows {
		if b.Role != "assistant" {
			continue
		}
		seen[b.Kind]++
		if b.Kind != "code" && (strings.Contains(b.Text, "**") || strings.Contains(b.Text, "## ")) {
			t.Fatalf("%s: marks shown in a %s row: %.80q", when, b.Kind, b.Text)
		}
	}
	for _, kind := range []string{"heading", "text", "list", "table", "code"} {
		if seen[kind] == 0 {
			t.Fatalf("%s: no %s row in %v", when, kind, seen)
		}
	}
	if seen["plain"] != 0 {
		t.Fatalf("%s: %d plain rows", when, seen["plain"])
	}
}

func TestLongMarkdownStaysFormatted(t *testing.T) {
	for _, size := range []int{100 << 10, 512 << 10} {
		x := newHistHarness(t, 0, nil)
		x.must("send:hỏi")
		x.expect("send", "")
		feed(t, x.tr, markdownAnswer(size))
		x.event("done", "")
		now := x.until("ready", func(c chatReply) bool { return c.State == "ready" })
		live, _ := allRows(t, x)
		formatted(t, "live", live)

		x.must("chat-new")
		x.must("chat-open:" + now.Chat)
		x.until("opened", func(c chatReply) bool { return c.Chat == now.Chat && c.State == "ready" })
		again, pages := allRows(t, x)
		formatted(t, "reopened", again)
		// The tab asks for a page at a time: a long answer must not take hundreds.
		if pages > size/(8<<10)+2 {
			t.Fatalf("%d bytes came in %d pages", size, pages)
		}
	}
}

// Past the most rows one answer may make, what was formatted stays so and the
// rest is shown as it was written.
func TestTooManyRowsKeepsTheStartFormatted(t *testing.T) {
	var p trialPanel
	const line = "- **a**\n"
	raw := strings.Repeat(line, mdMaxRows+500)
	p.appendAssistantMarkdown(raw)
	if n := len(p.blocks); n < mdMaxRows || n > mdMaxRows+len(raw)/trialRowLimit+2 {
		t.Fatal("rows", n)
	}
	if first := p.blocks[0]; first.Kind != "list" || first.Text != "<b>a</b>" {
		t.Fatalf("the first row: %s %q", first.Kind, first.Text)
	}
	var rest strings.Builder
	listed := 0
	for _, b := range p.blocks {
		if b.Kind == "list" {
			if rest.Len() > 0 {
				t.Fatal("a formatted row after the plain ones")
			}
			listed++
		} else if b.Kind == "plain" {
			rest.WriteString(b.Text)
		} else {
			t.Fatal("kind", b.Kind)
		}
	}
	if rest.String() != strings.Repeat(line, mdMaxRows+500-listed) {
		t.Fatal("the rest is not as written", rest.Len())
	}
}

// Input made to be expensive: rows and time stay bounded at the longest answer.
func TestHostileMarkdownStaysBounded(t *testing.T) {
	for _, unit := range []string{"- a\n", "# a\n", "a\n\n", "\n", "a\n", "*", "**", "`", "*a", "**`a", "*`", "|a|\n|-|\n\n", "```\n", "````\n```\n", "@@ \n\n", "<"} {
		var p trialPanel
		raw := strings.Repeat(unit, worker.AnswerLimit/len(unit))
		start := time.Now()
		p.appendAssistantMarkdown(raw)
		if took := time.Since(start); took > 3*time.Second {
			t.Errorf("%q took %v", unit, took)
		}
		if n := len(p.blocks); n > mdMaxRows+2*6*worker.AnswerLimit/trialRowLimit {
			t.Errorf("%q made %d rows", unit, n)
		}
	}
}
