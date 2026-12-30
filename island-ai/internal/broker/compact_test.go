package broker

import (
	"sync"
	"testing"
	"time"

	"github.com/godbus/dbus/v5"
)

type compactObserver struct {
	t  *testing.T
	ch chan *dbus.Signal
}

// watchCompactBusy observes CompactBusyChanged on the broker's private bus.
func watchCompactBusy(t *testing.T, dial func() *dbus.Conn) *compactObserver {
	t.Helper()
	c := dial()
	all, ch := make(chan *dbus.Signal, 16), make(chan *dbus.Signal, 16)
	c.Signal(all)
	if err := c.AddMatchSignal(dbus.WithMatchInterface(trialName), dbus.WithMatchMember("CompactBusyChanged")); err != nil {
		t.Fatal(err)
	}
	go func() {
		for s := range all { // closed with the connection
			if s.Name == trialName+".CompactBusyChanged" {
				ch <- s
			}
		}
	}()
	return &compactObserver{t: t, ch: ch}
}

func (o *compactObserver) want(busy bool) {
	o.t.Helper()
	select {
	case s := <-o.ch:
		if s.Path != "/Chat" || len(s.Body) != 1 {
			o.t.Fatalf("CompactBusyChanged path=%q body=%#v, want /Chat with single bool", s.Path, s.Body)
		}
		if got, ok := s.Body[0].(bool); !ok || got != busy {
			o.t.Fatalf("CompactBusyChanged body[0]=%T(%#v), want bool(%v)", s.Body[0], s.Body[0], busy)
		}
	case <-time.After(2 * time.Second):
		o.t.Fatalf("no CompactBusyChanged(%v)", busy)
	}
}

func (o *compactObserver) none(why string) {
	o.t.Helper()
	select {
	case s := <-o.ch:
		o.t.Fatalf("unexpected CompactBusyChanged (%s): path=%q body=%#v", why, s.Path, s.Body)
	case <-time.After(150 * time.Millisecond):
	}
}

func newCompactRig(t *testing.T, opts ...func(*Config)) (*cliRig, *scriptAgent, *compactObserver) {
	t.Helper()
	agent := newScriptAgent(t)
	r := newCLIRig(t, agent, "", opts...)
	return r, agent, watchCompactBusy(t, r.dial)
}

func awaitStreaming(r *cliRig, tok string) {
	r.t.Helper()
	r.until("streaming "+tok, func(c chatReply) bool { return c.State == "streaming" && c.Turn.Token == tok })
}

func startCompactTurn(t *testing.T, text string) (*cliRig, *compactObserver, string, func()) {
	t.Helper()
	r, agent, busy := newCompactRig(t, onDesktop)
	chunks := gate(agent)
	finish := sync.OnceFunc(func() { close(chunks) })
	t.Cleanup(finish)
	_, tok := r.send(text)
	awaitStreaming(r, tok)
	chunks <- "phần 1"
	r.received("phần 1")
	busy.want(true)
	return r, busy, tok, finish
}

func hangTurn(r *cliRig, agent *scriptAgent, text string) (string, func()) {
	r.t.Helper()
	arrived, release := agent.hang("session/prompt")
	r.t.Cleanup(release)
	_, tok := r.send(text)
	r.arrive(arrived)
	awaitStreaming(r, tok)
	return tok, release
}

func TestCompactBusyDeliveryAndCompletion(t *testing.T) {
	r, agent, busy := newCompactRig(t, onDesktop)
	chunks := gate(agent)
	finish := sync.OnceFunc(func() { close(chunks) })
	t.Cleanup(finish)

	// No busy signal while starting or when cancelled before delivery.
	arrived, release := r.hold(atStart)
	t.Cleanup(release)
	_, cancelled := r.send("hủy sớm")
	r.arrive(arrived)
	busy.none("while waiting to start CLI")
	r.must("cancel")
	release()
	r.until("refused", func(c chatReply) bool {
		return c.Turn.Token == cancelled && c.Turn.State == "refused" && c.Turn.Reason == reasonCancelled
	})
	busy.none("cancelled before delivery")

	// True once on delivery, unchanged across seen:0 and deltas, false once on completion.
	r.must("seen:1")
	_, tok := r.send("bí mật không phát lên bus")
	awaitStreaming(r, tok)
	busy.want(true)
	chunks <- "một "
	r.received("một ")
	r.must("seen:0")
	chunks <- "hai "
	r.received("một hai ")
	r.must("seen:1")
	busy.none("remains busy across seen:0 and deltas")
	finish()
	r.sent(tok)
	busy.want(false)
	busy.none("after completion")
}

func TestCompactBusyEndsOnStopInterruptAndDisconnect(t *testing.T) {
	for _, how := range []string{"stop", "interrupt", "disconnect"} {
		t.Run(how, func(t *testing.T) {
			r, busy, _, _ := startCompactTurn(t, "đang chạy")
			switch how {
			case "stop":
				r.must("cancel")
				r.until("stopped", func(c chatReply) bool { return c.State == "ready" && c.Live == "" })
			case "interrupt":
				r.lastRun().die()
				r.waitRun(runOff)
				r.until("interrupted", func(c chatReply) bool { return c.State == "idle" && c.Live == "" })
			case "disconnect":
				r.must("logout")
			}
			busy.want(false)
			busy.none("after " + how)
		})
	}
}

func TestCompactBusyScreenLock(t *testing.T) {
	for name, finishLocked := range map[string]bool{"unlock while running": false, "finished while locked": true} {
		t.Run(name, func(t *testing.T) {
			r, busy, tok, finish := startCompactTurn(t, name)
			r.tr.handleScreenLock(true)
			busy.want(false)
			if finishLocked {
				finish()
				r.sent(tok)
				busy.none("already false while locked")
				r.tr.handleScreenLock(false)
				busy.none("no stale true on unlock")
				return
			}
			busy.none("stays false while locked")
			r.tr.handleScreenLock(false)
			busy.want(true)
			finish()
			r.sent(tok)
			busy.want(false)
			busy.none("after completion")
		})
	}
}

func TestCompactBusyNextTurnAndQueue(t *testing.T) {
	r, agent, busy := newCompactRig(t, onDesktop)
	_, release1 := hangTurn(r, agent, "lượt một")
	busy.want(true)
	if v := r.queueView(queueRequest(r.state_(), "q-2", "lượt hai")); len(v.Queue) != 1 {
		t.Fatalf("queue = %+v", v.Queue)
	}
	busy.none("enqueue does not duplicate busy")
	// Hold the queued turn before delivery so completion clears busy until delivery.
	open2, releaseOpen2 := r.hold("opened")
	t.Cleanup(releaseOpen2)
	a2, release2 := agent.hang("session/prompt")
	t.Cleanup(release2)
	release1()
	r.arrive(open2)
	busy.want(false)
	busy.none("queued turn waiting before delivery")
	releaseOpen2()
	r.arrive(a2)
	awaitStreaming(r, "q-2")
	busy.want(true)
	release2()
	r.sent("q-2")
	busy.want(false)
	tok3, release3 := hangTurn(r, agent, "lượt ba")
	busy.want(true)
	release3()
	r.sent(tok3)
	busy.want(false)
	busy.none("after next turn")
}

func TestCompactBusyOrdinaryTrialSilent(t *testing.T) {
	r, agent, busy := newCompactRig(t)
	tok, release := hangTurn(r, agent, "bản dùng thử")
	busy.none("ordinary trial streaming")
	r.tr.handleScreenLock(true)
	r.tr.handleScreenLock(false)
	release()
	r.sent(tok)
	busy.none("ordinary trial completed")
}

func begunCompact(t *testing.T) (*handRig, *handRun, *compactObserver, string) {
	t.Helper()
	h := newHandRig(t, onDesktop)
	busy := watchCompactBusy(t, h.dial)
	_, token := h.send("một")
	one := h.run()
	one.boot()
	one.opens("", "s1")
	one.want("send", "một")
	busy.want(true)
	one.say("delta", "đáp một")
	one.say("done", "")
	chat := h.sent(token).Chat
	busy.want(false)
	return h, one, busy, chat
}

func TestCompactBusyCLIGoneParkedAndRedelivered(t *testing.T) {
	t.Run("parked and redelivered", func(t *testing.T) {
		h, one, busy, _ := begunCompact(t)
		_, token := h.send("hai")
		one.want("send", "hai")
		busy.want(true)
		one.ends()
		two := h.run()
		// Parked with run==0: busy must clear and unlock must stay silent.
		busy.want(false)
		h.tr.handleScreenLock(true)
		h.tr.handleScreenLock(false)
		busy.none("unlock while parked before boot")
		two.boot()
		two.want("open", "s1")
		busy.none("while next run opens session")
		h.tr.handleScreenLock(true)
		h.tr.handleScreenLock(false)
		busy.none("unlock while next run opens session")
		two.say("opened", "s1")
		two.want("send", "hai")
		busy.want(true)
		two.say("delta", "đáp hai")
		busy.none("remains busy during redelivered answer")
		two.say("done", "")
		h.sent(token)
		busy.want(false)
		busy.none("after redelivered completion")
	})

	t.Run("locked before cli-gone and unlocked while parked", func(t *testing.T) {
		h, one, busy, _ := begunCompact(t)
		_, token := h.send("hai")
		one.want("send", "hai")
		busy.want(true)
		h.tr.handleScreenLock(true)
		busy.want(false)
		one.ends()
		two := h.run()
		busy.none("already false while locked")
		h.tr.handleScreenLock(false)
		busy.none("unlock while parked after lock")
		two.boot()
		two.opens("s1", "s1")
		two.want("send", "hai")
		busy.want(true)
		two.say("delta", "đáp hai")
		two.say("done", "")
		h.sent(token)
		busy.want(false)
		busy.none("after completion")
	})

	t.Run("unlock during stalled redelivery write", func(t *testing.T) {
		h, one, busy, _ := begunCompact(t)
		send := h.long()
		token := send()
		one.want("send", "hai")
		busy.want(true)
		one.ends()
		busy.want(false)
		two := h.run()
		two.boot()
		two.want("open", "s1")
		goOn := two.stall()
		t.Cleanup(goOn)
		two.say("opened", "s1")
		h.writing()
		busy.none("still false while redelivery write is stalled")
		h.tr.handleScreenLock(true)
		h.tr.handleScreenLock(false)
		busy.none("unlock before redelivery write completes")
		goOn()
		two.want("send", "hai")
		busy.want(true)
		two.say("delta", "đáp hai")
		busy.none("remains busy during redelivered answer")
		two.say("done", "")
		h.sent(token)
		busy.want(false)
		busy.none("after completion")
	})
}

func TestCompactBusyRunLostBeforeAnswerStored(t *testing.T) {
	h, one, busy, _ := begunCompact(t)
	h.send("hai")
	one.want("send", "hai")
	busy.want(true)
	// Hold histMu so endLiveAnswer cannot store and clear t.live yet.
	h.tr.histMu.Lock()
	unlockHist := sync.OnceFunc(func() { h.tr.histMu.Unlock() })
	t.Cleanup(unlockHist)
	one.line.Close()
	h.waitRun(runOff)
	busy.want(false)
	h.tr.handleScreenLock(true)
	h.tr.handleScreenLock(false)
	busy.none("unlock after run ended")
	unlockHist()
	h.until("interrupted", func(c chatReply) bool { return c.State == "idle" && c.Live == "" })
	busy.none("no duplicate false after endLiveAnswer")
}

func TestCompactBusyCLIGoneBeforeStalledWriteDelivered(t *testing.T) {
	t.Run("initial stalled write", func(t *testing.T) {
		h, one, busy, chat := begunCompact(t)
		send := h.long()
		gone, park := h.hold("gone")
		t.Cleanup(park)
		goOn := one.stall()
		t.Cleanup(goOn)
		token := send()
		h.writing()
		busy.none("while initial large write is stalled")
		one.say("cli-gone", "")
		h.arrive(gone)
		// Normal chat publication still runs on cli-gone, without false busy.
		got := h.state_()
		if got.State != "streaming" || got.Live != chat || got.Turn.State != "sent" {
			t.Fatalf("after cli-gone publication before park: %+v", got)
		}
		busy.none("cli-gone before stalled initial write is delivered")
		h.tr.handleScreenLock(true)
		h.tr.handleScreenLock(false)
		busy.none("unlock between cli-gone publication and park")
		park()
		two := h.run()
		busy.none("while parked after stalled initial write")
		h.tr.handleScreenLock(true)
		h.tr.handleScreenLock(false)
		busy.none("unlock while parked after stalled initial write")
		two.boot()
		two.opens("s1", "s1")
		two.want("send", "hai")
		busy.want(true)
		two.say("delta", "đáp hai")
		busy.none("remains busy during redelivered answer")
		two.say("done", "")
		h.sent(token)
		busy.want(false)
		busy.none("after redelivered completion")
		if stored := h.stored(chat); len(stored) != 4 || stored[3] != "đáp hai/done" || h.says(unsentNotice) {
			t.Fatalf("%q, %v", stored, h.log())
		}
	})

	t.Run("stalled redelivery write", func(t *testing.T) {
		h, one, busy, chat := begunCompact(t)
		send := h.long()
		send()
		one.want("send", "hai")
		busy.want(true)
		one.ends()
		busy.want(false)
		two := h.run()
		two.boot()
		two.want("open", "s1")
		goOn := two.stall()
		t.Cleanup(goOn)
		two.say("opened", "s1")
		h.writing()
		busy.none("while redelivery write is stalled")
		gone, park := h.hold("gone")
		t.Cleanup(park)
		two.say("cli-gone", "")
		h.arrive(gone)
		busy.none("cli-gone before stalled redelivery write is delivered")
		h.tr.handleScreenLock(true)
		h.tr.handleScreenLock(false)
		busy.none("unlock between cli-gone and endUnsent on stalled redelivery")
		park()
		h.waitRun(runOff)
		h.cutOff(chat, "idle", "interrupted")
		busy.none("after second cli-gone ends unsent turn")
		h.tr.handleScreenLock(true)
		h.tr.handleScreenLock(false)
		busy.none("unlock after interrupted unsent turn")
	})

	t.Run("parked unpublished then stalled redelivery", func(t *testing.T) {
		h, one, busy, chat := begunCompact(t)
		send := h.long()
		recorded, record := h.hold("recorded")
		t.Cleanup(record)
		gone, park := h.hold("gone")
		t.Cleanup(park)
		unsent, releaseUnsent := h.hold("unsent")
		t.Cleanup(releaseUnsent)
		goOn1 := one.stall()
		t.Cleanup(goOn1)
		token := send()
		h.arrive(recorded)
		one.say("cli-gone", "")
		h.arrive(gone)
		record()
		h.writing()
		park()
		h.arrive(unsent)
		two := h.run()
		two.boot()
		two.want("open", "s1")
		goOn2 := two.stall()
		t.Cleanup(goOn2)
		two.say("opened", "s1")
		h.writing()
		// Late failure of run 1's write must not mark run 2's stalled write busy.
		releaseUnsent()
		busy.none("late unsentTurn while redelivery write is stalled")
		h.tr.handleScreenLock(true)
		h.tr.handleScreenLock(false)
		busy.none("unlock after late unsentTurn during stalled redelivery")
		goOn2()
		two.want("send", "hai")
		busy.want(true)
		two.say("delta", "đáp hai")
		two.say("done", "")
		h.sent(token)
		busy.want(false)
		busy.none("after completion")
		if stored := h.stored(chat); len(stored) != 4 || stored[3] != "đáp hai/done" || h.says(unsentNotice) {
			t.Fatalf("%q, %v", stored, h.log())
		}
	})

	t.Run("late writer from dead run leaves new stalled write silent", func(t *testing.T) {
		h, one, busy, _ := begunCompact(t)
		send := h.long()
		wrote, releaseWrote := h.hold("wrote")
		t.Cleanup(releaseWrote)
		token := send()
		h.arrive(wrote)
		one.want("send", "hai")
		one.ends()
		two := h.run()
		two.boot()
		two.want("open", "s1")
		goOn2 := two.stall()
		t.Cleanup(goOn2)
		two.say("opened", "s1")
		h.writing()
		releaseWrote()
		busy.none("late writer from dead run during new stalled write")
		h.tr.handleScreenLock(true)
		h.tr.handleScreenLock(false)
		busy.none("unlock after late writer during new stalled write")
		goOn2()
		two.want("send", "hai")
		busy.want(true)
		two.say("delta", "đáp hai")
		two.say("done", "")
		h.sent(token)
		busy.want(false)
		busy.none("after completion")
	})
}
