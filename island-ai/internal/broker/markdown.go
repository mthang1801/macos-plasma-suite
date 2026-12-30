package broker

import (
	"html"
	"strings"
	"unicode/utf8"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/worker"
)

const (
	// The most formatted rows of one answer: the longest answer at 32 bytes a
	// row, which ordinary text does not come near. It bounds what hostile text
	// costs the tab.
	mdMaxRows  = worker.AnswerLimit / 32
	mdFontOpen = `<font face="monospace">`
)

// finishReply commits the buffered assistant preview as bounded markdown blocks.
// Caller must hold t.mu.
func (t *Broker) finishReply() {
	text := t.panel.previewText()
	if text != "" {
		from := len(t.panel.blocks)
		t.panel.appendAssistantMarkdown(text)
		if model := safeAnswerModel(t.view.Model); model != "" && len(t.panel.blocks) > from && t.panel.blocks[from].Role == "assistant" {
			t.panel.blocks[from].Model = model
		}
		t.noteLocked(text)
	}
	t.panel.takePreview()
}

func (p *trialPanel) appendAssistantMarkdown(text string) {
	p.nextID++
	var rows []trialBlock
	if s := p.stream; s != nil && s.id == p.nextID && s.conv == p.conv+1 && s.source.String() == text {
		rows = s.Finish()
	} else {
		w := mdWriter{id: p.nextID, conv: p.conv + 1}
		rows = w.finish(text, 0)
	}
	if rows[0].Role == "notice" {
		p.nextID++
	}
	p.blocks = append(p.blocks, rows...)
}

func (w *mdWriter) finish(raw string, start int) []trialBlock {
	w.parse(mdNormalize(raw[start:]), false)
	if len(w.blocks) == 0 {
		// Even empty markup must retire the preview cursor.
		norm := mdNormalize(raw)
		if strings.TrimSpace(norm) == "" {
			return []trialBlock{{ID: w.id + 1, Conversation: w.conv, Role: "notice", Kind: "text", Text: "[Gemini không trả về văn bản.]"}}
		}
		w.emitPlain("plain", norm, "")
	}
	return w.blocks
}

func mdNormalize(text string) string {
	text = strings.ToValidUTF8(text, "�")
	text = strings.ReplaceAll(text, "\r\n", "\n")
	return strings.ReplaceAll(text, "\r", "\n")
}

// parse returns the first line and row that more input could change.
func (w *mdWriter) parse(norm string, live bool) (openLine, openRow int) {
	openRow = len(w.blocks)
	lines := strings.Split(norm, "\n")
	offset, previous := 0, 0
	for i := 0; i < len(lines); {
		for ; previous < i; previous++ {
			offset += len(lines[previous]) + 1
		}
		// A table or diff can start on one line and be decided by the next.
		if live && i+2 < len(lines) {
			openLine, openRow = i, len(w.blocks)
		}
		line := lines[i]
		if len(w.blocks) >= mdMaxRows {
			// The rest is shown as it was written.
			w.emitPlain("plain", norm[offset:], "")
			break
		}
		if strings.TrimSpace(line) == "" {
			i++
			continue
		}
		if ticks, lang, ok := mdParseFence(line); ok {
			end := len(lines)
			for j := i + 1; j < len(lines); j++ {
				if mdCloseFence(lines[j], ticks) {
					end = j
					break
				}
			}
			closed := end < len(lines)
			if !closed && end > i+1 && mdPartialFence(lines[end-1]) {
				end--
			}
			kind := "code"
			if lang == "diff" {
				kind = "diff"
			}
			if end > i+1 {
				w.emitPlain(kind, mdLines(norm[offset+len(line)+1:], lines[i+1:end]), lang)
			}
			if !closed {
				break
			}
			i = end + 1
			continue
		}
		if i+1 < len(lines) && mdTableRow(line) && mdTableSep(lines[i+1]) {
			end := i + 2
			for end < len(lines) && mdTableRow(lines[end]) {
				end++
			}
			complete := end
			if live && end == len(lines) && end > i+2 {
				complete--
			}
			w.emitPlain("table", mdLines(norm[offset:], lines[i:complete]), "")
			i = end
			continue
		}
		if mdIsDiffStart(lines, i) {
			end := i + 1
			for end < len(lines) && mdIsDiffLine(lines[end]) {
				end++
			}
			w.emitPlain("diff", mdLines(norm[offset:], lines[i:end]), "")
			i = end
			continue
		}
		if head, ok := mdParseHeading(line); ok {
			w.kind = "heading"
			w.inline(head, live && i == len(lines)-1)
			w.flush()
			i++
			continue
		}
		if item, ok := mdParseList(line); ok {
			w.kind = "list"
			w.inline(item, live && i == len(lines)-1)
			w.flush()
			i++
			continue
		}
		w.kind = "text"
		w.inline(line, live && i == len(lines)-1)
		i++
		for i < len(lines) && strings.TrimSpace(lines[i]) != "" {
			if _, _, ok := mdParseFence(lines[i]); ok || mdIsDiffStart(lines, i) {
				break
			}
			if _, ok := mdParseHeading(lines[i]); ok {
				break
			}
			if _, ok := mdParseList(lines[i]); ok {
				break
			}
			if i+1 < len(lines) && mdTableRow(lines[i]) && mdTableSep(lines[i+1]) {
				break
			}
			if live && i == len(lines)-1 && mdHeldStart(lines[i]) {
				break
			}
			w.newline()
			w.inline(lines[i], live && i == len(lines)-1)
			i++
		}
		w.flush()
	}
	return openLine, openRow
}

// Borrow whole lines from the source, including their inner newlines.
func mdLines(text string, lines []string) string {
	n := len(lines) - 1
	for _, line := range lines {
		n += len(line)
	}
	return text[:n]
}

func (w *mdWriter) inline(text string, live bool) {
	if live && mdHeldStart(text) {
		return
	}
	renderInline(w, text, true, true, true, live)
}

type mdWriter struct {
	blocks []trialBlock
	id     int
	conv   int
	kind   string
	buf    strings.Builder
	open   []string
}

func (w *mdWriter) closeLen() int {
	n := 0
	for _, tag := range w.open {
		n += len(mdCloseTag(tag))
	}
	return n
}

func (w *mdWriter) emit(reopen bool) {
	for i := len(w.open) - 1; i >= 0; i-- {
		w.buf.WriteString(mdCloseTag(w.open[i]))
	}
	if w.buf.Len() > 0 {
		w.blocks = append(w.blocks, trialBlock{
			ID: w.id, Conversation: w.conv, Role: "assistant", Kind: w.kind, Text: w.buf.String(),
		})
	}
	w.buf.Reset()
	if reopen {
		for _, tag := range w.open {
			w.buf.WriteString(tag)
		}
	} else {
		w.open = nil
	}
}

func (w *mdWriter) flush() { w.emit(false) }

func (w *mdWriter) push(tag string) {
	if w.buf.Len() > 0 && w.buf.Len()+len(tag)+len(mdCloseTag(tag))+w.closeLen() > trialRowLimit {
		w.emit(true)
	}
	w.buf.WriteString(tag)
	w.open = append(w.open, tag)
}

func (w *mdWriter) pop() {
	if n := len(w.open); n > 0 {
		w.buf.WriteString(mdCloseTag(w.open[n-1]))
		w.open = w.open[:n-1]
	}
}

func (w *mdWriter) newline() {
	if w.buf.Len() == 0 {
		return
	}
	if w.buf.Len()+len("<br>")+w.closeLen() > trialRowLimit {
		w.emit(true)
		return
	}
	w.buf.WriteString("<br>")
}

func (w *mdWriter) writeRaw(s string) {
	if s == "" {
		return
	}
	esc := html.EscapeString(s)
	if w.buf.Len()+len(esc)+w.closeLen() <= trialRowLimit {
		w.buf.WriteString(esc)
		return
	}
	for i := 0; i < len(s); {
		r, size := utf8.DecodeRuneInString(s[i:])
		piece := mdEscapeRune(s[i:i+size], r)
		if w.buf.Len()+len(piece)+w.closeLen() > trialRowLimit {
			w.emit(true)
		}
		w.buf.WriteString(piece)
		i += size
	}
}

func (w *mdWriter) emitPlain(kind, text, lang string) {
	if text == "" {
		return
	}
	for _, chunk := range splitUTF8(text, trialRowLimit) {
		w.blocks = append(w.blocks, trialBlock{
			ID: w.id, Conversation: w.conv, Role: "assistant", Kind: kind, Text: chunk, Language: lang,
		})
	}
}

// Ignore emphasis markers inside an inline code span.
func cutEmphasis(s, marker string) (string, string, bool) {
	for i := 0; i < len(s); i++ {
		if strings.HasPrefix(s[i:], marker) {
			return s[:i], s[i+len(marker):], true
		}
		if s[i] == '`' {
			if end := strings.IndexByte(s[i+1:], '`'); end >= 0 {
				i += end + 1
			}
		}
	}
	return "", "", false
}

func renderInline(w *mdWriter, s string, allowTick, allowBold, allowItalic, live bool) {
	for s != "" {
		if !allowTick && !allowBold && !allowItalic {
			w.writeRaw(s)
			return
		}
		idx := strings.IndexAny(s, "`*")
		if idx < 0 {
			w.writeRaw(s)
			return
		}
		if idx > 0 {
			w.writeRaw(s[:idx])
			s = s[idx:]
		}
		if s[0] == '`' {
			if allowTick {
				if inner, rest, ok := strings.Cut(s[1:], "`"); ok {
					if inner == "" {
						w.writeRaw("`")
						s = s[1:]
						continue
					}
					w.push(mdFontOpen)
					w.writeRaw(inner)
					w.pop()
					s = rest
					continue
				}
				if live {
					if len(s) > 1 {
						w.push(mdFontOpen)
						w.writeRaw(s[1:])
						w.pop()
					}
					return
				}
				allowTick = false
			}
			w.writeRaw("`")
			s = s[1:]
			continue
		}
		if strings.HasPrefix(s, "**") {
			if allowBold {
				if inner, rest, ok := cutEmphasis(s[2:], "**"); ok {
					if inner == "" {
						w.writeRaw("**")
						s = s[2:]
						continue
					}
					w.push("<b>")
					renderInline(w, inner, allowTick, false, allowItalic, false)
					w.pop()
					s = rest
					continue
				}
				if live {
					if len(s) > 2 {
						w.push("<b>")
						renderInline(w, s[2:], allowTick, false, allowItalic, true)
						w.pop()
					}
					return
				}
				allowBold = false
			}
			w.writeRaw("**")
			s = s[2:]
			continue
		}
		if allowItalic {
			if inner, rest, ok := cutEmphasis(s[1:], "*"); ok {
				if inner == "" {
					w.writeRaw("*")
					s = s[1:]
					continue
				}
				w.push("<i>")
				renderInline(w, inner, allowTick, allowBold, false, false)
				w.pop()
				s = rest
				continue
			}
			if live {
				if len(s) > 1 {
					w.push("<i>")
					renderInline(w, s[1:], allowTick, allowBold, false, true)
					w.pop()
				}
				return
			}
			allowItalic = false
		}
		w.writeRaw("*")
		s = s[1:]
	}
}

func mdCloseTag(open string) string {
	switch open {
	case "<b>":
		return "</b>"
	case "<i>":
		return "</i>"
	case mdFontOpen:
		return "</font>"
	default:
		return ""
	}
}

func mdEscapeRune(raw string, r rune) string {
	switch r {
	case '<':
		return "&lt;"
	case '>':
		return "&gt;"
	case '&':
		return "&amp;"
	case '"':
		return "&#34;"
	case '\'':
		return "&#39;"
	default:
		return raw
	}
}

func mdLeadSpace(s string) (string, bool) {
	n := 0
	for n < len(s) && s[n] == ' ' {
		n++
	}
	return s[n:], n <= 3
}

func mdParseFence(line string) (int, string, bool) {
	s, ok := mdLeadSpace(line)
	if !ok {
		return 0, "", false
	}
	n := 0
	for n < len(s) && s[n] == '`' {
		n++
	}
	if n < 3 || strings.ContainsRune(s[n:], '`') {
		return 0, "", false
	}
	return n, mdLang(s[n:]), true
}

func mdCloseFence(line string, minTicks int) bool {
	s, ok := mdLeadSpace(line)
	if !ok {
		return false
	}
	n := 0
	for n < len(s) && s[n] == '`' {
		n++
	}
	return n >= minTicks && strings.Trim(s[n:], " \t") == ""
}

func mdLang(s string) string {
	fields := strings.Fields(s)
	if len(fields) == 0 {
		return ""
	}
	var b strings.Builder
	for i := 0; i < len(fields[0]) && b.Len() < 32; i++ {
		c := fields[0][i]
		if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') ||
			c == '_' || c == '+' || c == '#' || c == '.' || c == '-' {
			b.WriteByte(c)
		}
	}
	return strings.ToLower(b.String())
}

func mdParseHeading(line string) (string, bool) {
	s, ok := mdLeadSpace(line)
	if !ok {
		return "", false
	}
	n := 0
	for n < len(s) && s[n] == '#' && n < 6 {
		n++
	}
	if n == 0 || n >= len(s) || (s[n] != ' ' && s[n] != '\t') {
		return "", false
	}
	return strings.TrimLeft(s[n:], " \t"), true
}

func mdParseList(line string) (string, bool) {
	s := strings.TrimLeft(line, " \t")
	if len(s) < 2 || (s[0] != '-' && s[0] != '*' && s[0] != '+') || (s[1] != ' ' && s[1] != '\t') {
		return "", false
	}
	return strings.TrimLeft(s[2:], " \t"), true
}

func mdTableRow(line string) bool {
	s := strings.TrimSpace(line)
	return s != "" && strings.Contains(s, "|")
}

func mdTableSep(line string) bool {
	s := strings.TrimSpace(line)
	if !strings.Contains(s, "|") || !strings.Contains(s, "-") {
		return false
	}
	for i := 0; i < len(s); i++ {
		switch s[i] {
		case ' ', '\t', '|', ':', '-':
		default:
			return false
		}
	}
	return true
}

func mdIsDiffStart(lines []string, i int) bool {
	l := lines[i]
	return strings.HasPrefix(l, "diff --git ") || strings.HasPrefix(l, "@@ ") ||
		(strings.HasPrefix(l, "--- ") && i+1 < len(lines) && strings.HasPrefix(lines[i+1], "+++ "))
}

func mdIsDiffLine(l string) bool {
	if l == "" {
		return false
	}
	switch l[0] {
	case '+', '-', ' ', '\\':
		return true
	}
	for _, prefix := range []string{"@@ ", "index ", "diff --git ", "new file mode ", "deleted file mode ", "old mode ", "new mode ", "rename from ", "rename to ", "similarity index "} {
		if strings.HasPrefix(l, prefix) {
			return true
		}
	}
	return false
}
