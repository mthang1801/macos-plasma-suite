// The guest's side of "run.sh ISO DISK history-check". The driver inside
// plasmashell (kde/history-check/AiHistoryDrive.qml) says each step on the
// journal. This process follows it, restarts plasmashell, reads the zip and
// writes the verdict to the serial line.
package main

import (
	"archive/zip"
	"bufio"
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"time"
)

// The driver types and renames with the same words.
const (
	demoQ1    = "Câu hỏi thử số một"
	demoQ2    = "Cho mình một câu trả lời dài"
	demoQ3    = "Bạn còn nhớ gì không"
	demoTitle = "Sổ tay thử nghiệm"
	demoZip   = "island-history-check.zip" // in the home folder

	historyTotal = 115 * time.Second
)

type historyStep struct {
	name  string
	limit time.Duration               // for do and for the driver to report the step
	do    func(context.Context) error // what has to happen before the driver can
	run   func() error                // a step of this process, not of the driver
}

func historyPlan(restart func(context.Context) error, checkZip func() error) []historyStep {
	const s = time.Second
	return []historyStep{
		{name: "open", limit: 45 * s},
		{name: "first", limit: 15 * s},
		{name: "second", limit: 20 * s},
		{name: "history", limit: 10 * s},
		{name: "rename", limit: 10 * s},
		{name: "archive", limit: 10 * s},
		{name: "copy", limit: 10 * s},
		{name: "restart", limit: 45 * s, do: restart},
		{name: "reopen", limit: 15 * s},
		{name: "continue", limit: 15 * s},
		{name: "export", limit: 20 * s},
		{name: "zip", run: checkZip},
		{name: "delete", limit: 10 * s},
	}
}

// Only short words of our own reach the serial line, never text of the tab.
var historyWord = regexp.MustCompile(`^[a-z0-9-]{1,32}$`)

func followHistory(lines <-chan string, out io.Writer, plan []historyStep, total time.Duration) bool {
	whole, cancel := context.WithTimeout(context.Background(), total)
	defer cancel()
	for _, step := range plan {
		why := ""
		if step.run != nil {
			if err := step.run(); err != nil {
				why = err.Error()
			}
		} else {
			why = driverStep(whole, lines, step)
		}
		if why != "" {
			if !historyWord.MatchString(why) {
				why = "fail"
			}
			fmt.Fprintf(out, "ISLAND_TRIAL failed=history step=%s why=%s\n", step.name, why)
			return false
		}
		fmt.Fprintf(out, "ISLAND_TRIAL history step=%s ok\n", step.name)
	}
	fmt.Fprintln(out, "ISLAND_TRIAL history-pass")
	return true
}

// driverStep returns "" once the driver reports the step, else why it did not.
func driverStep(whole context.Context, lines <-chan string, step historyStep) string {
	ctx, cancel := context.WithTimeout(whole, step.limit)
	defer cancel()
	if step.do != nil {
		if err := step.do(ctx); err != nil {
			if whole.Err() != nil {
				return "total"
			}
			return err.Error()
		}
	}
	// What the driver last said it was waiting for, if it said.
	waiting := "timeout"
	for {
		select {
		case line, open := <-lines:
			if !open {
				return "eof"
			}
			_, said, found := strings.Cut(line, "ISLAND_HISTORY ")
			words := strings.Fields(said)
			if !found || len(words) < 2 {
				continue
			}
			verb, name, rest := words[0], words[1], strings.Join(words[2:], " ")
			switch {
			case verb == "ok" && name == step.name:
				return ""
			case verb == "ok":
				return "order"
			case verb == "fail" && rest != "":
				return rest
			case verb == "fail":
				return "fail"
			case verb == "wait" && name == step.name && historyWord.MatchString(rest):
				waiting = rest
			}
		case <-ctx.Done():
			if whole.Err() != nil {
				return "total"
			}
			return waiting
		}
	}
}

var historyEntry = regexp.MustCompile(`^\d{4}-\d{2}-\d{2} (.+)\.md$`)

// checkHistoryZip wants the two conversations of the run: the renamed one with
// its continuation, and the long one.
func checkHistoryZip(path string) error {
	r, err := zip.OpenReader(path)
	if err != nil {
		return errors.New("zip-open")
	}
	defer r.Close()
	if len(r.File) != 2 {
		return errors.New("zip-entries")
	}
	texts := map[string]string{}
	for _, f := range r.File {
		name := historyEntry.FindStringSubmatch(f.Name)
		if name == nil {
			return errors.New("zip-names")
		}
		src, err := f.Open()
		if err != nil {
			return errors.New("zip-open")
		}
		data, err := io.ReadAll(io.LimitReader(src, 1<<20))
		src.Close()
		if err != nil {
			return errors.New("zip-open")
		}
		texts[name[1]] = string(data)
	}
	renamed, long := texts[demoTitle], texts[demoQ2]
	if renamed == "" || long == "" {
		return errors.New("zip-names")
	}
	quoted := func(q string) string { return "\nBạn vừa hỏi: «" + q + "»\n" }
	has := func(text string, questions int, parts ...string) bool {
		if strings.Count(text, "\n## Bạn · ") != questions || strings.Count(text, "\n## Gemini · ") != questions ||
			strings.Contains(text, "*Đã dừng.*") || strings.Contains(text, "*Lượt bị ngắt.*") {
			return false
		}
		return !slices.ContainsFunc(parts, func(part string) bool { return !strings.Contains(text, part) })
	}
	if !strings.HasPrefix(renamed, "# "+demoTitle+"\n") || !strings.HasPrefix(long, "# "+demoQ2+"\n") ||
		!has(renamed, 2, quoted(demoQ1), quoted(demoQ3), "```go\n", "\nMở lại phiên: có.\n",
			"\nMình nhớ 1 câu trước trong cuộc này. Câu đầu tiên: «"+demoQ1+"»\n") ||
		!has(long, 1, quoted(demoQ2), demoEnd) {
		return errors.New("zip-content")
	}
	return nil
}

// historyRun reads the journal of plasmashell on standard input.
func historyRun() int {
	cmdline, _ := os.ReadFile("/proc/cmdline")
	if !inGuest() || os.Getuid() != 1000 || !hasDemoArg(string(cmdline)) {
		return 70
	}
	lines := make(chan string, 64)
	go func() {
		defer close(lines)
		journal := bufio.NewScanner(os.Stdin)
		journal.Buffer(make([]byte, 4096), 1<<20)
		for journal.Scan() {
			lines <- journal.Text()
		}
	}()
	restart := func(parent context.Context) error {
		ctx, cancel := context.WithTimeout(parent, 40*time.Second)
		defer cancel()
		if exec.CommandContext(ctx, "systemctl", "--user", "restart", "plasma-plasmashell.service").Run() != nil {
			return errors.New("restart-command")
		}
		return nil
	}
	checkZip := func() error { return checkHistoryZip(filepath.Join(os.Getenv("HOME"), demoZip)) }
	if !followHistory(lines, os.Stdout, historyPlan(restart, checkZip), historyTotal) {
		return 1
	}
	return 0
}
