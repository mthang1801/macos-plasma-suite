package history

import (
	"archive/zip"
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"math/rand/v2"
	"os"
	"path/filepath"
	"runtime"
	"runtime/debug"
	"slices"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"
	"unicode"
	"unicode/utf8"
)

func useZone(t *testing.T, name string) *time.Location {
	t.Helper()
	loc, err := time.LoadLocation(name)
	if err != nil {
		t.Fatal(err)
	}
	old := time.Local
	time.Local = loc
	t.Cleanup(func() { time.Local = old })
	return loc
}

func readZip(t *testing.T, path string) map[string]struct {
	hdr  zip.FileHeader
	body string
} {
	t.Helper()
	zr, err := zip.OpenReader(path)
	if err != nil {
		t.Fatalf("OpenReader: %v", err)
	}
	defer zr.Close()
	out := make(map[string]struct {
		hdr  zip.FileHeader
		body string
	}, len(zr.File))
	for _, f := range zr.File {
		if _, dup := out[f.Name]; dup {
			t.Fatalf("duplicate zip entry %q", f.Name)
		}
		rc, err := f.Open()
		if err != nil {
			t.Fatalf("open %q: %v", f.Name, err)
		}
		data, err := io.ReadAll(rc)
		rc.Close()
		if err != nil {
			t.Fatalf("read %q: %v", f.Name, err)
		}
		out[f.Name] = struct {
			hdr  zip.FileHeader
			body string
		}{f.FileHeader, string(data)}
	}
	return out
}

func assertNoTemps(t *testing.T, dir string) {
	t.Helper()
	entries, err := os.ReadDir(dir)
	if err != nil {
		t.Fatal(err)
	}
	for _, e := range entries {
		if strings.HasPrefix(e.Name(), ".") && strings.HasSuffix(e.Name(), ".tmp") {
			t.Errorf("leftover temp file %q in %s", e.Name(), dir)
		}
	}
}

// repeatedText gives the same answer every time; deflate shrinks it to almost nothing.
func repeatedText(size int) func() string {
	answer := strings.ToValidUTF8(strings.Repeat(paragraph, size/len(paragraph)+1)[:size], "")
	return func() string { return answer }
}

// randomText gives new printable text every time, a quarter of it Vietnamese
// letters, that deflate cannot shorten by much.
func randomText(size int) func() string {
	rng := rand.New(rand.NewPCG(11, 2026))
	viet := []rune("ăâđêôơưáàảãạắằẳẵặấầẩẫậéèẻẽẹếềểễệíìỉĩịóòỏõọốồổỗộớờởỡợúùủũụứừửữựýỳỷỹỵĂÂĐÊÔƠƯ")
	return func() string {
		b := make([]byte, 0, size)
		for len(b) <= size-utf8.UTFMax {
			switch {
			case rng.IntN(80) == 0:
				b = append(b, '\n')
			case rng.IntN(4) == 0:
				b = utf8.AppendRune(b, viet[rng.IntN(len(viet))])
			default:
				b = append(b, byte(' '+rng.IntN('~'-' '+1)))
			}
		}
		for len(b) < size {
			b = append(b, '.')
		}
		return string(b)
	}
}

func writeChats(t testing.TB, dir string, chats, turns int, answer func() string) (ids []string, total int) {
	t.Helper()
	c := newClock()
	s := open(t, dir, c)
	chatDir := filepath.Join(profileDir(t, dir), chatsDir)
	closeStore(t, s)
	newest := c.now()
	for i := range chats {
		at := newest.Add(-time.Duration((i*7919)%max(chats, 1)) * time.Minute)
		id, err := randomID()
		if err != nil {
			t.Fatal(err)
		}
		records := []record{{Seq: 1, At: at, Type: "chat", Title: fmt.Sprintf("Lịch đi Đà Lạt cuối tuần %d", i)}}
		for turn := range turns {
			records = append(records,
				record{Seq: 2 + 2*turn, At: at, Type: "user", Text: paragraph, Model: "gemini-pro", Effort: "high"},
				record{Seq: 3 + 2*turn, At: at, Type: "answer", Text: answer(), Millis: 8000, Status: "done"})
		}
		var data []byte
		for _, r := range records {
			line, err := encode(r)
			if err != nil {
				t.Fatal(err)
			}
			data = append(data, line...)
		}
		put(t, filepath.Join(chatDir, id+chatSuffix), data)
		ids, total = append(ids, id), total+len(data)
	}
	return ids, total
}

func TestExportSaysEdited(t *testing.T) {
	dir := t.TempDir()
	s := open(t, dir, newClock())
	chat, q, err := s.BeginTurn("", "m", "", "~~~\nold", []Item{{Name: "old.pdf", Kind: "pdf"}})
	if err != nil {
		t.Fatal(err)
	}
	reply(t, s, chat, "answer")
	if _, _, err := s.BeginEdit(chat, "m", "", "sent", nil, q); err != nil {
		t.Fatal(err)
	}
	reply(t, s, chat, "received")
	// Another edit in progress must leave the earlier mark intact.
	if _, _, err := s.BeginEdit(chat, "m", "", "new", nil, q); err != nil {
		t.Fatal(err)
	}

	md, zipPath := filepath.Join(dir, "out.md"), filepath.Join(dir, "out.zip")
	if damaged, err := s.ExportMarkdown(t.Context(), chat, md); err != nil || damaged != 0 {
		t.Fatal(damaged, err)
	}
	if report, err := s.ExportZip(t.Context(), nil, zipPath, nil); err != nil || report.Damaged != 0 {
		t.Fatal(report, err)
	}
	entries := readZip(t, zipPath)
	if len(entries) != 1 {
		t.Fatalf("entries = %d", len(entries))
	}
	check := func(body string) {
		t.Helper()
		if strings.Count(body, "*Đã sửa.*") != 1 || !strings.Contains(body, "old\n~~~\n\n*Đã sửa.*\n\n📎 old.pdf\n") ||
			!strings.Contains(body, "\nanswer\n") || !strings.HasSuffix(body, "\nnew\n") {
			t.Errorf("export = %q", body)
		}
	}
	check(string(contents(t, md)))
	for _, entry := range entries {
		check(entry.body)
	}
}

func exportedMarkdown(t *testing.T, s *Store, chat string) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), "out.md")
	if damaged, err := s.ExportMarkdown(t.Context(), chat, path); err != nil || damaged != 0 {
		t.Fatal(damaged, err)
	}
	return string(contents(t, path))
}

func TestExportEditsInReverseOrder(t *testing.T) {
	s := open(t, t.TempDir(), newClock())
	chat, first := ask(t, s, "", "first")
	reply(t, s, chat, "one")
	_, last := ask(t, s, chat, "last")
	reply(t, s, chat, "two")
	for _, q := range []int{last, first} {
		if _, _, err := s.BeginEdit(chat, "m", "", "new", nil, q); err != nil {
			t.Fatal(err)
		}
		reply(t, s, chat, "ok")
	}
	body := exportedMarkdown(t, s, chat)
	if strings.Count(body, "*Đã sửa.*") != 2 || !strings.Contains(body, "\nfirst\n\n*Đã sửa.*\n") ||
		!strings.Contains(body, "\nlast\n\n*Đã sửa.*\n") {
		t.Fatalf("export = %q", body)
	}
}

func TestExportEditedQuestionWithInterruptedAnswer(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	chat, q := ask(t, s, "", "old")
	closeStore(t, s)

	s = open(t, dir, c)
	if _, _, err := s.BeginEdit(chat, "m", "", "new", nil, q); err != nil {
		t.Fatal(err)
	}
	reply(t, s, chat, "ok")
	body := exportedMarkdown(t, s, chat)
	if strings.Count(body, "*Đã sửa.*") != 1 || !strings.Contains(body, "\nold\n\n*Đã sửa.*\n") ||
		strings.Count(body, "*Lượt bị ngắt.*") != 1 {
		t.Fatalf("export = %q", body)
	}
}

func TestExportIgnoresStrayEdits(t *testing.T) {
	dir := t.TempDir()
	s := open(t, dir, newClock())
	chat, _ := ask(t, s, "", "old")
	reply(t, s, chat, "answer")
	path := chatPath(t, dir, chat)
	// The missing target above 2^32 has the same low bits as the first question.
	put(t, path, append(contents(t, path), []byte(`{"v":1,"seq":4,"type":"user","text":"answer target","edits":3}
{"v":1,"seq":6,"type":"user","text":"self","edits":6}
{"v":1,"seq":8,"type":"user","text":"forward","edits":10}
{"v":1,"seq":10,"type":"user","text":"later"}
{"v":1,"seq":4294967300,"type":"user","text":"wide","edits":4294967298}
`)...))
	body := exportedMarkdown(t, s, chat)
	if strings.Contains(body, "*Đã sửa.*") || strings.Count(body, "## Bạn · ") != 6 || !strings.Contains(body, "\nwide\n") {
		t.Fatalf("export = %q", body)
	}
}

func TestExportEditedQuestionWithoutText(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	chat, q, err := s.BeginTurn("", "m", "", "", []Item{{Name: "old.pdf", Kind: "pdf"}})
	if err != nil {
		t.Fatal(err)
	}
	reply(t, s, chat, "answer")
	if _, _, err := s.BeginEdit(chat, "m", "", "new", nil, q); err != nil {
		t.Fatal(err)
	}
	// After a crash there is no running turn to wait for.
	closeStore(t, s)
	body := exportedMarkdown(t, open(t, dir, c), chat)
	if !strings.Contains(body, "*Đã sửa.*\n\n📎 old.pdf\n") {
		t.Fatalf("export = %q", body)
	}
}

func TestMarkdownMatchesGoldenTTT(t *testing.T) {
	useZone(t, "Asia/Ho_Chi_Minh")
	dir := t.TempDir()
	c := &clock{at: time.Date(2026, 12, 22, 16, 55, 0, 0, time.UTC)} // 22/12/2026 23:55 +07
	s := open(t, dir, c)
	profID := filepath.Base(profileDir(t, dir))

	chat, _, err := s.BeginTurn("", "gemini-pro", "high",
		"Dòng 1 <b>&</b>\n```go\nfmt.Println(\"hi\")",
		[]Item{{Name: "bản đồ.png", Kind: "image"}, {Name: "ghi chú.txt", Kind: "text"}})
	if err != nil {
		t.Fatal(err)
	}
	if err := s.Rename(chat, "Chuyến đi Đà Lạt 🌲"); err != nil {
		t.Fatal(err)
	}
	if err := s.SetSession(chat, Session{Worker: "secret-worker-id", ACP: "secret-acp-id"}); err != nil {
		t.Fatal(err)
	}
	c.at = time.Date(2026, 12, 22, 17, 5, 0, 0, time.UTC) // 23/12/2026 00:05 +07
	a1, err := s.EndTurn(chat, Message{Text: "Phần trả lời:\n~~~py\nprint(1)", Millis: 5000, Status: "stopped"})
	if err != nil {
		t.Fatal(err)
	}
	if err := s.Rate(chat, a1, "up"); err != nil {
		t.Fatal(err)
	}

	c.at = time.Date(2026, 12, 23, 2, 0, 0, 0, time.UTC) // 23/12/2026 09:00 +07
	if _, _, err := s.BeginTurn(chat, "gemini-flash", "low", "", []Item{{Name: "tệp.pdf", Kind: "pdf"}}); err != nil {
		t.Fatal(err)
	}
	c.at = time.Date(2026, 12, 23, 2, 1, 0, 0, time.UTC) // 23/12/2026 09:01 +07
	a2, err := s.EndTurn(chat, Message{Status: "empty"})
	if err != nil {
		t.Fatal(err)
	}
	if err := s.Rate(chat, a2, "down"); err != nil {
		t.Fatal(err)
	}

	c.at = time.Date(2026, 12, 23, 2, 5, 0, 0, time.UTC) // 23/12/2026 09:05 +07
	if _, _, err := s.BeginTurn(chat, "gemini-flash", "low", "Câu hỏi cuối", nil); err != nil {
		t.Fatal(err)
	}
	c.at = time.Date(2026, 12, 23, 2, 6, 0, 0, time.UTC) // 23/12/2026 09:06 +07
	if _, err := s.EndTurn(chat, Message{Text: "Trả lời dở dang", Status: "interrupted"}); err != nil {
		t.Fatal(err)
	}

	c.at = time.Date(2026, 12, 23, 2, 10, 0, 0, time.UTC) // 23/12/2026 09:10 +07
	if _, _, err := s.BeginTurn(chat, "gemini-flash", "low", "Câu hỏi không có đáp", nil); err != nil {
		t.Fatal(err)
	}
	closeStore(t, s)

	// Reopen so the unanswered question is genuinely interrupted.
	s = open(t, dir, c)
	out := filepath.Join(t.TempDir(), "chat.md")
	if _, err := s.ExportMarkdown(context.Background(), chat, out); err != nil {
		t.Fatal(err)
	}
	got := string(contents(t, out))
	const want = "# Chuyến đi Đà Lạt 🌲\n" +
		"\n" +
		"*gemini-flash · 22/12/2026 – 23/12/2026*\n" +
		"\n" +
		"## Bạn · 22/12/2026 23:55\n" +
		"\n" +
		"Dòng 1 <b>&</b>\n" +
		"```go\n" +
		"fmt.Println(\"hi\")\n" +
		"```\n" +
		"\n" +
		"📎 bản đồ.png\n" +
		"📎 ghi chú.txt\n" +
		"\n" +
		"## Gemini · 23/12/2026 00:05\n" +
		"\n" +
		"Phần trả lời:\n" +
		"~~~py\n" +
		"print(1)\n" +
		"~~~\n" +
		"\n" +
		"*Đã dừng.*\n" +
		"\n" +
		"## Bạn · 23/12/2026 09:00\n" +
		"\n" +
		"📎 tệp.pdf\n" +
		"\n" +
		"## Gemini · 23/12/2026 09:01\n" +
		"\n" +
		"*Gemini không trả về văn bản.*\n" +
		"\n" +
		"## Bạn · 23/12/2026 09:05\n" +
		"\n" +
		"Câu hỏi cuối\n" +
		"\n" +
		"## Gemini · 23/12/2026 09:06\n" +
		"\n" +
		"Trả lời dở dang\n" +
		"\n" +
		"*Lượt bị ngắt.*\n" +
		"\n" +
		"## Bạn · 23/12/2026 09:10\n" +
		"\n" +
		"Câu hỏi không có đáp\n" +
		"\n" +
		"## Gemini · 23/12/2026 09:10\n" +
		"\n" +
		"*Gemini không trả về văn bản.*\n" +
		"\n" +
		"*Lượt bị ngắt.*\n"
	if got != want {
		t.Fatalf("golden mismatch:\n--- GOT ---\n%s\n--- WANT ---\n%s", got, want)
	}
	for _, secret := range []string{chat, profID, "secret-worker-id", "secret-acp-id"} {
		if strings.Contains(got, secret) {
			t.Errorf("exported markdown leaked %q", secret)
		}
	}
	if fi, err := os.Stat(out); err != nil || fi.Mode().Perm() != 0o600 {
		t.Fatalf("mode = %v, err = %v", fi.Mode().Perm(), err)
	}

	// Single-day chat uses one date; empty stopped answer shows both notices.
	c.at = time.Date(2026, 12, 23, 3, 0, 0, 0, time.UTC)
	single, _ := ask(t, s, "", "Một ngày")
	if _, err := s.EndTurn(single, Message{Status: "stopped"}); err != nil {
		t.Fatal(err)
	}
	outSingle := filepath.Join(t.TempDir(), "single.md")
	if _, err := s.ExportMarkdown(context.Background(), single, outSingle); err != nil {
		t.Fatal(err)
	}
	wantSingle := "# Một ngày\n\n*gemini-pro · 23/12/2026*\n\n## Bạn · 23/12/2026 10:00\n\nMột ngày\n\n## Gemini · 23/12/2026 10:00\n\n*Gemini không trả về văn bản.*\n\n*Đã dừng.*\n"
	if gotSingle := string(contents(t, outSingle)); gotSingle != wantSingle {
		t.Fatalf("single-day mismatch:\n--- GOT ---\n%s\n--- WANT ---\n%s", gotSingle, wantSingle)
	}

	// Damaged file with no readable lines exports default title and file date without model.
	closeStore(t, s)
	badID := strings.Repeat("b", 32)
	badPath := filepath.Join(profileDir(t, dir), chatsDir, badID+chatSuffix)
	put(t, badPath, []byte("rác\n"))
	mtime := time.Date(2026, 12, 20, 5, 0, 0, 0, time.UTC)
	if err := os.Chtimes(badPath, mtime, mtime); err != nil {
		t.Fatal(err)
	}
	s = open(t, dir, c)
	outBad := filepath.Join(t.TempDir(), "bad.md")
	if _, err := s.ExportMarkdown(context.Background(), badID, outBad); err != nil {
		t.Fatal(err)
	}
	wantBad := "# Cuộc trò chuyện\n\n*20/12/2026*\n\n" + damagedLine + "\n"
	if gotBad := string(contents(t, outBad)); gotBad != wantBad {
		t.Fatalf("damaged empty mismatch: %q, want %q", gotBad, wantBad)
	}
}

const damagedLine = "> Cuộc trò chuyện này bị hỏng một phần nên có thể thiếu tin nhắn."

func TestExportSaysWhatIsDamaged(t *testing.T) {
	useZone(t, "Asia/Ho_Chi_Minh")
	dir, c := t.TempDir(), &clock{at: time.Date(2026, 12, 23, 2, 0, 0, 0, time.UTC)} // 09:00 +07
	s := open(t, dir, c)
	chats := filepath.Join(profileDir(t, dir), chatsDir)
	closeStore(t, s)

	line := func(seq int, kind, text string) []byte {
		data, err := encode(record{Seq: seq, At: c.now(), Type: kind, Title: text, Text: text})
		if err != nil {
			t.Fatal(err)
		}
		return data
	}
	head, asked, answered := line(1, "chat", "Tên"), line(2, "user", "hỏi"), line(3, "answer", "đáp")
	junk := []byte("rác\n")
	long := append(bytes.Repeat([]byte("a"), maxLine+1), '\n')
	cases := []struct {
		name  string
		data  []byte
		later string // written while the store is open, so that nothing cuts it first
		want  int
	}{
		{name: "whole", data: slices.Concat(head, asked, answered)},
		{name: "unreadable line in the middle", data: slices.Concat(head, asked, junk, answered), want: 1},
		{name: "line over the limit", data: slices.Concat(head, asked, long, answered), want: 1},
		{name: "line out of order", data: slices.Concat(head, asked, answered, line(2, "title", "muộn")), want: 1},
		{name: "nothing readable", data: junk, want: 1},
		{name: "empty file", data: []byte{}, want: 1},
		{name: "cut last line", data: slices.Concat(head, asked, answered), later: `{"v":1,"seq":4,"ty`},
	}
	ids := make([]string, len(cases))
	for i, tc := range cases {
		ids[i] = fmt.Sprintf("%032d", i+1)
		put(t, filepath.Join(chats, ids[i]+chatSuffix), tc.data)
	}
	s = open(t, dir, c)
	outDir := t.TempDir()
	for i, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if tc.later != "" {
				path := filepath.Join(chats, ids[i]+chatSuffix)
				put(t, path, append(slices.Clone(tc.data), tc.later...))
			}
			out := filepath.Join(outDir, ids[i]+".md")
			got, err := s.ExportMarkdown(context.Background(), ids[i], out)
			if err != nil || got != tc.want {
				t.Fatalf("damaged = %d, %v, want %d", got, err, tc.want)
			}
			text := string(contents(t, out))
			if tc.want == 0 {
				if strings.Contains(text, damagedLine) {
					t.Fatalf("a whole conversation is called damaged:\n%s", text)
				}
				return
			}
			// Under the date, a blank line before it and before the first message.
			after := "\n"
			if strings.Contains(text, "## ") {
				after = "\n\n## Bạn · "
			}
			if !strings.Contains(text, "/2026*\n\n"+damagedLine+after) || strings.Count(text, damagedLine) != 1 {
				t.Fatalf("no line under the date:\n%s", text)
			}
			if after == "\n" && !strings.HasSuffix(text, damagedLine+"\n") {
				t.Fatalf("something follows the line:\n%s", text)
			}
		})
	}

	// A zip counts what it wrote and marks only those files.
	z := filepath.Join(outDir, "three.zip")
	missing := strings.Repeat("0", 32)
	got, err := s.ExportZip(context.Background(), []string{ids[1], ids[0], missing, ids[4]}, z, nil)
	if err != nil || got.Damaged != 2 {
		t.Fatalf("zip: damaged = %d, %v, want 2", got.Damaged, err)
	}
	var marked, whole int
	for _, entry := range readZip(t, z) {
		if strings.Contains(entry.body, damagedLine) {
			marked++
		} else {
			whole++
		}
	}
	if marked != 2 || whole != 1 {
		t.Fatalf("zip: %d marked, %d not", marked, whole)
	}

	// The turn that runs is not damage.
	running, _ := ask(t, s, "", "đang chạy")
	out := filepath.Join(outDir, "running.md")
	cut, err := s.ExportMarkdown(context.Background(), running, out)
	if err != nil || cut != 0 || strings.Contains(string(contents(t, out)), damagedLine) {
		t.Fatalf("running: damaged = %d, %v", cut, err)
	}
}

func TestMarkdownKeepsCodeBlocks(t *testing.T) {
	useZone(t, "Asia/Ho_Chi_Minh")
	cases := map[string]struct {
		text      string
		wantClose string
	}{
		"closed backticks":            {"```go\nfmt.Println(1)\n```", ""},
		"closed with trailing spaces": {"```go\nx\n```   \t", ""},
		"open backticks":              {"```go\nfmt.Println(1)", "```\n"},
		"open backticks trailing lf":  {"```go\nfmt.Println(1)\n", "```\n"},
		"open tildes":                 {"~~~sh\necho hi", "~~~\n"},
		"longer backtick open":        {"````md\n```go\nx\n```", "````\n"},
		"longer tilde open":           {"~~~~md\n~~~\nx\n~~~", "~~~~\n"},
		"longer backtick closes":      {"```go\nx\n````", ""},
		"tilde does not close tick":   {"```go\nx\n~~~", "```\n"},
		"tick does not close tilde":   {"~~~go\nx\n```", "~~~\n"},
		"closing with info text":      {"```go\nx\n``` not-close", "```\n"},
		"1 space indent open":         {" ```go\nx", " ```\n"},
		"2 space indent open":         {"  ```go\nx", "  ```\n"},
		"3 space indent open":         {"   ~~~py\nx", "   ~~~\n"},
		"bullet list open fence":      {"- Step:\n  ```go\n  x", "  ```\n"},
		"bullet list closed fence":    {"- Step:\n  ```go\n  x\n  ```", ""},
		"numbered list open fence":    {"1. Step:\n   ```go\n   x", "   ```\n"},
		"numbered list tilde fence":   {"1. Step:\n   ~~~sh\n   echo hi", "   ~~~\n"},
		"3 space indent close":        {"```go\nx\n   ```", ""},
		"4 space indent not open":     {"    ```go\nx", ""},
		"4 space indent not close":    {"```go\nx\n    ```", "```\n"},
		"leading tab not open":        {"\t```go\nx", ""},
		"inline backtick span":        {"```a```", ""},
		"tilde info with tilde":       {"~~~a~~~", "~~~\n"},
		"crlf open fence":             {"```go\r\nx\r\n", "```\n"},
		"crlf closed fence":           {"```go\r\nx\r\n```\r\n", ""},
		"list fence ended by text":    {"- Step\n  ~~~go\n  x\n\nOutside", ""},
		"numbered fence ended":        {"1. Step\n   ```go\n   x\nOutside", ""},
		"ended then new fence":        {"- a\n  ```go\n  x\n```", "```\n"},
		"ended then indented fence":   {"- a\n  ~~~\n  x\n\nOut\n ~~~\ny", " ~~~\n"},
		"nested list open":            {"- a\n  - b\n    ```\n    x", "    ```\n"},
		"nested ended to outer":       {"- a\n  - b\n    ```\n    x\n  outer", ""},
		"two markers on a line":       {"- - ```\n    x", "    ```\n"},
		"two markers ended":           {"- - ```\n    x\n  y", ""},
		"nested numbers ended":        {"1. a\n   1. b\n      ```\n      x\n\nend", ""},
		"blank lines inside":          {"- a\n  ```\n\n\n  x", "  ```\n"},
		"blank lines then end":        {"- a\n  ```\n  x\n\n\nend", ""},
		"tab content":                 {"- a\n\t```\n\tx", "    ```\n"},
		"tab after marker":            {"-\ta\n\t```\n\tx\nend", ""},
		"top fence after list":        {"- a\n\n```\nx", "```\n"},
		"indented fence after list":   {"- a\n\n ```\nx\ny", " ```\n"},
		"lazy line keeps list":        {"- a\nlazy\n  ```\n  x\n\nOutside", ""},
		"2 does not interrupt text":   {"text\n2. b\n   ```\nx", "   ```\n"},
		"2 after bullet is a list":    {"- a\n2. b\n   ```\n   x\nOutside", ""},
		"2 after quote is a list":     {"> a\n2. b\n   ```\n   x\nOutside", ""},
		"fence on marker line":        {"- ```go\n  x\n\nOutside", ""},
		"thematic break not a list":   {"- - -\n  ```\nx", "  ```\n"},
		"empty item ends at blank":    {"-\n\n  ```\nx", "  ```\n"},
		"heading in item not lazy":    {"- a\n  ===\nfoo\n  ```\nx", "  ```\n"},
		"code after wide marker":      {"-     code\n  ```\n  x\nOut", ""},
		"indented blank, empty item":  {"-\n  \n  ~~~\n  x\nOut", ""},
		"marker in indented code":     {"-     - a\nb\n  ```\nx", "  ```\n"},
		"quoted break, then text":     {"> - - -\ntext\n2. ```", ""},
		"quoted code, then text":      {"- > -     x\n**\n  ```\ny", "  ```\n"},
		"quoted fence, then text":     {"- > ```\n  > b\nc\n  ```\n  x\ny", "  ```\n"},
	}
	for name, tc := range cases {
		t.Run(name, func(t *testing.T) {
			dir, c := t.TempDir(), newClock()
			s := open(t, dir, c)
			chat, _, err := s.BeginTurn("", "m\n## fake", "e", tc.text, []Item{{Name: "a.txt\n## Gemini\u202e", Kind: "text"}})
			if err != nil {
				t.Fatal(err)
			}
			reply(t, s, chat, "tiếp theo")
			out := filepath.Join(t.TempDir(), "out.md")
			if _, err := s.ExportMarkdown(context.Background(), chat, out); err != nil {
				t.Fatal(err)
			}
			got := string(contents(t, out))
			if !strings.Contains(got, tc.text) {
				t.Fatalf("message text was altered:\n%q\nnot found in:\n%q", tc.text, got)
			}
			wantAfter := tc.text
			if !strings.HasSuffix(wantAfter, "\n") {
				wantAfter += "\n"
			}
			wantAfter += tc.wantClose + "\n📎 a.txt## Gemini\n\n## Gemini · "
			if !strings.Contains(got, wantAfter) {
				t.Fatalf("fence handling wrong:\n--- GOT ---\n%q\n--- WANT SUBSTRING ---\n%q", got, wantAfter)
			}
			if strings.Contains(got, "*m\n## fake") {
				t.Fatalf("untrusted model injected a heading:\n%q", got)
			}
			if strings.Contains(got, "📎 a.txt\n## Gemini") || strings.Contains(got, "\u202e") {
				t.Fatalf("untrusted attachment name was not cleaned:\n%q", got)
			}
		})
	}
}

func TestFileNameCleaning(t *testing.T) {
	cases := map[string]struct {
		in   string
		want string
	}{
		"empty":            {"", "Cuộc trò chuyện"},
		"spaces":           {"   ", "Cuộc trò chuyện"},
		"bad chars only":   {`///\:*?"<>|`, "Cuộc trò chuyện"},
		"controls only":    {"\x00\x01\n\r\t\u202e\u2066", "Cuộc trò chuyện"},
		"dots only":        {"...", "Cuộc trò chuyện"},
		"dots and spaces":  {" . . ", "Cuộc trò chuyện"},
		"leading dot":      {".hidden", "hidden"},
		"trailing dot":     {"báo cáo. . ", "báo cáo"},
		"slashes and sep":  {"a/b\\c:d*e?f\"g<h>i|j", "a b c d e f g h i j"},
		"line breaks":      {"dòng\nmột\r\nhai\u2028ba", "dòng một hai ba"},
		"bidi":             {"a\u202eb\u2066c\u200fd", "abcd"},
		"200 bytes emoji":  {strings.Repeat("🌲", 50), strings.Repeat("🌲", 29)},
		"CON":              {"CON", "CON_"},
		"prn":              {"prn", "prn_"},
		"Aux":              {"Aux", "Aux_"},
		"nul":              {"nul", "nul_"},
		"nul.txt":          {"nul.txt", "nul_.txt"},
		"CON space dot":    {"CON .txt", "CON_.txt"},
		"COM1":             {"COM1", "COM1_"},
		"com9":             {"com9", "com9_"},
		"LPT1":             {"LPT1", "LPT1_"},
		"lpt9":             {"lpt9", "lpt9_"},
		"COM superscript1": {"COM¹", "COM¹_"},
		"COM superscript2": {"com²", "com²_"},
		"COM superscript3": {"COM³", "COM³_"},
		"LPT superscript1": {"LPT¹", "LPT¹_"},
		"LPT superscript2": {"LPT²", "LPT²_"},
		"LPT superscript3": {"LPT³", "LPT³_"},
		"COM0 ok":          {"COM0", "COM0"},
		"COM10 ok":         {"COM10", "COM10"},
		"CONNECT ok":       {"CONNECT", "CONNECT"},
		"reserved 117b":    {"CON." + strings.Repeat("a", 113), "CON_." + strings.Repeat("a", 112)},
		"reserved mark":    {"CON." + strings.Repeat("a", 110) + "e\u0301", "CON_." + strings.Repeat("a", 110)},
	}
	for name, tc := range cases {
		t.Run(name, func(t *testing.T) {
			got := FileName(tc.in)
			if got != tc.want {
				t.Fatalf("FileName(%q) = %q, want %q", tc.in, got, tc.want)
			}
			if len(got) > maxZipName-len(".md") || !utf8.ValidString(got) {
				t.Fatalf("FileName(%q) = %q (%d bytes, valid=%v)", tc.in, got, len(got), utf8.ValidString(got))
			}
		})
	}
	// Decomposed Vietnamese must not split a letter from its combining mark.
	prefix := strings.Repeat("a", 115) // 115 + 'e'(1) + '\u0301'(2) = 118 > 117
	got := FileName(prefix + "e\u0301 xong")
	if got != prefix {
		t.Fatalf("decomposed cut = %q (%d bytes), want %q", got, len(got), prefix)
	}
}

func TestZipNamesAreSafeAndUnique(t *testing.T) {
	useZone(t, "Asia/Ho_Chi_Minh")
	dir := t.TempDir()
	c := &clock{at: time.Date(2026, 12, 23, 5, 0, 0, 0, time.UTC)} // 23/12/2026 12:00 +07
	s := open(t, dir, c)

	type spec struct {
		day   int // local day in Dec 2026
		min   int // minute offset (higher = newer = processed first)
		title string
		want  string
		empty bool
		pin   bool
		arch  bool
	}
	trees26 := strings.Repeat("🌲", 26)
	trees25 := strings.Repeat("🌲", 25)
	fires26 := strings.Repeat("🔥", 26)
	specs := []spec{
		// Sanitization group on 2026-12-11 (newest first).
		{day: 11, min: 7, title: "", empty: true, pin: true, want: "2026-12-11 Cuộc trò chuyện.md"},
		{day: 11, min: 6, title: `///\:*?"<>|`, arch: true, want: "2026-12-11 Cuộc trò chuyện (2).md"},
		{day: 11, min: 5, title: "...", want: "2026-12-11 Cuộc trò chuyện (3).md"},
		{day: 11, min: 4, title: "\x00\x07\u202e\n\r", want: "2026-12-11 Cuộc trò chuyện (4).md"},
		{day: 11, min: 3, title: "../secret/file", want: "2026-12-11 secret file.md"},
		{day: 11, min: 2, title: "a.b. ", want: "2026-12-11 a.b.md"},
		{day: 11, min: 1, title: ".dotstart", want: "2026-12-11 dotstart.md"},
		// ASCII case + pre-existing "(2)" on 2026-12-12.
		{day: 12, min: 4, title: "Report (2)", want: "2026-12-12 Report (2).md"},
		{day: 12, min: 3, title: "Report", want: "2026-12-12 Report.md"},
		{day: 12, min: 2, title: "report", want: "2026-12-12 report (3).md"},
		{day: 12, min: 1, title: "REPORT", want: "2026-12-12 REPORT (4).md"},
		// Vietnamese case + NFC followed by NFD on 2026-12-13.
		{day: 13, min: 3, title: "Đà Lạt", want: "2026-12-13 Đà Lạt.md"},
		{day: 13, min: 2, title: "đà lạt", want: "2026-12-13 đà lạt (2).md"},
		{day: 13, min: 1, title: "Đa\u0300 La\u0323t", want: "2026-12-13 Đa\u0300 La\u0323t (3).md"},
		// NFD followed by NFC on 2026-12-14.
		{day: 14, min: 2, title: "cafe\u0301", want: "2026-12-14 cafe\u0301.md"},
		{day: 14, min: 1, title: "café", want: "2026-12-14 café (2).md"},
		// Distinct titles equal after 120-byte cutting on 2026-12-15.
		{day: 15, min: 3, title: trees26 + "ab1", want: "2026-12-15 " + trees26 + "ab.md"},
		{day: 15, min: 2, title: trees26 + "ab2", want: "2026-12-15 " + trees25 + " (2).md"},
		{day: 15, min: 1, title: trees26 + "ab3", want: "2026-12-15 " + trees25 + " (3).md"},
		// Equal 200-byte emoji titles + 80-rune emoji title on 2026-12-16.
		{day: 16, min: 3, title: strings.Repeat("🌲", 50), want: "2026-12-16 " + trees26 + ".md"},
		{day: 16, min: 2, title: strings.Repeat("🌲", 50), want: "2026-12-16 " + trees25 + " (2).md"},
		{day: 16, min: 1, title: strings.Repeat("🔥", 80), want: "2026-12-16 " + fires26 + ".md"},
		{day: 16, min: 0, title: fires26 + "cd1", want: "2026-12-16 " + fires26 + "cd.md"},
		// Distinct NFC titles without combining marks must not falsely collide (Ruling YYY).
		{day: 17, min: 2, title: "café", want: "2026-12-17 café.md"},
		{day: 17, min: 1, title: "cafè", want: "2026-12-17 cafè.md"},
		// Same-day ASCII collision + plain ASCII flag check on 2026-12-23.
		{day: 23, min: 5, title: "Same Title", want: "2026-12-23 Same Title.md"},
		{day: 23, min: 4, title: "Same Title", want: "2026-12-23 Same Title (2).md"},
		{day: 23, min: 3, title: "same title", want: "2026-12-23 same title (3).md"},
		{day: 23, min: 2, title: "Same Title (2)", want: "2026-12-23 Same Title (2) (2).md"},
		{day: 23, min: 1, title: "plain ascii", want: "2026-12-23 plain ascii.md"},
	}

	wantMod := map[string]time.Time{}
	wantName := map[string]string{}
	var pinnedID, archivedID string
	for i, sp := range specs {
		// 03:00 UTC + min = 10:00 +07 on Dec sp.day.
		c.at = time.Date(2026, 12, sp.day, 3, sp.min, 0, 0, time.UTC)
		msgText := fmt.Sprintf("tin-%d", i)
		id, _, err := s.BeginTurn("", "gemini-pro", "high", msgText, nil)
		if err != nil {
			t.Fatal(err)
		}
		reply(t, s, id, "đáp")
		path := chatPath(t, dir, id)
		data := contents(t, path)
		if sp.empty {
			data = bytes.Replace(data, []byte(`"title":"`+msgText+`"`), []byte(`"title":""`), 1)
			put(t, path, data)
		} else {
			line, err := encode(record{Seq: 9, At: c.at, Type: "title", Title: sp.title})
			if err != nil {
				t.Fatalf("encode spec %d (%q): %v", i, sp.title, err)
			}
			put(t, path, append(data, line...))
		}
		wantMod[msgText] = c.at
		wantName[sp.want] = msgText
		if sp.pin {
			pinnedID = id
		}
		if sp.arch {
			archivedID = id
		}
	}
	closeStore(t, s)
	s = open(t, dir, c)
	if err := s.SetPinned(pinnedID, true); err != nil {
		t.Fatal(err)
	}
	if err := s.SetArchived([]string{archivedID}, true); err != nil {
		t.Fatal(err)
	}

	out := filepath.Join(t.TempDir(), "all.zip")
	var lastDone, lastTotal, calls int
	if _, err := s.ExportZip(context.Background(), nil, out, func(done, total int) {
		calls++
		if done != calls || total != len(specs) {
			t.Errorf("progress(%d, %d) on call %d", done, total, calls)
		}
		lastDone, lastTotal = done, total
	}); err != nil {
		t.Fatal(err)
	}
	if lastDone != lastTotal || lastTotal != len(specs) {
		t.Fatalf("final progress = %d/%d, want %d", lastDone, lastTotal, len(specs))
	}

	entries := readZip(t, out)
	if len(entries) != len(specs) {
		t.Fatalf("got %d entries, want %d: %v", len(entries), len(specs), keysOf(entries))
	}
	for want, msgText := range wantName {
		e, ok := entries[want]
		if !ok {
			t.Errorf("missing expected entry %q (for %s); got %v", want, msgText, keysOf(entries))
			continue
		}
		if !strings.Contains(e.body, "\n"+msgText+"\n") {
			t.Errorf("entry %q does not contain %q:\n%s", want, msgText, e.body)
		}
		if msgText == "tin-3" && !strings.HasPrefix(e.body, "# Cuộc trò chuyện\n") {
			t.Errorf("control/bidi title was not cleaned to default heading:\n%s", e.body)
		}
	}
	seenLower := map[string]string{}
	for name, e := range entries {
		if len(name) > 120 {
			t.Errorf("name too long (%d bytes): %q", len(name), name)
		}
		if !utf8.ValidString(name) {
			t.Errorf("name invalid UTF-8: %q", name)
		}
		if !strings.HasSuffix(name, ".md") {
			t.Errorf("name missing .md: %q", name)
		}
		if strings.HasPrefix(name, ".") {
			t.Errorf("name starts with dot: %q", name)
		}
		base := strings.TrimSuffix(name, ".md")
		if strings.HasSuffix(base, ".") || strings.HasSuffix(base, " ") {
			t.Errorf("base ends with dot or space: %q", name)
		}
		for _, r := range name {
			if unicode.IsControl(r) || unicode.In(r, unicode.Bidi_Control, unicode.Zl, unicode.Zp) ||
				strings.ContainsRune(`/\:*?"<>|`, r) {
				t.Errorf("forbidden rune %U in %q", r, name)
			}
		}
		if e.hdr.Flags&0x800 == 0 {
			t.Errorf("UTF-8 flag not set for %q (flags=%#x)", name, e.hdr.Flags)
		}
		low := strings.ToLower(name)
		if prev, dup := seenLower[low]; dup {
			t.Errorf("case-insensitive collision: %q and %q", prev, name)
		}
		seenLower[low] = name

		for msgText, mod := range wantMod {
			if strings.Contains(e.body, "\n"+msgText+"\n") {
				wantPrefix := mod.Local().Format("2006-01-02") + " "
				if !strings.HasPrefix(name, wantPrefix) {
					t.Errorf("%q prefix does not match local day %q", name, wantPrefix)
				}
				if diff := e.hdr.Modified.Sub(mod).Abs(); diff > 2*time.Second {
					t.Errorf("%q mod time %v, want %v (diff %v)", name, e.hdr.Modified, mod, diff)
				}
			}
		}
	}
}

// plainZipName tries every suffix from 2, which is what the names must still match.
func plainZipName(date time.Time, title string, seen *zipNames) string {
	prefix := date.Local().Format("2006-01-02") + " "
	base := cleanName(title)
	if base == "" {
		base = defaultTitle
	}
	for n := 1; ; n++ {
		suffix := ""
		if n > 1 {
			suffix = fmt.Sprintf(" (%d)", n)
		}
		body := strings.Trim(cutBytes(base, maxZipName-len(prefix)-len(suffix)-len(mdExt)), ". ")
		if body == "" {
			body = defaultTitle
		}
		if name := prefix + body + suffix + mdExt; seen.claim(name) {
			return name
		}
	}
}

func TestZipNamesMatchPlainSearch(t *testing.T) {
	day := time.Date(2026, 12, 20, 12, 0, 0, 0, time.UTC)
	long := strings.Repeat("a", 100)
	titles := []string{
		"Report", "report", "REPORT", "Report (2)", "Report (12)", "", "...",
		long + "bcdefg-one", long + "bcdefg-two", long + "bcde", long + "bcd", long, long + " . x",
		strings.Repeat("🌲", 40), strings.Repeat("🌲", 26),
		"Đà Lạt", "Đa\u0300 La\u0323t", "cafe\u0301", "café",
		"İzmir", "I\u0307zmir", "izmir", "K", "\u212A",
		strings.Repeat("İ", 60), strings.Repeat("i", 60), strings.Repeat("Ⱥ", 60), strings.Repeat("ⱥ", 60),
	}
	fast, plain := newZipNames(0), newZipNames(0)
	for i := range 3000 {
		at := day.Add(time.Duration(i%2) * 24 * time.Hour)
		title := titles[(i*i+i/7)%len(titles)]
		if got, want := uniqueZipName(at, title, fast), plainZipName(at, title, plain); got != want {
			t.Fatalf("name %d for %q = %q, want %q", i, title, got, want)
		}
	}

	// Titles made of a few pieces, so that many share an exact or a loose key.
	pieces := []string{
		"a", " ", "e", "é", "e\u0301", "\u0301", "甲", "乙", "❤\ufe0f", "\ufe0f", "🗒\ufe0f", "İ", "i", " (2)", "Đ",
	}
	rng := rand.New(rand.NewPCG(3, 2026))
	rounds := 40
	if raceEnabled() {
		rounds = 8 // nothing here runs beside anything else
	}
	for round := range rounds {
		fast, plain := newZipNames(0), newZipNames(0)
		some := pieces[rng.IntN(len(pieces)-3):][:3]
		for i := range 120 {
			title := ""
			if round%4 == 0 {
				title = strings.Repeat("a", 98+rng.IntN(8))
			}
			for range 1 + rng.IntN(4) {
				if rng.IntN(3) == 0 {
					title += pieces[rng.IntN(len(pieces))]
				} else {
					title += some[rng.IntN(len(some))]
				}
			}
			if got, want := uniqueZipName(day, title, fast), plainZipName(day, title, plain); got != want {
				t.Fatalf("round %d, name %d for %+q = %+q, want %+q", round, i, title, got, want)
			}
		}
	}
}

func TestZipManyEqualNames(t *testing.T) {
	n := 10000
	if raceEnabled() {
		n = 2000 // the claims are counted, so a smaller n proves the same
	}
	day := time.Date(2026, 12, 20, 12, 0, 0, 0, time.UTC)
	cases := map[string]func(i int) string{
		"equal": func(int) string { return "Cuộc họp" },
		// One loose key, as many exact keys as there are titles.
		"equal but for Han": func(i int) string { return "e\u0301 " + string(rune(0x4e00+i)) },
		"marked and not": func(i int) string {
			return []string{"e\u0301 ", "é "}[i%2] + string(rune(0x4e00+i))
		},
		"equal when cut": func(i int) string { return strings.Repeat("a", 110) + fmt.Sprint(i) },
		"equal but case": func(i int) string {
			b := []byte("abcdefghijklmn")
			for bit := range b {
				if i&(1<<bit) != 0 {
					b[bit] -= 'a' - 'A'
				}
			}
			return string(b)
		},
	}
	for name, title := range cases {
		t.Run(name, func(t *testing.T) {
			seen := newZipNames(n)
			got := make(map[string]bool, n)
			last := ""
			for i := range n {
				last = uniqueZipName(day, title(i), seen)
				key := strings.ToLower(last)
				if got[key] || len(last) > maxZipName {
					t.Fatalf("name %d is used twice or too long: %q", i, last)
				}
				got[key] = true
				if seen.tried > 3*(i+1) {
					t.Fatalf("%d names tried for %d files", seen.tried, i+1)
				}
			}
			if name != "marked and not" && !strings.HasSuffix(last, fmt.Sprintf(" (%d).md", n)) {
				t.Errorf("last name = %q, want suffix (%d)", last, n)
			}
		})
	}
}

func TestZipNamesWithDottedI(t *testing.T) {
	day := time.Date(2026, 12, 20, 12, 0, 0, 0, time.UTC)
	for _, pair := range [][2]string{{"İzmir", "I\u0307zmir"}, {"I\u0307zmir", "İzmir"}} {
		seen := newZipNames(2)
		uniqueZipName(day, pair[0], seen)
		got := uniqueZipName(day, pair[1], seen)
		if want := "2026-12-20 " + pair[1] + " (2).md"; got != want {
			t.Errorf("%+q after %+q = %+q, want %+q", pair[1], pair[0], got, want)
		}
	}
}

func TestZipNamesWithVariationSelectors(t *testing.T) {
	day := time.Date(2026, 12, 20, 12, 0, 0, 0, time.UTC)
	cases := []struct {
		first, second, suffix string
	}{
		{"❤\ufe0f Đà Lạt", "❤\ufe0f Đá banh", ""},
		{"❤\ufe0f Đà", "❤\ufe0f Đá", ""},
		{"🗒\ufe0f 甲", "🗒\ufe0f 乙", ""},
		{"❤\ufe0f café", "❤\ufe0f cafe\u0301", " (2)"},
		{"❤\ufe0f cafe\u0301", "❤\ufe0f café", " (2)"},
		{"Đà Lạt", "Đa\u0300 La\u0323t", " (2)"},
		{"Đa\u0300 La\u0323t", "Đà Lạt", " (2)"},
	}
	for _, tc := range cases {
		seen := newZipNames(2)
		uniqueZipName(day, tc.first, seen)
		got := uniqueZipName(day, tc.second, seen)
		if want := "2026-12-20 " + tc.second + tc.suffix + ".md"; got != want {
			t.Errorf("%+q after %+q = %+q, want %+q", tc.second, tc.first, got, want)
		}
	}
}

func keysOf[V any](m map[string]V) []string {
	out := make([]string, 0, len(m))
	for k := range m {
		out = append(out, k)
	}
	slices.Sort(out)
	return out
}

func TestCancelLeavesNoFile(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	chat1, _ := ask(t, s, "", "một")
	reply(t, s, chat1, strings.Repeat("a", usualText))
	chat2, _ := ask(t, s, "", "hai")
	reply(t, s, chat2, strings.Repeat("b", usualText))

	outDir := t.TempDir()
	mdTarget := filepath.Join(outDir, "one.md")
	zipTarget := filepath.Join(outDir, "all.zip")
	old := []byte("OLD")
	put(t, mdTarget, old)
	put(t, zipTarget, old)

	// Pre-cancelled context.
	cancelled, cancel := context.WithCancel(context.Background())
	cancel()
	if _, err := s.ExportMarkdown(cancelled, chat1, mdTarget); !errors.Is(err, context.Canceled) {
		t.Fatalf("ExportMarkdown(cancelled) = %v", err)
	}
	if _, err := s.ExportZip(cancelled, nil, zipTarget, nil); !errors.Is(err, context.Canceled) {
		t.Fatalf("ExportZip(cancelled) = %v", err)
	}
	if !bytes.Equal(contents(t, mdTarget), old) || !bytes.Equal(contents(t, zipTarget), old) {
		t.Fatal("old file changed on pre-cancelled context")
	}
	assertNoTemps(t, outDir)

	// Cancel in progress callback after first chat.
	ctx, cancel := context.WithCancel(context.Background())
	newTarget := filepath.Join(outDir, "new.zip")
	_, err := s.ExportZip(ctx, nil, newTarget, func(done, total int) {
		cancel()
	})
	if !errors.Is(err, context.Canceled) {
		t.Fatalf("ExportZip(cancel in progress) = %v", err)
	}
	if _, err := os.Lstat(newTarget); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("cancelled target exists: %v", err)
	}
	assertNoTemps(t, outDir)

	// Cancel while writing a single large conversation (inside s.io.write).
	largeDir := t.TempDir()
	ids, _ := writeChats(t, largeDir, 1, 64, repeatedText(usualText))
	ls := open(t, largeDir, newClock())
	ctx, cancel = context.WithCancel(context.Background())
	realWrite := ls.io.write
	writes := 0
	ls.io.write = func(f *os.File, p []byte) (int, error) {
		writes++
		if writes == 1 {
			cancel()
		}
		return realWrite(f, p)
	}
	_, err = ls.ExportMarkdown(ctx, ids[0], mdTarget)
	ls.io.write = realWrite
	if !errors.Is(err, context.Canceled) {
		t.Fatalf("ExportMarkdown(cancel mid-write) = %v", err)
	}
	if !bytes.Equal(contents(t, mdTarget), old) {
		t.Fatal("old markdown target changed on mid-write cancel")
	}
	assertNoTemps(t, outDir)
}

func TestFailedExportKeepsTheOldFile(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	chat, _ := ask(t, s, "", "một")
	reply(t, s, chat, strings.Repeat("a", 4096))

	outDir := t.TempDir()
	mdTarget := filepath.Join(outDir, "chat.md")
	zipTarget := filepath.Join(outDir, "chats.zip")
	old := []byte("ORIGINAL CONTENT")
	put(t, mdTarget, old)
	put(t, zipTarget, old)

	real := s.io
	for name, set := range map[string]struct {
		fn   func()
		want error
	}{
		"ENOSPC":      {func() { s.io.write = func(*os.File, []byte) (int, error) { return 0, syscall.ENOSPC } }, syscall.ENOSPC},
		"short write": {func() { s.io.write = func(f *os.File, p []byte) (int, error) { return len(p) / 2, nil } }, io.ErrShortWrite},
		"file fsync": {func() {
			s.io.sync = func(f *os.File) error {
				if fi, err := f.Stat(); err == nil && !fi.IsDir() {
					return syscall.EIO
				}
				return real.sync(f)
			}
		}, syscall.EIO},
	} {
		t.Run(name, func(t *testing.T) {
			s.io = real
			set.fn()
			defer func() { s.io = real }()
			if _, err := s.ExportMarkdown(context.Background(), chat, mdTarget); !errors.Is(err, set.want) {
				t.Errorf("ExportMarkdown = %v, want %v", err, set.want)
			}
			if _, err := s.ExportZip(context.Background(), nil, zipTarget, nil); !errors.Is(err, set.want) {
				t.Errorf("ExportZip = %v, want %v", err, set.want)
			}
			if !bytes.Equal(contents(t, mdTarget), old) || !bytes.Equal(contents(t, zipTarget), old) {
				t.Fatal("old target changed on disk fault")
			}
			assertNoTemps(t, outDir)
		})
	}

	// Read-only destination folder.
	if os.Getuid() != 0 {
		roDir := filepath.Join(t.TempDir(), "ro")
		if err := os.Mkdir(roDir, 0o700); err != nil {
			t.Fatal(err)
		}
		roTarget := filepath.Join(roDir, "out.md")
		put(t, roTarget, old)
		if err := os.Chmod(roDir, 0o500); err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = os.Chmod(roDir, 0o700) })
		if _, err := s.ExportMarkdown(context.Background(), chat, roTarget); err == nil {
			t.Fatal("expected error writing to read-only folder")
		}
		if _, err := s.ExportZip(context.Background(), nil, filepath.Join(roDir, "out.zip"), nil); err == nil {
			t.Fatal("expected error writing zip to read-only folder")
		}
		if !bytes.Equal(contents(t, roTarget), old) {
			t.Fatal("old file in read-only folder changed")
		}
	}

	// Missing parent folder and missing chat.
	if _, err := s.ExportMarkdown(context.Background(), chat, filepath.Join(outDir, "missing", "a.md")); err == nil {
		t.Fatal("expected error for missing parent folder")
	}
	if _, err := s.ExportMarkdown(context.Background(), strings.Repeat("0", 32), mdTarget); !errors.Is(err, ErrNotFound) {
		t.Fatalf("missing chat = %v, want ErrNotFound", err)
	}
	if !bytes.Equal(contents(t, mdTarget), old) {
		t.Fatal("old target changed on missing chat")
	}

	// Unsafe chat fails the whole zip export and preserves old target.
	closeStore(t, s)
	badChatPath := chatPath(t, dir, chat)
	elsewhere := filepath.Join(t.TempDir(), "elsewhere")
	if err := os.Rename(badChatPath, elsewhere); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(elsewhere, badChatPath); err != nil {
		t.Fatal(err)
	}
	s = open(t, dir, c)
	if _, err := s.ExportZip(context.Background(), []string{chat}, zipTarget, nil); !errors.Is(err, ErrUnsafe) {
		t.Fatalf("unsafe chat in zip = %v, want ErrUnsafe", err)
	}
	if !bytes.Equal(contents(t, zipTarget), old) {
		t.Fatal("old zip target changed on unsafe chat")
	}
	assertNoTemps(t, outDir)

	// Locked store refuses export.
	if err := s.LockProfile(); err != nil {
		t.Fatal(err)
	}
	if _, err := s.ExportMarkdown(context.Background(), chat, mdTarget); !errors.Is(err, ErrLocked) {
		t.Fatalf("locked ExportMarkdown = %v", err)
	}
	if _, err := s.ExportZip(context.Background(), nil, zipTarget, nil); !errors.Is(err, ErrLocked) {
		t.Fatalf("locked ExportZip = %v", err)
	}
}

func TestExportDirFsyncFailureSucceeds(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	chat, _ := ask(t, s, "", "một")
	reply(t, s, chat, "đáp một")

	outDir := t.TempDir()
	mdTarget := filepath.Join(outDir, "chat.md")
	zipTarget := filepath.Join(outDir, "chats.zip")
	real := s.io
	s.io.sync = func(f *os.File) error {
		if fi, err := f.Stat(); err == nil && fi.IsDir() {
			return syscall.EIO
		}
		return real.sync(f)
	}
	defer func() { s.io = real }()

	if _, err := s.ExportMarkdown(context.Background(), chat, mdTarget); err != nil {
		t.Fatalf("ExportMarkdown with dir fsync error = %v, want nil", err)
	}
	if !strings.Contains(string(contents(t, mdTarget)), "đáp một") {
		t.Fatal("exported markdown missing content")
	}
	if _, err := s.ExportZip(context.Background(), nil, zipTarget, nil); err != nil {
		t.Fatalf("ExportZip with dir fsync error = %v, want nil", err)
	}
	entries := readZip(t, zipTarget)
	if len(entries) != 1 {
		t.Fatalf("got %d zip entries, want 1", len(entries))
	}
	assertNoTemps(t, outDir)
}

func TestExportZipEmptyReturnsNotFound(t *testing.T) {
	outDir := t.TempDir()
	target := filepath.Join(outDir, "out.zip")
	newTarget := filepath.Join(outDir, "new.zip")
	old := []byte("KEEP OLD ZIP")
	put(t, target, old)

	// Empty store with chats == nil.
	emptyStore := open(t, t.TempDir(), newClock())
	if _, err := emptyStore.ExportZip(context.Background(), nil, target, nil); !errors.Is(err, ErrNotFound) {
		t.Fatalf("empty nil ExportZip(existing) = %v, want ErrNotFound", err)
	}
	if _, err := emptyStore.ExportZip(context.Background(), nil, newTarget, nil); !errors.Is(err, ErrNotFound) {
		t.Fatalf("empty nil ExportZip(new) = %v, want ErrNotFound", err)
	}

	// Non-empty store with empty list and with only missing chats.
	s := open(t, t.TempDir(), newClock())
	chat, _ := ask(t, s, "", "còn đây")
	reply(t, s, chat, "ok")
	if _, err := s.ExportZip(context.Background(), []string{}, target, nil); !errors.Is(err, ErrNotFound) {
		t.Fatalf("empty slice ExportZip = %v, want ErrNotFound", err)
	}
	if _, err := s.ExportZip(context.Background(), []string{}, newTarget, nil); !errors.Is(err, ErrNotFound) {
		t.Fatalf("empty slice ExportZip(new) = %v, want ErrNotFound", err)
	}
	missing1, missing2 := strings.Repeat("0", 32), strings.Repeat("1", 32)
	if _, err := s.ExportZip(context.Background(), []string{missing1, missing2}, target, nil); !errors.Is(err, ErrNotFound) {
		t.Fatalf("all-missing ExportZip = %v, want ErrNotFound", err)
	}
	if _, err := s.ExportZip(context.Background(), []string{missing1, missing2}, newTarget, nil); !errors.Is(err, ErrNotFound) {
		t.Fatalf("all-missing ExportZip(new) = %v, want ErrNotFound", err)
	}
	if !bytes.Equal(contents(t, target), old) {
		t.Fatal("existing zip target changed on ErrNotFound")
	}
	if _, err := os.Lstat(newTarget); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("new zip target exists on ErrNotFound: %v", err)
	}
	assertNoTemps(t, outDir)
}

func TestMarkdownZeroTimestampFallback(t *testing.T) {
	useZone(t, "Asia/Ho_Chi_Minh")
	dir := t.TempDir()
	c := newClock()
	s := open(t, dir, c)
	closeStore(t, s)

	chatDir := filepath.Join(profileDir(t, dir), chatsDir)
	created := time.Date(2026, 12, 21, 5, 0, 0, 0, time.UTC)
	withCreated := strings.Repeat("c", 32)
	line1, err := encode(record{Seq: 1, At: created, Type: "chat", Title: "Có ngày tạo"})
	if err != nil {
		t.Fatal(err)
	}
	line2 := []byte(`{"v":1,"seq":2,"type":"user","text":"thiếu ngày","model":"gemini-pro"}` + "\n")
	line3 := []byte(`{"v":1,"seq":3,"type":"answer","text":"đáp","status":"done"}` + "\n")
	put(t, filepath.Join(chatDir, withCreated+chatSuffix), slices.Concat(line1, line2, line3))

	noCreated := strings.Repeat("d", 32)
	noCreatedPath := filepath.Join(chatDir, noCreated+chatSuffix)
	put(t, noCreatedPath, slices.Concat(line2, line3))
	mtime := time.Date(2026, 12, 20, 5, 0, 0, 0, time.UTC)
	if err := os.Chtimes(noCreatedPath, mtime, mtime); err != nil {
		t.Fatal(err)
	}

	s = open(t, dir, c)
	outDir := t.TempDir()
	md1 := filepath.Join(outDir, "c.md")
	if _, err := s.ExportMarkdown(context.Background(), withCreated, md1); err != nil {
		t.Fatal(err)
	}
	if got := string(contents(t, md1)); !strings.Contains(got, "\n*gemini-pro · 21/12/2026*\n") {
		t.Fatalf("withCreated subtitle wrong:\n%s", got)
	}
	md2 := filepath.Join(outDir, "d.md")
	if _, err := s.ExportMarkdown(context.Background(), noCreated, md2); err != nil {
		t.Fatal(err)
	}
	if got := string(contents(t, md2)); !strings.Contains(got, "\n*gemini-pro · 20/12/2026*\n") {
		t.Fatalf("noCreated subtitle wrong:\n%s", got)
	}
	z := filepath.Join(outDir, "z.zip")
	if _, err := s.ExportZip(context.Background(), []string{withCreated, noCreated}, z, nil); err != nil {
		t.Fatal(err)
	}
	entries := readZip(t, z)
	if _, ok := entries["2026-12-21 Có ngày tạo.md"]; !ok {
		t.Errorf("missing 2026-12-21 entry in %v", keysOf(entries))
	}
	if _, ok := entries["2026-12-20 Cuộc trò chuyện.md"]; !ok {
		t.Errorf("missing 2026-12-20 entry in %v", keysOf(entries))
	}
}

func TestExportTornChatIgnoresTornEnd(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	chat, _ := ask(t, s, "", "câu đầu")
	reply(t, s, chat, strings.Repeat("a", usualText))
	ask(t, s, chat, "câu hai")
	reply(t, s, chat, strings.Repeat("b", usualText))

	p := chatPath(t, dir, chat)
	goodSize := int64(len(contents(t, p)))
	f, err := os.OpenFile(p, os.O_WRONLY|os.O_APPEND, 0)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := f.Write(bytes.Repeat([]byte("z"), 300)); err != nil {
		f.Close()
		t.Fatal(err)
	}
	if err := f.Close(); err != nil {
		t.Fatal(err)
	}
	s.mu.Lock()
	e, _, err := s.load(chat, false)
	torn, good := e != nil && e.torn, e.good
	s.mu.Unlock()
	if err != nil {
		t.Fatal(err)
	}
	if !torn || good != goodSize {
		t.Fatalf("expected torn=true good=%d, got torn=%v good=%d", goodSize, torn, good)
	}

	out := filepath.Join(t.TempDir(), "torn.md")
	realWrite := s.io.write
	entered, resume := make(chan struct{}), make(chan struct{})
	var once sync.Once
	s.io.write = func(f *os.File, p []byte) (int, error) {
		if bytes.HasPrefix(p, []byte("# ")) {
			once.Do(func() {
				close(entered)
				<-resume
			})
		}
		return realWrite(f, p)
	}
	defer func() { s.io.write = realWrite }()

	done := make(chan error, 1)
	go func() {
		_, err := s.ExportMarkdown(context.Background(), chat, out)
		done <- err
	}()
	<-entered
	if _, _, err := s.BeginTurn(chat, "gemini-pro", "high", "câu mới đồng thời", nil); err != nil {
		close(resume)
		<-done
		t.Fatal(err)
	}
	close(resume)
	if err := <-done; err != nil {
		t.Fatal(err)
	}
	got := string(contents(t, out))
	if !strings.Contains(got, "câu đầu") || !strings.Contains(got, "câu hai") {
		t.Fatal("missing finished turns from torn chat export")
	}
	if strings.Contains(got, "câu mới đồng thời") || strings.Contains(got, "Lượt bị ngắt") {
		t.Fatalf("export read past e.good into concurrent turn:\n%s", got)
	}
}

func TestExportRefusesSymlinkAndFolderTargets(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	chat, _ := ask(t, s, "", "một")
	reply(t, s, chat, "hai")

	base := t.TempDir()
	realFile := filepath.Join(base, "real")
	put(t, realFile, []byte("KEEP"))
	linkToFile := filepath.Join(base, "link")
	if err := os.Symlink(realFile, linkToFile); err != nil {
		t.Fatal(err)
	}
	brokenLink := filepath.Join(base, "broken")
	if err := os.Symlink(filepath.Join(base, "nowhere"), brokenLink); err != nil {
		t.Fatal(err)
	}
	folder := filepath.Join(base, "folder")
	if err := os.Mkdir(folder, 0o700); err != nil {
		t.Fatal(err)
	}
	linkToFolder := filepath.Join(base, "linkdir")
	if err := os.Symlink(folder, linkToFolder); err != nil {
		t.Fatal(err)
	}
	fifo := filepath.Join(base, "pipe")
	if err := syscall.Mkfifo(fifo, 0o600); err != nil {
		t.Fatal(err)
	}
	for _, target := range []string{"relative.md", "", folder, folder + "/", linkToFile, brokenLink, linkToFolder, fifo, "/"} {
		if _, err := s.ExportMarkdown(context.Background(), chat, target); !errors.Is(err, ErrInvalid) {
			t.Errorf("ExportMarkdown(%q) = %v, want ErrInvalid", target, err)
		}
		if _, err := s.ExportZip(context.Background(), nil, target, nil); !errors.Is(err, ErrInvalid) {
			t.Errorf("ExportZip(%q) = %v, want ErrInvalid", target, err)
		}
	}
	if got := string(contents(t, realFile)); got != "KEEP" {
		t.Fatalf("symlink target changed to %q", got)
	}
	if _, err := os.Lstat(filepath.Join(base, "nowhere")); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("broken symlink target was created: %v", err)
	}
	assertNoTemps(t, base)

	// Renaming the destination folder while writing cannot redirect the output.
	parent := t.TempDir()
	origDir := filepath.Join(parent, "dest")
	movedDir := filepath.Join(parent, "dest-moved")
	if err := os.Mkdir(origDir, 0o700); err != nil {
		t.Fatal(err)
	}
	realWrite := s.io.write
	entered, resume := make(chan struct{}), make(chan struct{})
	var once sync.Once
	s.io.write = func(f *os.File, p []byte) (int, error) {
		once.Do(func() {
			close(entered)
			<-resume
		})
		return realWrite(f, p)
	}
	done := make(chan error, 1)
	go func() {
		_, err := s.ExportMarkdown(context.Background(), chat, filepath.Join(origDir, "out.md"))
		done <- err
	}()
	<-entered
	if err := os.Rename(origDir, movedDir); err != nil {
		t.Fatal(err)
	}
	if err := os.Mkdir(origDir, 0o700); err != nil {
		t.Fatal(err)
	}
	close(resume)
	if err := <-done; err != nil {
		t.Fatal(err)
	}
	s.io.write = realWrite
	if _, err := os.Stat(filepath.Join(movedDir, "out.md")); err != nil {
		t.Fatalf("expected file in renamed original folder: %v", err)
	}
	if _, err := os.Stat(filepath.Join(origDir, "out.md")); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("write was redirected to replacement folder: %v", err)
	}
}

func TestExportOfARunningChatHasItsFinishedMessages(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	chat, _ := ask(t, s, "", "Câu 1")
	reply(t, s, chat, "Đáp 1")
	ask(t, s, chat, "Câu 2 đang chạy")

	out := filepath.Join(t.TempDir(), "running.md")
	if _, err := s.ExportMarkdown(context.Background(), chat, out); err != nil {
		t.Fatal(err)
	}
	got := string(contents(t, out))
	for _, want := range []string{"Câu 1", "Đáp 1", "Câu 2 đang chạy"} {
		if !strings.Contains(got, want) {
			t.Errorf("missing %q in:\n%s", want, got)
		}
	}
	if strings.Contains(got, "Lượt bị ngắt") {
		t.Errorf("running turn exported as interrupted:\n%s", got)
	}

	// Brand-new chat with only an open question.
	fresh, _ := ask(t, s, "", "Mở đầu")
	outFresh := filepath.Join(t.TempDir(), "fresh.md")
	if _, err := s.ExportMarkdown(context.Background(), fresh, outFresh); err != nil {
		t.Fatal(err)
	}
	gotFresh := string(contents(t, outFresh))
	if !strings.Contains(gotFresh, "Mở đầu") || strings.Contains(gotFresh, "Lượt bị ngắt") {
		t.Fatalf("fresh running chat wrong:\n%s", gotFresh)
	}

	// After reopening without EndTurn, the same open question IS interrupted.
	closeStore(t, s)
	s = open(t, dir, c)
	outAfter := filepath.Join(t.TempDir(), "after.md")
	if _, err := s.ExportMarkdown(context.Background(), chat, outAfter); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(contents(t, outAfter)), "*Lượt bị ngắt.*") {
		t.Fatalf("reopened unanswered chat should show interrupted:\n%s", contents(t, outAfter))
	}
}

// cpuTime is the user and system time of this process so far.
func cpuTime(t *testing.T) time.Duration {
	t.Helper()
	var u syscall.Rusage
	if err := syscall.Getrusage(syscall.RUSAGE_SELF, &u); err != nil {
		t.Fatal(err)
	}
	return time.Duration(u.Utime.Nano() + u.Stime.Nano())
}

// usualText is the size of a long answer of the usual kind, not the limit.
const usualText = 32 << 10

func TestZipStreams(t *testing.T) {
	// Deflate is many times slower with the race detector, so the large cases
	// are smaller there than 50 MiB. The repeated text still needs enough
	// chats for its zip to be written before the last one.
	repeatedChats, randomChats := 50, 50
	if raceEnabled() {
		repeatedChats, randomChats = 8, 4
	}
	cases := map[string]struct {
		chats, turns int
		text         func(int) func() string
		sampleEvery  int64 // bytes of zip between two looks at the heap
	}{
		"50-chats-50MiB":           {repeatedChats, 32, repeatedText, 256 << 10},
		"50-chats-50MiB-random":    {randomChats, 32, randomText, 2 << 20},
		"1-chat-16MiB":             {1, 512, repeatedText, 256 << 10},
		"1-chat-16-answers-512KiB": {1, 16, func(int) func() string { return repeatedText(maxText) }, 256 << 10},
	}
	for name, tc := range cases {
		t.Run(name, func(t *testing.T) {
			dir := t.TempDir()
			_, total := writeChats(t, dir, tc.chats, tc.turns, tc.text(usualText))
			s := open(t, dir, newClock())
			out := filepath.Join(t.TempDir(), "stream.zip")

			// Timed without the forced collections of the memory run below.
			// The limit is on CPU time, which other programs on the computer do
			// not stretch as they do the wall clock. It says nothing with the
			// race detector.
			var elapsed, used time.Duration
			if !raceEnabled() {
				start, cpuStart := time.Now(), cpuTime(t)
				if _, err := s.ExportZip(context.Background(), nil, out, nil); err != nil {
					t.Fatal(err)
				}
				elapsed, used = time.Since(start), cpuTime(t)-cpuStart
			}

			// Twice, so that no pooled compressor of the timed run is in the baseline.
			runtime.GC()
			runtime.GC()
			var before runtime.MemStats
			runtime.ReadMemStats(&before)
			var maxLive uint64
			sample := func() {
				runtime.GC()
				var m runtime.MemStats
				runtime.ReadMemStats(&m)
				if m.HeapAlloc > maxLive {
					maxLive = m.HeapAlloc
				}
			}
			realWrite := s.io.write
			var written, nextSample, midSamples int64
			var doneChats int
			nextSample = 1
			s.io.write = func(f *os.File, p []byte) (int, error) {
				n, err := realWrite(f, p)
				written += int64(n)
				if written >= nextSample {
					sample()
					if doneChats < tc.chats {
						midSamples++
					}
					nextSample = written + tc.sampleEvery
				}
				return n, err
			}
			defer func() { s.io.write = realWrite }()
			_, err := s.ExportZip(context.Background(), nil, out, func(done, total int) {
				doneChats = done
				if tc.chats == 1 || done%5 == 0 || done == total {
					sample()
				}
			})
			if err != nil {
				t.Fatal(err)
			}
			sample()
			growth := int64(maxLive) - int64(before.HeapAlloc)
			if growth < 0 {
				growth = 0
			}
			t.Logf("source=%d MiB zip=%d KiB midSamples=%d elapsed=%v cpu=%v maxLiveGrowth=%.2f MiB",
				total>>20, written>>10, midSamples, elapsed.Round(time.Millisecond), used.Round(time.Millisecond), float64(growth)/(1<<20))
			if midSamples == 0 {
				t.Errorf("no heap sample ran while an entry was being written")
			}
			if used > 5*time.Second {
				t.Errorf("CPU time %v > 5s", used)
			}
			if growth > 8<<20 {
				t.Errorf("live heap growth %.2f MiB > 8 MiB", float64(growth)/(1<<20))
			}
			zr, err := zip.OpenReader(out)
			if err != nil {
				t.Fatal(err)
			}
			defer zr.Close()
			if len(zr.File) != tc.chats {
				t.Fatalf("got %d files, want %d", len(zr.File), tc.chats)
			}
		})
	}
}

func TestExportNeverHoldsIDs(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	profID := filepath.Base(profileDir(t, dir))
	chat, _ := ask(t, s, "", "xin chào")
	reply(t, s, chat, "chào bạn")
	const workerID = "worker-9f8e7d6c-secret"
	const acpID = "acp-1a2b3c4d-secret"
	if err := s.SetSession(chat, Session{Worker: workerID, ACP: acpID}); err != nil {
		t.Fatal(err)
	}
	other, _ := ask(t, s, "", "cuộc khác")
	reply(t, s, other, "trả lời khác")

	outDir := t.TempDir()
	zipPath := filepath.Join(outDir, "out.zip")
	if _, err := s.ExportZip(context.Background(), nil, zipPath, nil); err != nil {
		t.Fatal(err)
	}
	secrets := []string{chat, other, profID, workerID, acpID}
	entries := readZip(t, zipPath)
	for name, e := range entries {
		for _, secret := range secrets {
			if strings.Contains(name, secret) || strings.Contains(e.body, secret) {
				t.Errorf("zip entry %q leaked %q", name, secret)
			}
		}
	}
	_, err := s.ExportMarkdown(context.Background(), strings.Repeat("a", 32), filepath.Join(outDir, "x.md"))
	if err == nil {
		t.Fatal("expected error for missing chat")
	}
	for _, secret := range []string{strings.Repeat("a", 32), outDir, "x.md"} {
		if strings.Contains(err.Error(), secret) {
			t.Errorf("error leaked %q: %v", secret, err)
		}
	}
	badPath := filepath.Join(outDir, "missing-dir", "secret-name.md")
	_, err = s.ExportMarkdown(context.Background(), chat, badPath)
	if err == nil {
		t.Fatal("expected error for missing export dir")
	}
	for _, secret := range []string{chat, profID, outDir, "secret-name.md"} {
		if strings.Contains(err.Error(), secret) {
			t.Errorf("error leaked %q: %v", secret, err)
		}
	}

	// Store lock must never be held while writing to the target disk or calling progress.
	realWrite := s.io.write
	entered, resume := make(chan struct{}), make(chan struct{})
	var blockOnce, resumeOnce sync.Once
	unblock := func() { resumeOnce.Do(func() { close(resume) }) }
	defer unblock()
	s.io.write = func(f *os.File, p []byte) (int, error) {
		if bytes.HasPrefix(p, []byte("PK")) {
			blockOnce.Do(func() {
				close(entered)
				<-resume
			})
		}
		return realWrite(f, p)
	}
	done := make(chan error, 1)
	progressChecked := false
	go func() {
		_, err := s.ExportZip(context.Background(), nil, filepath.Join(outDir, "lock.zip"), func(_, _ int) {
			if !progressChecked {
				progressChecked = true
				if _, err := s.Meta(chat); err != nil {
					t.Error(err)
				}
			}
		})
		done <- err
	}()
	select {
	case <-entered:
	case <-time.After(3 * time.Second):
		t.Fatal("export never entered write")
	}
	opsDone := make(chan error, 1)
	go func() {
		id, _, err := s.BeginTurn("", "gemini-pro", "high", "trong lúc export", nil)
		if err != nil {
			opsDone <- err
			return
		}
		if _, err := s.EndTurn(id, Message{Text: "xong", Status: "done"}); err != nil {
			opsDone <- err
			return
		}
		if err := s.Rename(chat, "tên mới trong lúc export"); err != nil {
			opsDone <- err
			return
		}
		opsDone <- s.Delete([]string{other})
	}()
	select {
	case err := <-opsDone:
		if err != nil {
			t.Fatalf("concurrent store ops failed: %v", err)
		}
	case <-time.After(3 * time.Second):
		t.Fatal("store lock was held while writing export target")
	}
	unblock()
	if err := <-done; err != nil {
		t.Fatal(err)
	}
	s.io.write = realWrite
	if !progressChecked {
		t.Fatal("progress callback was not called")
	}
}

func TestExportZipConcurrentMutations(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	var ids []string
	for i := range 20 {
		id, _ := ask(t, s, "", fmt.Sprintf("cuộc %d", i))
		reply(t, s, id, strings.Repeat("nội dung ", 50))
		ids = append(ids, id)
	}
	// Mark one chat damaged in the middle; it must still export its readable messages.
	damagedID := ids[0]
	closeStore(t, s)
	p := chatPath(t, dir, damagedID)
	raw := lines(contents(t, p))
	put(t, p, slices.Concat(raw[0], raw[1], []byte("rác\n"), raw[2]))
	s = open(t, dir, c)

	outDir := t.TempDir()
	var wg sync.WaitGroup
	wg.Go(func() {
		for i := range 10 {
			out := filepath.Join(outDir, fmt.Sprintf("r-%d.zip", i))
			var lastDone, lastTotal int
			if _, err := s.ExportZip(context.Background(), nil, out, func(done, total int) {
				lastDone, lastTotal = done, total
			}); err != nil {
				t.Errorf("ExportZip %d: %v", i, err)
				return
			}
			if lastDone != lastTotal {
				t.Errorf("progress stopped at %d/%d", lastDone, lastTotal)
			}
		}
	})
	wg.Go(func() {
		for i := range 15 {
			id, _, err := s.BeginTurn("", "m", "e", fmt.Sprintf("mới %d", i), nil)
			if err != nil {
				t.Error(err)
				return
			}
			if _, err := s.EndTurn(id, Message{Text: "đáp", Status: "done"}); err != nil {
				t.Error(err)
				return
			}
			if err := s.Rename(ids[1+i%5], fmt.Sprintf("đổi %d", i)); err != nil && !errors.Is(err, ErrNotFound) {
				t.Error(err)
				return
			}
			if i%3 == 0 {
				if err := s.Delete([]string{ids[10+i/3]}); err != nil {
					t.Error(err)
					return
				}
			}
		}
	})
	wg.Wait()

	for i := range 10 {
		zipPath := filepath.Join(outDir, fmt.Sprintf("r-%d.zip", i))
		entries := readZip(t, zipPath)
		if len(entries) == 0 {
			t.Errorf("r-%d.zip is empty", i)
		}
		for name, e := range entries {
			if !utf8.ValidString(e.body) {
				t.Errorf("r-%d.zip entry %q is not valid UTF-8", i, name)
			}
			if !strings.HasPrefix(e.body, "# ") {
				t.Errorf("r-%d.zip entry %q does not start with '# '", i, name)
			}
		}
	}

	// Verify the damaged chat exports what could be read.
	md := filepath.Join(outDir, "damaged.md")
	if _, err := s.ExportMarkdown(context.Background(), damagedID, md); err != nil {
		t.Fatal(err)
	}
	got := string(contents(t, md))
	if !strings.Contains(got, "cuộc 0") || !strings.Contains(got, "nội dung") {
		t.Fatalf("damaged chat missing readable content:\n%s", got)
	}
}

func raceEnabled() bool {
	info, ok := debug.ReadBuildInfo()
	if !ok {
		return false
	}
	for _, s := range info.Settings {
		if s.Key == "-race" && s.Value == "true" {
			return true
		}
	}
	return false
}

func BenchmarkZip50MiB(b *testing.B) {
	b.Run("repeated", func(b *testing.B) { benchmarkZip(b, repeatedText(usualText)) })
	b.Run("random", func(b *testing.B) { benchmarkZip(b, randomText(usualText)) })
}

func benchmarkZip(b *testing.B, text func() string) {
	dir := benchDir(b)
	_, total := writeChats(b, dir, 50, 32, text)
	if total < Limit {
		b.Fatalf("only %d bytes", total)
	}
	s := open(b, dir, newClock())
	outDir := benchDir(b)
	b.SetBytes(int64(total))
	var samples []time.Duration
	var zipBytes int64
	for i := 0; b.Loop(); i++ {
		out := filepath.Join(outDir, fmt.Sprintf("out-%d.zip", i))
		start := time.Now()
		_, err := s.ExportZip(context.Background(), nil, out, nil)
		elapsed := time.Since(start)
		b.StopTimer()
		if err != nil {
			b.Fatal(err)
		}
		samples = append(samples, elapsed)
		info, err := os.Stat(out)
		if err != nil {
			b.Fatal(err)
		}
		zipBytes = info.Size()
		os.Remove(out)
		b.StartTimer()
	}
	b.StopTimer()
	out := filepath.Join(outDir, "sample.zip")
	// Twice, so that no pooled compressor of an earlier run is in the baseline.
	runtime.GC()
	runtime.GC()
	var before runtime.MemStats
	runtime.ReadMemStats(&before)
	var maxLive uint64
	sample := func() {
		runtime.GC()
		var m runtime.MemStats
		runtime.ReadMemStats(&m)
		if m.HeapAlloc > maxLive {
			maxLive = m.HeapAlloc
		}
	}
	realWrite := s.io.write
	var written, nextSample int64
	nextSample = 1
	s.io.write = func(f *os.File, p []byte) (int, error) {
		n, err := realWrite(f, p)
		written += int64(n)
		if written >= nextSample {
			sample()
			nextSample = written + 1<<20
		}
		return n, err
	}
	_, err := s.ExportZip(context.Background(), nil, out, nil)
	s.io.write = realWrite
	os.Remove(out)
	if err != nil {
		b.Fatal(err)
	}
	sample()
	var maxGrowth uint64
	if maxLive > before.HeapAlloc {
		maxGrowth = maxLive - before.HeapAlloc
	}
	b.ReportMetric(float64(maxGrowth)/(1<<20), "heap-MiB")
	b.ReportMetric(float64(zipBytes)/(1<<20), "zip-MiB")
	percentiles(b, samples)
}

func TestExportUnsentEdit(t *testing.T) {
	s := open(t, t.TempDir(), newClock())
	chat, first := ask(t, s, "", "first")
	reply(t, s, chat, "ok")
	_, second := ask(t, s, chat, "second")
	reply(t, s, chat, "ok")
	edit := func(q int) {
		t.Helper()
		if _, _, err := s.BeginEdit(chat, "m", "", "replacement", nil, q); err != nil {
			t.Fatal(err)
		}
	}
	edit(first)
	reply(t, s, chat, "ok")
	for _, q := range []int{second, first} {
		edit(q)
		for _, state := range []string{"running", "unsent"} {
			if state == "unsent" {
				if _, err := s.EndTurn(chat, Message{Status: "interrupted", Unsent: true}); err != nil {
					t.Fatal(err)
				}
			}
			check := func(format, body string) {
				t.Helper()
				if strings.Count(body, "*Đã sửa.*") != 1 || !strings.Contains(body, "\nfirst\n\n*Đã sửa.*\n") {
					t.Errorf("%s %s target %d: %q", format, state, q, body)
				}
			}
			check("md", exportedMarkdown(t, s, chat))
			path := filepath.Join(t.TempDir(), "out.zip")
			if r, err := s.ExportZip(t.Context(), nil, path, nil); err != nil || r.Damaged != 0 {
				t.Fatal(r, err)
			}
			entries := readZip(t, path)
			if len(entries) != 1 {
				t.Fatal(len(entries))
			}
			for _, e := range entries {
				check("zip", e.body)
			}
		}
	}
}

func TestExportEditInterruptedByLaterQuestion(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	chat, q := ask(t, s, "", "first")
	reply(t, s, chat, "ok")
	if _, _, err := s.BeginEdit(chat, "m", "", "replacement", nil, q); err != nil {
		t.Fatal(err)
	}
	closeStore(t, s)
	s = open(t, dir, c)
	ask(t, s, chat, "later")
	check := func(format, body string) {
		t.Helper()
		if !strings.Contains(body, "\nfirst\n\n*Đã sửa.*\n") || strings.Count(body, "*Đã sửa.*") != 1 {
			t.Fatalf("%s lost edit: %q", format, body)
		}
	}
	check("md", exportedMarkdown(t, s, chat))
	path := filepath.Join(t.TempDir(), "out.zip")
	if r, err := s.ExportZip(t.Context(), nil, path, nil); err != nil || r.Damaged != 0 {
		t.Fatal(r, err)
	}
	entries := readZip(t, path)
	if len(entries) != 1 {
		t.Fatal(len(entries))
	}
	for _, e := range entries {
		check("zip", e.body)
	}
}
