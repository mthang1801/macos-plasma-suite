package broker

const (
	compactBusySignal = "CompactBusyChanged"
	compactQueueLimit = 64 // even, so dropping the oldest pair keeps transitions alternating
)

// compactState tracks CompactBusyChanged emissions on the desktop bus; under mu.
type compactState struct {
	last    bool
	sending bool
	pending []bool
}

func (t *Broker) liveRunActiveLocked(lt *liveTurn) bool {
	return lt != nil && !lt.gone &&
		(t.sup == nil || (t.sup.state == runOn && lt.run != 0 && lt.run == t.sup.run))
}

func (t *Broker) markWriteDelivered(lt *liveTurn, run int) {
	t.mu.Lock()
	if t.live == lt && lt.run == run && t.liveRunActiveLocked(lt) {
		lt.delivered = true
		t.syncCompactBusyLocked()
	}
	t.mu.Unlock()
}

func (t *Broker) markReplyDelivered() {
	t.mu.Lock()
	if t.liveRunActiveLocked(t.live) {
		t.live.delivered = true
		t.syncCompactBusyLocked()
	}
	t.mu.Unlock()
}

func (t *Broker) compactBusyLocked() bool {
	return t.desk != nil &&
		!t.desk.off &&
		!t.signedOut &&
		!t.closing &&
		!t.workerGone &&
		!t.screenLocked &&
		t.liveRunActiveLocked(t.live) &&
		t.live.delivered &&
		t.live.asked == nil &&
		t.view.State == "streaming"
}

// syncCompactBusyLocked queues a transition without blocking or spawning more than one sender.
func (t *Broker) syncCompactBusyLocked() {
	if t.desk == nil || t.bus == nil || t.name == "" {
		return
	}
	busy := t.compactBusyLocked()
	c := &t.desk.compact
	if busy == c.last {
		return
	}
	c.last = busy
	if len(c.pending) == compactQueueLimit {
		copy(c.pending, c.pending[2:])
		c.pending = c.pending[:len(c.pending)-2]
	}
	c.pending = append(c.pending, busy)
	if !c.sending {
		c.sending = true
		go t.drainCompactBusy()
	}
}

func (t *Broker) drainCompactBusy() {
	for {
		t.mu.Lock()
		c := &t.desk.compact
		if len(c.pending) == 0 {
			c.sending = false
			t.mu.Unlock()
			return
		}
		busy := c.pending[0]
		if len(c.pending) == 1 {
			c.pending = nil
		} else {
			copy(c.pending, c.pending[1:])
			c.pending = c.pending[:len(c.pending)-1]
		}
		bus, name := t.bus, t.name
		t.mu.Unlock()
		if err := bus.Emit("/Chat", name+"."+compactBusySignal, busy); err != nil {
			t.log("compact-busy=failed")
		}
	}
}
