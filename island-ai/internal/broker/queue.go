package broker

import (
	"bytes"
	"encoding/json"
	"slices"

	"github.com/godbus/dbus/v5"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/pref"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/worker"
)

type queueRow struct {
	Token string
	Text  string   `json:",omitempty"`
	Files int      `json:",omitempty"`
	Names []string `json:",omitempty"`
}
type waitingMessage struct {
	token, text, quickAction string
	replyStyle               pref.ReplyStyle
	items                    []internalStaged
}
type messageQueue struct {
	chat                             string
	view                             int
	messages                         []waitingMessage
	held, starting, dirty, sentEmpty bool
}

func (t *Broker) queueHereLocked() bool {
	q := &t.queue
	return q.chat == t.chat && (q.chat != "" || q.view == t.viewNo)
}

func (t *Broker) queueRowsLocked(full bool) []queueRow {
	rows := make([]queueRow, 0, len(t.queue.messages))
	for _, m := range t.queue.messages {
		r := queueRow{Token: m.token, Files: len(m.items)}
		if full {
			r.Text = m.text
			for _, s := range m.items {
				r.Names = append(r.Names, s.meta.Name)
			}
		}
		rows = append(rows, r)
	}
	return rows
}

// Keep the head until delivery so an opening failure can leave it held.
func (t *Broker) holdQueueLocked() {
	if len(t.queue.messages) > 0 {
		t.queue.held, t.queue.starting = true, false
	}
}

func (t *Broker) clearQueueLocked() []string {
	var paths []string
	for _, m := range t.queue.messages {
		paths = append(paths, takeThumbs(m.items)...)
	}
	t.queue = messageQueue{}
	return paths
}

func marshalView(v trialView) []byte {
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	_ = enc.Encode(v)
	return bytes.TrimSuffix(buf.Bytes(), []byte("\n"))
}

func (t *Broker) openingTurnLocked() *pendingTurn {
	if t.pending != nil {
		return t.pending
	}
	if t.live != nil && t.live.asked != nil {
		return t.live.asked.p
	}
	return nil
}

// Exclude files owned by an opening turn regardless of their position in staged.
func (t *Broker) queueableStagedLocked() []internalStaged {
	p := t.openingTurnLocked()
	if p == nil || p.queued || len(p.ids) == 0 {
		return t.staged
	}
	owned := make(map[string]bool, len(p.ids))
	for _, id := range p.ids {
		owned[id] = true
	}
	out := make([]internalStaged, 0, len(t.staged))
	for _, s := range t.staged {
		if !owned[s.meta.ID] {
			out = append(out, s)
		}
	}
	return out
}

func (t *Broker) turnItemsLocked(p *pendingTurn, take bool) []internalStaged {
	if !p.queued {
		return t.stagedLocked(p.ids, take)
	}
	q := &t.queue
	if len(q.messages) == 0 || q.messages[0].token != p.token {
		return nil
	}
	items := q.messages[0].items
	if take {
		q.messages = slices.Delete(q.messages, 0, 1)
		q.starting, q.dirty, q.sentEmpty = false, true, false
		if len(q.messages) == 0 {
			q.held = false
		}
	}
	return items
}

func (t *Broker) queueReplyLocked(dropped *queueRow) string {
	v := t.copyView()
	rows := t.queueRowsLocked(true)
	v.Queue = &rows
	v.Dropped = dropped
	data := marshalView(v)
	if len(data) > replyLimit {
		rows = t.queueRowsLocked(false)
		data = marshalView(v)
	}
	if len(data) > replyLimit && dropped != nil {
		v.Queue = nil
		data = marshalView(v)
	} else {
		t.queue.dirty = false
	}
	return string(data)
}

func (t *Broker) canQueueLocked(req turnRequest) bool {
	q := &t.queue
	if !t.records || t.hist == nil || t.workerGone || t.signedOut || t.offLocked() ||
		t.screenLocked || t.view.Recording != nil || t.editing != nil || t.startAfresh ||
		(t.sup != nil && t.sup.stopped) || t.accessLocked() != "open" ||
		t.isMutatingLocked(t.chat) || t.full(t.view.Used) ||
		req.Token == "" || req.After == "" || req.Token == req.After || req.Token == t.turn.Token ||
		(len(q.messages) > 0 && !t.queueHereLocked()) {
		return false
	}
	var turnChat string
	var turnView int
	var turnNew bool
	switch req.After {
	case t.turn.Token:
		turnChat, turnView, turnNew = t.turnChat, t.turnView, t.turnNew
	case t.prevTurn:
		if t.prevTurn == "" {
			return false
		}
		turnChat, turnView, turnNew = t.prevTurnChat, t.prevTurnView, t.prevTurnNew
	default:
		return false
	}
	if req.Chat != t.chat && (req.Chat != "" || !turnNew || turnView != t.viewNo) {
		return false
	}
	for _, m := range q.messages {
		if m.token == req.Token {
			return false
		}
	}
	if t.live != nil {
		if t.view.State != "streaming" && t.view.State != "connecting" {
			return false
		}
		if a := t.live.asked; a != nil {
			return a.p.chat == t.chat && (a.p.chat != "" || a.p.view == t.viewNo)
		}
		return t.live.chat == t.chat
	}
	if p := t.pending; p != nil {
		if t.view.State != "connecting" {
			return false
		}
		return p.chat == t.chat && (p.chat != "" || p.view == t.viewNo)
	}
	if (t.view.State != "ready" && t.view.State != "idle") || t.pendingModel || t.pendingReset {
		return false
	}
	return turnChat == t.chat && (t.chat != "" || turnView == t.viewNo)
}

func (t *Broker) enqueueLocked(req turnRequest, replyStyle pref.ReplyStyle, items []internalStaged) (string, *dbus.Error) {
	q := &t.queue
	if len(q.messages) >= 5 {
		return t.rejectTurnLocked("QueueFull")
	}
	if len(q.messages) == 0 {
		*q = messageQueue{chat: t.chat, view: t.viewNo}
	}
	q.messages = append(q.messages, waitingMessage{req.Token, req.Text, req.QuickAction, replyStyle, slices.Clone(items)})
	q.dirty, q.sentEmpty = true, false
	if len(items) > 0 {
		taken := make(map[string]bool, len(items))
		for _, s := range items {
			taken[s.meta.ID] = true
		}
		rest := make([]internalStaged, 0, len(t.staged)-len(items))
		for _, s := range t.staged {
			if !taken[s.meta.ID] {
				rest = append(rest, s)
			}
		}
		t.staged = rest
		t.rebuildItemsLocked()
	}
	if t.pending == nil && t.live == nil {
		if !q.held && t.turnDone && t.canSendLocked() {
			return t.startQueueLocked()
		}
		q.held = true
	}
	reply := t.queueReplyLocked(nil)
	t.mu.Unlock()
	return reply, nil
}

func (t *Broker) startQueueLocked() (string, *dbus.Error) {
	q := &t.queue
	q.starting, q.held = true, false
	m := q.messages[0]
	return t.beginTurnLocked(m.token, m.text, m.quickAction, m.replyStyle, true)
}

func (t *Broker) sendQueue() (string, *dbus.Error) {
	t.mu.Lock()
	if !t.queueHereLocked() || !t.queue.held || t.queue.starting || len(t.queue.messages) == 0 || t.screenLocked || t.editing != nil || !t.canSendLocked() {
		return t.rejectTurnLocked("InvalidTurn")
	}
	return t.startQueueLocked()
}

func (t *Broker) dropQueue(token string) (string, *dbus.Error) {
	t.mu.Lock()
	defer t.mu.Unlock()
	q := &t.queue
	if t.queueHereLocked() {
		for i, m := range q.messages {
			if token != m.token || i == 0 && q.starting {
				continue
			}
			if t.editing != nil || t.draftCountLocked(t.chat)+len(m.items) > worker.MaxItems {
				return "", busError("QueueNoRoom")
			}
			t.staged = append(t.staged, m.items...)
			t.rebuildItemsLocked()
			q.messages = slices.Delete(q.messages, i, i+1)
			q.dirty, q.sentEmpty = true, false
			if len(q.messages) == 0 {
				q.held = false
			}
			return t.queueReplyLocked(&queueRow{Token: token, Text: m.text}), nil
		}
	}
	return "", busError("QueueGone")
}
