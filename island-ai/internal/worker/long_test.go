package worker

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"strings"
	"testing"
	"testing/synctest"
	"time"
	"unicode/utf8"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
)

// cliFrame is what the scripted CLI reads of a request.
type cliFrame struct {
	ID     int
	Method string
	Params struct{ SessionID string }
}

// longRig is a real worker dialog over a real ACP client, with the test as the
// CLI. It is used inside a synctest bubble, where time is fake.
type longRig struct {
	t      *testing.T
	stdout *io.PipeWriter // of the CLI
	send   *io.PipeWriter // of the broker
	asked  chan cliFrame
	events chan Event
	done   chan error
	starts int
}

func newLongRig(t *testing.T) *longRig {
	r := &longRig{t: t, asked: make(chan cliFrame, 64), events: make(chan Event, 4096), done: make(chan error, 1)}
	in, send := io.Pipe()
	out, events := io.Pipe()
	r.send = send
	go func() {
		for dec := json.NewDecoder(out); ; {
			var ev Event
			if dec.Decode(&ev) != nil {
				close(r.events)
				return
			}
			r.events <- ev
		}
	}()
	state := ModelState{}
	cli := make(chan struct{}, 1)
	go func() {
		err := Dialog(t.Context(), in, events, Budget{}, &state, func(ctx context.Context, take func(Prompter) error) error {
			r.starts++
			stdin, toCLI := io.Pipe()
			fromCLI, stdout := io.Pipe()
			r.stdout = stdout
			go func() {
				for lines := bufio.NewScanner(stdin); lines.Scan(); {
					var f cliFrame
					if json.Unmarshal(lines.Bytes(), &f) != nil {
						break
					}
					r.asked <- f
				}
			}()
			cli <- struct{}{}
			defer stdin.Close()
			defer stdout.Close()
			return Connect(ctx, acp.New(fromCLI, toCLI), events, &state, take)
		})
		events.Close()
		in.Close()
		r.done <- err
	}()
	// A failed test must still let every goroutine of the bubble end.
	t.Cleanup(func() {
		r.send.Close()
		r.stdout.Close()
		synctest.Wait()
	})
	<-cli
	r.answer("initialize", `{"protocolVersion":1,"authMethods":[{"id":"oauth-personal"}]}`)
	r.answer("session/new", `{"sessionId":"chat","configOptions":[{"id":"m","category":"model","type":"select","currentValue":"gemini-4-hydrogen-medium","options":[{"value":"gemini-4-hydrogen-medium"}]}]}`)
	r.event("catalog")
	r.event("ready")
	return r
}

func (r *longRig) request(method string) cliFrame {
	r.t.Helper()
	select {
	case f := <-r.asked:
		if f.Method != method {
			r.t.Fatalf("the CLI got %s, want %s", f.Method, method)
		}
		return f
	case <-time.After(time.Minute):
		r.t.Fatalf("the CLI never got %s", method)
		return cliFrame{}
	}
}

func (r *longRig) say(line string) {
	r.t.Helper()
	if _, err := io.WriteString(r.stdout, line+"\n"); err != nil {
		r.t.Fatal("the worker stopped reading the CLI", err)
	}
}

func (r *longRig) answer(method, result string) {
	r.t.Helper()
	f := r.request(method)
	r.say(fmt.Sprintf(`{"jsonrpc":"2.0","id":%d,"result":%s}`, f.ID, result))
}

func (r *longRig) update(kind, text string) {
	r.t.Helper()
	quoted, _ := json.Marshal(text)
	r.say(fmt.Sprintf(`{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"chat","update":{"sessionUpdate":%q,"content":{"type":"text","text":%s}}}}`, kind, quoted))
}

func (r *longRig) chunk(text string) { r.t.Helper(); r.update("agent_message_chunk", text) }

func (r *longRig) prompt() cliFrame {
	r.t.Helper()
	if err := json.NewEncoder(r.send).Encode(Message{Kind: "send", Text: "một"}); err != nil {
		r.t.Fatal(err)
	}
	return r.request("session/prompt")
}

func (r *longRig) end(prompt cliFrame, reason string) {
	r.t.Helper()
	r.say(fmt.Sprintf(`{"jsonrpc":"2.0","id":%d,"result":{"stopReason":%q}}`, prompt.ID, reason))
}

func (r *longRig) event(kind string) Event {
	r.t.Helper()
	select {
	case ev := <-r.events:
		if ev.Kind != kind {
			r.t.Fatalf("event %s %.40q, want %s", ev.Kind, ev.Value, kind)
		}
		return ev
	case <-time.After(time.Minute):
		r.t.Fatalf("no %s event", kind)
		return Event{}
	}
}

// text reads deltas up to the event that ends the turn.
func (r *longRig) text() (string, Event) {
	r.t.Helper()
	var b strings.Builder
	for {
		select {
		case ev := <-r.events:
			if ev.Kind != "delta" {
				return b.String(), ev
			}
			b.WriteString(ev.Value)
		case <-time.After(time.Minute):
			r.t.Fatal("the turn did not end")
		}
	}
}

// quiet reports that nothing has been said once everything has settled.
func (r *longRig) quiet() {
	r.t.Helper()
	synctest.Wait()
	select {
	case ev := <-r.events:
		r.t.Fatalf("event %s %.40q, want none", ev.Kind, ev.Value)
	default:
	}
}

func (r *longRig) close() {
	r.t.Helper()
	r.send.Close()
	if err := <-r.done; err != nil {
		r.t.Fatal(err)
	}
}

// A turn has no time of its own: it runs for as long as something comes.
func TestAnswerRunsPastSixtyFiveSeconds(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		r := newLongRig(t)
		p := r.prompt()
		for range 20 {
			time.Sleep(30 * time.Second)
			r.chunk("x")
			r.event("delta")
		}
		r.end(p, "end_turn")
		r.event("done")
		r.close()
	})
}

// Three minutes without any sign of the CLI: the connection counts as lost.
// Text, tool and thinking updates are all signs, and the text stays.
func TestSilenceEndsTurnKeepsText(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		r := newLongRig(t)
		r.prompt()
		almost := 3*time.Minute - time.Second
		time.Sleep(almost) // before the first word too
		r.chunk("phần đầu")
		if ev := r.event("delta"); ev.Value != "phần đầu" {
			t.Fatal("lost text", ev.Value)
		}
		for _, kind := range []string{"tool_call", "tool_call_update", "agent_thought_chunk", "plan"} {
			time.Sleep(almost)
			r.quiet()
			r.update(kind, "…")
		}
		time.Sleep(almost)
		r.quiet()
		time.Sleep(2 * time.Second)
		if ev := r.event("interrupted"); ev.Value != "timeout" {
			t.Fatal(ev)
		}
		r.send.Close()
		<-r.done
	})
}

// A tool result is a list, which is read past: it is a sign all the same.
func TestToolResultIsASign(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		r := newLongRig(t)
		p := r.prompt()
		for range 3 {
			time.Sleep(2 * time.Minute)
			r.say(`{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"chat","update":{"sessionUpdate":"tool_call_update","content":[{"type":"content","content":{"type":"text","text":"kết quả"}}]}}}`)
		}
		r.quiet()
		r.end(p, "end_turn")
		r.event("empty")
		r.close()
	})
}

// fill says more than an answer may hold, in Vietnamese so that the cut falls
// inside a letter.
func fill(r *longRig) {
	r.t.Helper()
	chunk := strings.Repeat("ệ", 10000) // 30000 bytes
	for range AnswerLimit / len(chunk) {
		r.chunk(chunk)
	}
	r.chunk(chunk)
}

// At the limit the CLI's turn is cancelled, what came is kept and the session
// takes the next message.
func TestAnswerAtLimitKeepsSession(t *testing.T) {
	for _, ending := range []string{"cancelled", "end_turn"} {
		t.Run(ending, func(t *testing.T) {
			synctest.Test(t, func(t *testing.T) {
				r := newLongRig(t)
				p := r.prompt()
				var kept string
				var last Event
				read := make(chan struct{})
				go func() { kept, last = r.text(); close(read) }()
				fill(r)
				if c := r.request("session/cancel"); c.Params.SessionID != "chat" {
					t.Fatal("cancelled", c.Params.SessionID)
				}
				r.chunk("thừa") // on its way before the CLI heard
				r.end(p, ending)
				<-read
				if last.Kind != "limit" || last.Value != "" {
					t.Fatal("the turn ended as", last)
				}
				if len(kept) > AnswerLimit || len(kept) <= AnswerLimit-utf8.UTFMax || !utf8.ValidString(kept) || strings.Trim(kept, "ệ") != "" {
					t.Fatal("kept", len(kept), "of", AnswerLimit)
				}
				again := r.prompt()
				if again.Params.SessionID != "chat" || again.ID != p.ID+1 || r.starts != 1 {
					t.Fatal("not the same session", again, r.starts)
				}
				r.chunk("tiếp theo")
				r.event("delta")
				r.end(again, "end_turn")
				r.event("done")
				r.close()
			})
		})
	}
}

// Only the client's own deadline excuses a broken exchange.
func TestCancelGrace(t *testing.T) {
	for _, test := range []struct {
		name, want    string
		partial, dies bool
	}{
		{"ignored", "cancelled", false, false},
		{"ignored mid-line", "cancelled", true, false},
		{"CLI exits", "eof", false, true},
		{"CLI exits mid-line", "eof", true, true},
	} {
		t.Run(test.name, func(t *testing.T) {
			synctest.Test(t, func(t *testing.T) {
				r := newLongRig(t)
				r.prompt()
				if err := json.NewEncoder(r.send).Encode(Message{Kind: "cancel"}); err != nil {
					t.Fatal(err)
				}
				r.request("session/cancel")
				if test.partial {
					if _, err := io.WriteString(r.stdout, `{"jsonrpc":`); err != nil {
						t.Fatal(err)
					}
				}
				time.Sleep(4 * time.Second)
				r.quiet()
				if test.dies {
					r.stdout.Close()
				}
				ev := r.event("interrupted")
				r.send.Close()
				<-r.done
				if ev.Value != test.want {
					t.Fatalf("got %q, want %q", ev.Value, test.want)
				}
			})
		})
	}
}

// A CLI that does not stop at the limit is given up, as one that does not stop
// when asked.
func TestAnswerAtLimitWithoutAStop(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		r := newLongRig(t)
		r.prompt()
		var last Event
		read := make(chan struct{})
		go func() { _, last = r.text(); close(read) }()
		fill(r)
		r.request("session/cancel")
		<-read
		if last.Kind != "interrupted" || last.Value != "cancelled" {
			t.Fatal("the turn ended as", last)
		}
		r.send.Close()
		<-r.done
	})
}

// An answer of exactly the limit is whole.
func TestAnswerOfTheLimitIsWhole(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		r := newLongRig(t)
		p := r.prompt()
		var kept string
		var last Event
		read := make(chan struct{})
		go func() { kept, last = r.text(); close(read) }()
		chunk := strings.Repeat("x", 1<<15)
		for range AnswerLimit / len(chunk) {
			r.chunk(chunk)
		}
		r.end(p, "end_turn")
		<-read
		if last.Kind != "done" || len(kept) != AnswerLimit || AnswerLimit != 512<<10 {
			t.Fatal(last, len(kept), AnswerLimit)
		}
		r.close()
	})
}

// wokenClock is a clock for silence that the test moves. Its timers run on time
// spent awake only, as CLOCK_MONOTONIC does: a suspend does not reach them.
type wokenClock struct {
	now    time.Duration // awake
	timers []*wokenTimer
}

type wokenTimer struct {
	c    *wokenClock
	at   time.Duration
	f    func()
	live bool
}

func (c *wokenClock) after(d time.Duration, f func()) silenceTimer {
	w := &wokenTimer{c: c, at: c.now + d, f: f, live: true}
	c.timers = append(c.timers, w)
	return w
}

func (w *wokenTimer) Reset(d time.Duration) bool {
	was := w.live
	w.at, w.live = w.c.now+d, true
	return was
}

func (w *wokenTimer) Stop() bool {
	was := w.live
	w.live = false
	return was
}

func (c *wokenClock) awake(d time.Duration) {
	synctest.Wait()
	c.now += d
	for _, w := range c.timers {
		if w.live && c.now >= w.at {
			w.live = false
			w.f()
		}
	}
}

// The silence limit is a timer and nothing else: hours asleep, which only the
// wall clock sees, are not silence. Time awake is.
func TestSuspendIsNotSilence(t *testing.T) {
	clock := &wokenClock{}
	real := afterFunc
	afterFunc = clock.after
	defer func() { afterFunc = real }()
	synctest.Test(t, func(t *testing.T) {
		r := newLongRig(t)
		r.prompt()
		r.chunk("trước khi ngủ")
		r.event("delta")
		clock.awake(2 * time.Minute)
		r.quiet()
		time.Sleep(2 * time.Hour) // asleep: the wall moves, the timers do not
		r.quiet()
		r.chunk("sau khi thức")
		r.event("delta")
		clock.awake(3*time.Minute - time.Second)
		r.quiet()
		clock.awake(time.Second)
		if ev := r.event("interrupted"); ev.Value != "timeout" {
			t.Fatal(ev)
		}
		r.send.Close()
		<-r.done
	})
}

// The real timer is the runtime's, which counts on CLOCK_MONOTONIC.
func TestSilenceUsesARuntimeTimer(t *testing.T) {
	timer := afterFunc(time.Hour, func() {})
	defer timer.Stop()
	if _, ok := timer.(*time.Timer); !ok {
		t.Fatalf("%T", timer)
	}
}

// The CLI may end a turn for a reason of its own. The answer is kept and the
// same session takes the next message.
func TestStopReasonsEndTheTurnNotTheSession(t *testing.T) {
	for _, tc := range []struct{ reason, text, kind string }{
		{"max_tokens", "một phần", "limit"},
		{"max_turn_requests", "một phần", "limit"},
		{"refusal", "một phần", "refused"},
		{"refusal", "", "refused"},
		{"max_tokens", "", "empty"},
	} {
		t.Run(tc.reason+"/"+tc.kind, func(t *testing.T) {
			synctest.Test(t, func(t *testing.T) {
				r := newLongRig(t)
				p := r.prompt()
				if tc.text != "" {
					r.chunk(tc.text)
				}
				r.end(p, tc.reason)
				if text, ev := r.text(); text != tc.text || ev.Kind != tc.kind {
					t.Fatalf("%q then %s %q", text, ev.Kind, ev.Value)
				}
				p = r.prompt()
				r.chunk("hai")
				r.end(p, "end_turn")
				if text, ev := r.text(); text != "hai" || ev.Kind != "done" || r.starts != 1 {
					t.Fatalf("%q then %s %q, %d sessions", text, ev.Kind, ev.Value, r.starts)
				}
				r.close()
			})
		})
	}
}

// A turn the owner has stopped ends as stopped, whatever reason comes with it.
func TestStoppedTurnStaysStopped(t *testing.T) {
	for _, reason := range []string{"max_tokens", "refusal"} {
		synctest.Test(t, func(t *testing.T) {
			r := newLongRig(t)
			p := r.prompt()
			if err := json.NewEncoder(r.send).Encode(Message{Kind: "cancel"}); err != nil {
				t.Fatal(err)
			}
			r.request("session/cancel")
			r.end(p, reason)
			r.event("cancelled")
			r.close()
		})
	}
}

// Text that trails the end of a turn belongs to it, not to the next answer.
func TestLateTextIsNotTheNextAnswers(t *testing.T) {
	for _, reason := range []string{"cancelled", "end_turn"} {
		t.Run(reason, func(t *testing.T) {
			synctest.Test(t, func(t *testing.T) {
				r := newLongRig(t)
				p := r.prompt()
				end := "empty"
				if reason == "cancelled" {
					if err := json.NewEncoder(r.send).Encode(Message{Kind: "cancel"}); err != nil {
						t.Fatal(err)
					}
					r.request("session/cancel")
					end = "cancelled"
				}
				r.end(p, reason)
				r.event(end)
				// Written from another goroutine: it may have to wait for a reader.
				go func() {
					for _, text := range []string{"muộn ", "muộn nữa "} {
						fmt.Fprintf(r.stdout, `{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"chat","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":%q}}}}`+"\n", text)
					}
				}()
				synctest.Wait()
				p = r.prompt()
				r.chunk("mới")
				r.end(p, "end_turn")
				if text, ev := r.text(); text != "mới" || ev.Kind != "done" {
					t.Fatalf("%q then %s %q", text, ev.Kind, ev.Value)
				}
				r.close()
			})
		})
	}
}
