package tests

import (
	"math"
	"testing"
	"testing/fstest"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/resource"
)

func TestMemoryAdmission(t *testing.T) {
	// Synthetic thresholds. They are not recommendations for a real desktop.
	const MiB = 1 << 20
	budget := resource.Budget{Startup: 300 * MiB, Reserve: 500 * MiB, LimitedPSI: 1, CriticalPSI: 10}
	for _, tc := range []struct {
		name                 string
		available, remaining uint64
		psi                  float64
		want                 resource.Mode
	}{
		{"normal", 2000, 900, 0, resource.Normal},
		{"exact room", 800, 300, 0, resource.Limited},
		{"desktop reserve", 799, 900, 0, resource.Critical},
		{"cgroup too small", 3000, 299, 0, resource.Critical},
		{"small cgroup margin", 3000, 400, 0, resource.Limited},
		{"small host margin", 900, 900, 0, resource.Limited},
		{"pressure", 3000, 900, 1, resource.Limited},
		{"heavy pressure", 3000, 900, 10, resource.Critical},
		{"missing PSI", 3000, 900, math.NaN(), resource.Critical},
		{"invalid PSI", 3000, 900, -1, resource.Critical},
		{"no cgroup evidence", 3000, 0, 0, resource.Critical},
		{"no memory evidence", 0, 900, 0, resource.Critical},
	} {
		t.Run(tc.name, func(t *testing.T) {
			got := budget.Decide(resource.Snapshot{
				Available: tc.available * MiB, Remaining: tc.remaining * MiB, FullAvg10: tc.psi,
			})
			if got != tc.want {
				t.Errorf("got %d, want %d", got, tc.want)
			}
		})
	}
}

func TestUnknownBudgetRefusesLaunch(t *testing.T) {
	ample := resource.Snapshot{Available: math.MaxUint64, Remaining: math.MaxUint64}
	for _, b := range []resource.Budget{
		{}, {Startup: 1, Reserve: 1, LimitedPSI: 2, CriticalPSI: 1},
		{Startup: math.MaxUint64, Reserve: 1, LimitedPSI: 1, CriticalPSI: 5},
		{Startup: 1, Reserve: 1, LimitedPSI: math.NaN(), CriticalPSI: 10},
	} {
		if b.Decide(ample) != resource.Critical {
			t.Fatal("unsafe admission", b)
		}
	}
}

func TestSnapshotReadsTightestAncestor(t *testing.T) {
	data := func(value string) *fstest.MapFile { return &fstest.MapFile{Data: []byte(value)} }
	proc := fstest.MapFS{
		"meminfo":         data("MemTotal: 3000 kB\nMemAvailable: 2048 kB\n"),
		"pressure/memory": data("some avg10=9.3 avg60=9.2\nfull avg10=1.35 avg60=0.12\n"),
	}
	groups := fstest.MapFS{
		"session/ai/worker/memory.max": data("max\n"),
		"session/ai/memory.max":        data("20000\n"),
		"session/ai/memory.current":    data("10100\n"),
		"session/memory.max":           data("60000\n"),
		"session/memory.current":       data("56000\n"),
	}
	s, err := resource.Measure(proc, groups, "session/ai/worker")
	if err != nil || s.Available != 2048*1024 || s.FullAvg10 != 1.35 || s.Remaining != 4000 {
		t.Fatalf("wrong measurement %+v, error %v", s, err)
	}
	groups["session/memory.current"] = data("66000")
	s, err = resource.Measure(proc, groups, "session/ai/worker")
	if err != nil || s.Remaining != 0 {
		t.Fatalf("over-limit group wrapped: %+v, %v", s, err)
	}
}

func TestBadMeasurementsFailClosed(t *testing.T) {
	for _, tc := range []struct{ field, value string }{
		{"meminfo", ""}, {"pressure/memory", ""}, {"group/memory.max", ""},
		{"meminfo", "MemFree: 500 kB"}, {"meminfo", "MemAvailable: 5 MB"},
		{"meminfo", "MemAvailable: 18446744073709551615 kB"},
		{"pressure/memory", "some avg10=2"}, {"pressure/memory", "full avg10=NaN"},
		{"pressure/memory", "full avg10=105"}, {"group/memory.max", "max"},
		{"group/memory.max", "-1"}, {"group/memory.current", "bad"}, {"group/memory.current", ""},
	} {
		files := fstest.MapFS{
			"meminfo":              {Data: []byte("MemAvailable: 50000 kB")},
			"pressure/memory":      {Data: []byte("full avg10=0.0")},
			"group/memory.max":     {Data: []byte("50000")},
			"group/memory.current": {Data: []byte("20")},
		}
		if tc.value == "" {
			delete(files, tc.field)
		} else {
			files[tc.field].Data = []byte(tc.value)
		}
		if got, err := resource.Measure(files, files, "group"); err == nil || got != (resource.Snapshot{}) {
			t.Errorf("%+v leaked usable result: %+v, %v", tc, got, err)
		}
	}
}

func TestTargetMustIdentifySpecificCgroup(t *testing.T) {
	for _, group := range []string{"", ".", "/absolute", "../other", "ai/../other"} {
		if got, err := resource.Measure(fstest.MapFS{}, fstest.MapFS{}, group); err == nil || got != (resource.Snapshot{}) {
			t.Errorf("unexpected result for %q: %+v, %v", group, got, err)
		}
	}
}

// An idle 2 GiB guest and a larger guest under pressure can make opposite
// decisions. This is an offline policy test, not an approved launch budget.
func TestDesktopMemoryScenarios(t *testing.T) {
	const MiB = 1 << 20
	budget := resource.Budget{Startup: 300 * MiB, Reserve: 500 * MiB, LimitedPSI: 1, CriticalPSI: 10}
	group := fstest.MapFS{
		"ai/memory.max":     {Data: []byte("1073741824\n")},
		"ai/memory.current": {Data: []byte("10485760\n")},
	}
	for _, tc := range []struct {
		mem, pressure string
		want          resource.Mode
	}{
		{"MemTotal: 2097152 kB\nMemAvailable: 400000 kB", "full avg10=0.00", resource.Critical},
		{"MemTotal: 2097152 kB\nMemAvailable: 900000 kB", "full avg10=0.00", resource.Limited},
		{"MemTotal: 8388608 kB\nMemAvailable: 5000000 kB", "full avg10=14.06", resource.Critical},
		{"MemTotal: 8388608 kB\nMemAvailable: 5000000 kB", "full avg10=0.00", resource.Normal},
	} {
		proc := fstest.MapFS{"meminfo": {Data: []byte(tc.mem)}, "pressure/memory": {Data: []byte(tc.pressure)}}
		s, err := resource.Measure(proc, group, "ai")
		if err != nil || budget.Decide(s) != tc.want {
			t.Errorf("measurement %+v: got %d, want %d, err %v", s, budget.Decide(s), tc.want, err)
		}
	}
}
