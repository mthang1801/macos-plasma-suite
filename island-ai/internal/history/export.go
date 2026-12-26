package history

import (
	"archive/zip"
	"bufio"
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"golang.org/x/sys/unix"
)

const (
	maxZipName   = 120
	mdExt        = ".md"
	defaultTitle = "Cuộc trò chuyện"
	zipUTF8Flag  = 0x800
	exportBufCap = 32 << 10
	// Under the date of a file from which messages may be missing.
	damagedMark = "> Cuộc trò chuyện này bị hỏng một phần nên có thể thiếu tin nhắn."
	// The entry of a zip that names what is not in it.
	leftName = "Chưa tải được.md"
	leftHead = "# Cuộc trò chuyện chưa tải được\n\nCác cuộc sau quá lớn nên không có trong tệp này:\n\n"
)

// FileName returns a safe base name (without ".md") for saving one conversation.
func FileName(title string) string {
	const maxBase = maxZipName - len(mdExt)
	name := strings.Trim(cutBytes(cleanName(title), maxBase), ". ")
	if stem, rest, ok := reservedStem(name); ok {
		name = strings.Trim(cutBytes(stem+"_"+rest, maxBase), ". ")
	}
	if name == "" {
		return defaultTitle
	}
	return name
}

func reservedStem(name string) (stem, rest string, reserved bool) {
	stem, rest, hasDot := strings.Cut(name, ".")
	trimmed := strings.TrimRight(stem, " ")
	if !isWindowsReserved(trimmed) {
		return "", "", false
	}
	if hasDot {
		return trimmed, "." + rest, true
	}
	return trimmed, "", true
}

func isWindowsReserved(stem string) bool {
	switch strings.ToUpper(stem) {
	case "CON", "PRN", "AUX", "NUL",
		"COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
		"LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9",
		"COM¹", "COM²", "COM³", "LPT¹", "LPT²", "LPT³":
		return true
	}
	return false
}

// ExportMarkdown writes one conversation as Markdown to path atomically.
// damaged is 1 if the file says that messages may be missing.
func (s *Store) ExportMarkdown(ctx context.Context, chat, path string) (damaged int, err error) {
	s.mu.Lock()
	err = s.ready()
	s.mu.Unlock()
	if err != nil {
		return 0, err
	}
	dirPath, name, err := splitExportPath(path)
	if err != nil {
		return 0, err
	}
	f, st, size, running, err := s.openForExport(chat)
	if err != nil {
		return 0, err
	}
	defer f.Close()
	if err := ctx.Err(); err != nil {
		return 0, err
	}
	target, err := openExportTarget(dirPath, name)
	if err != nil {
		return 0, err
	}
	defer target.close()

	src := io.NewSectionReader(f, 0, size)
	head, err := scanChatHead(ctx, src, st, running)
	if err != nil {
		return 0, err
	}
	bw := bufio.NewWriterSize(&exportWriter{ctx: ctx, f: target.file, io: s.io}, exportBufCap)
	if err := writeChatMarkdown(ctx, bw, src, head, running); err != nil {
		return 0, err
	}
	if err := bw.Flush(); err != nil {
		return 0, err
	}
	if head.damaged {
		damaged = 1
	}
	return damaged, target.commit(ctx, s.io)
}

// ZipReport says what of a written zip is not as asked.
type ZipReport struct {
	Damaged int      // entries that say that messages may be missing
	Left    []string // titles of conversations too large to be read, which are not in it
}

// ExportZip writes conversations as Markdown entries in a streamed zip at path.
// A nil chats slice exports all conversations, including pinned and archived.
func (s *Store) ExportZip(ctx context.Context, chats []string, path string, progress func(done, total int)) (report ZipReport, err error) {
	var none ZipReport
	ids, err := s.snapshotChats(chats)
	if err != nil {
		return none, err
	}
	dirPath, name, err := splitExportPath(path)
	if err != nil {
		return none, err
	}
	if err := ctx.Err(); err != nil {
		return none, err
	}
	if len(ids) == 0 {
		return none, ErrNotFound
	}
	target, err := openExportTarget(dirPath, name)
	if err != nil {
		return none, err
	}
	defer target.close()

	bw := bufio.NewWriterSize(&exportWriter{ctx: ctx, f: target.file, io: s.io}, exportBufCap)
	zw := zip.NewWriter(bw)
	seen := newZipNames(len(ids))
	total := len(ids)
	written := 0

	for i, id := range ids {
		if err := ctx.Err(); err != nil {
			return none, err
		}
		switch harmed, err := s.writeZipEntry(ctx, zw, id, seen); {
		case errors.Is(err, errTooLarge):
			// It is found so before its entry is begun.
			report.Left = append(report.Left, s.titleOfLarge(id))
		case errors.Is(err, ErrNotFound):
		case err != nil:
			return none, err
		default:
			written++
			if harmed {
				report.Damaged++
			}
		}
		if progress != nil {
			progress(i+1, total)
		}
	}
	if err := ctx.Err(); err != nil {
		return none, err
	}
	if len(report.Left) > 0 {
		if err := writeLeft(zw, report.Left); err != nil {
			return none, err
		}
	} else if written == 0 {
		return none, ErrNotFound
	}
	if err := zw.Close(); err != nil {
		return none, err
	}
	if err := bw.Flush(); err != nil {
		return none, err
	}
	return report, target.commit(ctx, s.io)
}

func (s *Store) snapshotChats(chats []string) ([]string, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if err := s.ready(); err != nil {
		return nil, err
	}
	if chats != nil {
		ids := make([]string, len(chats))
		for i, id := range chats {
			if !validID(id) {
				return nil, ErrInvalid
			}
			ids[i] = id
		}
		return ids, nil
	}
	keys := make([]order, 0, len(s.entries))
	for id, e := range s.entries {
		if !e.unsafe {
			keys = append(keys, order{updated: e.Updated, id: id})
		}
	}
	slices.SortFunc(keys, compare)
	ids := make([]string, len(keys))
	for i, k := range keys {
		ids[i] = k.id
	}
	return ids, nil
}

func (s *Store) openForExport(chat string) (*os.File, unix.Stat_t, int64, bool, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	e, err := s.entryOf(chat)
	if err != nil {
		return nil, unix.Stat_t{}, 0, false, err
	}
	f, st, err := s.openChat(chat, unix.O_RDONLY)
	if err != nil {
		return nil, unix.Stat_t{}, 0, false, err
	}
	size := st.Size
	// Do not read past e.good on a torn file; a concurrent BeginTurn cuts back to e.good.
	if e.loaded && e.torn && e.stamp == stampOf(st) && e.good < size {
		size = e.good
	}
	return f, st, size, s.running[chat], nil
}

// writeZipEntry reports whether the conversation is damaged.
func (s *Store) writeZipEntry(ctx context.Context, zw *zip.Writer, chat string, seen *zipNames) (bool, error) {
	f, st, size, running, err := s.openForExport(chat)
	if err != nil {
		return false, err
	}
	defer f.Close()

	src := io.NewSectionReader(f, 0, size)
	head, err := scanChatHead(ctx, src, st, running)
	if err != nil {
		return false, err
	}
	hdr := zip.FileHeader{
		Name:     uniqueZipName(head.last, head.title, seen),
		Method:   zip.Deflate,
		Flags:    zipUTF8Flag,
		Modified: head.last.Local(),
	}
	entry, err := zw.CreateHeader(&hdr)
	if err != nil {
		return false, err
	}
	return head.damaged, writeChatMarkdown(ctx, entry, src, head, running)
}

// titleOfLarge names a conversation that is too large to be read: by what is
// known of it, or else by its first line, which holds the first title.
func (s *Store) titleOfLarge(chat string) string {
	s.mu.Lock()
	defer s.mu.Unlock()
	if e := s.entries[chat]; e != nil && cleanTitle(e.Title) != "" {
		return shorten(cleanTitle(e.Title))
	}
	if f, err := openFile(s.chats, chat+chatSuffix, unix.O_RDONLY); err == nil {
		defer f.Close()
		line, err := bufio.NewReaderSize(io.LimitReader(f, maxInfo), maxInfo).ReadSlice('\n')
		if v, ok := decode(line); err == nil && ok && v.Type == "chat" && cleanTitle(v.Title) != "" {
			return shorten(cleanTitle(v.Title))
		}
	}
	return defaultTitle
}

func writeLeft(zw *zip.Writer, titles []string) error {
	w, err := zw.CreateHeader(&zip.FileHeader{Name: leftName, Method: zip.Deflate, Flags: zipUTF8Flag})
	if err != nil {
		return err
	}
	_, err = io.WriteString(w, leftHead+"- "+strings.Join(titles, "\n- ")+"\n")
	return err
}

type chatHead struct {
	title, model string
	first, last  time.Time
	damaged      bool // by the rule of parse
	edited       map[int][]uint32
}

// Group by the high byte to keep each target to four bytes.
func (h *chatHead) markEdit(id int) {
	if id == 0 {
		return
	}
	if h.edited == nil {
		h.edited = make(map[int][]uint32)
	}
	hi := id >> 32
	h.edited[hi] = append(h.edited[hi], uint32(id))
}

func (h *chatHead) isEdited(id int) bool {
	_, ok := slices.BinarySearch(h.edited[id>>32], uint32(id))
	return ok
}

func scanChatHead(ctx context.Context, src *io.SectionReader, st unix.Stat_t, running bool) (chatHead, error) {
	var head chatHead
	var created, asked time.Time
	var seq, question, pendingEdit int
	var hasMsg, valid bool
	recordTime := func(at time.Time) {
		if at.IsZero() {
			return
		}
		if !hasMsg || at.Before(head.first) {
			head.first = at
		}
		if !hasMsg || at.After(head.last) {
			head.last = at
		}
		hasMsg = true
	}
	if _, err := src.Seek(0, io.SeekStart); err != nil {
		return head, wrap(err)
	}
	r := bufio.NewReaderSize(src, exportBufCap)
	var buf []byte
	for {
		if err := ctx.Err(); err != nil {
			return head, err
		}
		line, _, long, complete, err := nextLine(r, buf)
		if err != nil {
			return head, wrap(err)
		}
		if !complete {
			break
		}
		buf = line
		if long {
			head.damaged = true
			continue
		}
		v, ok := decode(line)
		reserved := v.Type == "answer" && question != 0 && v.Seq == question+1
		if !ok || v.Seq <= seq && !reserved {
			head.damaged = true
			continue
		}
		valid = true
		seq = max(seq, v.Seq)
		switch v.Type {
		case "chat":
			head.title, created = v.Title, v.At.UTC()
		case "title":
			head.title = v.Title
		case "user":
			// A later question closes an interrupted turn.
			head.markEdit(pendingEdit)
			pendingEdit = 0
			if v.Edits > 0 && v.Edits < v.Seq {
				pendingEdit = v.Edits
			}
			question, asked = v.Seq, v.At.UTC()
			seq = max(seq, v.Seq+1)
			head.model = v.Model
			recordTime(asked)
		case "answer":
			if !reserved || !v.Unsent {
				head.markEdit(pendingEdit)
			}
			pendingEdit = 0
			question = 0
			recordTime(v.At.UTC())
		}
	}
	if !running {
		head.markEdit(pendingEdit)
	}
	for _, ids := range head.edited {
		slices.Sort(ids)
	}
	head.damaged = head.damaged || !valid
	if !hasMsg {
		t := created
		if t.IsZero() {
			t = time.Unix(0, st.Mtim.Nano()).UTC()
		}
		head.first, head.last = t, t
	}
	return head, nil
}

func writeChatMarkdown(ctx context.Context, w io.Writer, src *io.SectionReader, head chatHead, running bool) error {
	writeStr := func(s string) error {
		_, err := io.WriteString(w, s)
		return err
	}
	title := cleanTitle(head.title)
	if title == "" {
		title = defaultTitle
	}
	firstDate := head.first.Local().Format("02/01/2006")
	lastDate := head.last.Local().Format("02/01/2006")
	dates := firstDate
	if lastDate != firstDate {
		dates += " – " + lastDate
	}
	model := cleanTitle(head.model)
	subtitle := "*" + dates + "*\n"
	if model != "" {
		subtitle = "*" + model + " · " + dates + "*\n"
	}
	if head.damaged {
		subtitle += "\n" + damagedMark + "\n"
	}
	if err := writeStr("# " + title + "\n\n" + subtitle); err != nil {
		return err
	}

	var seq, question int
	writeMsg := func(role, text string, items []Item, at time.Time, status string) error {
		if err := ctx.Err(); err != nil {
			return err
		}
		if err := writeStr("\n## " + role + " · " + at.Local().Format("02/01/2006 15:04") + "\n\n"); err != nil {
			return err
		}
		if role == "Gemini" && text == "" {
			if err := writeStr("*Gemini không trả về văn bản.*\n"); err != nil {
				return err
			}
		} else if text != "" {
			if err := writeStr(text); err != nil {
				return err
			}
			if !strings.HasSuffix(text, "\n") {
				if err := writeStr("\n"); err != nil {
					return err
				}
			}
			if fence := openFence(text); fence != "" {
				if err := writeStr(fence + "\n"); err != nil {
					return err
				}
			}
		}
		edited := role == "Bạn" && head.isEdited(question)
		if edited {
			if err := writeStr("\n*Đã sửa.*\n"); err != nil {
				return err
			}
		}
		if role == "Bạn" && len(items) > 0 {
			if text != "" || edited {
				if err := writeStr("\n"); err != nil {
					return err
				}
			}
			for _, item := range items {
				if err := writeStr("📎 " + cleanTitle(item.Name) + "\n"); err != nil {
					return err
				}
			}
		}
		if role == "Gemini" {
			switch status {
			case "stopped":
				return writeStr("\n*Đã dừng.*\n")
			case "interrupted":
				return writeStr("\n*Lượt bị ngắt.*\n")
			case "refused":
				return writeStr("\n*Gemini từ chối trả lời.*\n")
			case "limit":
				return writeStr("\n*Câu trả lời quá dài nên đã dừng.*\n")
			}
		}
		return nil
	}

	if _, err := src.Seek(0, io.SeekStart); err != nil {
		return wrap(err)
	}
	r := bufio.NewReaderSize(src, exportBufCap)
	var buf []byte
	var asked time.Time
	for {
		if err := ctx.Err(); err != nil {
			return err
		}
		line, _, long, complete, err := nextLine(r, buf)
		if err != nil {
			return wrap(err)
		}
		if !complete {
			break
		}
		buf = line
		if long {
			continue
		}
		v, ok := decode(line)
		reserved := v.Type == "answer" && question != 0 && v.Seq == question+1
		if !ok || v.Seq <= seq && !reserved {
			continue
		}
		seq = max(seq, v.Seq)
		switch v.Type {
		case "user":
			if question != 0 {
				if err := writeMsg("Gemini", "", nil, asked, "interrupted"); err != nil {
					return err
				}
			}
			question, asked = v.Seq, v.At.UTC()
			seq = max(seq, v.Seq+1)
			if err := writeMsg("Bạn", v.Text, v.Items, asked, ""); err != nil {
				return err
			}
		case "answer":
			question = 0
			if err := writeMsg("Gemini", v.Text, nil, v.At.UTC(), v.Status); err != nil {
				return err
			}
		}
	}
	if question != 0 && !running {
		return writeMsg("Gemini", "", nil, asked, "interrupted")
	}
	return nil
}

// openFence returns the closing line for a CommonMark code fence still open at
// the end of text, or "". List items are followed because a less indented line
// ends one together with its fence, and a closing line added then would open a
// new fence. A block quote needs none: the blank line after a message ends it.
func openFence(text string) string {
	var (
		items                 []int // content column of each open list item
		emptyItem             bool  // the innermost item has nothing in it yet
		paragraph, quoted     bool  // a paragraph is open; it is in a block quote
		quoteFence            bool  // the block quote holds an open fence
		ch                    byte  // of the open fence, or 0
		length, column, depth int   // of the open fence
	)
	for line := range strings.SplitSeq(text, "\n") {
		indent, rest := skipBlank(strings.TrimSuffix(line, "\r"), 0)
		if rest == "" {
			// As in libcmark, an indented blank line stays in an empty item.
			if emptyItem && indent < items[len(items)-1] {
				items = items[:len(items)-1]
				emptyItem = false
			}
			paragraph, quoteFence = false, false
			continue
		}
		quoteFence = quoteFence && rest[0] == '>'
		held := 0
		for held < len(items) && items[held] <= indent {
			held++
		}
		base := 0
		if held > 0 {
			base = items[held-1]
		}
		if ch != 0 {
			if held >= depth {
				if n := countLeading(rest, ch); indent-base <= 3 && n >= length && strings.Trim(rest[n:], " \t") == "" {
					ch = 0
				}
				continue
			}
			ch = 0
		}
		all := held == len(items)
		emptyItem = false
		if !all && paragraph && (indent-base > 3 || !startsBlock(rest)) {
			continue // lazy continuation: the items stay open
		}
		items = items[:held]
		if indent-base > 3 {
			paragraph = paragraph && all
			continue
		}
		interrupting := paragraph && all && !quoted
		col := indent
		for rest != "" && col-base <= 3 && !isThematicBreak(rest) {
			width := listMarker(rest, interrupting)
			if width == 0 {
				break
			}
			after := col + width
			col, rest = skipBlank(rest[width:], after)
			base = col
			if rest == "" || col-after > 4 {
				base = after + 1
			}
			items = append(items, base)
			emptyItem, paragraph, interrupting = rest == "", false, false
		}
		if rest == "" || col-base > 3 {
			paragraph = false
			continue
		}
		if n := fenceStart(rest); n > 0 {
			ch, length, column, depth = rest[0], n, col, len(items)
			paragraph = false
			continue
		}
		switch {
		case rest[0] == '>':
			inner := skipMarkers(rest)
			quoteFence = quoteFence != (fenceStart(inner) > 0)
			paragraph = !quoteFence && inner != "" && !startsBlock(inner)
			quoted = paragraph
		case isHeading(rest), isThematicBreak(rest), interrupting && isUnderline(rest):
			paragraph = false
		default:
			quoted = quoted && paragraph
			paragraph = true
		}
	}
	if ch == 0 {
		return ""
	}
	return strings.Repeat(" ", column) + strings.Repeat(string(ch), length)
}

// skipBlank passes spaces and tabs from column col; a tab stops every 4 columns.
func skipBlank(s string, col int) (int, string) {
	for s != "" && (s[0] == ' ' || s[0] == '\t') {
		if s[0] == '\t' {
			col += 3 - col%4
		}
		col, s = col+1, s[1:]
	}
	return col, s
}

// listMarker returns the length of the list marker s starts with, or 0. Only a
// filled item, and of the numbers only 1, can interrupt a paragraph.
func listMarker(s string, interrupting bool) int {
	n := 0
	for n < len(s) && n < 9 && s[n] >= '0' && s[n] <= '9' {
		n++
	}
	switch {
	case n == 0 && strings.IndexByte("-+*", s[0]) >= 0:
	case n > 0 && n < len(s) && (s[n] == '.' || s[n] == ')'):
		if interrupting && strings.TrimLeft(s[:n], "0") != "1" {
			return 0
		}
	default:
		return 0
	}
	n++
	if n < len(s) && s[n] != ' ' && s[n] != '\t' || interrupting && strings.Trim(s[n:], " \t") == "" {
		return 0
	}
	return n
}

// skipMarkers returns what a quoted line holds after its quote and list markers.
func skipMarkers(s string) string {
	for s != "" && !isThematicBreak(s) {
		width := 1
		if s[0] != '>' {
			width = listMarker(s, false)
		}
		if width == 0 {
			break
		}
		var blanks int
		if blanks, s = skipBlank(s[width:], 0); blanks > 4 {
			return "" // indented code
		}
	}
	return s
}

// fenceStart returns the length of the code fence s opens, or 0.
func fenceStart(s string) int {
	if s == "" || s[0] != '`' && s[0] != '~' {
		return 0
	}
	n := countLeading(s, s[0])
	if n < 3 || s[0] == '`' && strings.IndexByte(s[n:], '`') >= 0 {
		return 0
	}
	return n
}

func startsBlock(s string) bool {
	return fenceStart(s) > 0 || isHeading(s) || isThematicBreak(s) || s[0] == '>' || listMarker(s, false) > 0
}

func isHeading(s string) bool {
	n := countLeading(s, '#')
	return n >= 1 && n <= 6 && (n == len(s) || s[n] == ' ' || s[n] == '\t')
}

func isThematicBreak(s string) bool {
	if s == "" || strings.IndexByte("-_*", s[0]) < 0 {
		return false
	}
	n := 0
	for i := range len(s) {
		switch s[i] {
		case s[0]:
			n++
		case ' ', '\t':
		default:
			return false
		}
	}
	return n >= 3
}

// isUnderline reports a line that turns the paragraph above into a heading.
func isUnderline(s string) bool {
	s = strings.TrimRight(s, " \t")
	return strings.Trim(s, "=") == "" || strings.Trim(s, "-") == ""
}

func countLeading(s string, ch byte) int {
	n := 0
	for n < len(s) && s[n] == ch {
		n++
	}
	return n
}

func cleanName(s string) string {
	var b strings.Builder
	space := false
	for _, r := range strings.ToValidUTF8(s, "\uFFFD") {
		switch {
		case r == ' ', r == '\t', r == '\n', r == '\r', r == '\v', r == '\f',
			r == '/', r == '\\', r == ':', r == '*', r == '?', r == '"', r == '<', r == '>', r == '|',
			unicode.In(r, unicode.Zl, unicode.Zp):
			if b.Len() > 0 && !space {
				b.WriteByte(' ')
				space = true
			}
		case unicode.IsControl(r), unicode.In(r, unicode.Bidi_Control):
		default:
			b.WriteRune(r)
			space = false
		}
	}
	return strings.Trim(b.String(), ". ")
}

func cutBytes(s string, maxBytes int) string {
	if maxBytes <= 0 {
		return ""
	}
	if len(s) <= maxBytes {
		return s
	}
	end := 0
	for i, r := range s {
		next := i + utf8.RuneLen(r)
		if next > maxBytes {
			break
		}
		end = next
	}
	// Keep combining marks with their base letter, as shorten does for titles.
	if end < len(s) {
		if r, _ := utf8.DecodeRuneInString(s[end:]); unicode.Is(unicode.M, r) {
			safe := end
			for safe > 0 {
				prev, size := utf8.DecodeLastRuneInString(s[:safe])
				safe -= size
				if !unicode.Is(unicode.M, prev) {
					end = safe
					break
				}
			}
		}
	}
	return s[:end]
}

type zipNames struct {
	exact       map[string]bool
	loose       map[string]bool
	looseMarked map[string]bool
	next        map[suffixRun]int // lowest suffix of a run that may still be free
	tried       int
}

// suffixRun is the names that differ only in a suffix with this many digits. A
// run without an exact key stands for what the loose key alone rules out.
type suffixRun struct {
	exact, loose string
	marked       bool
	digits       int
}

func newZipNames(n int) *zipNames {
	return &zipNames{
		exact:       make(map[string]bool, n),
		loose:       make(map[string]bool, n),
		looseMarked: make(map[string]bool),
		next:        make(map[suffixRun]int),
	}
}

// zipNameKeys builds the case-folded exact key and a loose key omitting
// non-ASCII letters and letters followed by combining marks, so NFC/NFD pairs
// collide on macOS without a Unicode normalization dependency. The loose key is
// built before lowering, which would turn İ into an ASCII i. Variation
// selectors are part of many emoji and do not count as combining marks.
func zipNameKeys(name string) (exact, loose string, hasMark bool) {
	rs := []rune(name)
	var b strings.Builder
	b.Grow(len(name))
	for i, r := range rs {
		if isCombining(r) {
			hasMark = true
			continue
		}
		if unicode.IsLetter(r) && (r >= utf8.RuneSelf || (i+1 < len(rs) && isCombining(rs[i+1]))) {
			continue
		}
		b.WriteRune(unicode.ToLower(r))
	}
	return strings.ToLower(name), b.String(), hasMark
}

func isCombining(r rune) bool {
	return unicode.Is(unicode.M, r) && !(r >= 0xfe00 && r <= 0xfe0f)
}

// blocksLoose reports that no name with this loose key can be claimed any more.
func (z *zipNames) blocksLoose(loose string, marked bool) bool {
	return z.looseMarked[loose] || marked && z.loose[loose]
}

func (z *zipNames) claim(name string) bool {
	z.tried++
	exact, loose, hasMark := zipNameKeys(name)
	if z.exact[exact] || z.blocksLoose(loose, hasMark) {
		return false
	}
	z.exact[exact] = true
	z.loose[loose] = true
	if hasMark {
		z.looseMarked[loose] = true
	}
	return true
}

func uniqueZipName(date time.Time, title string, seen *zipNames) string {
	prefix := date.Local().Format("2006-01-02") + " "
	base := cleanName(title)
	if base == "" {
		base = defaultTitle
	}
	stem := func(suffixLen int) string {
		body := strings.Trim(cutBytes(base, maxZipName-len(prefix)-suffixLen-len(mdExt)), ". ")
		if body == "" {
			body = defaultTitle
		}
		return prefix + body
	}
	if name := stem(0) + mdExt; seen.claim(name) {
		return name
	}
	// Suffixes with as many digits cut the title at the same place, and a name
	// once taken stays taken, so a search goes on where one with the same keys,
	// or with the same loose key, has already been.
	for digits, first, end := 1, 2, 10; ; digits, first, end = digits+1, end, end*10 {
		head := stem(len(" ()") + digits)
		run := suffixRun{digits: digits}
		run.exact, run.loose, run.marked = zipNameKeys(head)
		loose := run
		loose.exact = ""
		looseFrom := max(first, seen.next[loose])
		from := max(looseFrom, seen.next[run])
		// The loose run only grows while nothing is left out below n.
		unbroken := from == looseFrom
		for n := from; n < end; n++ {
			suffix := fmt.Sprintf(" (%d)%s", n, mdExt)
			free := seen.claim(head + suffix)
			seen.next[run] = n + 1
			if unbroken = unbroken && seen.blocksLoose(run.loose+suffix, run.marked); unbroken {
				seen.next[loose] = n + 1
			}
			if free {
				return head + suffix
			}
		}
	}
}

type exportWriter struct {
	ctx context.Context
	f   *os.File
	io  disk
}

func (w *exportWriter) Write(p []byte) (int, error) {
	if err := w.ctx.Err(); err != nil {
		return 0, err
	}
	n, err := w.io.write(w.f, p)
	if err == nil && n != len(p) {
		return n, io.ErrShortWrite
	}
	return n, wrap(err)
}

type exportTarget struct {
	dir     *os.File
	name    string
	tmp     string
	file    *os.File
	renamed bool
}

func splitExportPath(path string) (string, string, error) {
	if path == "" || !filepath.IsAbs(path) || strings.HasSuffix(path, "/") || strings.ContainsRune(path, 0) {
		return "", "", ErrInvalid
	}
	name := filepath.Base(path)
	if name == "." || name == ".." || name == "/" || name == "" {
		return "", "", ErrInvalid
	}
	return filepath.Dir(path), name, nil
}

func openExportTarget(dirPath, name string) (*exportTarget, error) {
	var fd int
	var err error
	for {
		fd, err = unix.Open(dirPath, unix.O_RDONLY|unix.O_DIRECTORY|unix.O_CLOEXEC, 0)
		if !errors.Is(err, unix.EINTR) {
			break
		}
	}
	if err != nil {
		return nil, unsafeOr(err)
	}
	t := &exportTarget{dir: os.NewFile(uintptr(fd), "export"), name: name}
	if err := checkExportTarget(t.dir, name); err != nil {
		t.close()
		return nil, err
	}
	random, err := randomID()
	if err != nil {
		t.close()
		return nil, err
	}
	tmp := "." + random + ".tmp"
	f, err := openFile(t.dir, tmp, unix.O_WRONLY|unix.O_CREAT|unix.O_EXCL)
	if err != nil {
		t.close()
		return nil, err
	}
	t.file, t.tmp = f, tmp
	if err := f.Chmod(0o600); err != nil {
		t.close()
		return nil, wrap(err)
	}
	return t, nil
}

func checkExportTarget(dir *os.File, name string) error {
	var st unix.Stat_t
	err := unix.Fstatat(int(dir.Fd()), name, &st, unix.AT_SYMLINK_NOFOLLOW)
	switch {
	case errors.Is(err, unix.ENOENT):
		return nil
	case err != nil:
		return wrap(err)
	case st.Mode&unix.S_IFMT != unix.S_IFREG:
		return ErrInvalid
	default:
		return nil
	}
}

func (t *exportTarget) commit(ctx context.Context, ioDisk disk) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	if err := ioDisk.sync(t.file); err != nil {
		return wrap(err)
	}
	f := t.file
	t.file = nil
	if err := f.Close(); err != nil {
		return wrap(err)
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	// Re-check through the folder descriptor so a late symlink or folder swap is refused.
	if err := checkExportTarget(t.dir, t.name); err != nil {
		return err
	}
	if err := unix.Renameat(int(t.dir.Fd()), t.tmp, int(t.dir.Fd()), t.name); err != nil {
		return wrap(err)
	}
	t.renamed = true
	// The file is already in place; a failed folder sync must not report a failed export.
	_ = ioDisk.sync(t.dir)
	return nil
}

func (t *exportTarget) close() {
	if t.file != nil {
		t.file.Close()
		t.file = nil
	}
	if !t.renamed && t.tmp != "" && t.dir != nil {
		unix.Unlinkat(int(t.dir.Fd()), t.tmp, 0)
		t.tmp = ""
	}
	if t.dir != nil {
		t.dir.Close()
		t.dir = nil
	}
}
