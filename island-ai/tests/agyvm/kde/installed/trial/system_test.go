package main

import (
	"strings"
	"testing"
)

// Opening the wallet stops whatever holds the password store and starts one with
// a password of the trial's: never on a desktop that somebody uses.
func TestWalletIsLeftAloneOutsideTheTrial(t *testing.T) {
	t.Setenv("DBUS_SESSION_BUS_ADDRESS", "unix:path=/nonexistent")
	t.Setenv("ISLAND_TRIAL_SANDBOX", "")
	for _, what := range []string{"init", "unlock", "lock", "store", "clear", "stop"} {
		if _, err := wallet(what); err == nil || !strings.Contains(err.Error(), "not the trial's") {
			t.Error(what, err)
		}
	}
}

func TestServicesRefuseOutsideTrial(t *testing.T) {
	t.Setenv("DBUS_SESSION_BUS_ADDRESS", "unix:path=/nonexistent")
	t.Setenv("ISLAND_TRIAL_SANDBOX", "")
	for _, cmd := range []string{"serve", "fakestore", "notifyd"} {
		var output strings.Builder
		if run([]string{cmd}, &output, &output) == 0 || !strings.Contains(output.String(), "not the trial's") {
			t.Errorf("%s: %s", cmd, output.String())
		}
	}
}

func TestWatchCanStopOnlyTheHelper(t *testing.T) {
	var out strings.Builder
	if run([]string{"watch", "--pid", "1", "--signal", "stop", "."}, &out, &out) == 0 ||
		!strings.Contains(out.String(), "watch needs") {
		t.Fatal(out.String())
	}
}
