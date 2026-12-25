package sandboxtest

import (
	"os"
	"os/exec"
	"path/filepath"
	"testing"
	"time"
)

// Only the lifetime of the socket folder matters here. No socket is opened.
func TestBusFolderRemovedAfterAbruptExit(t *testing.T) {
	if os.Getenv("ISLAND_TEST_BUS_EXIT") == "1" {
		Bus(t)
		os.Exit(0) // skip t.Cleanup
	}
	bin, tmp := t.TempDir(), t.TempDir()
	if err := os.WriteFile(filepath.Join(bin, "dbus-daemon"), []byte("#!/bin/sh\necho ready\nexec sleep 15\n"), 0700); err != nil {
		t.Fatal(err)
	}
	child := exec.Command(os.Args[0], "-test.run=^TestBusFolderRemovedAfterAbruptExit$")
	child.Env = append(os.Environ(), "ISLAND_TEST_BUS_EXIT=1", "PATH="+bin+":"+os.Getenv("PATH"), "TMPDIR="+tmp)
	if out, err := child.CombinedOutput(); err != nil {
		t.Fatalf("%v: %s", err, out)
	}
	deadline := time.Now().Add(2 * time.Second)
	for {
		entries, err := os.ReadDir(tmp)
		if err != nil {
			t.Fatal(err)
		}
		if len(entries) == 0 {
			return
		}
		if time.Now().After(deadline) {
			t.Fatalf("left after exit: %v", entries)
		}
		time.Sleep(10 * time.Millisecond)
	}
}
