package broker

// The broker views one conversation and answers one, which need not be the
// same. Locks: voiceMu, then histMu, then mu. The store is called under histMu
// or without a lock, never under mu.

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"path/filepath"
	"slices"
	"strings"
	"sync/atomic"
	"time"
	"unicode"
	"unicode/utf16"
	"unicode/utf8"

	"github.com/godbus/dbus/v5"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/history"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/pref"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/worker"
)

// replyLimit caps a reply over D-Bus. It is not the cap of an answer.
const replyLimit = 32 << 10

const unsentNotice = "[Không gửi được yêu cầu.]"

// What the page says when something broke. The reason code goes to the log only.
const (
	sessionFailedNotice      = "Phiên Gemini đã dừng. Đóng và mở lại bản dùng thử để hỏi tiếp."
	sessionInterruptedNotice = "Phiên bị ngắt. Bắt đầu cuộc mới để hỏi tiếp."
	answerInterruptedNotice  = "Câu trả lời bị ngắt. Lượt này vẫn được tính và không tự gửi lại."
	modelNotChangedNotice    = "Không đổi được mô hình. Bắt đầu cuộc mới để tiếp tục."
	signOutUnfinishedNotice  = "Chưa khóa được lịch sử nên chưa đăng xuất xong. Hãy bấm Đăng xuất lại."
)

const (
	turnOpening = "opening"
	turnSent    = "sent"
	turnRefused = "refused"

	reasonHistory   = "history"
	reasonFull      = "full"
	reasonOpen      = "open"
	reasonWorker    = "worker"
	reasonCancelled = "cancelled"
	reasonStart     = "start" // no CLI could be started for it
	reasonAudio     = "audio" // the CLI takes no clips

	maxToken = 64
)

type turnStatus struct {
	Token  string `json:",omitempty"`
	State  string `json:",omitempty"`
	Reason string `json:",omitempty"`
}

type editView struct {
	Message   int
	Text      string `json:",omitempty"`
	Files     bool
	wasEdited bool // reopening during a write must preserve earlier marks
}

// ChatView is what every reply says about the conversations.
// Empty fields are left out: the answer is polled many times a second.
type ChatView struct {
	CanQueue     bool          `json:",omitempty"`
	Queue        *[]queueRow   `json:",omitempty"`
	QueueHeld    bool          `json:",omitempty"`
	Dropped      *queueRow     `json:",omitempty"`
	Editing      *editView     `json:",omitempty"`
	View         int           `json:",omitempty"`
	Chat         string        `json:",omitempty"`
	Title        string        `json:",omitempty"`
	Live         string        `json:",omitempty"`
	Access       string        `json:",omitempty"`
	Rev          int           `json:",omitempty"`
	Turn         turnStatus    `json:",omitzero"`
	Run          string        `json:",omitempty"` // names this broker run to a deletion
	Lazy         bool          `json:",omitempty"` // the CLI is started when it is needed
	Unlimited    bool          `json:",omitempty"` // messages are not counted
	Starting     bool          `json:",omitempty"` // a CLI is on its way
	Lock         string        `json:",omitempty"` // why sending is locked until "retry"
	Desktop      bool          `json:",omitempty"` // this is the helper of the owner's desktop
	Trouble      string        `json:",omitempty"` // what keeps it from working, a word the tab knows
	Version      string        `json:",omitempty"` // of an agy that failed its check
	CLIInstalled string        `json:",omitempty"` // verified installed agy X.Y.Z
	CLILatest    string        `json:",omitempty"` // latest published agy X.Y.Z
	Says         string        `json:",omitempty"` // the helper's sentence about the trouble
	Hint         string        `json:",omitempty"` // how to finish signing in
	Unclean      bool          `json:",omitempty"` // the CLI still has something of a deleted conversation
	Cleaning     bool          `json:",omitempty"` // it is being removed now
	Source       string        `json:",omitempty"` // "isolated"; absent from older or non-desktop helpers means isolated
	Locks        *FeatureLocks `json:",omitempty"` // conservative desktop per-feature lock reason codes
}

// pendingTurn is an accepted text that the worker has not been given yet.
type pendingTurn struct {
	queued                   bool
	edit                     *editView
	chat                     string // "" is a new conversation
	view                     int    // tells one new conversation from the next
	token, text, quickAction string
	replyStyle               pref.ReplyStyle
	ids                      []string        // the staged items, which stay until it is sent
	session                  history.Session // as stored with chat
	cancelled                bool
	gen                      uint64
	run                      int  // the run that was given it, 0 while it waits for one
	moved                    bool // its run's CLI ended first: it has had its one move
	orphan                   bool // that was while it was recorded: runTurn parks it
}

// openStep is an "open" the worker has not answered yet. With neither a turn
// nor a model change it only asks which session the worker has.
type openStep struct {
	chat      string
	value     string // the session asked for, "" for a new or unused one
	state     string // to go back to
	choose    string
	turn      *pendingTurn
	model     *worker.Message
	cancelled bool
	run       int // the run that was asked, 0 while it waits for one
	// A live turn whose message no CLI got: it is written again once the
	// session is open.
	live  *liveTurn
	moved bool // the run that was asked died: a model change has had its move
}

// liveTurn collects the answer, whatever is viewed meanwhile.
type liveTurn struct {
	chat       string
	msg        int    // the question; the answer is stored as the next number
	model      string // confirmed model ID when the turn was recorded
	text       strings.Builder
	started    time.Time
	run        int    // the run it is written to, 0 while no CLI has any part of it
	writing    bool   // the worker may not have the message yet
	delivered  bool   // current run received the prompt or replied
	cancelled  bool   // "cancel" came during the write
	stopped    bool   // the owner asked for it to stop
	notice     string // to show after the answer
	gone       bool   // the run that had it is over
	asked      *askedTurn
	unsentEdit bool // sign-out can drop asked before the answer is stored
	moved      bool // it has had its one move to another run
	// To write it to another run: the message, until the answer begins, and the
	// session it was for, which is fresh if it has had no turn.
	send    worker.Message
	session history.Session
	fresh   bool
}

// askedTurn is what the view learns of a turn once the worker has its message.
// Until then the view shows what it did before, so that the panel keeps the text.
type askedTurn struct {
	p               *pendingTurn
	title, question string
	attachmentChars int
	session         history.Session
	recorded        bool
}

// keptAnswer is shown again as it was: the store does not have it.
type keptAnswer struct {
	message               history.Message
	notice, kind, unsaved string
	no                    int // the order they were kept in
}

// histStore is the subset of *history.Store used by the broker.
type histStore interface {
	Read(chat string) (history.Meta, []history.Message, error)
	Meta(chat string) (history.Meta, error)
	Session(chat string) (history.Session, error)
	List(q history.Query) (history.Page, error)
	BeginEdit(chat, model, effort, text string, items []history.Item, edits int) (string, int, error)
	BeginTurn(chat, model, effort, text string, items []history.Item) (string, int, error)
	EndTurn(chat string, answer history.Message) (int, error)
	SetSession(chat string, v history.Session) error
	Rename(chat, title string) error
	Purge(chats []string, all bool) error
	SetPinned(chat string, on bool) error
	Rate(chat string, msg int, value string) error
	SetArchived(chats []string, on bool) error
	Delete(chats []string) error
	DeleteAll() error
	TakeDeleted() []string
	ExportMarkdown(ctx context.Context, chat, path string) (damaged int, err error)
	ExportZip(ctx context.Context, chats []string, path string, progress func(done, total int)) (history.ZipReport, error)
	Sessions(chats []string, all bool) ([]history.Named, bool)
	LockProfile() error
	Close() error
}

// openHistory makes the broker record conversations below dir. It comes before
// the first request. If it fails nothing can be sent.
func (t *Broker) openHistory(dir string, now func() time.Time) {
	store, err := history.Open(dir, now)
	// One worker has a home of its own; runs that follow each other share one.
	worker := rand.Text()
	if t.sup != nil && !t.resumeOff() { // a disconnected CLI has no ID
		var kept bool
		if worker, kept = cliID(t.prefDir); !kept {
			t.log("cli-id=unavailable")
		}
	}
	t.mu.Lock()
	defer t.mu.Unlock()
	t.records, t.histDir, t.now, t.worker = true, dir, now, worker
	t.viewNo = 1 // never 0, which a reply leaves out
	var run [16]byte
	_, _ = rand.Read(run[:]) // does not fail
	t.run = hex.EncodeToString(run[:])
	t.hist = store
	if err != nil {
		t.hist = nil
		t.log("history=unavailable")
	}
}

func (t *Broker) clock() time.Time {
	if t.now == nil {
		return time.Now()
	}
	return t.now()
}

func (t *Broker) step(name string) {
	if t.turnStep != nil {
		t.turnStep(name)
	}
}

func (t *Broker) accessLocked() string {
	switch {
	case t.chat == "":
	case t.damaged:
		return "damaged"
	// The CLI session lived in the home of a worker that is gone, or it was never
	// noted. A new session would know nothing of what is on the page.
	// A broker with many runs opens the conversation again after it is gone, and
	// one without a session has had no turn there.
	case t.sup == nil && (t.workerGone || t.session.ACP == ""), t.session.Worker != t.worker:
		return "ended"
	case t.resumeFailed:
		return "failed"
	}
	return "open"
}

// chatViewLocked is nil for a broker without history, which answers as before.
func (t *Broker) chatViewLocked() *ChatView {
	if !t.records {
		return nil
	}
	v := &ChatView{CanQueue: true, QueueHeld: t.queue.held && len(t.queue.messages) > 0 && t.queueHereLocked(), Editing: t.editing, View: t.viewNo, Chat: t.chat, Title: t.title, Rev: t.rev, Turn: t.turn, Access: t.accessLocked(), Run: t.run,
		Lazy: t.sup != nil, Unlimited: t.limit == 0, Starting: t.sup != nil && t.sup.state == runStarting}
	if t.sup != nil && t.sup.stopped {
		v.Lock = t.sup.lock
	}
	if t.view.State == "login" || t.view.State == "connecting" {
		v.Hint = t.loginHint
	}
	if t.desk != nil {
		now := t.troubleViewLocked()
		v.Desktop, v.Trouble, v.Says, v.Version = true, now.word, now.says, now.version
		v.CLIInstalled, v.CLILatest = t.desk.update.installed, t.desk.update.latest
		v.Unclean, v.Cleaning = t.uncleanLocked(), t.desk.clean.busy
		v.Source, v.Locks = t.backendViewLocked()
	}
	if t.live != nil && t.live.asked != nil {
		v.Live = t.live.asked.p.chat
	} else if t.live != nil {
		v.Live = t.live.chat
	} else if t.pending != nil {
		v.Live = t.pending.chat
	}
	return v
}

func (t *Broker) replyLocked() string {
	return string(marshalView(t.copyView()))
}

// ---- The viewed conversation ----

type carryReply struct {
	trialView
	Carried bool `json:",omitempty"` // the draft may move to the new conversation
}

func (t *Broker) chatsAllowedLocked() bool {
	return t.hist != nil && !t.signedOut && !t.offLocked() && t.view.State != "login" && t.view.State != "closed"
}

// forgetViewLocked leaves an empty new conversation on the page.
func (t *Broker) forgetViewLocked() {
	t.clearChatLocked()
	t.viewNo++
	t.panel.clear()
}

func (t *Broker) clearChatLocked() {
	t.chat, t.title, t.session = "", "", history.Session{}
	t.archived, t.damaged, t.resumeFailed, t.startAfresh = false, false, false, false
}

// Reset switches drafts but keeps the transcript above the separator.
func (t *Broker) switchDraftLocked(chat string) {
	if chat != t.chat {
		t.endEditLocked()
	}
	if len(t.staged) != 0 {
		if t.drafts == nil {
			t.drafts = map[string][]internalStaged{}
		}
		t.drafts[t.chat] = append(t.drafts[t.chat], t.staged...)
	}
	t.staged = t.drafts[chat]
	delete(t.drafts, chat)
	if len(t.drafts) == 0 {
		t.drafts = nil
	}
	t.rebuildItemsLocked()
	t.view.VoiceNotice, t.view.Playing, t.unseenClip = "", "", ""
	t.warnAudioLocked()
}

func (t *Broker) switchLocked(chat string) {
	t.switchDraftLocked(chat)
	t.forgetViewLocked()
	t.chat = chat
	if t.queueHereLocked() && len(t.queue.messages) > 0 {
		t.queue.dirty, t.queue.sentEmpty = true, false
	}
	// The separator of "reset" belongs to what was on the page then.
	t.noSeparator = true
}

// leaveView ends what belongs to the conversation on the page. The caller holds
// voiceMu and not mu.
func (t *Broker) leaveView() {
	// A clip belongs to the conversation it was begun in.
	if done := t.requestRecordingEnd(false); done != nil {
		<-done
	}
	if t.recorder != nil {
		t.recorder.StopPlay()
	}
}

func (t *Broker) dispatchChat(request string) (bool, string, *dbus.Error) {
	id, open := strings.CutPrefix(request, "chat-open:")
	switch {
	case request == "edit-end":
		t.mu.Lock()
		defer t.mu.Unlock()
		t.endEditLocked()
		return true, t.replyLocked(), nil
	case strings.HasPrefix(request, "edit:"):
		reply, derr := t.beginEdit(strings.TrimPrefix(request, "edit:"))
		if derr != nil {
			t.mu.Lock()
			t.rev++
			t.mu.Unlock()
		}
		return true, reply, derr
	case open:
		reply, derr := t.openChat(id)
		return true, reply, derr
	case request == "chat-new", request == "chat-carry":
		reply, derr := t.newChat(request == "chat-carry")
		return true, reply, derr
	case strings.HasPrefix(request, "history:"):
		reply, derr := t.listHistory(strings.TrimPrefix(request, "history:"))
		return true, reply, derr
	case strings.HasPrefix(request, "chat-rename:"):
		reply, derr := t.renameChat(strings.TrimPrefix(request, "chat-rename:"))
		return true, reply, derr
	case strings.HasPrefix(request, "chat-pin:"):
		reply, derr := t.pinChat(strings.TrimPrefix(request, "chat-pin:"))
		return true, reply, derr
	case strings.HasPrefix(request, "chat-archive:"):
		reply, derr := t.archiveChats(strings.TrimPrefix(request, "chat-archive:"))
		return true, reply, derr
	case strings.HasPrefix(request, "chat-delete:"):
		reply, derr := t.deleteChats(strings.TrimPrefix(request, "chat-delete:"), false)
		return true, reply, derr
	case request == "chat-delete-all", strings.HasPrefix(request, "chat-delete-all:"):
		reply, derr := t.deleteChats(strings.TrimPrefix(strings.TrimPrefix(request, "chat-delete-all"), ":"), true)
		return true, reply, derr
	case strings.HasPrefix(request, "answer:"):
		reply, derr := t.answerText(strings.TrimPrefix(request, "answer:"))
		return true, reply, derr
	case strings.HasPrefix(request, "rate:"):
		reply, derr := t.rateAnswer(strings.TrimPrefix(request, "rate:"))
		return true, reply, derr
	case strings.HasPrefix(request, "export:"):
		reply, derr := t.startExport(strings.TrimPrefix(request, "export:"))
		return true, reply, derr
	case request == "export-cancel", request == "export-close":
		reply, derr := t.stopExport(request == "export-close")
		return true, reply, derr
	}
	return false, "", nil
}

func (t *Broker) editableLocked() bool {
	return t.chatsAllowedLocked() && t.chat != "" && !t.archived && t.accessLocked() == "open" &&
		!t.workerGone && !t.full(t.view.Used) && !t.startAfresh && (t.sup == nil || !t.sup.stopped)
}

func (t *Broker) beginEdit(raw string) (string, *dbus.Error) {
	var req struct {
		Chat    string
		Message int
	}
	invalid := busError("InvalidEdit")
	if !decodeStrictObject(raw, maxAnswerReqBytes, &req) || !validChatID(req.Chat) || req.Message <= 0 {
		return "", invalid
	}
	t.histMu.Lock()
	defer t.histMu.Unlock()
	t.mu.Lock()
	store, view := t.hist, t.viewNo
	allowed := req.Chat == t.chat && t.editableLocked()
	t.mu.Unlock()
	if !allowed {
		return "", invalid
	}
	meta, messages, err := store.Read(req.Chat)
	if err != nil || meta.Archived || meta.Damaged {
		return "", invalid
	}
	i := slices.IndexFunc(messages, func(m history.Message) bool { return m.ID == req.Message })
	if i < 0 || messages[i].Role != "user" || strings.TrimSpace(messages[i].Text) == "" {
		return "", invalid
	}
	m := messages[i]
	t.mu.Lock()
	defer t.mu.Unlock()
	if view != t.viewNo || req.Chat != t.chat || !t.editableLocked() ||
		t.pending != nil || t.live != nil && t.live.asked != nil {
		return "", invalid
	}
	if t.editing == nil {
		t.aside, t.staged = t.staged, nil
		t.asideThrough = t.readSeq
		if t.view.VoiceNotice == "audio" && t.view.Recording == nil && slices.ContainsFunc(t.aside, isClip) {
			t.view.VoiceNotice = ""
		}
		t.rebuildItemsLocked()
	}
	t.editing = &editView{Message: m.ID, Files: len(m.Items) > 0, wasEdited: m.Edited}
	v := t.copyView()
	// Only the pencil may replace the composer's text.
	edit := *t.editing
	edit.Text = m.Text
	v.Editing = &edit
	data, _ := json.Marshal(v)
	return string(data), nil
}

func (t *Broker) endEditLocked() {
	if len(t.aside) > 0 {
		t.restoreLocked(t.chat, t.aside)
		t.warnAudioLocked()
	}
	t.aside, t.editing = nil, nil
}

// newChat is local, but like "＋ Cuộc mới" of today it brings a lost session back.
func (t *Broker) newChat(carry bool) (string, *dbus.Error) {
	t.voiceMu.Lock()
	defer t.voiceMu.Unlock()
	t.mu.Lock()
	allowed := t.chatsAllowedLocked()
	t.mu.Unlock()
	if !allowed {
		return "", busError("InvalidAction")
	}
	t.leaveView()
	t.mu.Lock()
	if !t.chatsAllowedLocked() {
		t.mu.Unlock()
		return "", busError("InvalidAction")
	}
	carry = carry && t.editing == nil
	from, items, carried := t.chat, t.staged, false
	t.switchLocked("")
	if carry && from != "" && len(t.staged) == 0 {
		t.staged, carried = items, true
		delete(t.drafts, from)
		t.rebuildItemsLocked()
	}
	reconnect := t.view.State == "interrupted" && !t.full(t.view.Used)
	if reconnect {
		t.reconnectLocked()
	}
	data, _ := json.Marshal(carryReply{trialView: t.copyView(), Carried: carried})
	t.mu.Unlock()
	if reconnect {
		go t.post(0, worker.Message{Kind: "reset"}) // one worker only: run 0
	}
	return string(data), nil
}

// openChat shows a stored conversation. Nothing goes to the worker.
func (t *Broker) openChat(id string) (string, *dbus.Error) {
	refused := busError("InvalidAction")
	t.voiceMu.Lock()
	defer t.voiceMu.Unlock()
	t.histMu.Lock()
	defer t.histMu.Unlock()
	t.mu.Lock()
	allowed, running, unasked := t.chatsAllowedLocked(), 0, 0
	hideMark := 0
	if t.live != nil && t.live.chat == id {
		running = t.live.msg + 1
		if t.live.asked != nil {
			unasked = t.live.msg
			if p := t.live.asked.p; p.edit != nil && !p.edit.wasEdited {
				hideMark = p.edit.Message
			}
		}
	}
	kept := t.kept[id]
	t.mu.Unlock()
	if !allowed {
		return "", refused
	}
	meta, messages, err := t.hist.Read(id)
	if err != nil {
		return "", refused
	}
	session, err := t.hist.Session(id)
	if err != nil {
		return "", refused
	}
	if unasked != 0 { // the question is not shown until the worker has it
		messages = slices.DeleteFunc(messages, func(m history.Message) bool { return m.ID >= unasked })
	}
	panel := storedPanel(messages, running, kept)
	if hideMark != 0 {
		if b := panel.question(hideMark); b != nil {
			b.Edited = false
		}
	}
	t.leaveView()
	t.mu.Lock()
	defer t.mu.Unlock()
	if !t.chatsAllowedLocked() {
		return "", refused
	}
	t.switchLocked(id)
	t.title, t.session, t.damaged, t.archived = meta.Title, session, meta.Damaged, meta.Archived
	t.panel = panel
	if t.live != nil && t.live.chat == id {
		t.panel.preview = &t.live.text
	}
	data, _ := json.Marshal(carryReply{trialView: t.copyView()})
	return string(data), nil
}

// ---- The page of a stored conversation ----

func questionText(text string, names []string) string {
	for _, name := range names {
		if text != "" {
			text += "\n"
		}
		text += "📎 " + name
	}
	return text
}

func questionWithAttachmentChars(text string, names []string) (string, int) {
	full := questionText(text, names)
	if len(names) == 0 {
		return full, 0
	}
	return full, len(utf16.Encode([]rune(full[len(text):])))
}

// storedPanel leaves out the answer numbered running, which the live text covers.
// An answer in kept stands for what the store has at its number.
func storedPanel(messages []history.Message, running int, kept []keptAnswer) trialPanel {
	var p trialPanel
	for idx, m := range messages {
		switch {
		case m.Role == "user":
			names := make([]string, len(m.Items))
			for i, item := range m.Items {
				names[i] = item.Name
			}
			unsent := false
			if k := slices.IndexFunc(kept, func(k keptAnswer) bool { return k.message.ID == m.ID+1 }); k >= 0 {
				unsent = kept[k].message.Unsent
			} else if idx+1 < len(messages) && messages[idx+1].Role == "assistant" && messages[idx+1].ID == m.ID+1 {
				unsent = messages[idx+1].Unsent
			}
			question, attachmentChars := questionWithAttachmentChars(m.Text, names)
			from := len(p.blocks)
			p.appendMessage("user", "text", question, "")
			p.number(from, m.ID)
			if len(p.blocks) > from {
				last := &p.blocks[len(p.blocks)-1]
				last.Edited = m.Edited
				last.Editable = strings.TrimSpace(m.Text) != ""
				last.AttachmentChars = attachmentChars
				last.Unsent = unsent
			}
		case running == 0 || m.ID != running:
			if i := slices.IndexFunc(kept, func(k keptAnswer) bool { return k.message.ID == m.ID }); i >= 0 {
				k := kept[i]
				k.message.ID = 0 // shown as before: the answer has no number
				p.appendAnswer(k.message, k.notice, k.kind, k.unsaved)
				break
			}
			p.appendAnswer(m, "", "text", "")
		}
	}
	return p
}

func (p *trialPanel) number(from, message int) {
	for i := from; i < len(p.blocks); i++ {
		p.blocks[i].Message = message
	}
}

func (p *trialPanel) question(message int) *trialBlock {
	for i := len(p.blocks) - 1; i >= 0; i-- {
		if p.blocks[i].Message == message && p.blocks[i].Role == "user" {
			return &p.blocks[i]
		}
	}
	return nil
}

func (p *trialPanel) setRating(message int, rating string) {
	for i := len(p.blocks) - 1; i >= 0; i-- {
		if p.blocks[i].Message == message && p.blocks[i].Role != "user" {
			p.blocks[i].Rating = rating
			return
		}
	}
}

// noText stands for a stored answer that has no text.
func noText(status, model string) string {
	actor := "Gemini"
	if isClaudeModel(model) {
		actor = "Claude"
	}
	switch status {
	case "interrupted":
		return "Lượt bị ngắt."
	case "stopped":
		return "Đã dừng."
	case "refused":
		return actor + " từ chối trả lời."
	}
	return actor + " không trả về văn bản."
}

// appendAnswer adds a finished answer. The notice stands for an answer without
// text and otherwise follows it. An answer with ID 0 is not stored.
func (p *trialPanel) appendAnswer(m history.Message, notice, kind, unsaved string) {
	from := len(p.blocks)
	model := safeAnswerModel(m.Model)
	// Blank text would get the words for no text whatever the status.
	blank := strings.TrimSpace(m.Text) == ""
	if !blank {
		p.appendAssistantMarkdown(m.Text)
		if model != "" && len(p.blocks) > from && p.blocks[from].Role == "assistant" {
			p.blocks[from].Model = model
		}
	}
	text := len(p.blocks) > from
	if !text {
		switch {
		case notice != "":
		case m.ID != 0:
			notice = noText(m.Status, model)
		case m.Text != "" && blank:
			notice = "[" + noText("empty", model) + "]"
		}
		p.appendMessage("notice", kind, notice, "")
	}
	if m.ID != 0 && len(p.blocks) > from {
		p.number(from, m.ID)
		last := &p.blocks[len(p.blocks)-1]
		last.Ended, last.Millis, last.Status, last.Rating = m.At.UnixMilli(), m.Millis, m.Status, m.Rating
	} else if len(p.blocks) > from && (m.Status == "stopped" || m.Status == "refused") {
		p.blocks[len(p.blocks)-1].Status = m.Status
	}
	if m.ID == 0 && m.Status == "limit" {
		notice = cutNotice
	}
	if text && notice != "" && m.Status != "stopped" && m.Status != "refused" {
		p.appendMessage("notice", kind, notice, "")
	}
	p.appendMessage("notice", "error", unsaved, "")
}

// ---- A turn ----

// canSendLocked: one answer at a time, and only into a session that can go on.
func (t *Broker) canSendLocked() bool {
	return !t.workerGone && (t.view.State == "ready" || t.view.State == "idle") && !t.full(t.view.Used) && t.view.Recording == nil &&
		t.pending == nil && t.live == nil && t.accessLocked() == "open" && !t.isMutatingLocked(t.chat) && (t.editing == nil || !t.archived)
}

func (t *Broker) isMutatingLocked(chat string) bool {
	return t.mutatingAll > 0 || (chat != "" && t.mutating[chat] > 0)
}

func (t *Broker) markMutatingLocked(ids []string, all bool) {
	if all {
		t.mutatingAll++
		return
	}
	if t.mutating == nil {
		t.mutating = map[string]int{}
	}
	for _, id := range ids {
		t.mutating[id]++
	}
}

func (t *Broker) unmarkMutating(ids []string, all bool) {
	t.mu.Lock()
	defer t.mu.Unlock()
	if all {
		t.mutatingAll--
		return
	}
	for _, id := range ids {
		if t.mutating[id] <= 1 {
			delete(t.mutating, id)
		} else {
			t.mutating[id]--
		}
	}
	if len(t.mutating) == 0 {
		t.mutating = nil
	}
}

func (t *Broker) needsOpenLocked(session history.Session) bool {
	// Without the ID of the session it has, it cannot be stored with the turn.
	return t.held == "" || (session.ACP != "" && t.held != session.ACP) || (session.ACP == "" && !t.heldFresh)
}

// A model is set on the session of the viewed conversation.
func (t *Broker) modelNeedsOpenLocked() bool {
	if t.hist == nil || t.accessLocked() != "open" {
		return false
	}
	if t.session.ACP != "" {
		return t.held != t.session.ACP
	}
	return t.held != "" && !t.heldFresh
}

// leaveOldChatLocked: "reset" is "new conversation" on the page of today, so its
// next text does not go on in the old one.
func (t *Broker) leaveOldChatLocked() {
	if t.startAfresh && t.view.State == "ready" && t.pending == nil {
		t.clearChatLocked()
	}
}

// startTurnLocked takes checked text and everything staged. It is called with mu
// held and releases it. The page of today has no token: it counts on the reply
// to say whether the turn was taken, so it waits for the disk.
func (t *Broker) startTurnLocked(token, text string) (string, *dbus.Error) {
	return t.beginTurnLocked(token, text, "", pref.ReplyStyle{}, false)
}

func (t *Broker) beginTurnLocked(token, text, quickAction string, replyStyle pref.ReplyStyle, queued bool) (string, *dbus.Error) {
	reply, stopPlay, after := t.launchTurnLocked(token, text, quickAction, replyStyle, queued, false)
	if after != nil {
		after()
	}
	if stopPlay {
		t.stopRemovedPlayer()
	}
	return reply, nil
}

// launchTurnLocked starts a turn under mu and releases mu; hooks and voiceMu
// work return in after/stopPlay so callers holding histMu run them unlocked.
func (t *Broker) launchTurnLocked(token, text, quickAction string, replyStyle pref.ReplyStyle, queued, auto bool) (reply string, stopPlay bool, after func()) {
	if auto {
		t.prevTurn, t.prevTurnChat, t.prevTurnView, t.prevTurnNew = t.turn.Token, t.turnChat, t.turnView, t.turnNew
	} else {
		t.prevTurn, t.prevTurnChat, t.prevTurnView, t.prevTurnNew = "", "", 0, false
	}
	t.turnChat, t.turnView, t.turnNew, t.turnDone = t.chat, t.viewNo, t.chat == "", false
	v := &t.view
	p := &pendingTurn{queued: queued, edit: t.editing, chat: t.chat, view: t.viewNo, token: token, text: text, quickAction: quickAction, replyStyle: replyStyle, session: t.session, gen: t.gen}
	if !queued {
		for _, s := range t.staged {
			p.ids = append(p.ids, s.meta.ID)
		}
	}
	t.pending = p
	t.startAfresh = false
	t.turn = turnStatus{Token: token, State: turnOpening}
	v.VoiceNotice = ""
	stopPlay = v.Playing != ""
	v.Playing = ""
	v.State = "connecting"
	switch {
	case t.records && t.hist == nil:
		t.refuseLocked(p, reasonHistory)
		reply = t.replyLocked()
		t.mu.Unlock()
	case t.records && t.downLocked():
		// The session is opened by the run that becomes ready.
		t.opening = &openStep{chat: p.chat, value: p.session.ACP, state: "ready", turn: p}
		if !t.needLocked() {
			t.opening = nil
			t.refuseLocked(p, reasonStart)
		}
		reply = t.replyLocked()
		t.mu.Unlock()
	case t.records && t.needsOpenLocked(p.session):
		p.run = t.runLocked()
		t.opening = &openStep{chat: p.chat, value: p.session.ACP, state: "ready", turn: p, run: p.run}
		t.touchLocked()
		reply = t.replyLocked()
		ask, n := t.openMsgLocked(p.session.ACP), p.run
		t.mu.Unlock()
		after = func() {
			t.step("ask")
			go t.post(n, ask)
		}
	case t.records && token != "":
		p.run = t.runLocked()
		t.touchLocked()
		reply = t.replyLocked()
		t.mu.Unlock()
		go t.runTurn(p)
	default:
		p.run = t.runLocked()
		t.touchLocked()
		t.mu.Unlock()
		reply = t.runTurn(p)
	}
	return reply, stopPlay, after
}

// refuseLocked gives up a turn that was not sent. Draft and items stay.
func (t *Broker) refuseLocked(p *pendingTurn, reason string) {
	if p == nil || t.pending != p {
		return
	}
	t.pending = nil
	t.holdQueueLocked()
	t.turn = turnStatus{p.token, turnRefused, reason}
	if p.edit != nil {
		// Even ErrInvalid may mean the conversation vanished.
		t.rev++
	}
	if reason != reasonCancelled {
		// Distinct from cutText so the owner knows nothing went out.
		t.notifyLocked(unsentText)
	}
	if t.view.State == "connecting" {
		t.view.State = t.restingLocked()
	}
	// The page of today does not read Turn.
	if p.token == "" {
		switch reason {
		case reasonHistory:
			t.appendNotice("Không lưu được lịch sử. Tin nhắn chưa được gửi.")
		case reasonFull:
			t.appendNotice("Lịch sử đã đầy 50 MB. Tải xuống hoặc xóa bớt cuộc cũ rồi gửi lại.")
		}
	}
}

// refusePendingLocked reports whether p may still be sent, and gives it up if not.
func (t *Broker) refusePendingLocked(p *pendingTurn) bool {
	switch {
	case t.pending != p:
	case p.cancelled || p.queued && t.queue.held:
		t.refuseLocked(p, reasonCancelled)
	case p.gen != t.gen || t.view.State != "connecting" || t.workerGone || t.lostLocked(p) && !p.orphan:
		t.refuseLocked(p, reasonWorker)
	// Its worker would end on a clip it cannot take.
	case t.sup != nil && !t.hasAudioCap && slices.ContainsFunc(t.turnItemsLocked(p, false), isClip):
		t.refuseLocked(p, reasonAudio)
	default:
		return true
	}
	return false
}

// stagedLocked finds items wherever their conversation is, and removes them if
// take is set.
func (t *Broker) stagedLocked(ids []string, take bool) []internalStaged {
	wanted := map[string]bool{}
	for _, id := range ids {
		wanted[id] = true
	}
	var found []internalStaged
	split := func(list []internalStaged) []internalStaged {
		var rest []internalStaged
		for _, s := range list {
			if wanted[s.meta.ID] {
				found = append(found, s)
			} else {
				rest = append(rest, s)
			}
		}
		if take {
			return rest
		}
		return list
	}
	t.staged = split(t.staged)
	for chat, list := range t.drafts {
		if rest := split(list); len(rest) > 0 {
			t.drafts[chat] = rest
		} else {
			delete(t.drafts, chat)
		}
	}
	if take {
		t.rebuildItemsLocked()
	}
	return found
}

// restoreLocked puts the items of a turn that did not go out back.
func (t *Broker) restoreLocked(chat string, items []internalStaged) {
	if len(items) == 0 {
		return
	}
	if t.chat == chat {
		t.staged = append(items, t.staged...)
		t.rebuildItemsLocked()
		return
	}
	if t.drafts == nil {
		t.drafts = map[string][]internalStaged{}
	}
	t.drafts[chat] = append(items, t.drafts[chat]...)
}

// showQuestionLocked adds a recorded question to the page, if it shows that
// conversation, and moves a new conversation to its ID.
func (t *Broker) showQuestionLocked(p *pendingTurn, chat, title string, session history.Session, msg int, question string, attachmentChars int, unsent bool) {
	t.turnChat = chat
	if p.chat == "" && t.queue.chat == "" && t.queue.view == p.view {
		t.queue.chat = chat
	}
	// A new conversation may have been opened from the list meanwhile.
	viewing := t.chat == p.chat && (p.chat != "" || t.viewNo == p.view) || chat != "" && t.chat == chat
	if !viewing {
		if list := t.drafts[p.chat]; p.chat == "" && len(list) > 0 && len(p.ids) > 0 && list[0].meta.ID == p.ids[0] {
			t.drafts[chat] = list
			delete(t.drafts, "")
		}
		return
	}
	if p.chat == "" {
		t.chat, t.title = chat, title
	}
	t.session = session
	from := len(t.panel.blocks)
	t.panel.appendMessage("user", "text", question, "")
	t.panel.number(from, msg)
	if len(t.panel.blocks) > from {
		last := &t.panel.blocks[len(t.panel.blocks)-1]
		last.AttachmentChars = attachmentChars
		last.Unsent = unsent
		if msg > 0 {
			last.Editable = strings.TrimSpace(p.text) != ""
		}
	}
}

func refusalOf(err error) string {
	if errors.Is(err, history.ErrFull) {
		return reasonFull
	}
	return reasonHistory
}

// runTurn records the question and then sends it. The worker holds the session
// of the turn by now. It returns the reply for a caller that waited.
func (t *Broker) runTurn(p *pendingTurn) string {
	t.step("opened")
	t.histMu.Lock()
	locked := true
	unlockHistory := func() {
		if locked {
			t.histMu.Unlock()
			locked = false
		}
	}
	defer unlockHistory()
	t.mu.Lock()
	v := &t.view
	if !t.refusePendingLocked(p) {
		defer t.mu.Unlock()
		return t.replyLocked()
	}
	items := t.turnItemsLocked(p, false)
	names, stored := make([]string, len(items)), make([]history.Item, len(items))
	for i, s := range items {
		names[i], stored[i] = s.meta.Name, history.Item{Name: s.meta.Name, Kind: s.att.Kind}
	}
	model, effort := v.Model, worker.CurrentChoice(v.Efforts)
	session, fresh := history.Session{Worker: t.worker, ACP: t.held}, t.heldFresh
	if p.orphan { // the run that held the session is over
		fresh = false
		if p.chat != "" {
			session = p.session
		} else {
			session.ACP = ""
		}
	}
	store := t.hist
	t.mu.Unlock()

	question, attachmentChars := questionWithAttachmentChars(p.text, names)
	chat, msg, title := p.chat, 0, ""
	if store != nil {
		var err error
		if p.edit != nil {
			chat, msg, err = store.BeginEdit(p.chat, model, effort, p.text, stored, p.edit.Message)
		} else {
			chat, msg, err = store.BeginTurn(p.chat, model, effort, p.text, stored)
		}
		if err != nil {
			var meta *history.Meta
			if p.chat != "" && (p.edit != nil || mayHaveChanged(err, false)) {
				if m, merr := store.Meta(p.chat); merr == nil {
					meta = &m
				}
			}
			t.mu.Lock()
			defer t.mu.Unlock()
			t.refuseLocked(p, refusalOf(err))
			if meta != nil && t.chat == p.chat {
				t.title, t.damaged = meta.Title, meta.Damaged
			}
			if errors.Is(err, history.ErrDamaged) && t.chat == p.chat {
				t.damaged = true
			}
			if p.edit == nil && mayHaveChanged(err, false) {
				t.rev++
			}
			return t.replyLocked()
		}
		if p.chat == "" {
			meta, _, err := store.Read(chat)
			if err == nil {
				title = meta.Title
			}
		}
		if err = store.SetSession(chat, session); err != nil {
			t.spendSession(session.ACP) // the line may be on disk all the same
			return t.abandonTurn(p, chat, title, model, p.session, msg, question, attachmentChars, refusalOf(err))
		}
	}
	t.step("recorded")
	started := t.clock()

	t.mu.Lock()
	// "cancel", sign-out or the end of the worker may have come during the write.
	if t.pending != p || p.cancelled || p.queued && t.queue.held || p.gen != t.gen || v.State != "connecting" || t.workerGone || t.lostLocked(p) && !p.orphan {
		reason := reasonWorker
		if p.cancelled || p.queued && t.queue.held {
			reason = reasonCancelled
		}
		if store == nil { // nothing was recorded
			defer t.mu.Unlock()
			t.refuseLocked(p, reason)
			return t.replyLocked()
		}
		t.mu.Unlock()
		return t.abandonTurn(p, chat, title, model, session, msg, question, attachmentChars, reason)
	}
	items = t.turnItemsLocked(p, false)
	t.pending = nil
	t.heldFresh = false
	atts := make([]acp.Attachment, len(items))
	for i, s := range items {
		atts[i] = s.att
	}
	lt := &liveTurn{chat: chat, msg: msg, model: safeAnswerModel(model), started: started, writing: true, unsentEdit: p.edit != nil,
		asked: &askedTurn{p: p, title: title, question: question, attachmentChars: attachmentChars, session: session, recorded: store != nil},
		send:  worker.Message{Kind: "send", Text: formatComposedPrompt(resolveReplyStyle(p.replyStyle), p.quickAction, p.text), Items: atts}, session: session, fresh: fresh, moved: p.moved}
	t.live = lt
	t.log(fmt.Sprintf("reserved=%d", v.Used+1))
	lt.run = t.runLocked()
	n, send, orphan := lt.run, lt.send, p.orphan
	if orphan {
		t.parkLocked(lt)
	}
	t.mu.Unlock()
	unlockHistory()

	if orphan {
		t.step("parked")
		t.delivered(lt)
		t.fetchRun(lt)
		t.mu.Lock()
		defer t.mu.Unlock()
		return t.replyLocked()
	}
	if err := t.sendWorkerMsg(n, send); err != nil {
		return t.unsentTurn(lt, n)
	}
	t.step("wrote")
	t.markWriteDelivered(lt, n)
	t.delivered(lt)
	t.mu.Lock()
	reply := t.replyLocked()
	t.mu.Unlock()
	t.writtenTurn(lt, n)
	return reply
}

// retitle reads the title again: the conversation may have been renamed while
// its first message was being written. The caller holds histMu and not mu.
func (t *Broker) retitle(lt *liveTurn) {
	t.mu.Lock()
	store := t.hist
	t.mu.Unlock()
	if store == nil || lt == nil {
		return
	}
	meta, err := store.Meta(lt.chat)
	if err != nil {
		return
	}
	t.mu.Lock()
	defer t.mu.Unlock()
	if lt.asked != nil {
		lt.asked.title = meta.Title
	}
}

// A parked edit can still be refused before its first write.
func (lt *liveTurn) publishable() bool {
	return lt != nil && lt.asked != nil && !(lt.unsentEdit && lt.moved && lt.run == 0)
}

// delivered publishes a turn: the worker has its message, as the write or an
// event of the worker says. A writer names its turn, which may be over and
// followed by another; an event is nil and speaks of the live one.
func (t *Broker) delivered(wrote *liveTurn) {
	t.mu.Lock()
	waiting := t.live.publishable()
	t.mu.Unlock()
	if !waiting {
		return
	}
	t.histMu.Lock() // not between the two halves of a chat-open
	defer t.histMu.Unlock()
	t.mu.Lock()
	live := t.live
	t.mu.Unlock()
	t.retitle(live)
	t.mu.Lock()
	var thumbs []string
	var saveChat string
	var saveStyle pref.ReplyStyle
	if lt := t.live; lt.publishable() && (wrote == nil || wrote == lt) {
		q := lt.asked
		lt.asked = nil
		lt.unsentEdit = false
		if q.recorded && q.p.chat == "" && q.p.edit == nil && q.p.replyStyle.Kind != "" && q.p.replyStyle.Kind != pref.ReplyStyleDefault {
			saveChat, saveStyle = lt.chat, q.p.replyStyle
		}
		thumbs = takeThumbs(t.turnItemsLocked(q.p, true))
		if q.p.edit != nil && t.editing == q.p.edit {
			t.endEditLocked()
		}
		v := &t.view
		v.Used++
		if v.State == "connecting" && !lt.gone { // the worker may have ended meanwhile
			v.State = "streaming"
		}
		t.turn = turnStatus{Token: q.p.token, State: turnSent}
		t.showQuestionLocked(q.p, lt.chat, q.title, q.session, lt.msg, q.question, q.attachmentChars, false)
		if q.p.edit != nil && t.chat == lt.chat {
			if b := t.panel.question(q.p.edit.Message); b != nil {
				b.Edited = true
				t.panel.blocks[len(t.panel.blocks)-1].Edits = q.p.edit.Message
			}
		}
		if q.recorded {
			t.rev++
		}
		t.syncCompactBusyLocked()
	}
	t.mu.Unlock()
	if saveChat != "" {
		t.saveFirstTurnStyle(saveChat, saveStyle)
	}
	removeStageFiles("", thumbs)
}

// abandonTurn closes a question that is on disk but will not be sent. The
// caller holds histMu.
func (t *Broker) abandonTurn(p *pendingTurn, chat, title, model string, session history.Session, msg int, question string, attachmentChars int, reason string) string {
	at := t.clock()
	answer := history.Message{At: at.UTC(), Status: "interrupted", Model: safeAnswerModel(model), Unsent: true}
	id, err := t.hist.EndTurn(chat, answer)
	if err == nil {
		answer.ID = id
	}
	// The worker never got it, so the session stays free for another one.
	back := p.session
	if t.sup != nil && p.chat == "" { // a new conversation stays open to a first message
		back = history.Session{Worker: t.worker}
	}
	kept := back
	if session != back && t.hist.SetSession(chat, back) != nil {
		kept = session // it cannot be taken back, so no other conversation gets it
		t.spendSession(session.ACP)
	}
	t.mu.Lock()
	defer t.mu.Unlock()
	t.refuseLocked(p, reason)
	if p.edit == nil {
		t.rev++
	}
	if t.view.State != "closed" {
		from := len(t.panel.blocks)
		t.showQuestionLocked(p, chat, title, kept, msg, question, attachmentChars, true)
		if len(t.panel.blocks) > from {
			t.panel.appendAnswer(answer, "Lượt bị ngắt.", "text", "")
		}
	}
	return t.replyLocked()
}

// unsentTurn gives up a turn whose message could not be written. The worker is
// of no use any more, whether or not its end has been seen already. A turn that
// has left that run is no longer its first writer's to give up.
func (t *Broker) unsentTurn(lt *liveTurn, n int) string {
	t.step("unsent")
	t.histMu.Lock()
	t.retitle(lt)
	t.mu.Lock()
	q := lt.asked
	if lt.run != n { // it waits for another run, or that one has it
		t.mu.Unlock()
		t.histMu.Unlock()
		t.delivered(lt)
		t.mu.Lock()
		defer t.mu.Unlock()
		return t.replyLocked()
	}
	if t.signedOut || t.live != lt || q == nil {
		answered := !t.signedOut && t.live == lt // so it has the message
		t.mu.Unlock()
		t.histMu.Unlock()
		if answered {
			t.failWrite(n, unsentNotice)
			t.writtenTurn(lt, n) // the answer was left to the writer
		}
		t.mu.Lock()
		defer t.mu.Unlock()
		return t.replyLocked()
	}
	t.live = nil
	t.holdQueueLocked()
	t.turn = turnStatus{q.p.token, turnRefused, reasonWorker}
	lt.run = 0
	session := q.session
	if lt.fresh {
		session.ACP = "" // see dropNewSession
	}
	// The page follows the disk, and a new conversation takes the draft along.
	var items []internalStaged
	// An edit's files may already follow the restored draft.
	if q.p.edit == nil {
		items = t.stagedLocked(q.p.ids, true)
	}
	t.showQuestionLocked(q.p, lt.chat, q.title, session, lt.msg, q.question, q.attachmentChars, true)
	t.restoreLocked(lt.chat, items)
	if q.recorded {
		t.rev++
	}
	then := func() {}
	if t.sup != nil { // the run is of no use, the broker goes on
		t.loseLocked(q.p.run, false)
		t.appendNotice(unsentNotice)
	} else {
		then = t.endSessionLocked(unsentNotice, true)
	}
	if t.view.State == "connecting" { // an expected end came first
		t.view.State = t.restingLocked()
	}
	if t.sup == nil {
		t.appendNotice(lt.notice) // the end came first and left its notice here
		if t.cancel != nil {
			t.cancel()
		}
	}
	store := t.hist
	t.mu.Unlock()
	if store != nil {
		t.dropNewSession(lt)
		_, _ = store.EndTurn(lt.chat, history.Message{Status: "interrupted", Unsent: true})
	}
	t.histMu.Unlock()
	then()
	t.mu.Lock()
	defer t.mu.Unlock()
	return t.replyLocked()
}

// writtenTurn passes on what came while the message was being written to run n.
func (t *Broker) writtenTurn(lt *liveTurn, n int) {
	t.mu.Lock()
	if lt.run != n { // another run's writer sees to it
		t.mu.Unlock()
		return
	}
	lt.writing = false
	if t.live != lt {
		t.mu.Unlock()
		return
	}
	// The end of the worker left the answer to the writer.
	if t.view.State != "streaming" || lt.gone || t.workerGone {
		notice := lt.notice
		if lt.gone {
			notice = t.cutAnswerNotice()
		}
		t.mu.Unlock()
		t.step("written")
		t.endLiveAnswer(notice)
		return
	}
	cancel := lt.cancelled
	t.mu.Unlock()
	if cancel {
		t.sendCancel(n, "")
	}
}

// ---- The answer ----

// storedAnswer is what became of the live answer on disk.
type storedAnswer struct {
	message history.Message
	unsaved string
	changed bool
}

// storeAnswer writes the live answer. The caller holds histMu and not mu, and
// shows it only afterwards.
func (t *Broker) storeAnswer(lt *liveTurn, status string) storedAnswer {
	t.mu.Lock()
	text, store, unsent, model := lt.text.String(), t.hist, lt.unsentEdit, safeAnswerModel(lt.model)
	t.mu.Unlock()
	at := t.clock()
	a := storedAnswer{message: history.Message{Unsent: unsent, Text: text, At: at.UTC(), Millis: max(0, at.Sub(lt.started).Milliseconds()), Status: status, Model: model}}
	if store == nil {
		return a
	}
	t.dropNewSession(lt)
	id, err := store.EndTurn(lt.chat, a.message)
	a.changed = mayHaveChanged(err, false)
	switch {
	case err == nil:
		a.message.ID = id
	case !errors.Is(err, history.ErrLocked):
		a.unsaved = "Câu trả lời này chưa được lưu vào lịch sử."
	}
	return a
}

// showAnswerLocked ends the live turn. The page changes only if it shows that
// conversation.
func (t *Broker) showAnswerLocked(lt *liveTurn, a storedAnswer, notice, kind string) {
	t.turnDone = a.message.Status == "done" && a.message.ID != 0 && !lt.stopped && !lt.cancelled && !t.screenLocked && t.chat == lt.chat
	if !t.turnDone {
		t.holdQueueLocked()
	}
	if q := lt.asked; q != nil && lt.unsentEdit {
		reason := reasonWorker
		if lt.stopped || lt.cancelled {
			reason = reasonCancelled
		}
		t.turn = turnStatus{q.p.token, turnRefused, reason}
		t.showQuestionLocked(q.p, lt.chat, q.title, q.session, lt.msg, q.question, q.attachmentChars, true)
		lt.asked = nil
	}
	t.live = nil
	t.syncCompactBusyLocked()
	if t.opening != nil && t.opening.live == lt {
		t.opening = nil
	}
	switch {
	case lt.stopped || a.message.Status == "stopped":
	case a.message.Status == "done" || a.message.Status == "empty" || a.message.Status == "refused":
		t.notifyLocked(answeredNotice(a.message.Model))
	default:
		t.notifyLocked(cutText)
	}
	if a.message.ID != 0 || a.changed {
		t.rev++
	}
	if a.unsaved != "" && !t.signedOut {
		k := keptAnswer{message: a.message, notice: notice, kind: kind, unsaved: a.unsaved}
		k.message.ID = lt.msg + 1 // where the store would have put it
		if t.kept == nil {
			t.kept = map[string][]keptAnswer{}
		}
		t.keptNo++
		k.no = t.keptNo
		t.kept[lt.chat] = append(t.kept[lt.chat], k)
		if t.dropKeptLocked() {
			defer t.appendNotice(keptDroppedNotice) // after the answer
		}
	}
	if t.view.State == "closed" {
		return
	}
	if t.chat != lt.chat {
		t.noteLocked(a.message.Text)
		return
	}
	t.noteLocked(a.message.Text)
	t.panel.appendAnswer(a.message, notice, kind, a.unsaved)
	t.panel.takePreview()
}

// dropKeptLocked forgets the oldest answer kept in memory if there are too many.
func (t *Broker) dropKeptLocked() bool {
	total, oldest := 0, ""
	for chat, list := range t.kept { // each list is in the order it grew
		total += len(list)
		if oldest == "" || list[0].no < t.kept[oldest][0].no {
			oldest = chat
		}
	}
	if total <= keptLimit {
		return false
	}
	if t.kept[oldest] = t.kept[oldest][1:]; len(t.kept[oldest]) == 0 {
		delete(t.kept, oldest)
	}
	return true
}

// endLiveAnswer stores a running answer as interrupted and shows the notice
// after it.
func (t *Broker) endLiveAnswer(notice string) {
	t.histMu.Lock()
	defer t.histMu.Unlock()
	t.mu.Lock()
	lt := t.live
	status, shown := "interrupted", ""
	if lt != nil && t.stoppedUnsentLocked(lt) {
		status, shown, notice = "stopped", "[Đã dừng.]", ""
	}
	t.mu.Unlock()
	var a storedAnswer
	if lt != nil {
		a = t.storeAnswer(lt, status)
	}
	t.mu.Lock()
	defer t.mu.Unlock()
	if lt != nil && t.live == lt {
		t.showAnswerLocked(lt, a, shown, "text")
		switch {
		case t.sup == nil && t.view.State == "streaming":
			t.view.State = "failed"
		case t.sup != nil && (t.view.State == "streaming" || t.view.State == "connecting" && t.pending == nil):
			t.view.State = t.restingLocked()
		}
	}
	// After a sign-out the page says only how the sign-out went.
	if !t.signedOut && !t.offLocked() && t.view.State != "closed" {
		t.appendNotice(notice)
	}
}

// cutNotice says of an answer without a number what its status says of a stored
// one.
const cutNotice = "[Câu trả lời quá dài nên đã dừng.]"

// turnEnded handles "done", "empty", "limit", "refused", "cancelled" and
// "interrupted". The state
// stays "streaming" until the answer is on disk, so no turn can start before.
func (t *Broker) turnEnded(e worker.Event) {
	status, notice, kind := "done", "", "text"
	switch e.Kind {
	case "empty":
		status = "empty"
	case "cancelled":
		status, notice = "stopped", "[Đã dừng.]"
	case "limit":
		status = "limit"
	case "refused":
		status = "refused"
	case "interrupted":
		status, notice, kind = "interrupted", t.cutAnswerNotice(), "error"
	}
	dir, paths, atLimit, stopPlay, after := t.finishTurnEvent(e, status, notice, kind)
	if after != nil {
		after()
	}
	// Not under histMu: the voice lock comes first.
	if stopPlay {
		t.stopRemovedPlayer()
	}
	if atLimit {
		t.cancelVoice()
		removeStageFiles(dir, paths)
	}
}

func (t *Broker) finishTurnEvent(e worker.Event, status, notice, kind string) (dir string, paths []string, atLimit, stopPlay bool, after func()) {
	t.histMu.Lock()
	defer t.histMu.Unlock()
	t.mu.Lock()
	unlocked := false
	defer func() {
		if !unlocked {
			t.mu.Unlock()
		}
	}()
	v := &t.view
	if v.State != "streaming" { // signed out or failed meanwhile
		return
	}
	if lt := t.live; lt != nil {
		if t.stoppedUnsentLocked(lt) {
			status, notice, kind = "stopped", "[Đã dừng.]", "text"
		} else if status == "empty" || status == "refused" {
			notice = "[" + noText(status, lt.model) + "]"
		}
		t.mu.Unlock()
		a := t.storeAnswer(lt, status)
		t.mu.Lock()
		if t.live != lt {
			return
		}
		t.showAnswerLocked(lt, a, notice, kind)
		t.touchLocked()
		if v.State != "streaming" {
			return
		}
	} else {
		if status == "empty" || status == "refused" {
			notice = "[" + noText(status, v.Model) + "]"
		}
		t.touchLocked()
		t.finishReply()
		if e.Kind == "limit" {
			notice = cutNotice
		}
		if notice != "" {
			t.panel.appendMessage("notice", kind, notice, "")
		}
	}
	switch e.Kind {
	case "interrupted":
		v.State = "interrupted"
		t.held, t.heldFresh = "", false
		t.log("interrupted=" + e.Value)
		if t.sup != nil { // the next message starts another run
			t.loseLocked(t.sup.run, e.Value != "eof") // only the CLI's EOF counts
		}
	case "cancelled":
		v.State = "ready"
		t.log("cancelled")
	case "limit":
		v.State = "ready"
		t.log(fmt.Sprintf("cut=%d", v.Used))
	case "refused":
		v.State = "ready"
		t.log(fmt.Sprintf("refused=%d", v.Used))
	default:
		v.State = "ready"
		t.log(fmt.Sprintf("done=%d", v.Used))
	}
	if atLimit = t.full(v.Used); atLimit {
		v.State = "limit"
		dir, paths = t.takeDraftCleanupLocked(true)
	} else if len(t.queue.messages) > 0 && !t.queue.held {
		if t.turnDone && t.queueHereLocked() && t.editing == nil && t.canSendLocked() {
			t.queue.starting, t.queue.held = true, false
			unlocked = true
			m := t.queue.messages[0]
			_, stopPlay, after = t.launchTurnLocked(m.token, m.text, m.quickAction, m.replyStyle, true, true)
		} else {
			t.holdQueueLocked()
		}
	}
	return
}

// ---- The worker's sessions ----

// dropNewSession runs as a turn ends, under histMu and not mu. A session made
// for a message no CLI got has had no turn, and the CLI may not know it later,
// which would make the conversation read-only: only the worker is kept.
func (t *Broker) dropNewSession(lt *liveTurn) {
	t.mu.Lock()
	store, acp := t.hist, lt.session.ACP
	drop := t.sup != nil && lt.run == 0 && lt.fresh && acp != ""
	kept := history.Session{Worker: t.worker}
	t.mu.Unlock()
	if !drop || store == nil {
		return
	}
	if store.SetSession(lt.chat, kept) != nil {
		t.spendSession(acp)
		// Either write may have reached disk despite its error.
		stored, err := store.Session(lt.chat)
		if err != nil {
			return
		}
		kept = stored
	}
	t.mu.Lock()
	defer t.mu.Unlock()
	if t.chat == lt.chat {
		t.session = kept
	}
}

// openMsgLocked asks the worker for a session, or for a new one if value is "".
func (t *Broker) openMsgLocked(value string) worker.Message {
	return worker.Message{Kind: "open", Value: value, Spent: t.spent}
}

// spendSession keeps a session that never had a turn to its own conversation.
func (t *Broker) spendSession(acp string) {
	if acp == "" {
		return
	}
	t.mu.Lock()
	defer t.mu.Unlock()
	t.spent = acp
	if t.held == acp {
		t.heldFresh = false
	}
}

// post writes to the worker and gives the session up if that fails.
func (t *Broker) post(run int, msg worker.Message) {
	if t.sendWorkerMsg(run, msg) != nil {
		t.failWrite(run, unsentNotice)
	}
}

// lostLocked reports that the run p was given to is no longer there.
func (t *Broker) lostLocked(p *pendingTurn) bool {
	return t.sup != nil && (t.sup.state != runOn || p.run != t.sup.run)
}

// sendCancel asks the worker to stop the answer and returns the reply.
func (t *Broker) sendCancel(run int, reply string) string {
	if t.sendWorkerMsg(run, worker.Message{Kind: "cancel"}) == nil {
		return reply
	}
	t.mu.Lock()
	// The worker ends after its last turn, perhaps just now. What it wrote is
	// still to be read, and says how the turn ended.
	last := t.full(t.view.Used)
	t.mu.Unlock()
	if last {
		return reply
	}
	return t.failWrite(run, unsentNotice)
}

// learnLocked asks which session a new CLI process has, so that the turns can be
// stored with it. It costs the CLI nothing. The caller posts the message.
func (t *Broker) learnLocked() (ask bool) {
	// A broker with many runs opens a session when a turn needs one.
	if t.sup != nil || t.hist == nil || t.held != "" || t.view.State != "ready" {
		return false
	}
	t.opening = &openStep{state: "ready"}
	t.view.State = "connecting"
	return true
}

func (t *Broker) reconnectLocked() {
	t.view.State = "connecting"
	t.pendingReset, t.pendingModel = true, false
	t.held, t.heldFresh = "", false
}

func (t *Broker) chooseLocked(reason string) {
	t.view.State = "choose"
	t.view.ModelNotice = reason
	if reason == "missing" {
		t.view.Model = ""
	} else {
		t.view.Model = worker.CurrentChoice(t.view.Models)
	}
	t.log("choose=" + reason)
}

// openedLocked goes on with what waited for the session. The returned function
// runs without mu.
func (t *Broker) openedLocked(session string) (then func()) {
	o := t.opening
	t.opening = nil
	t.held, t.heldFresh = session, o.value == ""
	switch {
	case o.live != nil && (o.live.stopped || o.choose != ""):
		if o.choose != "" {
			t.chooseLocked(o.choose)
		}
		return func() { t.endUnsent(o.live) }
	case o.live != nil:
		o.live.session, o.live.fresh = history.Session{Worker: t.worker, ACP: session}, t.heldFresh
		t.heldFresh, t.opening = false, o // it waits until sendAgain writes it
		return func() { go t.sendAgain(o) }
	case o.model != nil && !o.cancelled:
		// The choice of the user settles a pending "choose".
		n := t.runLocked()
		return func() { t.post(n, *o.model) }
	case o.model != nil:
		t.pendingModel = false
		t.view.State = o.state
	case o.turn != nil && t.pending == o.turn && !o.turn.cancelled && !(o.turn.queued && t.queue.held) && o.choose == "":
		return func() { go t.runTurn(o.turn) }
	case o.turn != nil && (o.turn.cancelled || o.turn.queued && t.queue.held):
		t.refuseLocked(o.turn, reasonCancelled)
	case o.turn != nil:
		t.refuseLocked(o.turn, reasonOpen)
	default:
		t.view.State = o.state
	}
	if o.choose != "" {
		t.chooseLocked(o.choose)
	}
	return nil
}

// openFailedLocked returns what is to run without mu.
func (t *Broker) openFailedLocked(reason string) (then func()) {
	o := t.opening
	t.opening = nil
	then = func() {}
	if o.live != nil { // the turn that waited cannot go on
		then = func() { t.endUnsent(o.live) }
	}
	later := t.sup != nil && reason == "quota" // the conversation is not at fault
	why := reasonOpen
	if later {
		why = reasonStart
	}
	t.refuseLocked(o.turn, why)
	t.pendingModel = false
	t.log("open-failed=" + reason)
	if reason == "sign-in" { // the worker has no session and waits for "reset"
		t.held, t.heldFresh = "", false
		t.view.State = "interrupted"
		switch {
		case t.sup == nil:
			t.appendNotice(sessionInterruptedNotice)
		case !t.troubledLocked("sign-in", nil):
			t.appendNotice(signInNotice)
		}
		if t.sup != nil { // which only another run gives
			t.sup.cold = true
			t.loseLocked(t.sup.run, true)
		}
		return then
	}
	// The worker still has the session it had before.
	t.view.State = o.state
	if o.model != nil {
		t.view.ModelNotice = "failed"
	}
	if later {
		t.appendNotice(quotaNotice)
	}
	if o.chat != "" && t.chat == o.chat && !later {
		t.resumeFailed = true
	}
	return then
}

func (t *Broker) openInterruptedLocked(reason string) {
	o := t.opening
	t.opening = nil
	t.refuseLocked(o.turn, reasonWorker)
	t.pendingModel = false
	t.held, t.heldFresh = "", false
	t.view.State = "interrupted"
	switch {
	case o.model != nil && t.sup != nil:
		t.appendNotice(modelLostNotice)
	case o.model != nil:
		t.appendNotice(modelNotChangedNotice)
	case t.sup != nil && (t.chat == "" || t.accessLocked() == "open"): // another run takes it
		t.appendNotice(resendNotice)
	default:
		t.appendNotice(sessionInterruptedNotice)
	}
	t.log("interrupted=" + reason)
	if t.sup != nil {
		t.loseLocked(t.sup.run, reason != "eof")
	}
}

// ---- The end of the worker and of the broker ----

// endSessionLocked is the one place where the worker's session ends. The first
// caller wins and later ones change nothing. notice is "" for an expected end:
// the turn limit, sign-out, the end of the broker. keep leaves the drafts, as
// does an end in the middle of anything. The caller runs then without a lock.
func (t *Broker) endSessionLocked(notice string, keep bool) (then func()) {
	if t.workerGone {
		return func() {}
	}
	lt := t.live
	keep = keep || t.editing != nil || lt != nil || t.pending != nil || t.opening != nil || t.pendingModel || t.pendingReset
	t.holdQueueLocked()
	t.workerGone = true
	t.opening = nil
	t.pendingModel, t.pendingReset = false, false
	t.refuseLocked(t.pending, reasonWorker)
	// A live turn that is being written is ended by its writer.
	store := lt != nil && !lt.writing
	var dir string
	var paths []string
	// After the last turn the worker has nothing left to fail at.
	if t.view.State == "limit" || t.view.State == "closed" {
		notice = ""
	}
	if notice != "" {
		t.view.State = "failed"
		t.view.Models = nil
		t.view.Efforts = nil
		t.view.ModelNotice = ""
		t.hasCatalog, t.catalogDirty = false, false
		if keep {
			t.endStagingLocked()
		} else {
			dir, paths = t.takeDraftCleanupLocked(true)
		}
		switch {
		case lt == nil:
			t.finishReply()
			t.appendNotice(notice)
		case lt.writing:
			lt.notice = notice
		}
	}
	t.syncCompactBusyLocked()
	return func() {
		if store {
			t.endLiveAnswer(notice)
		}
		if notice != "" {
			t.cancelVoice()
			removeStageFiles(dir, paths)
		}
	}
}

func (t *Broker) endSession(notice string, keep bool) {
	t.mu.Lock()
	then := t.endSessionLocked(notice, keep)
	t.mu.Unlock()
	then()
}

// failSession ends a worker that broke. The history stays readable.
func (t *Broker) failSession(reason string) {
	t.log("session-failed=" + reason)
	t.endSession(sessionFailedNotice, false)
}

// workerEnded is an end that was expected.
func (t *Broker) workerEnded() { t.endSession("", true) }

// failWrite gives up a worker that cannot be written to and returns the view.
func (t *Broker) failWrite(run int, notice string) string {
	t.mu.Lock()
	then := func() {}
	if t.sup != nil {
		// A run that is over already has been dealt with.
		if run == t.sup.run && (t.sup.state == runOn || t.sup.state == runStarting) {
			t.loseLocked(run, false)
			t.appendNotice(notice)
		}
	} else if then = t.endSessionLocked(notice, true); t.cancel != nil {
		t.cancel()
	}
	t.mu.Unlock()
	then()
	t.mu.Lock()
	defer t.mu.Unlock()
	return t.replyLocked()
}

// closeHistory is the broker's last step: a running answer is stored and the
// profile is released. A sign-out that could not write its lock tries again; it
// reports false if the lock is still not written.
func (t *Broker) closeHistory() (complete bool) {
	t.workerEnded()
	t.endLiveAnswer("") // one that was still being written
	t.histMu.Lock()
	defer t.histMu.Unlock()
	t.mu.Lock()
	ended, signedOut := t.closing, t.signedOut && t.records
	t.mu.Unlock()
	if ended {
		return t.endComplete
	}
	// The lock goes to disk before the wait for an export, which can be long.
	if signedOut {
		t.lockStore()
	}
	t.endExport()
	// A sign-out may have come during the wait. None is taken after this look.
	t.mu.Lock()
	t.closing = true
	t.syncCompactBusyLocked()
	signedOut = t.signedOut && t.records
	t.mu.Unlock()
	t.stopUpdateCheck()
	complete = true
	if signedOut {
		if complete = t.lockStore(); complete {
			t.log("history=closed")
		} else {
			t.log("history=not-locked")
		}
	}
	t.endComplete = complete
	t.mu.Lock()
	store := t.hist
	t.hist = nil
	t.mu.Unlock()
	if store != nil {
		_ = store.Close()
	}
	return complete
}

// ---- Sign-out ----

// lockHistory is the history's part of sign-out. A running answer is stored
// first. Nothing is read or written afterwards.
func (t *Broker) lockHistory() bool {
	t.histMu.Lock()
	defer t.histMu.Unlock()
	t.mu.Lock()
	ended := t.closing
	t.mu.Unlock()
	if ended { // the end of the broker has locked it, or failed to
		return t.endComplete
	}
	// Waited for only after the lock is written: a target disk that hangs must
	// not hold it back.
	defer t.endExport()
	return t.lockStore()
}

// lockStore does the work of lockHistory. The caller holds histMu.
func (t *Broker) lockStore() bool {
	t.mu.Lock()
	t.cancelExportLocked()
	records, store, lt := t.records, t.hist, t.live
	t.mu.Unlock()
	if !records {
		return true
	}
	if store == nil {
		// Conversations of an earlier run may still be open to the next login.
		var err error
		if store, err = history.Open(t.histDir, t.now); err != nil {
			return false
		}
		t.mu.Lock()
		t.hist = store
		t.mu.Unlock()
	}
	if lt != nil {
		a := t.storeAnswer(lt, "interrupted")
		t.mu.Lock()
		t.showAnswerLocked(lt, a, "", "text")
		t.mu.Unlock()
	}
	err := store.LockProfile()
	return err == nil || errors.Is(err, history.ErrLocked)
}

// signOut is refused once the end of the broker could no longer finish it.
func (t *Broker) signOut() (string, *dbus.Error) {
	t.mu.Lock()
	if t.closing {
		t.mu.Unlock()
		return "", busError("Ended")
	}
	v := &t.view
	t.refuseLocked(t.pending, reasonCancelled)
	if lt := t.live; lt != nil && lt.asked != nil { // its write has not returned
		t.turn = turnStatus{lt.asked.p.token, turnRefused, reasonCancelled}
		lt.asked = nil
	}
	end := t.endSessionLocked("", false)
	t.signedOut = true
	t.syncCompactBusyLocked()
	t.kept = nil
	t.copying.chat, t.copying.msg, t.copying.text = "", 0, ""
	t.cancelExportLocked()
	*v = trialView{State: "closed", Used: v.Used, ShareAccepted: v.ShareAccepted}
	t.hasCatalog, t.catalogDirty, t.pendingModel, t.pendingReset = false, false, false, false
	dir, paths := t.takeStageCleanupLocked()
	t.forgetViewLocked()
	t.rev++
	cancel, quit := t.cancel, t.quit
	t.mu.Unlock()
	t.step("signed-out")
	end()
	t.cancelVoice()
	removeStageFiles(dir, paths)

	locked := t.lockHistory()
	t.mu.Lock()
	if !locked {
		v.State = "failed"
		t.appendNotice(signOutUnfinishedNotice)
		t.log("history=not-locked")
	}
	reply := t.replyLocked()
	t.mu.Unlock()
	// The broker first, so that the end of the worker is not taken for a failure.
	if locked && quit != nil {
		quit()
	}
	if cancel != nil {
		cancel()
	}
	return reply, nil
}

// ---- Listing and managing conversations ----

const (
	maxChatIDs         = 1000
	maxHistoryReqBytes = 4096
	maxSearchBytes     = 1024
	maxCursorBytes     = 128
	maxTitleInputBytes = 1024
	maxPinReqBytes     = 256
	maxAnswerReqBytes  = 256
	maxRateReqBytes    = 256
	answerPartBytes    = 16 << 10
	maxIDListReqBytes  = 40 << 10
)

type historyRow struct {
	ID     string
	Title  string
	Model  string
	Time   string
	Group  string
	Pinned bool
	State  string
}

type historyReply struct {
	Rows     []historyRow
	Next     string
	Archived int
	Total    int
	Rev      int
	Run      string
	Export   *exportView `json:",omitempty"`
}

func invalidAction() *dbus.Error { return busError("InvalidAction") }
func chatBusy() *dbus.Error      { return busError("ChatBusy") }

// historyErr maps store failures without exposing paths, IDs, titles or text.
func historyErr(err error) *dbus.Error {
	switch {
	case errors.Is(err, history.ErrInvalid), errors.Is(err, history.ErrNotFound), errors.Is(err, history.ErrLocked):
		return invalidAction()
	case errors.Is(err, history.ErrFull):
		return busError("NoRoom")
	default:
		return busError("HistoryError")
	}
}

func validChatID(id string) bool {
	if len(id) != 32 {
		return false
	}
	for _, c := range []byte(id) {
		if (c < '0' || c > '9') && (c < 'a' || c > 'f') {
			return false
		}
	}
	return true
}

func validateIDList(ids []string) ([]string, bool) {
	if len(ids) == 0 || len(ids) > maxChatIDs {
		return nil, false
	}
	seen := make(map[string]bool, len(ids))
	out := make([]string, 0, len(ids))
	for _, id := range ids {
		if !validChatID(id) {
			return nil, false
		}
		if !seen[id] {
			seen[id] = true
			out = append(out, id)
		}
	}
	return out, true
}

func decodeStrictObject(raw string, limit int, dst any) bool {
	if len(raw) == 0 || len(raw) > limit || !utf8.ValidString(raw) {
		return false
	}
	trimmed := strings.TrimSpace(raw)
	if !strings.HasPrefix(trimmed, "{") {
		return false
	}
	dec := json.NewDecoder(strings.NewReader(trimmed))
	dec.DisallowUnknownFields()
	if err := dec.Decode(dst); err != nil {
		return false
	}
	return dec.Decode(&struct{}{}) == io.EOF
}

func (t *Broker) liveChatLocked() string {
	if t.live != nil {
		return t.live.chat
	}
	if t.pending != nil {
		return t.pending.chat
	}
	return ""
}

func (t *Broker) hasLiveLocked(ids []string, deleteAll bool) bool {
	if deleteAll {
		return t.live != nil || t.pending != nil
	}
	live := t.liveChatLocked()
	return live != "" && slices.Contains(ids, live)
}

func safeAnswerModel(model string) string {
	if !acp.IsSupportedModel(model) || model == "gemini-" || strings.HasSuffix(model, "-") {
		return ""
	}
	return model
}

func isClaudeModel(model string) bool {
	return strings.HasPrefix(safeAnswerModel(model), "claude-")
}

func stripGeminiPrefix(name string) string {
	rest, ok := strings.CutPrefix(name, "Gemini ")
	if !ok {
		return name
	}
	i := 0
	for i < len(rest) && ((rest[i] >= '0' && rest[i] <= '9') || rest[i] == '.') {
		i++
	}
	if i > 0 && i < len(rest) && rest[i] == ' ' && rest[0] != '.' {
		rest = rest[i+1:]
	}
	rest = strings.TrimSpace(rest)
	if rest == "" {
		return name
	}
	return rest
}

func shortModel(model string, models []acp.Choice) string {
	if model == "" {
		return ""
	}
	for _, c := range models {
		if c.Value == model {
			return stripGeminiPrefix(c.Name)
		}
	}
	rest, ok := strings.CutPrefix(model, "gemini-")
	if !ok {
		return stripGeminiPrefix(model)
	}
	parts := strings.Split(rest, "-")
	if len(parts) > 1 && len(parts[0]) > 0 && parts[0][0] >= '0' && parts[0][0] <= '9' {
		allVer := true
		for _, b := range []byte(parts[0]) {
			if (b < '0' || b > '9') && b != '.' {
				allVer = false
				break
			}
		}
		if allVer {
			parts = parts[1:]
		}
	}
	for i, p := range parts {
		if len(p) > 0 {
			parts[i] = strings.ToUpper(p[:1]) + p[1:]
		}
	}
	return strings.Join(parts, " ")
}

func marshalHistoryReply(res historyReply) []byte {
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	_ = enc.Encode(res)
	return bytes.TrimSuffix(buf.Bytes(), []byte("\n"))
}

func buildHistoryReply(page history.Page, archived bool, now time.Time, currentID, liveID string, rev int, models []acp.Choice) historyReply {
	rows := make([]historyRow, 0, len(page.Rows))
	for _, m := range page.Rows {
		group := history.Group(m.Updated, now)
		if !archived && m.Pinned {
			group = "pinned"
		}
		state := ""
		switch {
		case liveID != "" && m.ID == liveID:
			state = "live"
		case currentID != "" && m.ID == currentID:
			state = "current"
		}
		rows = append(rows, historyRow{
			ID:     m.ID,
			Title:  m.Title,
			Model:  shortModel(m.Model, models),
			Time:   m.Updated.In(now.Location()).Format("15:04"),
			Group:  group,
			Pinned: m.Pinned,
			State:  state,
		})
	}
	return historyReply{
		Rows:     rows,
		Next:     page.Next,
		Archived: page.Archived,
		Total:    page.Total,
		Rev:      rev,
	}
}

func (t *Broker) listHistory(raw string) (string, *dbus.Error) {
	var req struct {
		Search   string
		Archived bool
		Cursor   string
	}
	if !decodeStrictObject(raw, maxHistoryReqBytes, &req) {
		return "", invalidAction()
	}
	if len(req.Search) > maxSearchBytes || strings.ContainsRune(req.Search, 0) ||
		len(req.Cursor) > maxCursorBytes || strings.ContainsRune(req.Cursor, 0) {
		return "", invalidAction()
	}
	t.histMu.Lock()
	defer t.histMu.Unlock()
	t.mu.Lock()
	allowed, store := t.chatsAllowedLocked(), t.hist
	t.mu.Unlock()
	if !allowed || store == nil {
		return "", invalidAction()
	}
	q := history.Query{Search: req.Search, Archived: req.Archived, Cursor: req.Cursor}
	page, err := store.List(q)
	if err != nil {
		return "", historyErr(err)
	}
	t.mu.Lock()
	if !t.chatsAllowedLocked() {
		t.mu.Unlock()
		return "", invalidAction()
	}
	currentID, liveID, rev := t.chat, t.liveChatLocked(), t.rev
	export := t.exportViewLocked()
	var models []acp.Choice
	if len(t.view.Models) > 0 {
		models = slices.Clone(t.view.Models)
	}
	t.mu.Unlock()
	now := t.clock()
	marshal := func() []byte {
		res := buildHistoryReply(page, req.Archived, now, currentID, liveID, rev, models)
		res.Export, res.Run = export, t.run
		return marshalHistoryReply(res)
	}
	data := marshal()
	for len(data) > replyLimit && len(page.Rows) > 1 {
		q.Limit = len(page.Rows) / 2
		page, err = store.List(q)
		if err != nil {
			return "", historyErr(err)
		}
		data = marshal()
	}
	if len(data) > replyLimit {
		return "", busError("HistoryError")
	}
	// A sign-out may have come while the store was read again.
	t.mu.Lock()
	allowed = t.chatsAllowedLocked()
	t.mu.Unlock()
	if !allowed {
		return "", invalidAction()
	}
	return string(data), nil
}

func mayHaveChanged(err error, ignoreNotFound bool) bool {
	if err == nil {
		return true
	}
	if errors.Is(err, history.ErrLocked) || err == history.ErrInvalid {
		return false
	}
	if ignoreNotFound && errors.Is(err, history.ErrNotFound) {
		return false
	}
	return true
}

// reconcileStore compares the viewed chat and drafts against store (in memory)
// while holding histMu and not mu, drops anything gone, and raises Rev.
func (t *Broker) reconcileStore(store histStore, ids []string, deleteAll, bumpRev bool) (string, *dbus.Error) {
	t.mu.Lock()
	cur := t.chat
	seen := map[string]bool{}
	var check []string
	addCheck := func(id string) {
		if id != "" && !seen[id] {
			seen[id] = true
			check = append(check, id)
		}
	}
	addCheck(cur)
	addCheck(t.queue.chat)
	for _, id := range ids {
		addCheck(id)
	}
	if deleteAll {
		for k := range t.drafts {
			addCheck(k)
		}
		for k := range t.kept {
			addCheck(k)
		}
	}
	t.mu.Unlock()

	gone := map[string]bool{}
	var curMeta *history.Meta
	for _, id := range check {
		meta, err := store.Meta(id)
		switch {
		case errors.Is(err, history.ErrNotFound):
			gone[id] = true
		case err == nil && id == cur:
			m := meta
			curMeta = &m
		}
	}

	var thumbs []string
	t.mu.Lock()
	if !t.chatsAllowedLocked() {
		t.mu.Unlock()
		return "", invalidAction()
	}
	changed := bumpRev
	for id := range gone {
		if t.queue.chat == id {
			thumbs = append(thumbs, t.clearQueueLocked()...)
		}
		delete(t.kept, id)
		if t.copying.chat == id {
			t.copying.chat, t.copying.msg, t.copying.text = "", 0, ""
		}
		if list, ok := t.drafts[id]; ok {
			thumbs = append(thumbs, takeThumbs(list)...)
			delete(t.drafts, id)
			changed = true
		}
	}
	if cur != "" && t.chat == cur {
		if gone[cur] {
			t.endEditLocked()
			thumbs = append(thumbs, takeThumbs(t.staged)...)
			t.staged = nil
			t.switchLocked("")
			changed = true
		} else if curMeta != nil {
			if t.title != curMeta.Title || t.damaged != curMeta.Damaged {
				changed = true
			}
			t.title, t.damaged, t.archived = curMeta.Title, curMeta.Damaged, curMeta.Archived
		}
	}
	if len(t.drafts) == 0 {
		t.drafts = nil
	}
	if changed {
		t.rev++
	}
	reply := t.replyLocked()
	t.mu.Unlock()
	removeStageFiles("", thumbs)
	return reply, nil
}

func (t *Broker) renameChat(raw string) (string, *dbus.Error) {
	var req struct {
		ID    string
		Title string
	}
	if !decodeStrictObject(raw, maxHistoryReqBytes, &req) || !validChatID(req.ID) || len(req.Title) > maxTitleInputBytes {
		return "", invalidAction()
	}
	t.histMu.Lock()
	defer t.histMu.Unlock()
	t.mu.Lock()
	allowed, store := t.chatsAllowedLocked(), t.hist
	t.mu.Unlock()
	if !allowed || store == nil {
		return "", invalidAction()
	}
	err := store.Rename(req.ID, req.Title)
	if err == history.ErrInvalid || errors.Is(err, history.ErrLocked) {
		return "", historyErr(err)
	}
	reply, derr := t.reconcileStore(store, []string{req.ID}, false, mayHaveChanged(err, true))
	if derr != nil {
		return "", derr
	}
	if err != nil {
		return "", historyErr(err)
	}
	return reply, nil
}

func (t *Broker) pinChat(raw string) (string, *dbus.Error) {
	var req struct {
		ID string
		On *bool
	}
	if !decodeStrictObject(raw, maxPinReqBytes, &req) || !validChatID(req.ID) || req.On == nil {
		return "", invalidAction()
	}
	t.histMu.Lock()
	defer t.histMu.Unlock()
	t.mu.Lock()
	allowed, store := t.chatsAllowedLocked(), t.hist
	t.mu.Unlock()
	if !allowed || store == nil {
		return "", invalidAction()
	}
	err := store.SetPinned(req.ID, *req.On)
	if err == history.ErrInvalid || errors.Is(err, history.ErrLocked) {
		return "", historyErr(err)
	}
	reply, derr := t.reconcileStore(store, []string{req.ID}, false, mayHaveChanged(err, true))
	if derr != nil {
		return "", derr
	}
	if err != nil {
		return "", historyErr(err)
	}
	return reply, nil
}

type answerReply struct {
	Text   string
	Offset int
	More   bool
}

func marshalAnswerReply(res answerReply) []byte {
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	_ = enc.Encode(res)
	return bytes.TrimSuffix(buf.Bytes(), []byte("\n"))
}

func (t *Broker) answerText(raw string) (string, *dbus.Error) {
	var req struct {
		Chat    string
		Message int
		Offset  int
	}
	if !decodeStrictObject(raw, maxAnswerReqBytes, &req) || !validChatID(req.Chat) || req.Message <= 0 || req.Offset < 0 {
		return "", invalidAction()
	}
	t.histMu.Lock()
	defer t.histMu.Unlock()
	t.mu.Lock()
	allowed, store, running := t.chatsAllowedLocked(), t.hist, 0
	if t.live != nil && t.live.chat == req.Chat {
		running = t.live.msg + 1
	}
	t.mu.Unlock()
	if !allowed || store == nil {
		return "", invalidAction()
	}
	if running != 0 && req.Message == running {
		return "", invalidAction()
	}
	text, err := t.copiedText(store, req.Chat, req.Message, req.Offset)
	if err != nil {
		return "", historyErr(err)
	}
	t.mu.Lock()
	allowed = t.chatsAllowedLocked()
	t.mu.Unlock()
	if !allowed {
		return "", invalidAction()
	}
	if req.Offset > len(text) || (req.Offset > 0 && req.Offset < len(text) && !utf8.RuneStart(text[req.Offset])) {
		return "", invalidAction()
	}
	rest := text[req.Offset:]
	part := rest[:cutUTF8(rest, answerPartBytes)]
	res := answerReply{Text: part, Offset: req.Offset + len(part), More: req.Offset+len(part) < len(text)}
	data := marshalAnswerReply(res)
	// Escaped control or quote bytes can expand a 16 KiB slice past replyLimit.
	for len(data) > replyLimit && len(part) > 0 {
		keep := cutUTF8(part, len(part)/2)
		if keep <= 0 {
			break
		}
		part = part[:keep]
		res = answerReply{Text: part, Offset: req.Offset + len(part), More: true}
		data = marshalAnswerReply(res)
	}
	if len(data) > replyLimit {
		return "", busError("HistoryError")
	}
	t.mu.Lock()
	t.copying.chat, t.copying.msg, t.copying.text = "", 0, ""
	if res.More && t.chatsAllowedLocked() {
		t.copying.chat, t.copying.msg, t.copying.text = req.Chat, req.Message, text
	}
	t.mu.Unlock()
	return string(data), nil
}

// copiedText is the text of a stored answer. A part after the first one takes it
// from what the part before left, if the conversation is still there.
func (t *Broker) copiedText(store histStore, chat string, msg, offset int) (string, error) {
	t.mu.Lock()
	held := t.copying
	t.mu.Unlock()
	if offset > 0 && held.chat == chat && held.msg == msg {
		_, err := store.Meta(chat)
		return held.text, err
	}
	_, messages, err := store.Read(chat)
	if err != nil {
		return "", err
	}
	for _, m := range messages {
		if m.ID == msg && m.Role == "assistant" {
			return m.Text, nil
		}
	}
	return "", history.ErrInvalid
}

func (t *Broker) rateAnswer(raw string) (string, *dbus.Error) {
	var req struct {
		Chat    string
		Message int
		Value   *string
	}
	if !decodeStrictObject(raw, maxRateReqBytes, &req) || !validChatID(req.Chat) || req.Message <= 0 || req.Value == nil {
		return "", invalidAction()
	}
	switch *req.Value {
	case "", "up", "down":
	default:
		return "", invalidAction()
	}
	t.histMu.Lock()
	defer t.histMu.Unlock()
	t.mu.Lock()
	allowed, store, running := t.chatsAllowedLocked(), t.hist, 0
	if t.live != nil && t.live.chat == req.Chat {
		running = t.live.msg + 1
	}
	t.mu.Unlock()
	if !allowed || store == nil {
		return "", invalidAction()
	}
	if running != 0 && req.Message == running {
		return "", invalidAction()
	}
	err := store.Rate(req.Chat, req.Message, *req.Value)
	if errors.Is(err, history.ErrInvalid) || errors.Is(err, history.ErrLocked) {
		return "", historyErr(err)
	}
	rating, haveRating := *req.Value, err == nil
	if err != nil && !errors.Is(err, history.ErrNotFound) {
		t.mu.Lock()
		viewing := t.chat == req.Chat
		t.mu.Unlock()
		if viewing {
			if _, msgs, rerr := store.Read(req.Chat); rerr == nil {
				for _, m := range msgs {
					if m.ID == req.Message && m.Role == "assistant" {
						rating, haveRating = m.Rating, true
						break
					}
				}
			}
		}
	}
	if haveRating {
		t.mu.Lock()
		if t.chatsAllowedLocked() && t.chat == req.Chat {
			t.panel.setRating(req.Message, rating)
		}
		t.mu.Unlock()
	}
	reply, derr := t.reconcileStore(store, []string{req.Chat}, false, false)
	if derr != nil {
		return "", derr
	}
	if err != nil {
		return "", historyErr(err)
	}
	return reply, nil
}

func (t *Broker) archiveChats(raw string) (string, *dbus.Error) {
	var req struct {
		IDs []string
		On  *bool
	}
	if !decodeStrictObject(raw, maxIDListReqBytes, &req) || req.On == nil {
		return "", invalidAction()
	}
	ids, ok := validateIDList(req.IDs)
	if !ok {
		return "", invalidAction()
	}
	t.histMu.Lock()
	defer t.histMu.Unlock()
	t.mu.Lock()
	allowed, store, busy := t.chatsAllowedLocked(), t.hist, t.hasLiveLocked(ids, false)
	if !allowed || store == nil {
		t.mu.Unlock()
		return "", invalidAction()
	}
	if busy {
		t.mu.Unlock()
		return "", chatBusy()
	}
	t.markMutatingLocked(ids, false)
	defer t.unmarkMutating(ids, false)
	t.mu.Unlock()
	applied := 0
	var firstErr error
	for _, id := range ids {
		err := store.SetArchived([]string{id}, *req.On)
		switch {
		case err == nil:
			applied++
		case errors.Is(err, history.ErrNotFound):
			// Another view may have deleted it already.
		default:
			if firstErr == nil {
				firstErr = err
			}
		}
		if firstErr != nil {
			break
		}
	}
	bump := applied > 0 || (firstErr != nil && mayHaveChanged(firstErr, true))
	reply, derr := t.reconcileStore(store, ids, false, bump)
	if derr != nil {
		return "", derr
	}
	if firstErr != nil {
		return "", historyErr(firstErr)
	}
	return reply, nil
}

func takeThumbs(list []internalStaged) []string {
	var paths []string
	for _, s := range list {
		if s.thumbPath != "" {
			paths = append(paths, s.thumbPath)
		}
	}
	return paths
}

func (t *Broker) viewingDeletedLocked(ids []string, deleteAll bool) bool {
	return t.chat != "" && (deleteAll || slices.Contains(ids, t.chat))
}

// deleteSignedOut carries out a deletion that was confirmed before the sign-out
// overtook it. The caller holds histMu and mu; both are released.
func (t *Broker) deleteSignedOut(ids []string, deleteAll bool) (string, *dbus.Error) {
	store := t.hist
	t.mu.Unlock()
	defer t.histMu.Unlock()
	if store == nil {
		return "", invalidAction()
	}
	store.TakeDeleted()
	err := store.Purge(ids, deleteAll)
	t.cleanupDeletedReplyStyles(store.TakeDeleted())
	if err != nil {
		return "", historyErr(err)
	}
	t.mu.Lock()
	defer t.mu.Unlock()
	return t.replyLocked(), nil
}

// deleteChats takes the request without its verb. A deletion names the broker
// run it was confirmed on, so that a broker that replaced it deletes nothing.
func (t *Broker) deleteChats(raw string, deleteAll bool) (string, *dbus.Error) {
	var ids []string
	var req struct {
		IDs []string
		Run string
	}
	if (raw != "" || !deleteAll) && !decodeStrictObject(raw, maxIDListReqBytes, &req) {
		return "", invalidAction()
	}
	if deleteAll {
		if req.IDs != nil {
			return "", invalidAction()
		}
	} else {
		var ok bool
		if ids, ok = validateIDList(req.IDs); !ok {
			return "", invalidAction()
		}
	}
	t.mu.Lock()
	run := t.run
	t.mu.Unlock()
	if req.Run != run {
		return "", busError("OtherRun")
	}
	t.histMu.Lock()
	t.mu.Lock()
	if t.signedOut {
		return t.deleteSignedOut(ids, deleteAll)
	}
	allowed, store := t.chatsAllowedLocked(), t.hist
	busy := t.hasLiveLocked(ids, deleteAll)
	viewingDeleted := t.viewingDeletedLocked(ids, deleteAll)
	if !allowed || store == nil {
		t.mu.Unlock()
		t.histMu.Unlock()
		return "", invalidAction()
	}
	if busy {
		t.mu.Unlock()
		t.histMu.Unlock()
		return "", chatBusy()
	}
	if viewingDeleted {
		t.mu.Unlock()
		t.histMu.Unlock()
		t.step("delete-voice-wait")
		t.voiceMu.Lock()
		defer t.voiceMu.Unlock()
		t.mu.Lock()
		var recDone <-chan struct{}
		stillViewing := t.viewingDeletedLocked(ids, deleteAll)
		if stillViewing && t.recDone != nil {
			t.discardClip = true
			t.recorder.RequestStop()
			recDone = t.recDone
		}
		t.mu.Unlock()
		if recDone != nil {
			<-recDone
		}
		if stillViewing && t.recorder != nil {
			t.step("delete-play-check")
			t.mu.Lock()
			stopPlay := t.viewingDeletedLocked(ids, deleteAll)
			if stopPlay {
				t.view.Playing = ""
			}
			t.mu.Unlock()
			if stopPlay {
				t.recorder.StopPlay()
			}
		}
		t.histMu.Lock()
		t.mu.Lock()
		if t.signedOut {
			return t.deleteSignedOut(ids, deleteAll)
		}
		allowed, store = t.chatsAllowedLocked(), t.hist
		busy = t.hasLiveLocked(ids, deleteAll)
		if !allowed || store == nil {
			t.mu.Unlock()
			t.histMu.Unlock()
			return "", invalidAction()
		}
		if busy {
			t.mu.Unlock()
			t.histMu.Unlock()
			return "", chatBusy()
		}
	}
	defer t.histMu.Unlock()
	t.markMutatingLocked(ids, deleteAll)
	t.dropReadsLocked(ids, deleteAll)
	defer t.unmarkMutating(ids, deleteAll)
	t.mu.Unlock()
	unkept := t.queueCopies(store, ids, deleteAll) // before the files go
	store.TakeDeleted()
	var err error
	if deleteAll {
		err = store.DeleteAll()
	} else {
		err = store.Delete(ids)
	}
	t.cleanupDeletedReplyStyles(store.TakeDeleted())
	if unkept {
		t.keepCopies()
	}
	t.mu.Lock()
	t.kickCleanLocked()
	t.mu.Unlock()
	if !mayHaveChanged(err, false) {
		return "", historyErr(err)
	}
	reply, derr := t.reconcileStore(store, ids, deleteAll, true)
	if derr != nil {
		// A sign-out may have come while the store was deleting.
		t.mu.Lock()
		signedOut := t.signedOut
		if signedOut {
			reply, derr = t.replyLocked(), nil
		}
		t.mu.Unlock()
		if !signedOut {
			return "", derr
		}
	}
	if err != nil {
		return "", historyErr(err)
	}
	return reply, nil
}

// ---- Export ----

const (
	maxExportPathBytes = 4096
	maxExportReqBytes  = maxIDListReqBytes + 6*maxExportPathBytes // the path may come escaped
	// A write or fsync on a disk that no longer answers cannot be interrupted, so
	// the end waits no longer than this. Such an export is cancelled: it opens no
	// further conversation and, when the disk answers, does not rename.
	exportStopWait = 5 * time.Second

	exportRunning = "running"
	exportDone    = "done"
	exportFailed  = "failed"
)

type exportView struct {
	State        string
	Done, Total  int
	Name, Folder string
	Damaged      int `json:",omitempty"` // conversations, said with "done" only
	// Conversations too large for the file, and the title of one. The note in
	// the file names them all; a reply has no room for that.
	Left     int    `json:",omitempty"`
	LeftName string `json:",omitempty"`
}

// exportJob is the one export, running or not yet closed. view is under mu. The
// counts are not, so that the store never waits to report them.
type exportJob struct {
	view        exportView // Done and Total are not kept here
	done, total atomic.Int64
	cancel      context.CancelFunc
	ended       chan struct{} // closed when the store has returned
}

type exportReply struct {
	trialView
	Export *exportView `json:",omitempty"`
}

// exportViewLocked is nil after sign-out: the export is of the account that left.
func (t *Broker) exportViewLocked() *exportView {
	job := t.export
	if job == nil || t.signedOut {
		return nil
	}
	v := job.view
	v.Done = int(job.done.Load()) // before the total, which is written first
	v.Total = int(job.total.Load())
	return &v
}

// exportReplyLocked does not escape HTML, which would make the longest path too
// long for a reply.
func (t *Broker) exportReplyLocked() string {
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	_ = enc.Encode(exportReply{t.copyView(), t.exportViewLocked()})
	return string(bytes.TrimSuffix(buf.Bytes(), []byte("\n")))
}

// validExportPath wants the path of a file. What is there is up to the store.
func validExportPath(path string) bool {
	if len(path) > maxExportPathBytes || !filepath.IsAbs(path) || !utf8.ValidString(path) ||
		strings.IndexFunc(path, unicode.IsControl) >= 0 || strings.HasSuffix(path, "/") {
		return false
	}
	name := filepath.Base(path)
	return name != "." && name != ".."
}

// startExport answers at once. The store writes without a lock of the broker.
func (t *Broker) startExport(raw string) (string, *dbus.Error) {
	var req struct {
		IDs, All     json.RawMessage // raw, so that a null is not taken for an absent field
		Format, Path string
	}
	if !decodeStrictObject(raw, maxExportReqBytes, &req) || !validExportPath(req.Path) {
		return "", invalidAction()
	}
	var ids []string // nil is all
	switch {
	case req.IDs == nil && string(req.All) == "true":
	case req.IDs != nil && req.All == nil:
		var list []string
		if json.Unmarshal(req.IDs, &list) != nil {
			return "", invalidAction()
		}
		var ok bool
		if ids, ok = validateIDList(list); !ok || len(ids) != len(list) {
			return "", invalidAction()
		}
	default:
		return "", invalidAction()
	}
	if req.Format != "zip" && (req.Format != "md" || len(ids) != 1) {
		return "", invalidAction()
	}

	t.histMu.Lock()
	defer t.histMu.Unlock()
	t.mu.Lock()
	allowed, store := t.chatsAllowedLocked(), t.hist
	t.mu.Unlock()
	if !allowed || store == nil {
		return "", invalidAction()
	}
	total := len(ids)
	if ids == nil {
		page, err := store.List(history.Query{Limit: 1})
		if err != nil {
			return "", historyErr(err)
		}
		total = page.Total
	}
	t.mu.Lock()
	defer t.mu.Unlock()
	if !t.chatsAllowedLocked() {
		return "", invalidAction()
	}
	if t.export != nil && t.export.view.State == exportRunning {
		return "", chatBusy()
	}
	ctx, cancel := context.WithCancel(context.Background())
	job := &exportJob{
		view:   exportView{State: exportRunning, Name: filepath.Base(req.Path), Folder: filepath.Dir(req.Path)},
		cancel: cancel,
		ended:  make(chan struct{}),
	}
	job.total.Store(int64(total))
	t.export = job
	reply := t.exportReplyLocked()
	go t.runExport(ctx, job, func() (history.ZipReport, error) {
		if req.Format == "md" {
			damaged, err := store.ExportMarkdown(ctx, ids[0], req.Path)
			return history.ZipReport{Damaged: damaged}, err
		}
		return store.ExportZip(ctx, ids, req.Path, func(done, total int) {
			job.total.Store(int64(total))
			job.done.Store(int64(done))
		})
	})
	return reply, nil
}

func (t *Broker) runExport(ctx context.Context, job *exportJob, write func() (history.ZipReport, error)) {
	report, err := write()
	t.step("export-written")
	t.mu.Lock()
	stopped := ctx.Err() != nil // under mu, so that an accepted cancel is seen
	job.cancel()
	t.touchLocked()
	switch {
	case err == nil: // the file is there, even if a stop came too late
		job.done.Store(job.total.Load())
		job.view.State, job.view.Damaged = exportDone, report.Damaged
		if job.view.Left = len(report.Left); job.view.Left > 0 {
			job.view.LeftName = report.Left[0]
		}
	case !stopped:
		job.view.State = exportFailed
	case t.export == job:
		t.export = nil
	}
	t.mu.Unlock()
	close(job.ended)
	t.step("export-ended")
}

// stopExport is "export-cancel", or with forget "export-close".
func (t *Broker) stopExport(forget bool) (string, *dbus.Error) {
	t.mu.Lock()
	defer t.mu.Unlock()
	if !t.chatsAllowedLocked() {
		return "", invalidAction()
	}
	switch {
	case !forget:
		t.cancelExportLocked()
	case t.export != nil && t.export.view.State != exportRunning:
		t.export = nil
	}
	return t.exportReplyLocked(), nil
}

func (t *Broker) cancelExportLocked() {
	if t.export != nil {
		t.export.cancel()
	}
}

// endExport stops the export and waits for the store to leave it. The caller
// holds histMu, so that no other one starts, and not mu, which the export needs.
func (t *Broker) endExport() {
	t.mu.Lock()
	job, wait := t.export, t.exportGrace
	t.cancelExportLocked()
	t.mu.Unlock()
	if job == nil {
		return
	}
	if wait == 0 {
		wait = exportStopWait
	}
	t.step("export-wait")
	select {
	case <-job.ended:
	case <-time.After(wait):
	}
	t.mu.Lock()
	defer t.mu.Unlock()
	if t.export == job { // one that hangs is waited for once
		t.export = nil
	}
}
