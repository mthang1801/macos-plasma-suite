package history

import (
	"bytes"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"
)

// benchDir is on the disk named by ISLAND_BENCH_DIR, so that fsync costs what it
// does for real; the usual temporary folder is in memory.
func benchDir(b *testing.B) string {
	base := os.Getenv("ISLAND_BENCH_DIR")
	if base == "" {
		return b.TempDir()
	}
	dir, err := os.MkdirTemp(base, "history-")
	if err != nil {
		b.Fatal(err)
	}
	b.Cleanup(func() { os.RemoveAll(dir) })
	return dir
}

// percentiles reports a p95 only from 200 samples or more (-benchtime=300x),
// and the slowest one otherwise.
func percentiles(b *testing.B, samples []time.Duration) {
	slices.Sort(samples)
	at := func(p int) float64 {
		return float64(samples[(len(samples)*p+99)/100-1]) / float64(time.Millisecond)
	}
	b.ReportMetric(at(50), "p50-ms")
	if len(samples) >= 200 {
		b.ReportMetric(at(95), "p95-ms")
	} else {
		b.ReportMetric(at(100), "max-ms")
	}
	b.ReportMetric(float64(len(samples)), "samples")
}

const paragraph = "Ngày đầu đi Đà Lạt: buổi sáng ghé chợ, buổi trưa ăn bánh căn, buổi chiều dạo quanh hồ Xuân Hương. "

// write puts whole conversations on disk without an fsync for every message.
func write(b *testing.B, dir string, chats, turns, answerBytes int) (ids []string, total int) {
	b.Helper()
	s := open(b, dir, newClock())
	chatDir := filepath.Join(profileDir(b, dir), chatsDir)
	closeStore(b, s)
	answer := strings.Repeat(paragraph, answerBytes/len(paragraph)+1)[:answerBytes]
	answer = strings.ToValidUTF8(answer, "")
	newest := newClock().now()
	for i := range chats {
		at := newest.Add(-time.Duration((i*7919)%chats) * time.Minute) // not in file order
		id, err := randomID()
		if err != nil {
			b.Fatal(err)
		}
		records := []record{{Seq: 1, At: at, Type: "chat", Title: fmt.Sprintf("Lịch đi Đà Lạt cuối tuần %d", i)}}
		for t := range turns {
			records = append(records,
				record{Seq: 2 + 2*t, At: at, Type: "user", Text: paragraph, Model: "gemini-pro", Effort: "high"},
				record{Seq: 3 + 2*t, At: at, Type: "answer", Text: answer, Millis: 8000, Status: "done"})
		}
		var data []byte
		for _, r := range records {
			line, err := encode(r)
			if err != nil {
				b.Fatal(err)
			}
			data = append(data, line...)
		}
		put(b, filepath.Join(chatDir, id+chatSuffix), data)
		ids, total = append(ids, id), total+len(data)
	}
	return ids, total
}

func BenchmarkListFirstPage1000(b *testing.B) {
	dir := benchDir(b)
	write(b, dir, 1000, 2, 1024)
	c := newClock()
	closeStore(b, open(b, dir, c)) // the index is now written
	page := func(b *testing.B, s *Store, q Query) {
		p, err := s.List(q)
		if err != nil || len(p.Rows) != 50 || p.Total != 1000 {
			b.Fatal(len(p.Rows), p.Total, err)
		}
	}
	for name, q := range map[string]Query{"list": {}, "search": {Search: "da lat"}} {
		b.Run(name, func(b *testing.B) {
			s := open(b, dir, c)
			var samples []time.Duration
			for b.Loop() {
				if q.Search != "" { // as the first search of a session: nothing folded yet
					b.StopTimer()
					for _, e := range s.entries {
						e.folded, e.foldedOf = "", ""
					}
					b.StartTimer()
				}
				start := time.Now()
				page(b, s, q)
				samples = append(samples, time.Since(start))
			}
			percentiles(b, samples)
			closeStore(b, s)
		})
	}
	b.Run("open-and-list", func(b *testing.B) {
		var samples []time.Duration
		for b.Loop() {
			start := time.Now()
			s, err := Open(dir, c.now)
			if err != nil {
				b.Fatal(err)
			}
			page(b, s, Query{})
			samples = append(samples, time.Since(start))
			s.Close()
		}
		percentiles(b, samples)
	})
}

func BenchmarkOpen1000Messages(b *testing.B) {
	for _, edits := range []int{0, 100} {
		b.Run(fmt.Sprintf("%d-edits", edits), func(b *testing.B) {
			dir := benchDir(b)
			ids, _ := write(b, dir, 1, 500, 1024)
			path := chatPath(b, dir, ids[0])
			data := lines(contents(b, path))
			// Both versions must read the same bytes, even the one without Edits.
			for i := range edits {
				line := 1 + 2*(500-edits+i)
				field := fmt.Sprintf(`"type":"user","edits":%d`, 2+2*i)
				data[line] = bytes.Replace(data[line], []byte(`"type":"user"`), []byte(field), 1)
			}
			raw := bytes.Join(data, nil)
			if bytes.Count(raw, []byte(`"edits":`)) != edits {
				b.Fatal("wrong number of edits")
			}
			put(b, path, raw)
			c := newClock()
			closeStore(b, open(b, dir, c)) // build the index before the first read
			check := func(b *testing.B, s *Store) {
				meta, msgs, err := s.Read(ids[0])
				if err != nil || meta.Damaged || len(msgs) != 1000 {
					b.Fatal(meta, len(msgs), err)
				}
			}
			b.Run("first", func(b *testing.B) {
				b.ReportAllocs()
				for b.Loop() {
					b.StopTimer()
					s, err := Open(dir, c.now)
					if err != nil {
						b.Fatal(err)
					}
					if s.entries[ids[0]].loaded {
						b.Fatal("conversation already loaded")
					}
					b.StartTimer()
					check(b, s)
					b.StopTimer()
					closeStore(b, s)
					b.StartTimer()
				}
			})
			b.Run("repeated", func(b *testing.B) {
				s := open(b, dir, c)
				check(b, s)
				b.ReportAllocs()
				for b.Loop() {
					check(b, s)
				}
			})
		})
	}
}

func BenchmarkOpen1MiB(b *testing.B) {
	for name, shape := range map[string][2]int{"long-answers": {32, 32 << 10}, "short-answers": {1100, 700}} {
		b.Run(name, func(b *testing.B) {
			dir := benchDir(b)
			ids, total := write(b, dir, 1, shape[0], shape[1])
			if total < 1<<20 {
				b.Fatalf("only %d bytes", total)
			}
			s := open(b, dir, newClock())
			var samples []time.Duration
			b.SetBytes(int64(total))
			for b.Loop() {
				start := time.Now()
				_, msgs, err := s.Read(ids[0])
				samples = append(samples, time.Since(start))
				if err != nil || len(msgs) != 2*shape[0] {
					b.Fatal(len(msgs), err)
				}
			}
			percentiles(b, samples)
		})
	}
}

// BenchmarkBeginTurnFsync needs ISLAND_BENCH_DIR: in memory, fsync is free.
func BenchmarkBeginTurnFsync(b *testing.B) {
	if os.Getenv("ISLAND_BENCH_DIR") == "" {
		b.Skip("set ISLAND_BENCH_DIR to an empty folder on a real disk")
	}
	question := strings.ToValidUTF8(strings.Repeat(paragraph, 40)[:4096], "")
	answer := Message{Text: strings.ToValidUTF8(strings.Repeat(paragraph, 280)[:usualText], ""), Status: "done"}
	for _, kind := range []string{"question", "new-chat", "answer"} {
		b.Run(kind, func(b *testing.B) {
			s := open(b, benchDir(b), newClock())
			chat := ""
			var samples []time.Duration
			// timed counts one call; everything else runs with the timer stopped.
			timed := func(call func() error) {
				b.StartTimer()
				start := time.Now()
				err := call()
				samples = append(samples, time.Since(start))
				b.StopTimer()
				if err != nil {
					b.Fatal(err)
				}
			}
			for b.Loop() {
				b.StopTimer()
				if chat == "" || s.used > Limit/2 { // before it is full
					if err := s.DeleteAll(); err != nil {
						b.Fatal(err)
					}
					chat, _ = ask(b, s, "", question)
					reply(b, s, chat, "x")
				}
				into := chat
				if kind == "new-chat" {
					into = ""
				}
				var id string
				begin := func() (err error) {
					id, _, err = s.BeginTurn(into, "gemini-pro", "high", question, nil)
					return err
				}
				if kind == "answer" {
					if err := begin(); err != nil {
						b.Fatal(err)
					}
					timed(func() error { _, err := s.EndTurn(id, answer); return err })
				} else {
					timed(begin)
					if _, err := s.EndTurn(id, Message{Status: "done"}); err != nil {
						b.Fatal(err)
					}
				}
				b.StartTimer() // b.Loop wants it running
			}
			percentiles(b, samples)
		})
	}
}

func BenchmarkRebuild50MiB(b *testing.B) {
	for name, shape := range map[string][3]int{
		"long-answers": {50, 32, 32 << 10},
		"short-lines":  {800, 44, 1150},
	} {
		b.Run(name, func(b *testing.B) {
			dir := benchDir(b)
			_, total := write(b, dir, shape[0], shape[1], shape[2])
			if total < Limit {
				b.Fatalf("only %d bytes", total)
			}
			index := filepath.Join(profileDir(b, dir), indexFile)
			c := newClock()
			var samples []time.Duration
			b.SetBytes(int64(total))
			for b.Loop() {
				b.StopTimer()
				os.Remove(index)
				b.StartTimer()
				start := time.Now()
				s, err := Open(dir, c.now)
				samples = append(samples, time.Since(start))
				b.StopTimer()
				if err != nil || len(s.entries) != shape[0] {
					b.Fatal(err)
				}
				s.Close()
				b.StartTimer()
			}
			percentiles(b, samples)
		})
	}
}
