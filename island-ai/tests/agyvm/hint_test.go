package main

import (
	"strings"
	"testing"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/broker"
)

// The tab has no words of the VM: the trial's broker sends them.
func TestTheTrialSaysHowToSignIn(t *testing.T) {
	hint := trialConfig(broker.Config{}).LoginHint
	for _, word := range []string{"Konsole", "Firefox", "máy ảo"} {
		if !strings.Contains(hint, word) {
			t.Errorf("%q does not name %s", hint, word)
		}
	}
}
