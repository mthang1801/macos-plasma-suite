package main

import (
	"context"
	"slices"
	"testing"
)

const demoCmdline = "root=LABEL=ISLAND43 rw island.acp=isolated island.interactive=1 island.used=0 island.demo=1 quiet\n"

func TestOnlyTheKernelWordSelectsTheScriptedAgent(t *testing.T) {
	real := "root=LABEL=ISLAND43 rw island.acp=isolated island.interactive=1 island.used=0 quiet\n"
	for _, c := range []struct {
		cmdline string
		smoke   bool
		mode    string
		ok      bool
	}{
		{real, false, "manual", true},
		{real, true, "echo", true},
		{real + " island.media=1", false, "media", true},
		{real + " island.media=1", true, "", false},
		{real + " island.demo=0", false, "manual", true},
		{real + " island.demo=10", false, "manual", true},
		{real + " xisland.demo=1", false, "manual", true},
		{demoCmdline, false, "demo", true},
		{demoCmdline, true, "", false},
		{demoCmdline + " island.media=1", false, "", false},
	} {
		mode, ok := trialMode(c.cmdline, c.smoke)
		if mode != c.mode || ok != c.ok {
			t.Errorf("trialMode(%q, %v) = %q, %v, want %q, %v", c.cmdline, c.smoke, mode, ok, c.mode, c.ok)
		}
		if hasDemoArg(c.cmdline) != (c.mode == "demo" || c.mode == "" && c.cmdline != real+" island.media=1") {
			t.Errorf("hasDemoArg(%q) = %v", c.cmdline, hasDemoArg(c.cmdline))
		}
	}
}

func TestScriptedModeSkipsTheChecksThatNeedTheCLI(t *testing.T) {
	if got := preflight("demo"); len(got) != 0 {
		t.Errorf("demo runs %v first", got)
	}
	for _, mode := range []string{"manual", "media", "echo"} {
		if got := preflight(mode); !slices.Equal(got, []string{"fresh", "tls"}) {
			t.Errorf("%s runs %v first", mode, got)
		}
	}
}

func TestScriptedWorkerGetsNoCLINoNetworkNoCertificates(t *testing.T) {
	args := sandbox(context.Background(), false, "demo").Args
	if !slices.Contains(args, "--unshare-all") {
		t.Error("the worker is not unshared")
	}
	for _, path := range []string{"/bin/agy", "/link", "/ca.pem", "--share-net"} {
		if slices.Contains(args, path) {
			t.Errorf("the sandbox of the scripted worker has %s", path)
		}
	}
}
