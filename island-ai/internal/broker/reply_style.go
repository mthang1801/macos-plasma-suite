package broker

import (
	"bytes"
	"encoding/json"
	"io"
	"slices"
	"strings"
	"unicode/utf8"

	"github.com/godbus/dbus/v5"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/pref"
)

type replyStyleReply struct {
	Chat  string
	Style pref.ReplyStyle
}

func resolveReplyStyle(style pref.ReplyStyle) string {
	switch style.Kind {
	case pref.ReplyStyleConcise:
		return "Trả lời ngắn gọn, đúng trọng tâm."
	case pref.ReplyStyleDetailed:
		return "Trả lời chi tiết, rõ ràng, có cấu trúc."
	case pref.ReplyStyleProfessional:
		return "Trả lời chuyên nghiệp, lịch sự, mạch lạc."
	case pref.ReplyStyleDeveloper:
		return "Trả lời kỹ thuật, chính xác, ưu tiên code."
	case pref.ReplyStyleCustom:
		return style.Prompt
	default:
		return ""
	}
}

func composedPromptParts(style, qa, text string) [3]string {
	if qa == style {
		qa = ""
	}
	return [3]string{style, qa, text}
}

func formatComposedPrompt(style, qa, text string) string {
	var out string
	for _, part := range composedPromptParts(style, qa, text) {
		if part == "" {
			continue
		}
		if out != "" {
			out += "\n\n"
		}
		out += part
	}
	return out
}

func composedPromptLen(style, qa, text string) int {
	total := 0
	for _, part := range composedPromptParts(style, qa, text) {
		if part == "" {
			continue
		}
		if total > 0 {
			total += 2
		}
		total += len(part)
	}
	return total
}

// decodeExactObject parses a single JSON object allowing only exact-case field names
// in allowed, with no duplicate keys and no trailing tokens.
func decodeExactObject(raw string, limit int, allowed ...string) (map[string]json.RawMessage, bool) {
	if len(raw) == 0 || (limit > 0 && len(raw) > limit) || !utf8.ValidString(raw) {
		return nil, false
	}
	trimmed := strings.TrimSpace(raw)
	if !strings.HasPrefix(trimmed, "{") {
		return nil, false
	}
	dec := json.NewDecoder(strings.NewReader(trimmed))
	tok, err := dec.Token()
	if err != nil || tok != json.Delim('{') {
		return nil, false
	}
	fields := make(map[string]json.RawMessage, len(allowed))
	for dec.More() {
		keyTok, err := dec.Token()
		if err != nil {
			return nil, false
		}
		key, ok := keyTok.(string)
		if !ok || !slices.Contains(allowed, key) {
			return nil, false
		}
		if _, dup := fields[key]; dup {
			return nil, false
		}
		var val json.RawMessage
		if err := dec.Decode(&val); err != nil {
			return nil, false
		}
		fields[key] = val
	}
	endTok, err := dec.Token()
	if err != nil || endTok != json.Delim('}') {
		return nil, false
	}
	if _, err := dec.Token(); err != io.EOF {
		return nil, false
	}
	return fields, true
}

func decodeJSONString(raw json.RawMessage) (string, bool) {
	v := bytes.TrimSpace(raw)
	if len(v) == 0 || v[0] != '"' {
		return "", false
	}
	var s string
	if json.Unmarshal(v, &s) != nil {
		return "", false
	}
	return s, true
}

func marshalReplyStyle(chat string, style pref.ReplyStyle) (string, *dbus.Error) {
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(replyStyleReply{Chat: chat, Style: style}); err != nil {
		return "", invalidAction()
	}
	data := bytes.TrimSuffix(buf.Bytes(), []byte("\n"))
	if len(data) > replyLimit {
		return "", invalidAction()
	}
	return string(data), nil
}

func (t *Broker) replyStyleTargetLocked(chat string) (histStore, string, bool) {
	if !t.chatsAllowedLocked() || t.desk == nil || t.offLocked() || t.closing || t.prefDir == "" || chat != t.chat {
		return nil, "", false
	}
	return t.hist, t.prefDir, true
}

func (t *Broker) getReplyStyle(raw string) (string, *dbus.Error) {
	fields, ok := decodeExactObject(raw, maxAnswerReqBytes, "Chat")
	if !ok {
		return "", invalidAction()
	}
	chat, ok := decodeJSONString(fields["Chat"])
	if !ok || !validChatID(chat) {
		return "", invalidAction()
	}
	t.histMu.Lock()
	defer t.histMu.Unlock()
	t.mu.Lock()
	store, dir, ok := t.replyStyleTargetLocked(chat)
	t.mu.Unlock()
	if !ok || store == nil {
		return "", invalidAction()
	}
	if _, err := store.Meta(chat); err != nil {
		return "", invalidAction()
	}
	t.prefMu.Lock()
	style, err := pref.LoadReplyStyle(dir, chat)
	t.prefMu.Unlock()
	if err != nil {
		return "", invalidAction()
	}
	t.mu.Lock()
	_, _, stillOK := t.replyStyleTargetLocked(chat)
	t.mu.Unlock()
	if !stillOK {
		return "", invalidAction()
	}
	return marshalReplyStyle(chat, style)
}

func (t *Broker) setReplyStyle(raw string) (string, *dbus.Error) {
	fields, ok := decodeExactObject(raw, min(replyLimit, pref.MaxReplyStyleFileBytes), "Chat", "Style")
	if !ok {
		return "", invalidAction()
	}
	chat, ok := decodeJSONString(fields["Chat"])
	rawStyle, hasStyle := fields["Style"]
	if !ok || !validChatID(chat) || !hasStyle {
		return "", invalidAction()
	}
	style, err := pref.DecodeReplyStyle(rawStyle)
	if err != nil {
		return "", invalidAction()
	}
	t.histMu.Lock()
	defer t.histMu.Unlock()
	t.mu.Lock()
	store, dir, ok := t.replyStyleTargetLocked(chat)
	t.mu.Unlock()
	if !ok || store == nil {
		return "", invalidAction()
	}
	if _, err := store.Meta(chat); err != nil {
		return "", invalidAction()
	}
	t.prefMu.Lock()
	saved, err := pref.SaveReplyStyle(dir, chat, style)
	t.prefMu.Unlock()
	if err != nil {
		return "", invalidAction()
	}
	t.mu.Lock()
	_, _, stillOK := t.replyStyleTargetLocked(chat)
	t.mu.Unlock()
	if !stillOK {
		return "", invalidAction()
	}
	return marshalReplyStyle(chat, saved)
}

// saveFirstTurnStyle persists a non-default style once the first turn of a new chat is delivered.
// Failures are logged with a fixed word and never block or fail the live turn.
// Caller holds histMu and not mu.
func (t *Broker) saveFirstTurnStyle(chat string, style pref.ReplyStyle) {
	t.mu.Lock()
	ok := t.desk != nil && !t.signedOut && !t.offLocked() && !t.closing && t.prefDir != ""
	dir := t.prefDir
	t.mu.Unlock()
	if !ok {
		return
	}
	t.prefMu.Lock()
	_, err := pref.SaveReplyStyle(dir, chat, style)
	t.prefMu.Unlock()
	if err != nil {
		t.log("reply-style=save-failed")
	}
}

// cleanupDeletedReplyStyles removes regular stored style files for active-profile
// chats actually removed from history, logging a fixed non-secret code on failure.
// Caller holds histMu and not mu.
func (t *Broker) cleanupDeletedReplyStyles(ids []string) {
	if len(ids) == 0 {
		return
	}
	t.mu.Lock()
	ok := t.desk != nil && t.prefDir != ""
	dir := t.prefDir
	t.mu.Unlock()
	if !ok {
		return
	}
	failed := false
	t.prefMu.Lock()
	for _, id := range ids {
		if err := pref.DeleteReplyStyle(dir, id); err != nil {
			failed = true
		}
	}
	t.prefMu.Unlock()
	if failed {
		t.log("reply-style=cleanup-failed")
	}
}
