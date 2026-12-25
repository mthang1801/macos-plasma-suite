package broker

// Random interleavings around a CLI that ends: deaths, failed starts, the
// owner's actions and delays at the broker's steps and at the history.

import (
	"encoding/json"
	"errors"
	"fmt"
	"math/rand/v2"
	"os"
	"slices"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/history"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/worker"
)

// chaos speaks for every worker of one life of the helper.
type chaos struct {
	mu       sync.Mutex
	random   *rand.Rand
	calm     atomic.Bool // no more faults
	offered  map[string]int
	taken    map[string]int
	sessions int
	runs     int
	trace    []string // what happened, in order
}

func (c *chaos) note(format string, args ...any) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.trace = append(c.trace, fmt.Sprintf(format, args...))
}

func (c *chaos) n(n int) int {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.random.IntN(n)
}

// fault reports one time in n, until calm.
func (c *chaos) fault(n int) bool { return !c.calm.Load() && c.n(n) == 0 }

func (c *chaos) dawdle() {
	if c.fault(3) {
		time.Sleep(time.Duration(c.n(3000)) * time.Microsecond)
	}
}

func (c *chaos) took(text string) int {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.taken[text]
}

func (c *chaos) drive(run *handRun) {
	c.mu.Lock()
	c.runs++
	no := c.runs
	c.mu.Unlock()
	say := func(kind, value string) {
		c.dawdle()
		if kind != "catalog" {
			c.note("run %d says %s %s", no, kind, value)
		}
		_ = json.NewEncoder(run.line).Encode(worker.Event{Kind: kind, Value: value})
	}
	defer func() { // whatever it was told after it ended
		for range run.got {
		}
	}()
	catalog := func(current string) string {
		value, _ := worker.EncodeCatalog([]acp.Choice{
			{Value: "gemini-4-hydrogen", Name: "Gemini", Current: current == "gemini-4-hydrogen"},
			{Value: "gemini-flash", Name: "Flash", Current: current == "gemini-flash"},
		}, nil)
		return value
	}
	if c.fault(15) {
		shutLine(run.line)
		return
	}
	say("catalog", catalog("gemini-4-hydrogen"))
	say("ready", "gemini-4-hydrogen")
	answering := false // an answer that waits for "cancel", or for calm
	tick := time.NewTicker(time.Millisecond)
	defer tick.Stop()
	for {
		var m workerMsg
		var open bool
		select {
		case m, open = <-run.got:
			if !open {
				return
			}
		case <-tick.C:
			if answering && (c.calm.Load() || c.n(20) == 0) {
				answering = false
				say("done", "")
			}
			continue
		}
		c.note("run %d gets %s %s%s", no, m.Kind, m.Text, m.Value)
		switch m.Kind {
		case "open":
			switch {
			case c.fault(20):
				say("open-failed", "gone")
			case c.fault(30):
				say("open-failed", "quota")
			case c.fault(8):
				say("cli-gone", "")
				return
			case c.fault(15):
				say("interrupted", "eof")
				return
			case c.fault(20):
				shutLine(run.line)
				return
			default:
				id := m.Value
				if id == "" {
					c.mu.Lock()
					c.sessions++
					id = "s" + strconv.Itoa(c.sessions)
					c.mu.Unlock()
				}
				say("opened", id)
				if c.fault(10) {
					say("cli-gone", "")
					return
				}
			}
		case "send":
			c.mu.Lock()
			c.offered[m.Text]++
			c.mu.Unlock()
			if c.fault(5) { // the CLI did not get it
				say("cli-gone", "")
				return
			}
			c.mu.Lock()
			c.taken[m.Text]++
			c.mu.Unlock()
			switch {
			case c.fault(12):
				shutLine(run.line)
				return
			case c.fault(15):
				say("interrupted", "eof")
				return
			case c.fault(5):
				say("delta", "đáp")
				answering = true
			default:
				say("delta", "đáp")
				say("done", "")
				if c.fault(8) { // between two turns
					say("cli-gone", "")
					return
				}
			}
		case "cancel":
			if answering {
				answering = false
				say("cancelled", "")
			}
		case "model":
			say("catalog", catalog(m.Value))
			say("chosen", m.Value)
		}
	}
}

// Read synthesizes an interrupted answer for a missing line. Check the actual
// writes under histMu, even for conversations deleted before the final read.
type answerKey struct {
	chat string
	id   int
}

type chaosHistory struct {
	t *testing.T
	histStore
	c         *chaos
	questions map[string]string
	pending   map[answerKey]string
}

func (s *chaosHistory) BeginTurn(chat, model, effort, text string, items []history.Item) (string, int, error) {
	s.c.dawdle()
	id, seq, err := s.histStore.BeginTurn(chat, model, effort, text, items)
	if err == nil {
		if s.questions[text] != "" {
			s.t.Errorf("duplicate question %q", text)
		}
		s.questions[text] = id
		s.pending[answerKey{id, seq + 1}] = text
	}
	return id, seq, err
}

func (s *chaosHistory) EndTurn(chat string, answer history.Message) (int, error) {
	s.c.dawdle()
	id, err := s.histStore.EndTurn(chat, answer)
	if err == nil {
		key := answerKey{chat, id}
		if _, ok := s.pending[key]; !ok {
			s.t.Errorf("unexpected answer %v", key)
		}
		delete(s.pending, key)
	}
	return id, err
}

func (s *chaosHistory) SetSession(chat string, session history.Session) error {
	s.c.dawdle()
	if s.c.fault(30) {
		return errors.New("disk")
	}
	return s.histStore.SetSession(chat, session)
}

// Whatever comes of it: the CLI takes no message twice, what is refused was
// never taken, nothing hangs, nothing is lost and the page has every question.
// ISLAND_AI_RANDOM sets how many lives of the helper are tried.
func TestRandomInterleavings(t *testing.T) {
	lives := 24
	if count := os.Getenv("ISLAND_AI_RANDOM"); count != "" {
		n, err := strconv.Atoi(count)
		if err != nil || n < 1 {
			t.Fatal("ISLAND_AI_RANDOM must be positive")
		}
		lives = max(lives, n)
	}
	for life := range lives {
		t.Run(strconv.Itoa(life), func(t *testing.T) { interleave(t, uint64(life)) })
	}
}

func interleave(t *testing.T, seed uint64) {
	c := &chaos{random: rand.New(rand.NewPCG(seed, 1)), offered: map[string]int{}, taken: map[string]int{}}
	h := newHandRig(t, onADesktop, func(config *Config) {
		log := config.Log
		config.Log = func(line string) {
			c.note("log %s", line)
			log(line)
		}
	})
	defer func() {
		if t.Failed() {
			c.mu.Lock()
			defer c.mu.Unlock()
			t.Log("\n" + strings.Join(c.trace, "\n"))
		}
	}()
	h.state_()
	h.tr.histMu.Lock()
	h.tr.mu.Lock()
	h.tr.turnStep = func(step string) { c.note("step %s", step); c.dawdle() }
	disk := &chaosHistory{histStore: h.tr.hist, c: c, t: t,
		questions: map[string]string{}, pending: map[answerKey]string{}}
	h.tr.hist = disk
	h.tr.mu.Unlock()
	h.tr.histMu.Unlock()
	over := make(chan struct{})
	var drivers sync.WaitGroup
	drivers.Go(func() {
		for {
			select {
			case run := <-h.runs:
				drivers.Go(func() { c.drive(run) })
			case <-over:
				return
			}
		}
	})
	stop := sync.OnceFunc(func() {
		h.quit()
		close(over)
		drivers.Wait()
	})
	defer stop()

	tokens := map[string]string{} // the text of each turn
	refused := map[string]bool{}
	deleted := map[string]bool{}
	var owed, chats []string // texts that have to turn up somewhere
	judge := func(got chatReply) chatReply {
		t.Helper()
		if text := tokens[got.Turn.Token]; got.Turn.State == "refused" && text != "" && !refused[text] {
			refused[text] = true
			c.note("sees %s refused: %s", text, got.Turn.Reason)
			// A disconnect gives a message back whose write has not returned.
			if c.took(text) != 0 && got.Turn.Reason != reasonCancelled {
				t.Fatalf("%q is refused although the CLI got it", text)
			}
		}
		if got.Chat != "" && !slices.Contains(chats, got.Chat) {
			chats = append(chats, got.Chat)
		}
		return got
	}
	look := func() chatReply { t.Helper(); return judge(h.state_()) }
	act := func(req string) string {
		t.Helper()
		c.note("asks %s", req)
		reply, name, err := h.callErr(req)
		if err != nil {
			t.Fatal(err)
		}
		judge(reply)
		c.note("is told %q", name)
		return name
	}
	for k := 0; k < 40; k++ {
		now := look()
		switch x := c.n(100); {
		case x < 35:
			// As the tab does, nothing is sent while a turn is opening: its
			// outcome would be written over before it was looked at.
			if now = look(); now.Turn.State == "opening" {
				break
			}
			text := fmt.Sprintf("m%d", k)
			req, token := h.turnRequest(text, now.Chat, nil)
			tokens[token] = text
			c.note("sends %s to %q", text, now.Chat)
			reply, name, err := h.callErr(req)
			if err != nil {
				t.Fatal(err)
			}
			c.note("is told %q %s", name, reply.Turn.State)
			if name == "" {
				owed = append(owed, text)
				judge(reply)
			}
		case x < 47:
			act("cancel")
		case x < 52:
			act("logout")
			if c.n(3) != 0 {
				h.until("off", func(r chatReply) bool { return r.State == stateOff })
				act("connect")
			}
		case x < 55:
			if now.State == stateOff {
				act("connect")
			}
		case x < 63:
			act("chat-new")
		case x < 68:
			if len(chats) > 0 {
				act("chat-open:" + chats[c.n(len(chats))])
			}
		case x < 72:
			if now.Chat != "" && act(fmt.Sprintf(`chat-delete:{"IDs":[%q],"Run":%q}`, now.Chat, now.Run)) == "" {
				deleted[now.Chat] = true
			}
		case x < 77:
			if now.Model == "gemini-flash" {
				act("model:gemini-4-hydrogen")
			} else {
				act("model:gemini-flash")
			}
		case x < 80:
			act("retry")
		case x < 87:
			if c.n(2) == 0 {
				h.mu2.Lock()
				h.fail[h.count+1] = errors.New("no agy")
				h.mu2.Unlock()
				c.note("the next start fails")
			}
		case x < 93:
			c.note("later")
			h.advance(time.Duration(1+c.n(90)) * time.Second)
		}
		time.Sleep(time.Duration(c.n(2000)) * time.Microsecond)
	}

	c.calm.Store(true)
	h.mu2.Lock()
	clear(h.fail)
	h.mu2.Unlock()
	for deadline := time.Now().Add(5 * time.Second); ; time.Sleep(time.Millisecond) {
		h.tr.mu.Lock()
		settled := h.tr.live == nil && h.tr.pending == nil && h.tr.opening == nil && !h.tr.pendingModel &&
			(h.tr.sup.state == runOff || h.tr.sup.state == runOn)
		h.tr.mu.Unlock()
		if got := look(); settled && got.Turn.State != "opening" && got.State != "streaming" && got.State != "connecting" {
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("it hangs: %+v", h.state_())
		}
	}

	// The page has every question of the conversation it shows.
	got, blocks, _ := h.read()
	if got.Chat != "" && got.State != stateOff {
		_, messages, err := h.tr.hist.Read(got.Chat)
		if err != nil {
			t.Fatal(err)
		}
		for _, m := range messages {
			if m.Role != "user" {
				continue
			}
			i := slices.IndexFunc(blocks, func(b chatBlock) bool { return b.Role == "user" && b.Message == m.ID && b.Text == m.Text })
			if i < 0 || i+1 == len(blocks) || blocks[i+1].Role == "user" {
				t.Fatalf("missing question or answer for %q: %+v", m.Text, blocks)
			}
		}
	}
	// Every question on disk has its answer, and no message is lost.
	var stored []string
	page, err := h.tr.hist.List(history.Query{Limit: 50})
	if err != nil {
		t.Fatal(err)
	}
	for _, row := range page.Rows {
		_, messages, err := h.tr.hist.Read(row.ID)
		if err != nil {
			t.Fatal(err)
		}
		if len(messages)%2 != 0 {
			t.Fatalf("missing answer: %+v", messages)
		}
		for i, m := range messages {
			if i%2 == 0 {
				if m.Role != "user" || messages[i+1].Role != "assistant" || messages[i+1].ID != m.ID+1 || slices.Contains(stored, m.Text) {
					t.Fatalf("unpaired or repeated question: %+v", messages)
				}
				stored = append(stored, m.Text)
			} else if !slices.Contains([]string{"done", "empty", "stopped", "interrupted"}, m.Status) {
				t.Fatalf("invalid answer: %+v", m)
			}
		}
	}
	func() {
		h.tr.histMu.Lock()
		defer h.tr.histMu.Unlock()
		if len(disk.pending) != 0 {
			t.Fatalf("missing answer lines: %v", disk.pending)
		}
		for _, text := range owed {
			id := disk.questions[text]
			if id == "" && (!refused[text] || c.took(text) != 0) || id != "" && !deleted[id] && !slices.Contains(stored, text) {
				t.Fatalf("%q is lost", text)
			}
		}
	}()

	// And the helper still answers.
	c.note("the end")
	h.advance(2 * time.Minute)
	switch h.state_().State {
	case "stopped":
		h.must("retry")
	case stateOff:
		h.must("connect")
	}
	h.until("at rest", func(r chatReply) bool { return r.State == "idle" || r.State == "ready" })
	h.must("chat-new")
	_, token := h.send("khỏe")
	h.until("answered", func(r chatReply) bool {
		return r.Turn.Token == token && r.Turn.State == "sent" && r.State == "ready" && r.Live == ""
	})
	stop()
	c.mu.Lock()
	defer c.mu.Unlock()
	for text, n := range c.offered {
		if n > 2 {
			t.Fatalf("%q was offered to %d workers", text, n)
		}
	}
	for text, n := range c.taken {
		if n > 1 {
			t.Fatalf("the CLI got %q %d times", text, n)
		}
	}
}

// The worker drains a late write after cli-gone. Its CLI cannot take it.
func TestRandomWorkerDrainsAfterGone(t *testing.T) {
	reader, line, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	defer reader.Close()
	defer line.Close()
	// This seed ends the CLI instead of answering open.
	c := &chaos{random: rand.New(rand.NewPCG(33, 1)), offered: map[string]int{}, taken: map[string]int{}}
	r := &handRun{line: line, got: make(chan workerMsg, 2)}
	r.got <- workerMsg{Kind: "open"}
	r.got <- workerMsg{Kind: "send", Text: "late"}
	close(r.got)
	c.drive(r)
	if !strings.Contains(strings.Join(c.trace, " "), "says cli-gone") || c.took("late") != 0 || len(r.got) != 0 {
		t.Fatal(c.trace)
	}
}
