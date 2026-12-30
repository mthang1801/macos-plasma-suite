package broker

// A run whose CLI ends while its worker waits says "cli-gone": the worker
// vouches that the CLI got nothing sent to it since the last turn's end. So the
// run ends like any other, and what it was sent goes to the next one.

// cliGoneLocked ends such a run, which counts as a death. A message moves to
// another run once: after that it is given up as interrupted. The returned
// function, if any, runs without mu.
func (t *Broker) cliGoneLocked() (then func()) {
	s := t.sup
	if o := t.opening; o != nil && o.run == s.run {
		switch {
		case o.live != nil: // it has moved already
			t.opening = nil
			then = func() { t.endUnsent(o.live) }
		case o.turn != nil && o.turn.cancelled:
			t.opening = nil
			t.refuseLocked(o.turn, reasonCancelled)
		case o.turn != nil && o.turn.moved:
			t.opening = nil
			t.refuseLocked(o.turn, reasonWorker)
			t.appendNotice(resendNotice)
		case o.turn != nil:
			o.turn.moved, o.turn.run = true, 0
			o.run, o.choose = 0, ""
		case o.cancelled:
			t.opening, t.pendingModel = nil, false
		case o.moved:
			t.opening, t.pendingModel = nil, false
			t.appendNotice(modelLostNotice)
		default:
			o.moved, o.run, o.choose = true, 0, ""
		}
	} else if lt := t.live; lt != nil && lt.run == s.run && lt.send.Kind == "send" {
		if lt.cancelled || lt.stopped || lt.moved {
			// Not writing, or the end of the run would cut it off first.
			lt.run, lt.writing, lt.delivered = 0, false, false
			then = func() { t.endUnsent(lt) }
		} else {
			t.parkLocked(lt)
		}
	} else if p := t.pending; p != nil && p.run == s.run && !p.moved {
		p.moved, p.orphan = true, true // it is being recorded
	}
	t.loseLocked(s.run, false)
	return then
}

// endUnsent ends the live turn lt, of which no CLI has any part, unless it has
// ended already: as stopped if the owner asked for that, else as interrupted.
func (t *Broker) endUnsent(lt *liveTurn) {
	t.delivered(lt)
	t.histMu.Lock()
	defer t.histMu.Unlock()
	t.mu.Lock()
	live, stopped := t.live == lt, lt.stopped || lt.cancelled
	t.mu.Unlock()
	if !live {
		return
	}
	status, shown, notice := "interrupted", "", t.cutAnswerNotice()
	if stopped {
		status, shown, notice = "stopped", "[Đã dừng.]", ""
	}
	a := t.storeAnswer(lt, status)
	t.mu.Lock()
	defer t.mu.Unlock()
	if t.live != lt {
		return
	}
	t.showAnswerLocked(lt, a, shown, "text")
	t.touchLocked()
	if stopped {
		t.log("cancelled")
	}
	v := &t.view
	if v.State == "streaming" || v.State == "ready" || v.State == "connecting" && t.pending == nil {
		v.State = t.restingLocked()
	}
	if notice != "" && !t.signedOut && !t.offLocked() && v.State != "closed" {
		t.appendNotice(notice)
	}
}

// parkLocked keeps the live turn, of which no CLI has any part, for the next run.
func (t *Broker) parkLocked(lt *liveTurn) {
	value := lt.session.ACP
	if lt.fresh { // a session without a turn may not be there to go on with
		value = ""
	}
	lt.run, lt.writing, lt.delivered = 0, false, false
	lt.moved = true
	t.opening = &openStep{chat: lt.chat, value: value, state: "streaming", live: lt}
	t.syncCompactBusyLocked()
}

// stoppedUnsentLocked reports that the owner stopped lt while no CLI had any
// part of it: it is shown as stopped, however its wait ends. A disconnect sets
// "stopped" too, and shows what it shows for any running answer.
func (t *Broker) stoppedUnsentLocked(lt *liveTurn) bool {
	return t.sup != nil && lt.run == 0 && lt.stopped && !t.offLocked()
}

// waitingLocked reports that the live turn waits to be written to another run.
func (t *Broker) waitingLocked() bool { return t.opening != nil && t.opening.live != nil }

// fetchRun sees that a run comes for a turn that was parked when it may have
// been too late for the end of the last one to start it.
func (t *Broker) fetchRun(lt *liveTurn) {
	t.mu.Lock()
	o, s := t.opening, t.sup
	if o == nil || o.live != lt {
		// A disconnect may have dropped the wait: no run is left to end the turn.
		left := t.live == lt && !lt.writing && lt.run == 0
		t.mu.Unlock()
		if left {
			t.endLiveAnswer(t.cutAnswerNotice())
		}
		return
	}
	if o.run != 0 {
		t.mu.Unlock()
		return
	}
	switch s.state {
	case runOn:
		o.run = s.run
		n, ask := s.run, t.openMsgLocked(o.value)
		t.mu.Unlock()
		t.post(n, ask)
		return
	case runOff:
		if !t.needLocked() {
			t.mu.Unlock()
			t.endUnsent(lt)
			return
		}
	}
	t.mu.Unlock()
}

// sendAgain writes the turn that waited to the run that has opened its session.
// The turn waits, with run 0, until just before the write: whoever ends the wait
// takes o away, and then nothing is written.
func (t *Broker) sendAgain(o *openStep) {
	lt := o.live
	// Whoever recorded the turn may not have put it on the page yet, and the end
	// of this write reads an unpublished turn as one whose worker is gone.
	t.delivered(lt)
	t.histMu.Lock()
	t.mu.Lock()
	store, session, waits := t.hist, lt.session, t.opening == o
	t.mu.Unlock()
	var err error
	if store != nil && waits {
		err = store.SetSession(lt.chat, session)
	}
	t.mu.Lock()
	if waits = t.opening == o; !waits {
		t.mu.Unlock()
		t.histMu.Unlock()
		return
	}
	if err != nil || lt.stopped {
		t.mu.Unlock()
		t.histMu.Unlock()
		if err != nil {
			t.spendSession(session.ACP) // the line may be on disk all the same
		}
		t.endUnsent(lt)
		return
	}
	if t.chat == lt.chat {
		t.session = session
	}
	if lt.asked != nil {
		lt.asked.session = session
	}
	t.opening = nil
	n, send := o.run, lt.send
	lt.run, lt.writing, lt.delivered = n, true, false
	t.mu.Unlock()
	t.histMu.Unlock()
	if t.sendWorkerMsg(n, send) != nil {
		t.failWrite(n, unsentNotice)
	} else {
		t.markWriteDelivered(lt, n)
		t.delivered(lt)
	}
	t.writtenTurn(lt, n)
}
