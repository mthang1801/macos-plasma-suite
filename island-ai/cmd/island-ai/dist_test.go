package main

import (
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"testing"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/broker"
)

const (
	unitName       = "macos-island-ai.service"
	activationName = "com.macosglass.IslandAI1.service"
	placeholder    = "@ISLAND_AI@" // setup puts the program's path here
)

// entries reads a unit: "Section.Key" → value.
func entries(t *testing.T, name string) map[string]string {
	t.Helper()
	raw, err := os.ReadFile(filepath.Join("..", "..", "dist", name))
	if err != nil {
		t.Fatal(err)
	}
	found, section := map[string]string{}, ""
	for _, line := range strings.Split(string(raw), "\n") {
		switch {
		case line == "" || strings.HasPrefix(line, "#"):
		case strings.HasPrefix(line, "["):
			section = strings.Trim(line, "[]")
			found[section] = ""
		default:
			key, value, ok := strings.Cut(line, "=")
			if !ok {
				t.Fatal("line", line)
			}
			if _, again := found[section+"."+key]; again {
				t.Fatal("twice:", key)
			}
			found[section+"."+key] = value
		}
	}
	for _, m := range regexp.MustCompile(`@[A-Z_]+@`).FindAllString(string(raw), -1) {
		if m != placeholder {
			t.Error("another placeholder:", m)
		}
	}
	return found
}

func TestServiceUnit(t *testing.T) {
	unit := entries(t, unitName)
	for key, want := range map[string]string{
		"Service.Type": "dbus", "Service.BusName": broker.Name, "Service.ExecStart": placeholder + " serve",
		"Service.MemoryHigh": "640M", "Service.MemoryMax": "1G", "Service.TasksMax": "256", "Service.CPUQuota": "50%",
		// A CLI that runs out of memory is a lost run, not the end of the service.
		"Service.OOMPolicy": "continue",
		// The bus does not start it again and again either.
		"Unit.StartLimitIntervalSec": "120", "Unit.StartLimitBurst": "5",
		"Service.KillMode": "mixed", "Service.TimeoutStopSec": "15",
		"Service.NoNewPrivileges": "yes", "Service.UMask": "0077", "Service.LimitCORE": "0",
	} {
		if unit[key] != want {
			t.Errorf("%s=%q, want %q", key, unit[key], want)
		}
	}
	// It does not start by itself again: the next call of the tab starts it.
	for _, key := range []string{"Service.Restart", "Service.RestartSec", "Service.RestartPreventExitStatus"} {
		if value, set := unit[key]; set {
			t.Errorf("%s=%q", key, value)
		}
	}
	// It is started by the bus, never enabled.
	if _, ok := unit["Install"]; ok {
		t.Error("the unit can be enabled")
	}
}

func TestActivationFile(t *testing.T) {
	file := entries(t, activationName)
	for key, want := range map[string]string{
		"D-BUS Service.Name": broker.Name, "D-BUS Service.Exec": "/bin/false", "D-BUS Service.SystemdService": unitName,
	} {
		if file[key] != want {
			t.Errorf("%s=%q, want %q", key, file[key], want)
		}
	}
}

// systemd reads the unit, filled in as setup fills it in, without a complaint.
// It only reads files: no manager is spoken to.
func TestServiceUnitVerifies(t *testing.T) {
	analyze, err := exec.LookPath("systemd-analyze")
	if err != nil {
		t.Skip("NOT TESTED: no systemd-analyze")
	}
	raw, err := os.ReadFile(filepath.Join("..", "..", "dist", unitName))
	if err != nil {
		t.Fatal(err)
	}
	self, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	dir := t.TempDir()
	unit := filepath.Join(dir, unitName)
	if err := os.WriteFile(unit, []byte(strings.ReplaceAll(string(raw), placeholder, self)), 0600); err != nil {
		t.Fatal(err)
	}
	cmd := exec.Command(analyze, "verify", "--user", "--man=no", "--recursive-errors=no", unit)
	cmd.Env = []string{"HOME=" + dir, "XDG_RUNTIME_DIR=" + dir, "XDG_CONFIG_HOME=" + dir}
	out, err := cmd.CombinedOutput()
	if strings.Contains(string(out), unitName) {
		t.Fatal(string(out))
	}
	if err != nil {
		t.Skip("NOT TESTED: systemd-analyze verify does not run here: ", string(out))
	}
}

// The unit's NoNewPrivileges must leave the sandbox able to be made.
func TestSandboxWorksWithoutNewPrivileges(t *testing.T) {
	i := newIsland(t, "")
	setpriv, err := exec.LookPath("setpriv")
	if err != nil {
		t.Skip("NOT TESTED: no setpriv")
	}
	cmd := exec.Command(setpriv, "--no-new-privs", os.Args[0], "check")
	cmd.Env = i.env
	out, err := cmd.Output()
	if err != nil || string(out) != "ok 9.9.9\n" {
		t.Fatal(err, string(out))
	}
}
