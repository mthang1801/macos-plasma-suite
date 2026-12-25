package broker

import (
	"slices"
	"strings"
	"testing"
)

const noMemory = "Máy đang thiếu bộ nhớ, chưa mở được Gemini."

// A start that is refused is not the death of a CLI: however often, the next
// message may try again, and the words stay the owner's to send.
func TestRefusedStartSaysWhyAndIsNoDeath(t *testing.T) {
	r := newCLIRig(t, newScriptAgent(t), "")
	refusal := &Refused{Word: "memory", Notice: noMemory}
	r.fails = []error{refusal, refusal, refusal, refusal}
	for i := range 4 {
		_, token := r.send("câu hỏi")
		r.refused(token, reasonStart)
		r.waitRun(runOff)
		if st := r.state_(); st.State != "idle" || r.started() != i+1 {
			t.Fatalf("after refusal %d: %q, %d starts", i+1, st.State, r.started())
		}
	}
	if n := slices.Index(r.notices(), noMemory); n < 0 {
		t.Fatal("not said:", r.notices())
	}
	if !slices.Contains(r.log(), "session-failed=memory") || slices.Contains(r.log(), "stopped") {
		t.Fatal(r.log())
	}
	// Typing alone does not try again.
	r.must("warm")
	if r.started() != 4 {
		t.Fatal("typing started a CLI")
	}
	if got := r.answer("câu hỏi"); got.State != "ready" || r.started() != 5 {
		t.Fatalf("%q after %d starts", got.State, r.started())
	}
}

// A CLI that may not be used locks sending with a word the tab can show, until
// the owner asks to try again. Reading goes on.
func TestLockedStartWaitsForRetry(t *testing.T) {
	agent, state := newScriptAgent(t), t.TempDir()
	first := newCLIRig(t, agent, state)
	chat := first.answer("cuộc cũ").Chat
	first.quit()
	<-first.code

	r := newCLIRig(t, agent, state)
	notice := "agy 9.9.9 chưa dùng được với Island."
	r.fails = []error{&Refused{Word: "check", Notice: notice, Lock: true}}
	r.must("chat-open:" + chat)
	_, token := r.send("câu mới")
	r.refused(token, reasonStart)
	r.waitRun(runOff)
	st := r.state_()
	if st.State != "stopped" || st.Lock != "check" {
		t.Fatalf("state %q, lock %q", st.State, st.Lock)
	}
	if !slices.Contains(r.notices(), notice) {
		t.Fatal("not said:", r.notices())
	}
	if _, name := r.call(r.request("nữa", chat)); name != "InvalidTurn" {
		t.Fatal("a send was taken:", name)
	}
	r.must("warm")
	if r.started() != 1 {
		t.Fatal("started again unasked:", r.started())
	}
	// The history is read as ever.
	r.must("chat-new")
	r.must("chat-open:" + chat)
	if _, blocks, _ := r.read(); len(blocks) == 0 || !strings.Contains(blocks[0].Text, "cuộc cũ") {
		t.Fatal("the history is not there:", blocks)
	}
	r.must("retry")
	got := r.until("ready", func(c chatReply) bool { return c.State == "ready" })
	if got.Lock != "" || r.started() != 2 {
		t.Fatalf("lock %q, %d starts", got.Lock, r.started())
	}
}

// Of the tools a turn asked for, the log gets numbers and a fixed kind, and
// nothing else a worker says on such a line.
func TestTurnToolsAreLogged(t *testing.T) {
	for _, c := range []struct {
		line, want string
	}{
		{"ISLAND_ACP turn tools=2 kind=execute asked=1", "turn tools=2 kind=execute asked=1"},
		{"ISLAND_ACP turn tools=0 kind=none asked=0", "turn tools=0 kind=none asked=0"},
		{"ISLAND_ACP turn tools=1 kind=other asked=0", "turn tools=1 kind=other asked=0"},
		{"ISLAND_ACP turn tools=1 kind=read asked=0 path=/home/x", ""},
		{"ISLAND_ACP turn tools=1 kind=secretword asked=0", ""},
		{"ISLAND_ACP turn tools=x kind=read asked=0", ""},
	} {
		r := newCLIRig(t, newScriptAgent(t), "")
		r.says = []string{c.line}
		_, token := r.send("câu hỏi")
		r.refused(token, reasonStart)
		var logged []string
		for _, line := range r.log() {
			if strings.HasPrefix(line, "turn") {
				logged = append(logged, line)
			}
		}
		if strings.Join(logged, "|") != c.want {
			t.Errorf("%q: logged %q, want %q", c.line, logged, c.want)
		}
	}
}
