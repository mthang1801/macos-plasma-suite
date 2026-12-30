package history

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestAnswerModelPerTurnRead(t *testing.T) {
	dir := t.TempDir()
	c := newClock()
	s := open(t, dir, c)

	chat, _, err := s.BeginTurn("", "", "", "câu cũ không có model", nil)
	if err != nil {
		t.Fatalf("BeginTurn legacy: %v", err)
	}
	if _, err := s.EndTurn(chat, Message{Text: "đáp cũ", Millis: 1000, Status: "done"}); err != nil {
		t.Fatalf("EndTurn legacy: %v", err)
	}

	c.add(time.Second)
	_, q2, err := s.BeginTurn(chat, "claude-sonnet-4.6", "high", "hỏi claude", nil)
	if err != nil {
		t.Fatalf("BeginTurn claude: %v", err)
	}
	if _, err := s.EndTurn(chat, Message{Text: "đáp claude", Millis: 2000, Status: "done"}); err != nil {
		t.Fatalf("EndTurn claude: %v", err)
	}

	c.add(time.Second)
	if _, _, err := s.BeginTurn(chat, "gemini-4-neon", "medium", "hỏi neon", nil); err != nil {
		t.Fatalf("BeginTurn neon: %v", err)
	}
	if _, err := s.EndTurn(chat, Message{Text: "đáp neon", Millis: 3000, Status: "done"}); err != nil {
		t.Fatalf("EndTurn neon: %v", err)
	}

	// A later legacy record without a model must stay empty rather than inherit the prior turn.
	c.add(time.Second)
	if _, _, err := s.BeginTurn(chat, "", "", "câu cũ sau", nil); err != nil {
		t.Fatalf("BeginTurn legacy-after: %v", err)
	}
	if _, err := s.EndTurn(chat, Message{Text: "đáp cũ 2", Millis: 1500, Status: "done"}); err != nil {
		t.Fatalf("EndTurn legacy-after: %v", err)
	}

	c.add(time.Second)
	if _, _, err := s.BeginEdit(chat, "claude-opus-5.1", "high", "sửa câu claude", nil, q2); err != nil {
		t.Fatalf("BeginEdit opus: %v", err)
	}
	if _, err := s.EndTurn(chat, Message{Text: "đáp opus", Millis: 2500, Status: "done"}); err != nil {
		t.Fatalf("EndTurn opus: %v", err)
	}

	c.add(time.Second)
	if _, _, err := s.BeginTurn(chat, "claude-sonnet-4.6", "medium", "câu bị ngắt", nil); err != nil {
		t.Fatalf("BeginTurn interrupted: %v", err)
	}

	closeStore(t, s)
	s2 := open(t, dir, c)
	_, msgs, err := s2.Read(chat)
	if err != nil {
		t.Fatalf("Read after reopen: %v", err)
	}

	// Round-trip through JSON so RED compiles before Message.Model exists.
	raw, err := json.Marshal(msgs)
	if err != nil {
		t.Fatalf("marshal messages: %v", err)
	}
	var decoded []struct {
		ID     int
		Role   string
		Text   string
		Status string
		Model  string
	}
	if err := json.Unmarshal(raw, &decoded); err != nil {
		t.Fatalf("unmarshal messages: %v", err)
	}

	type wantAnswer struct {
		status string
		model  string
	}
	want := []wantAnswer{
		{status: "done", model: ""},
		{status: "done", model: "claude-sonnet-4.6"},
		{status: "done", model: "gemini-4-neon"},
		{status: "done", model: ""},
		{status: "done", model: "claude-opus-5.1"},
		{status: "interrupted", model: "claude-sonnet-4.6"},
	}
	var got []wantAnswer
	for _, m := range decoded {
		if m.Role == "assistant" {
			got = append(got, wantAnswer{status: m.Status, model: m.Model})
		}
	}
	if len(got) != len(want) {
		t.Fatalf("assistant count = %d (%+v), want %d", len(got), got, len(want))
	}
	for i := range want {
		if got[i] != want[i] {
			t.Errorf("answer[%d] = %+v, want %+v", i, got[i], want[i])
		}
	}
}

func TestAnswerModelSanitizationAndQuestionSourceOfTruth(t *testing.T) {
	dir := t.TempDir()
	c := newClock()
	s := open(t, dir, c)

	turns := []struct {
		model, q, a string
	}{
		{"claude-sonnet-4.6", "hỏi claude", "đáp claude"},
		{"", "câu legacy", "đáp legacy"},
		{"evil-model", "id lạ", "đáp 1"},
		{"claude-haiku-4.5", "haiku lạ", "đáp 2"},
		{"gemini-", "rỗng sau dấu gạch", "đáp 3"},
		{"claude-sonnet-4.6\n", "xuống dòng", "đáp 4"},
		{"gemini-" + strings.Repeat("a", 125), "quá dài", "đáp 5"},
		{"claude-opus-5.1", "hỏi opus", "đáp opus"},
	}
	chat := ""
	for i, tc := range turns {
		if i > 0 {
			c.add(time.Second)
		}
		var err error
		chat, _, err = s.BeginTurn(chat, tc.model, "high", tc.q, nil)
		if err != nil {
			t.Fatalf("BeginTurn[%d]: %v", i, err)
		}
		if _, err := s.EndTurn(chat, Message{Text: tc.a, Millis: 1000, Status: "done"}); err != nil {
			t.Fatalf("EndTurn[%d]: %v", i, err)
		}
	}
	closeStore(t, s)

	// Inject model fields onto stored answer lines: answers must never override or inject over their question.
	path := filepath.Join(profileDir(t, dir), "chats", chat+".jsonl")
	raw, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("ReadFile: %v", err)
	}
	overrides := map[int]string{
		0: "gemini-4-neon",
		1: "claude-sonnet-4.6",
		7: "evil-override",
	}
	lines := strings.Split(strings.TrimSuffix(string(raw), "\n"), "\n")
	ansIdx := 0
	for i, line := range lines {
		var rec map[string]any
		if err := json.Unmarshal([]byte(line), &rec); err != nil {
			t.Fatalf("unmarshal line %d: %v", i, err)
		}
		if rec["type"] == "answer" {
			if m, ok := overrides[ansIdx]; ok {
				rec["model"] = m
				b, err := json.Marshal(rec)
				if err != nil {
					t.Fatalf("marshal line %d: %v", i, err)
				}
				lines[i] = string(b)
			}
			ansIdx++
		}
	}
	if err := os.WriteFile(path, []byte(strings.Join(lines, "\n")+"\n"), 0o600); err != nil {
		t.Fatalf("WriteFile: %v", err)
	}

	s2 := open(t, dir, c)
	_, msgs, err := s2.Read(chat)
	if err != nil {
		t.Fatalf("Read after tamper: %v", err)
	}
	want := []string{"claude-sonnet-4.6", "", "", "", "", "", "", "claude-opus-5.1"}
	var got []string
	for _, m := range msgs {
		if m.Role == "assistant" {
			got = append(got, m.Model)
		}
	}
	if len(got) != len(want) {
		t.Fatalf("assistant count = %d (%v), want %d", len(got), got, len(want))
	}
	for i := range want {
		if got[i] != want[i] {
			t.Errorf("answer[%d].Model = %q, want %q", i, got[i], want[i])
		}
	}
}
