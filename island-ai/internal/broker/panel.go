package broker

import (
	"bytes"
	"encoding/json"
	"strconv"
	"strings"
	"unicode/utf8"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/worker"
)

const (
	trialRowLimit  = 4096
	trialPageRows  = 160
	trialPageBytes = 20480
)

type trialBlock struct {
	ID, Conversation int
	Role, Kind, Text string
	Language         string `json:",omitempty"`
	Model            string `json:",omitempty"` // confirmed turn model, first assistant block only
	Message          int    `json:",omitempty"` // as stored, for rating
	Editable         bool   `json:",omitempty"`
	Edited           bool   `json:",omitempty"`
	Edits            int    `json:",omitempty"` // tells a page past the original which message to mark
	AttachmentChars  int    `json:",omitempty"` // UTF-16 length of display-only file suffix on final user block
	Unsent           bool   `json:",omitempty"` // user question recorded on disk or page but never confirmed sent
	// The last block of a finished answer.
	Ended  int64  `json:",omitempty"` // Unix ms
	Millis int64  `json:",omitempty"`
	Status string `json:",omitempty"`
	Rating string `json:",omitempty"`
}

type trialViewWire struct {
	State, Model  string
	Used          int
	Items         []stagedItem
	ShareAccepted bool
	Models        *[]acp.Choice `json:",omitempty"`
	Efforts       *[]acp.Choice `json:",omitempty"`
	ModelNotice   string        `json:",omitempty"`
	Audio         bool          `json:",omitempty"`
	CanRecord     bool          `json:",omitempty"`
	Recording     *recView      `json:",omitempty"`
	Playing       string        `json:",omitempty"`
	VoiceNotice   string        `json:",omitempty"`
	*ChatView
}

type tailPatch struct {
	Keep   int          `json:"Keep,omitempty"`
	Append string       `json:"Append,omitempty"`
	Blocks []trialBlock `json:"Blocks,omitempty"`
}

type trialPage struct {
	trialViewWire
	CanEdit bool `json:",omitempty"`
	Reset   bool `json:",omitempty"`
	Next    string
	More    bool
	Blocks  []trialBlock `json:",omitempty"`
	Delta   string       `json:",omitempty"`
	Tail    *tailPatch   `json:",omitempty"`
	Export  *exportView  `json:",omitempty"`
}

type tailSync struct {
	k    int
	n    int
	snap []trialBlock
}

type trialPanel struct {
	blocks []trialBlock
	// The answer as it comes. For a turn that is recorded it is the turn's own
	// builder, so that a long answer is held once.
	preview      *strings.Builder
	stream       *mdStream
	tail         tailSync
	tailSeq      int
	nextID, conv int
}

func (p *trialPanel) clear() { *p = trialPanel{} }

func (p *trialPanel) syncStream() {
	if p.preview == nil || p.preview.Len() == 0 {
		p.stream = nil
		p.tail = tailSync{}
		p.tailSeq = 0
		return
	}
	if p.stream == nil {
		p.stream = &mdStream{id: p.nextID + 1, conv: p.conv + 1, source: p.preview}
		p.tail = tailSync{}
		p.tailSeq = 0
	}
	p.stream.refresh()
}

func (p *trialPanel) newConversation() {
	p.conv++
	p.appendMessage("notice", "text", "— Phiên mới · chưa gửi lại nội dung cũ —", "")
}

func (p *trialPanel) appendPreview(delta string) bool {
	if !utf8.ValidString(delta) || len(delta) > worker.AnswerLimit-len(p.previewText()) {
		return false
	}
	if p.preview == nil {
		p.preview = new(strings.Builder)
	}
	p.preview.WriteString(delta)
	return true
}

func (p *trialPanel) previewText() string {
	if p.preview == nil {
		return ""
	}
	return p.preview.String()
}

func (p *trialPanel) takePreview() string {
	s := p.previewText()
	p.preview = nil
	p.stream = nil
	p.tail = tailSync{}
	p.tailSeq = 0
	return s
}

func (p *trialPanel) appendMessage(role, kind, text, lang string) {
	if text == "" {
		return
	}
	p.nextID++
	for _, chunk := range splitUTF8(text, trialRowLimit) {
		p.blocks = append(p.blocks, trialBlock{
			ID: p.nextID, Conversation: p.conv + 1, Role: role, Kind: kind, Text: chunk, Language: lang,
		})
	}
}

// appendNotice appends a visible error notice row. Caller must hold t.mu.
func (t *Broker) appendNotice(text string) { t.panel.appendMessage("notice", "error", text, "") }

func (t *Broker) copyViewWireLocked(includeCatalog bool) trialViewWire {
	v := t.copyView()
	wire := trialViewWire{
		State:         v.State,
		Model:         v.Model,
		Used:          v.Used,
		Items:         v.Items,
		ShareAccepted: v.ShareAccepted,
		ModelNotice:   v.ModelNotice,
		Audio:         v.Audio,
		CanRecord:     v.CanRecord,
		Recording:     v.Recording,
		Playing:       v.Playing,
		VoiceNotice:   v.VoiceNotice,
		ChatView:      v.ChatView,
	}
	if includeCatalog && t.hasCatalog {
		ms := make([]acp.Choice, len(t.view.Models))
		copy(ms, t.view.Models)
		es := make([]acp.Choice, len(t.view.Efforts))
		copy(es, t.view.Efforts)
		wire.Models = &ms
		wire.Efforts = &es
	}
	return wire
}

func marshalViewWire(res trialViewWire) ([]byte, error) {
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(res); err != nil {
		return nil, err
	}
	return bytes.TrimSuffix(buf.Bytes(), []byte("\n")), nil
}

func marshalPage(res trialPage) ([]byte, error) {
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(res); err != nil {
		return nil, err
	}
	return bytes.TrimSuffix(buf.Bytes(), []byte("\n")), nil
}

func sameBlockMeta(a, b trialBlock) bool {
	return a.ID == b.ID && a.Conversation == b.Conversation && a.Role == b.Role &&
		a.Kind == b.Kind && a.Language == b.Language && a.Model == b.Model && a.Message == b.Message &&
		a.Ended == b.Ended && a.Millis == b.Millis && a.Status == b.Status && a.Rating == b.Rating
}

func diffTail(prev, cur []trialBlock) *tailPatch {
	common := 0
	for common < len(prev) && common < len(cur) && prev[common] == cur[common] {
		common++
	}
	if common == len(prev) && common == len(cur) {
		return nil
	}
	if common == len(prev)-1 && len(prev) > 0 && len(cur) >= len(prev) {
		a, b := prev[common], cur[common]
		if sameBlockMeta(a, b) && strings.HasPrefix(b.Text, a.Text) {
			extra := b.Text[len(a.Text):]
			var add []trialBlock
			if len(cur) > len(prev) {
				add = append([]trialBlock(nil), cur[len(prev):]...)
			}
			return &tailPatch{Keep: len(prev), Append: extra, Blocks: add}
		}
	}
	var add []trialBlock
	if common < len(cur) {
		add = append([]trialBlock(nil), cur[common:]...)
	}
	return &tailPatch{Keep: common, Blocks: add}
}

// Borrow the current bytes even for unchanged rows. Old strings can pin
// entire previous allocations of the answer builder.
func tailSnapshot(prev, cur []trialBlock, patch *tailPatch) []trialBlock {
	out := append([]trialBlock(nil), cur[:patch.Keep+len(patch.Blocks)]...)
	if patch.Append != "" {
		i := patch.Keep - 1
		out[i].Text = out[i].Text[:len(prev[i].Text)+len(patch.Append)]
	}
	return out
}

// Existing tabs get the original wire format until an edit is sent.
func (t *Broker) pollPage(n, k int, edits bool) ([]byte, bool) {
	p := &t.panel
	p.syncStream()
	base := len(p.blocks)
	var pub, curTail []trialBlock
	if p.stream != nil {
		pub = p.stream.Published()
		curTail = p.stream.Tail()
	}
	total := base + len(pub)
	if n < 0 || k < 0 {
		return nil, false
	}
	reset := n > total || n == total && k > 0 && (p.stream == nil || k > p.tailSeq)
	if reset {
		n, k = 0, 0
	}
	if n < total {
		k = 0
	}
	blockAt := func(i int) trialBlock {
		if i < base {
			return p.blocks[i]
		}
		return pub[i-base]
	}
	sliceBlocks := func(from, to int) []trialBlock {
		if to <= base {
			return p.blocks[from:to]
		}
		if from >= base {
			return pub[from-base : to-base]
		}
		out := make([]trialBlock, 0, to-from)
		out = append(out, p.blocks[from:base]...)
		out = append(out, pub[:to-base]...)
		return out
	}
	nextN := n
	for limit, textBytes := min(total, n+trialPageRows), 0; nextN < limit; nextN++ {
		if nextN > n && textBytes+len(blockAt(nextN).Text) > trialPageBytes {
			break
		}
		textBytes += len(blockAt(nextN).Text)
	}
	includeCatalog := t.hasCatalog && ((n == 0 && k == 0) || t.catalogDirty)
	res := trialPage{CanEdit: edits && t.editableLocked(), Reset: reset, trialViewWire: t.copyViewWireLocked(includeCatalog), Export: t.exportViewLocked()}
	if !edits && res.ChatView != nil {
		res.ChatView.CanQueue = false
	}
	if t.queueHereLocked() && (t.queue.dirty || len(t.queue.messages) > 0 && (reset || n == 0 && k == 0 && (total > 0 || !t.queue.sentEmpty))) {
		rows := t.queueRowsLocked(true)
		res.Queue = &rows
	}
	if nextN > n {
		res.Blocks = sliceBlocks(n, nextN)
		if !edits {
			// Hide pencils only while encoding a legacy page under mu.
			var hidden [trialPageRows]*trialBlock
			count := 0
			for i := range res.Blocks {
				if b := &res.Blocks[i]; b.Editable {
					hidden[count] = b
					count++
					b.Editable = false
				}
			}
			defer func() {
				for _, b := range hidden[:count] {
					b.Editable = true
				}
			}()
		}
	}
	nextK := 0
	moreTail := false
	var prevTail []trialBlock
	if nextN == total && p.stream != nil {
		if k > 0 && k == p.tail.k && p.tail.n == nextN {
			prevTail = p.tail.snap
		}
		if patch := diffTail(prevTail, curTail); patch != nil {
			res.Tail = patch
			nextK = p.tailSeq + 1
		} else {
			nextK = k
		}
	}
	res.Next, res.More = formatCursor(nextN, nextK), nextN < total || moreTail
	data, err := marshalPage(res)
	if err == nil && len(data) > replyLimit && res.ChatView != nil && res.Queue != nil {
		rows := t.queueRowsLocked(false)
		res.Queue = &rows
		data, err = marshalPage(res)
	}
	if err == nil && len(data) > replyLimit && len(res.Blocks) > 0 && res.Tail != nil {
		res.Tail, nextK, moreTail = nil, 0, true
		res.Next, res.More = formatCursor(nextN, 0), true
		data, err = marshalPage(res)
	}
	for err == nil && len(data) > replyLimit && len(res.Blocks) > 1 {
		keep := len(res.Blocks) / 2
		res.Blocks, nextN, nextK, res.Tail = res.Blocks[:keep], n+keep, 0, nil
		res.Next, res.More = formatCursor(nextN, 0), true
		data, err = marshalPage(res)
	}
	if err == nil && len(data) > replyLimit && includeCatalog && (len(res.Blocks) == 1 || (len(res.Blocks) == 0 && res.Tail != nil)) {
		res.Models, res.Efforts = nil, nil
		includeCatalog = false
		// A new tab has no other way to get the list.
		t.catalogDirty, res.More = true, true
		data, err = marshalPage(res)
	}
	for err == nil && len(data) > replyLimit && len(res.Blocks) == 0 && res.Tail != nil {
		switch {
		case len(res.Tail.Blocks) > 1:
			res.Tail.Blocks = res.Tail.Blocks[:len(res.Tail.Blocks)/2]
		case len(res.Tail.Blocks) == 1 && res.Tail.Append != "":
			res.Tail.Blocks = nil
		case len(res.Tail.Blocks) == 0 && len(res.Tail.Append) > 1:
			keep := cutUTF8(res.Tail.Append, len(res.Tail.Append)/2)
			if keep <= 0 {
				goto fitted
			}
			res.Tail.Append = res.Tail.Append[:keep]
		default:
			goto fitted
		}
		moreTail = true
		res.More = true
		data, err = marshalPage(res)
	}
fitted:
	// The longest folder may not fit beside text: a later page has it. A page
	// without text moves no cursor, so it has to fit as it is.
	if err == nil && len(data) > replyLimit && res.Export != nil && (len(res.Blocks) > 0 || res.Tail != nil) {
		res.Export, res.More = nil, true
		data, err = marshalPage(res)
	}
	if err == nil && len(data) <= replyLimit {
		if res.ChatView != nil && res.Queue != nil {
			t.queue.dirty = false
			t.queue.sentEmpty = nextN == 0 && nextK == 0
		} else if nextN > 0 || nextK > 0 {
			t.queue.sentEmpty = false
		}
		if includeCatalog {
			t.catalogDirty = false
		}
		if res.Tail != nil {
			p.tailSeq = nextK
			p.tail = tailSync{k: nextK, n: nextN, snap: tailSnapshot(prevTail, curTail, res.Tail)}
		}
	}
	return data, err == nil && len(data) <= replyLimit
}

// parsePoll reads "<view>:<n>:<k>". The old "<n>:<k>" means the current view,
// given as -1.
func parsePoll(raw string) (view, n, k int, ok bool) {
	view = -1
	if strings.Count(raw, ":") == 2 {
		first, rest, _ := strings.Cut(raw, ":")
		number, err := strconv.ParseUint(first, 10, strconv.IntSize-1)
		if err != nil {
			return 0, 0, 0, false
		}
		view, raw = int(number), rest
	}
	n, k, ok = parseCursor(raw)
	return view, n, k, ok
}

func formatCursor(n, k int) string { return strconv.Itoa(n) + ":" + strconv.Itoa(k) }

func parseCursor(raw string) (int, int, bool) {
	left, right, ok := strings.Cut(raw, ":")
	n, err1 := strconv.ParseUint(left, 10, strconv.IntSize-1)
	k, err2 := strconv.ParseUint(right, 10, strconv.IntSize-1)
	if !ok || err1 != nil || err2 != nil {
		return 0, 0, false
	}
	return int(n), int(k), true
}

func splitUTF8(s string, maxBytes int) []string {
	var out []string
	for maxBytes > 0 && s != "" {
		cut := cutUTF8(s, maxBytes)
		out, s = append(out, s[:cut]), s[cut:]
	}
	return out
}

func cutUTF8(s string, maxBytes int) int {
	if len(s) <= maxBytes {
		return len(s)
	}
	for cut := maxBytes; cut > 0 && maxBytes-cut < utf8.UTFMax; cut-- {
		if utf8.RuneStart(s[cut]) {
			return cut
		}
	}
	if maxBytes < utf8.UTFMax {
		_, maxBytes = utf8.DecodeRuneInString(s)
	}
	return maxBytes
}
