package broker

import (
	"context"
	"encoding/json"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

type cliUpdatePage struct {
	State        string
	Trouble      string
	Version      string
	CLIInstalled string
	CLILatest    string
	raw          map[string]json.RawMessage
}

func pollCLIUpdatePage(t *testing.T, r *cliRig, req string) cliUpdatePage {
	t.Helper()
	raw, derr, err := r.dispatchTimed(req)
	if err != nil || derr != nil {
		t.Fatalf("%s: err=%v derr=%v", req, err, derr)
	}
	var out cliUpdatePage
	if err := json.Unmarshal([]byte(raw), &out); err != nil {
		t.Fatalf("%s: unmarshal: %v (%s)", req, err, raw)
	}
	if err := json.Unmarshal([]byte(raw), &out.raw); err != nil {
		t.Fatalf("%s: unmarshal map: %v", req, err)
	}
	return out
}

func waitCLIUpdatePage(t *testing.T, r *cliRig, what string, want func(cliUpdatePage) bool) cliUpdatePage {
	t.Helper()
	for deadline := time.Now().Add(3 * time.Second); ; time.Sleep(10 * time.Millisecond) {
		got := pollCLIUpdatePage(t, r, "poll:edit:0:0")
		if want(got) {
			return got
		}
		if time.Now().After(deadline) {
			t.Fatalf("%s: got %+v", what, got)
		}
	}
}

func TestCLIUpdateSeenOnlyAndNoAGYStart(t *testing.T) {
	var calls atomic.Int32
	done := make(chan struct{}, 4)
	r := newCLIRig(t, newScriptAgent(t), "", func(c *Config) {
		c.Desktop = &Desktop{
			CheckUpdate: func(ctx context.Context) (string, string) {
				calls.Add(1)
				done <- struct{}{}
				return "1.6.4", "1.10.0"
			},
		}
	})

	// Polls and seen:0 must never trigger update checks or start agy.
	for _, req := range []string{"poll:0:0", "poll:edit:0:0", "seen:0", "poll:0:0"} {
		got := pollCLIUpdatePage(t, r, req)
		if _, has := got.raw["CLIInstalled"]; has {
			t.Fatalf("%s before seen:1 leaked CLIInstalled: %s", req, got.raw["CLIInstalled"])
		}
		if _, has := got.raw["CLILatest"]; has {
			t.Fatalf("%s before seen:1 leaked CLILatest: %s", req, got.raw["CLILatest"])
		}
	}
	if calls.Load() != 0 || r.started() != 0 {
		t.Fatalf("before seen:1: calls=%d starts=%d", calls.Load(), r.started())
	}

	// Desktop seen:1 runs CheckUpdate asynchronously without starting agy.
	r.must("seen:1")
	select {
	case <-done:
	case <-time.After(2 * time.Second):
		t.Fatal("seen:1 did not invoke Desktop.CheckUpdate")
	}
	waitCLIUpdatePage(t, r, "update fields on poll:edit", func(p cliUpdatePage) bool {
		return p.CLIInstalled == "1.6.4" && p.CLILatest == "1.10.0"
	})
	for _, req := range []string{"poll:0:0", "poll:edit:0:0"} {
		got := pollCLIUpdatePage(t, r, req)
		if got.CLIInstalled != "1.6.4" || got.CLILatest != "1.10.0" {
			t.Fatalf("%s: got (%q, %q), want (1.6.4, 1.10.0)", req, got.CLIInstalled, got.CLILatest)
		}
		if _, has := got.raw["Version"]; has {
			t.Fatalf("%s: unexpected trouble Version field: %s", req, got.raw["Version"])
		}
	}
	// Further polls and seen:0 must not re-fetch or start agy.
	r.must("seen:0")
	_ = pollCLIUpdatePage(t, r, "poll:0:0")
	if calls.Load() != 1 || r.started() != 0 {
		t.Fatalf("after seen:1: calls=%d starts=%d, want (1, 0)", calls.Load(), r.started())
	}

	// Non-desktop brokers omit CLIInstalled and CLILatest.
	nonDesk := newCLIRig(t, newScriptAgent(t), "")
	got := pollCLIUpdatePage(t, nonDesk, "poll:0:0")
	if _, has := got.raw["CLIInstalled"]; has {
		t.Fatalf("non-desktop leaked CLIInstalled: %s", got.raw["CLIInstalled"])
	}
	if _, has := got.raw["CLILatest"]; has {
		t.Fatalf("non-desktop leaked CLILatest: %s", got.raw["CLILatest"])
	}
}

func TestCLIUpdateAsyncSeenDoesNotStallPollAndComposer(t *testing.T) {
	var calls atomic.Int32
	entered := make(chan struct{}, 2)
	release := make(chan struct{})
	r := newCLIRig(t, newScriptAgent(t), "", func(c *Config) {
		c.Desktop = &Desktop{
			CheckUpdate: func(ctx context.Context) (string, string) {
				calls.Add(1)
				entered <- struct{}{}
				select {
				case <-release:
					return "1.6.4", "1.10.0"
				case <-ctx.Done():
					return "", ""
				}
			},
		}
	})
	t.Cleanup(func() {
		select {
		case <-release:
		default:
			close(release)
		}
	})

	start := time.Now()
	r.must("seen:1")
	if elapsed := time.Since(start); elapsed > 500*time.Millisecond {
		t.Fatalf("seen:1 blocked for %v while CheckUpdate was waiting", elapsed)
	}
	select {
	case <-entered:
	case <-time.After(2 * time.Second):
		t.Fatal("CheckUpdate did not start")
	}

	// Poll and composer sends must complete without stalling while CheckUpdate is blocked.
	_ = pollCLIUpdatePage(t, r, "poll:0:0")
	_ = pollCLIUpdatePage(t, r, "poll:edit:0:0")
	r.answer("xin chào")

	// Repeated seen:1 while in-flight must not launch duplicate concurrent checks.
	r.must("seen:1")
	r.must("seen:0")
	r.must("seen:1")
	if calls.Load() != 1 {
		t.Fatalf("duplicate concurrent CheckUpdate calls: %d", calls.Load())
	}

	close(release)
	waitCLIUpdatePage(t, r, "update fields after release", func(p cliUpdatePage) bool {
		return p.CLIInstalled == "1.6.4" && p.CLILatest == "1.10.0"
	})
	if calls.Load() != 1 {
		t.Fatalf("total CheckUpdate calls = %d, want 1", calls.Load())
	}
}

func TestCLIUpdateFieldsValidationAndTroubleVersionPreserved(t *testing.T) {
	var mu sync.Mutex
	nextInstalled, nextLatest := "1.6.4", "1.10.0"
	r := newCLIRig(t, newScriptAgent(t), "", func(c *Config) {
		c.Desktop = &Desktop{
			CheckUpdate: func(ctx context.Context) (string, string) {
				mu.Lock()
				defer mu.Unlock()
				return nextInstalled, nextLatest
			},
		}
	})

	setPair := func(installed, latest string) {
		mu.Lock()
		nextInstalled, nextLatest = installed, latest
		mu.Unlock()
		r.must("seen:1")
	}

	// Seed valid values first so each invalid/clearing transition synchronizes deterministically.
	seedValid := func() {
		setPair("1.6.4", "1.10.0")
		waitCLIUpdatePage(t, r, "seed valid", func(p cliUpdatePage) bool {
			return p.CLIInstalled == "1.6.4" && p.CLILatest == "1.10.0"
		})
	}

	for _, tc := range []struct {
		name              string
		installed, latest string
		wantClearedAll    bool
	}{
		{"unknown-installed", "", "1.10.0", true},
		{"invalid-installed", "v1.6.4", "1.10.0", true},
		{"invalid-latest-prefix", "1.6.4", "v1.10.0", false},
		{"invalid-latest-prerelease", "1.6.4", "1.10.0-beta", false},
		{"invalid-latest-url", "1.6.4", "https://evil.example/manifest.json", false},
		{"cleared-after-stamp-change", "", "", true},
	} {
		seedValid()
		setPair(tc.installed, tc.latest)
		got := waitCLIUpdatePage(t, r, tc.name, func(p cliUpdatePage) bool {
			if tc.wantClearedAll {
				return p.CLIInstalled == "" && p.CLILatest == ""
			}
			return p.CLILatest == ""
		})
		if _, has := got.raw["CLILatest"]; has {
			t.Errorf("%s: invalid CLILatest leaked onto wire: %s", tc.name, got.raw["CLILatest"])
		}
		if tc.wantClearedAll {
			if _, has := got.raw["CLIInstalled"]; has {
				t.Errorf("%s: CLIInstalled leaked onto wire: %s", tc.name, got.raw["CLIInstalled"])
			}
		}
	}

	// Trouble Version must stay distinct from CLIInstalled and CLILatest.
	tr := newCLIRig(t, newScriptAgent(t), "", func(c *Config) {
		c.Desktop = &Desktop{
			CheckUpdate: func(ctx context.Context) (string, string) {
				return "1.6.4", "1.10.0"
			},
		}
	})
	tr.fails = []error{&Refused{Word: "check", Notice: "agy 9.9.9 chưa dùng được với Island.", Version: "9.9.9", Lock: true}}
	tr.must("seen:1")
	waitCLIUpdatePage(t, tr, "update ready", func(p cliUpdatePage) bool {
		return p.CLIInstalled == "1.6.4" && p.CLILatest == "1.10.0"
	})
	_, tok := tr.send("xin")
	tr.turnedDown(tok)
	for _, req := range []string{"poll:0:0", "poll:edit:0:0"} {
		got := pollCLIUpdatePage(t, tr, req)
		if got.Trouble != "check" || got.Version != "9.9.9" || got.CLIInstalled != "1.6.4" || got.CLILatest != "1.10.0" {
			t.Fatalf("%s: got %+v, want Trouble=check Version=9.9.9 CLIInstalled=1.6.4 CLILatest=1.10.0", req, got)
		}
	}
}

func TestCLIUpdateShutdownCancelsInFlightCheck(t *testing.T) {
	entered := make(chan struct{}, 1)
	canceled := make(chan struct{}, 1)
	r := newCLIRig(t, newScriptAgent(t), "", func(c *Config) {
		c.Desktop = &Desktop{
			CheckUpdate: func(ctx context.Context) (string, string) {
				entered <- struct{}{}
				<-ctx.Done()
				canceled <- struct{}{}
				return "", ""
			},
		}
	})

	r.must("seen:1")
	select {
	case <-entered:
	case <-time.After(2 * time.Second):
		t.Fatal("CheckUpdate did not start")
	}
	r.quit()
	select {
	case <-canceled:
	case <-time.After(2 * time.Second):
		t.Fatal("shutdown did not cancel in-flight CheckUpdate context")
	}
}
