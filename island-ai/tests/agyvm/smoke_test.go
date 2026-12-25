package main

import (
	"encoding/json"
	"io"
	"testing"
)

func TestSmokeSessionAnswersOpen(t *testing.T) {
	inR, inW := io.Pipe()
	outR, outW := io.Pipe()
	done := make(chan error, 1)
	go func() {
		done <- manualTurns(t.Context(), inR, outW, smokeEcho{})
		_ = outW.Close()
	}()
	// The worker takes one waiting message, so each open waits for its answer.
	dec := json.NewDecoder(outR)
	for _, value := range []string{"earlier", ""} {
		_ = json.NewEncoder(inW).Encode(workerMsg{Kind: "open", Value: value})
		var ev trialEvent
		if err := dec.Decode(&ev); err != nil || ev != (trialEvent{Kind: "opened", Value: "fixture"}) {
			t.Fatal(err, ev)
		}
	}
	_ = inW.Close()
	if err := <-done; err != nil {
		t.Fatal(err)
	}
}
