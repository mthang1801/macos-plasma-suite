package resource

import (
	"errors"
	"io/fs"
	"math"
	"path"
	"strconv"
	"strings"
)

var errUnavailable = errors.New("incomplete memory measurement")

// Measure reads a trusted procfs and a cgroup v2 hierarchy once per request.
// group is the service-owned target path relative to the hierarchy root.
// Pass the full hierarchy, including parents outside the worker's own slice.
func Measure(proc, groups fs.FS, group string) (Snapshot, error) {
	if !fs.ValidPath(group) || group == "." {
		return Snapshot{}, errUnavailable
	}
	available, err := availableBytes(proc)
	if err != nil {
		return Snapshot{}, err
	}
	pressure, err := fullPressure(proc)
	if err != nil {
		return Snapshot{}, err
	}
	remaining, err := headroom(groups, group)
	if err != nil {
		return Snapshot{}, err
	}
	return Snapshot{Available: available, Remaining: remaining, FullAvg10: pressure}, nil
}

func availableBytes(proc fs.FS) (uint64, error) {
	data, err := fs.ReadFile(proc, "meminfo")
	if err != nil {
		return 0, err
	}
	for line := range strings.Lines(string(data)) {
		if value, ok := strings.CutPrefix(line, "MemAvailable:"); ok {
			fields := strings.Fields(value)
			if len(fields) != 2 || fields[1] != "kB" {
				break
			}
			kib, err := strconv.ParseUint(fields[0], 10, 54)
			return kib * 1024, err
		}
	}
	return 0, errUnavailable
}

func fullPressure(proc fs.FS) (float64, error) {
	data, err := fs.ReadFile(proc, "pressure/memory")
	if err != nil {
		return 0, err
	}
	for line := range strings.Lines(string(data)) {
		if value, ok := strings.CutPrefix(line, "full avg10="); ok {
			first, _, _ := strings.Cut(strings.TrimSpace(value), " ")
			psi, err := strconv.ParseFloat(first, 64)
			if err == nil && psi >= 0 && psi <= 100 {
				return psi, nil
			}
			break
		}
	}
	return 0, errUnavailable
}

func headroom(groups fs.FS, group string) (uint64, error) {
	room := uint64(math.MaxUint64)
	for ; group != "."; group = path.Dir(group) {
		raw, err := fs.ReadFile(groups, group+"/memory.max")
		if err != nil {
			return 0, err
		}
		maximum := strings.TrimSpace(string(raw))
		if maximum == "max" {
			continue
		}
		limit, err := strconv.ParseUint(maximum, 10, 64)
		if err != nil {
			return 0, err
		}
		raw, err = fs.ReadFile(groups, group+"/memory.current")
		if err != nil {
			return 0, err
		}
		used, err := strconv.ParseUint(strings.TrimSpace(string(raw)), 10, 64)
		if err != nil {
			return 0, err
		}
		room = min(room, limit-min(limit, used))
	}
	if room == math.MaxUint64 {
		return 0, errUnavailable
	}
	return room, nil
}
