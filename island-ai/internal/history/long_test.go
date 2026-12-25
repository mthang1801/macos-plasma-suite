package history

import (
	"context"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"unicode/utf8"
)

// longest is an answer of exactly 512 KiB with what grows or could break a line.
func longest() string {
	const piece = "Câu trả lời dài \"có dấu\" \\ <&> \u2028\n```\n\x01```\n"
	s := strings.Repeat(piece, 512<<10/len(piece))
	return s + strings.Repeat("x", 512<<10-len(s))
}

func TestLongestAnswerRoundTrip(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	text := longest()
	if len(text) != 512<<10 || !utf8.ValidString(text) {
		t.Fatal(len(text))
	}
	chat, _ := ask(t, s, "", "dài")
	if _, err := s.EndTurn(chat, Message{Text: text, Millis: 1, Status: "limit"}); err != nil {
		t.Fatal(err)
	}
	ask(t, s, chat, "Tiếp tục")
	reply(t, s, chat, "hết")
	for range 2 {
		meta, msgs := read(t, s, chat)
		if meta.Damaged || len(msgs) != 4 || msgs[1].Text != text || msgs[1].Status != "limit" || msgs[3].Text != "hết" {
			t.Fatalf("damaged %v, %d messages", meta.Damaged, len(msgs))
		}
		closeStore(t, s)
		s = open(t, dir, c)
	}
	// One byte more is refused.
	ask(t, s, chat, "nữa")
	if _, err := s.EndTurn(chat, Message{Text: text + "!", Status: "done"}); err != ErrInvalid {
		t.Fatal(err)
	}
}

// Lines as version 1 wrote them when an answer had at most 32 KiB.
func TestOldFileStillOpens(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	closeStore(t, open(t, dir, c))
	id := strings.Repeat("a", 32)
	old := strings.Repeat("x", 32<<10)
	put(t, filepath.Join(profileDir(t, dir), "chats", id+".jsonl"), []byte(
		`{"v":1,"seq":1,"at":"2026-12-23T09:00:00Z","type":"chat","title":"cuộc cũ"}`+"\n"+
			`{"v":1,"seq":2,"at":"2026-12-23T09:00:00Z","type":"user","text":"hỏi","model":"gemini-pro","effort":"high"}`+"\n"+
			`{"v":1,"seq":4,"at":"2026-12-23T09:00:01Z","type":"session","worker":"w","acp":"s"}`+"\n"+
			`{"v":1,"seq":3,"at":"2026-12-23T09:00:08Z","type":"answer","text":"`+old+`","millis":8000,"status":"done"}`+"\n"+
			`{"v":1,"seq":5,"at":"2026-12-23T09:01:00Z","type":"user","text":"nữa"}`+"\n"+
			`{"v":1,"seq":6,"at":"2026-12-23T09:01:02Z","type":"answer","text":"dở","millis":2000,"status":"stopped"}`+"\n"+
			`{"v":1,"seq":7,"at":"2026-12-23T09:02:00Z","type":"rate","msg":3,"value":"up"}`+"\n"))
	s := open(t, dir, c)
	meta, msgs := read(t, s, id)
	if meta.Damaged || meta.Title != "cuộc cũ" || len(msgs) != 4 {
		t.Fatalf("%+v, %d messages", meta, len(msgs))
	}
	if msgs[1].Text != old || msgs[1].Status != "done" || msgs[1].Rating != "up" || msgs[3].Status != "stopped" {
		t.Fatalf("answers %q %q %q", msgs[1].Status, msgs[1].Rating, msgs[3].Status)
	}
}

func TestExportSaysThatAnAnswerWasCut(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	chat, _ := ask(t, s, "", "dài")
	if _, err := s.EndTurn(chat, Message{Text: "phần đầu", Status: "limit"}); err != nil {
		t.Fatal(err)
	}
	out := filepath.Join(t.TempDir(), "a.md")
	if _, err := s.ExportMarkdown(context.Background(), chat, out); err != nil {
		t.Fatal(err)
	}
	if got := string(contents(t, out)); !strings.HasSuffix(got, "phần đầu\n\n*Câu trả lời quá dài nên đã dừng.*\n") {
		t.Fatalf("%q", got)
	}
}

// One conversation whose file is too large to be read is left out of a zip and
// named in it; the others are delivered.
func TestZipSkipsOversized(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	good, _ := ask(t, s, "", "cuộc còn đọc được")
	reply(t, s, good, "trả lời")
	big, _ := ask(t, s, "", "cuộc quá lớn")
	reply(t, s, big, "x")
	grow := func(path string) {
		t.Helper()
		if err := os.Truncate(path, maxChat+1); err != nil {
			t.Fatal(err)
		}
	}
	grow(chatPath(t, dir, big))
	for _, when := range []string{"grown while open", "found so at the start"} {
		out := filepath.Join(t.TempDir(), "all.zip")
		var done int
		report, err := s.ExportZip(context.Background(), []string{big, good}, out, func(n, _ int) { done = n })
		if err != nil {
			t.Fatal(when, err)
		}
		if !slices.Equal(report.Left, []string{"cuộc quá lớn"}) || report.Damaged != 0 || done != 2 {
			t.Fatalf("%s: %+v, %d done", when, report, done)
		}
		files := readZip(t, out)
		var note, chat string
		for name, f := range files {
			if name == "Chưa tải được.md" {
				note = f.body
			} else {
				chat = name
			}
		}
		if len(files) != 2 || !strings.Contains(chat, "cuộc còn đọc được") || !strings.Contains(note, "- cuộc quá lớn\n") {
			t.Fatalf("%s: %d files, note %q", when, len(files), note)
		}
		// Alone it is the note only, and still a download that tells why.
		report, err = s.ExportZip(context.Background(), []string{big}, out, nil)
		if err != nil || len(report.Left) != 1 || len(readZip(t, out)) != 1 {
			t.Fatal(when, report, err)
		}
		closeStore(t, s)
		s = open(t, dir, c)
	}
}

func TestRefusedAnswerIsStoredAndExported(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	chat, _ := ask(t, s, "", "hỏi")
	if _, err := s.EndTurn(chat, Message{Text: "phần đầu", Status: "refused"}); err != nil {
		t.Fatal(err)
	}
	closeStore(t, s)
	s = open(t, dir, c)
	if _, msgs := read(t, s, chat); msgs[len(msgs)-1].Status != "refused" {
		t.Fatal(msgs[len(msgs)-1].Status)
	}
	out := filepath.Join(t.TempDir(), "a.md")
	if _, err := s.ExportMarkdown(context.Background(), chat, out); err != nil {
		t.Fatal(err)
	}
	if got := string(contents(t, out)); !strings.HasSuffix(got, "phần đầu\n\n*Gemini từ chối trả lời.*\n") {
		t.Fatalf("%q", got)
	}
}
