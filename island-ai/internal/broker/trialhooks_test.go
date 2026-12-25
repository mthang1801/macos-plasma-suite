package broker

import (
	"slices"
	"strings"
	"testing"
)

// What a trial adds to the broker is its own: without it no line of the log
// follows from what an answer says, and no other request is taken.
func TestTrialHooksAreOptIn(t *testing.T) {
	plain := newCLIRig(t, newScriptAgent(t), "")
	chat := plain.answer("câu hỏi")
	if _, name := plain.call("verified"); name != "InvalidAction" {
		t.Fatal("request taken:", name)
	}
	if chat.Model == "" {
		t.Fatal("no real session")
	}
	for _, line := range plain.log() {
		if strings.HasPrefix(line, "said=") || line == "other-taken" {
			t.Fatal("logged:", line)
		}
	}

	hooked := newCLIRig(t, newScriptAgent(t), "", func(c *Config) {
		c.Note = func(answer string) string {
			return "said=" + map[bool]string{true: "some", false: "none"}[answer != ""]
		}
		c.Other = func(request, state, model string, used int) string {
			if request == "verified" && state == "ready" && model != "" {
				return "other-taken"
			}
			return ""
		}
	})
	hooked.answer("câu hỏi")
	hooked.must("verified")
	if _, name := hooked.call("something else"); name != "InvalidAction" {
		t.Fatal("request taken:", name)
	}
	for _, want := range []string{"said=some", "other-taken"} {
		if !slices.Contains(hooked.log(), want) {
			t.Fatal("not logged:", want, hooked.log())
		}
	}
}
