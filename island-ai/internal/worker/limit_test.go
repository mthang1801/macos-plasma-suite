package worker

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"testing"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
)

type countPrompter struct{ n int }

func (p *countPrompter) Prompt(context.Context, acp.Turn) error { p.n++; return nil }

// A Limit of 0 is no limit; another one is kept, with what is gone already.
func TestBudgetLimit(t *testing.T) {
	for _, c := range []struct {
		budget Budget
		taken  int
	}{{Budget{}, 12}, {Budget{Limit: 3}, 3}, {Budget{Used: 2, Limit: 3}, 1}, {Budget{Used: 3, Limit: 3}, 0}} {
		in, send := io.Pipe()
		out, events := io.Pipe()
		p := &countPrompter{}
		done := make(chan error, 1)
		go func() {
			err := Dialog(t.Context(), in, events, c.budget, &ModelState{}, func(_ context.Context, take func(Prompter) error) error {
				return take(p)
			})
			events.Close()
			in.Close() // a message past the limit is not read
			done <- err
		}()
		seen := make(chan struct{}, 16)
		go func() {
			for dec := json.NewDecoder(out); ; {
				var ev Event
				if dec.Decode(&ev) != nil {
					close(seen)
					return
				}
				seen <- struct{}{}
			}
		}()
		for range 12 {
			var line bytes.Buffer
			json.NewEncoder(&line).Encode(Message{Kind: "send", Text: "một"})
			if _, err := send.Write(line.Bytes()); err != nil {
				break
			}
			if _, ok := <-seen; !ok {
				break
			}
		}
		send.Close()
		if err := <-done; err != nil || p.n != c.taken {
			t.Errorf("%+v: took %d messages, want %d, err=%v", c.budget, p.n, c.taken, err)
		}
	}
}
