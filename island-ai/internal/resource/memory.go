// Package resource evaluates a single pre-launch measurement. It has no
// background monitor and cannot start a worker or change cgroup limits.
package resource

type Mode uint8

const (
	Critical Mode = iota // Keep the draft. Do not start a worker.
	Limited
	Normal
)

// Budget is calibrated separately per worker or window. There are no
// production defaults until the target VM has passed its measurements.
type Budget struct {
	Startup, Reserve        uint64  // peak additional bytes and desktop reserve
	LimitedPSI, CriticalPSI float64 // memory full avg10, percent
}

type Snapshot struct {
	Available uint64  // MemAvailable in bytes
	Remaining uint64  // tightest remaining cgroup limit including ancestors
	FullAvg10 float64 // NaN if unavailable
}

func (b Budget) Decide(s Snapshot) Mode {
	if b.Startup == 0 || b.Reserve == 0 || s.Available < b.Reserve ||
		!(0 < b.LimitedPSI && b.LimitedPSI < b.CriticalPSI && b.CriticalPSI <= 100) ||
		!(0 <= s.FullAvg10 && s.FullAvg10 < b.CriticalPSI) {
		return Critical
	}

	// Subtraction after bounds checks avoids overflow when comparing peaks.
	room := min(s.Available-b.Reserve, s.Remaining)
	if room < b.Startup {
		return Critical
	}
	if room-b.Startup < b.Startup || s.FullAvg10 >= b.LimitedPSI {
		return Limited
	}
	return Normal
}
