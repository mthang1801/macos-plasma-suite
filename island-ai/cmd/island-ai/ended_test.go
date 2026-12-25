package main

import (
	"os"
	"strconv"
	"strings"
	"syscall"
	"testing"
)

// agy alone is killed while it waits, as the kernel does for its memory: the run
// ends by itself, and the next message gets a new one and its answer.
func TestAKilledIdleAgyIsStartedForTheNextMessage(t *testing.T) {
	i := newIsland(t, "")
	service := i.serve(t)
	i.ask(t, "một")
	var agy []int
	for _, pid := range i.sandboxes() {
		if line, _ := os.ReadFile("/proc/" + strconv.Itoa(pid) + "/cmdline"); strings.HasPrefix(string(line), "/bin/agy\x00acp") {
			agy = append(agy, pid)
		}
	}
	if len(agy) != 1 {
		t.Fatal("agy runs", len(agy), "times")
	}
	if err := syscall.Kill(agy[0], syscall.SIGKILL); err != nil {
		t.Fatal(err)
	}
	i.until(t, "the run goes on without agy", func() bool { return len(i.sandboxes()) == 0 })
	got := i.ask(t, "hai")
	// The notice of an answer that was cut off.
	if strings.Contains(got.raw, "không tự gửi lại") {
		t.Fatal(got.raw)
	}
	service.stop(t)
	log := i.log.String()
	if strings.Count(log, "session-failed=transport") != 1 || strings.Count(log, "\nready\n") != 2 || strings.Contains(log, "interrupted=") {
		t.Fatal(log)
	}
}
