package broker

import "testing"

// A broker with a Limit of 0 takes messages whatever their number.
func TestNoLimit(t *testing.T) {
	h := newComposeHarness(t, "ready", 100)
	h.tr.limit = 0
	h.mustCall(t, "send:một câu nữa")
	if msg := readWorkerMsg(t, h.pr); msg.Kind != "send" {
		t.Fatalf("worker got %q", msg.Kind)
	}
	if !h.tr.event(trialEvent{Kind: "done"}) {
		t.Fatal("end of the turn refused")
	}
	if v := h.tr.snapshotView(); v.State != "ready" || v.Used != 101 {
		t.Fatalf("state %s after %d messages", v.State, v.Used)
	}
}
