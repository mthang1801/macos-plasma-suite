package tunnel

import (
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

// The packages run on a real desktop. Nothing in them may name what only the
// test VM has. The words are put together here, so that this file passes too.
func TestNoVMInPackages(t *testing.T) {
	words := []string{"/run/" + "island", "/proc/" + "cmdline", "ISLAND_" + "TRIAL", "tty" + "S", "island" + "."}
	// The modes and hosts of the trials, in no file that is built into the
	// program.
	var trial []string
	for _, mode := range []string{"fixture", "reject", "tls", "login", "prompt", "interactive", "browser"} {
		trial = append(trial, `"`+mode+`"`)
	}
	trial = append(trial, "antigravity."+"google", "model."+"test")
	files, err := filepath.Glob("*.go")
	if err != nil || len(files) == 0 {
		t.Fatal("no files", err)
	}
	for _, file := range files {
		data, err := os.ReadFile(file)
		if err != nil {
			t.Fatal(err)
		}
		banned := words
		if !strings.HasSuffix(file, "_test.go") {
			banned = append(slices.Clone(words), trial...)
		}
		for _, word := range banned {
			if n := strings.Count(string(data), word); n > 0 {
				t.Errorf("%s names %q %d times", file, word, n)
			}
		}
	}
}
