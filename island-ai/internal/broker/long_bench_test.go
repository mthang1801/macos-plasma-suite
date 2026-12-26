package broker

import (
	"encoding/json"
	"fmt"
	"strings"
	"testing"
	"time"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/history"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/worker"
)

// What one long answer costs the helper, step by step:
//
//	go test -run '^$' -bench LongAnswer -benchmem ./internal/broker
func BenchmarkLongAnswer(b *testing.B) {
	for _, size := range []int{32 << 10, 256 << 10, 512 << 10} {
		text := markdownAnswer(size)
		text += strings.Repeat("x", size-len(text))
		chunks := splitUTF8(text, worker.InputLimit)
		name := fmt.Sprintf("%dKiB", size>>10)
		every := func(b *testing.B, p *Broker) {
			for n, k, more := 0, 0, true; more; {
				data, ok := p.pollPage(n, k, false)
				if !ok {
					b.Fatal("page", n, k)
				}
				n, k, more = nextCursor(b, data)
			}
		}
		// A delta and the poll that follows it, as the tab does while it watches.
		b.Run(name+"/stream", func(b *testing.B) {
			b.ReportAllocs()
			for b.Loop() {
				p := &Broker{}
				var live strings.Builder
				n, k := 0, 0
				for _, c := range chunks {
					live.WriteString(c)
					p.panel.preview = &live
					data, ok := p.pollPage(n, k, false)
					if !ok {
						b.Fatal("page", n, k)
					}
					n, k, _ = nextCursor(b, data)
				}
			}
		})
		b.Run(name+"/store", func(b *testing.B) {
			s, err := history.Open(b.TempDir(), time.Now)
			if err != nil {
				b.Fatal(err)
			}
			defer s.Close()
			b.ReportAllocs()
			for b.Loop() {
				b.StopTimer()
				chat, _, err := s.BeginTurn("", "m", "high", "dài", nil)
				b.StartTimer()
				if err == nil {
					_, err = s.EndTurn(chat, history.Message{Text: text, Status: "done"})
				}
				b.StopTimer()
				if err == nil {
					err = s.Delete([]string{chat})
				}
				if err != nil {
					b.Fatal(err)
				}
				b.StartTimer()
			}
		})
		b.Run(name+"/show", func(b *testing.B) {
			b.ReportAllocs()
			for b.Loop() {
				p := &Broker{}
				p.panel.appendAssistantMarkdown(text)
				every(b, p)
			}
		})
		// "Sao chép": every part of the answer, each read from the store.
		b.Run(name+"/copy", func(b *testing.B) {
			s, err := history.Open(b.TempDir(), time.Now)
			if err != nil {
				b.Fatal(err)
			}
			defer s.Close()
			chat, _, err := s.BeginTurn("", "m", "high", "dài", nil)
			msg := 0
			if err == nil {
				msg, err = s.EndTurn(chat, history.Message{Text: text, Status: "done"})
			}
			if err != nil {
				b.Fatal(err)
			}
			p := &Broker{hist: s}
			p.view.State = "ready"
			b.ReportAllocs()
			for b.Loop() {
				for offset, more := 0, true; more; {
					raw, derr := p.answerText(fmt.Sprintf(`{"Chat":%q,"Message":%d,"Offset":%d}`, chat, msg, offset))
					var part answerReply
					if derr != nil || json.Unmarshal([]byte(raw), &part) != nil {
						b.Fatal(derr)
					}
					offset, more = part.Offset, part.More
				}
			}
		})
	}
}

func nextCursor(b *testing.B, data []byte) (int, int, bool) {
	var page trialPage
	if json.Unmarshal(data, &page) != nil {
		b.Fatal("not a page")
	}
	n, k, ok := parseCursor(page.Next)
	if !ok {
		b.Fatal(page.Next)
	}
	return n, k, page.More
}
