package main

import (
	"archive/zip"
	"bytes"
	"context"
	"errors"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/history"
)

var historyNames = []string{"open", "first", "second", "history", "rename", "archive", "copy",
	"restart", "reopen", "continue", "export", "zip", "delete"}

// said is the journal of a driver that does every step it has to.
func said(names ...string) []string {
	var lines []string
	for _, name := range names {
		if name != "zip" { // the coordinator's own
			lines = append(lines, "qml: ISLAND_HISTORY ok "+name)
		}
	}
	return lines
}

func follow(t *testing.T, lines []string, open bool, plan []historyStep, total time.Duration) (string, bool) {
	t.Helper()
	ch := make(chan string, len(lines))
	for _, line := range lines {
		ch <- line
	}
	if !open {
		close(ch)
	}
	var out strings.Builder
	ok := followHistory(ch, &out, plan, total)
	return out.String(), ok
}

func TestHistoryRunPasses(t *testing.T) {
	var did []string
	plan := historyPlan(func(context.Context) error { did = append(did, "restart"); return nil },
		func() error { did = append(did, "zip"); return nil })
	lines := append([]string{"kwin: noise", "qml: ISLAND_HISTORY wait open hidden"}, said(historyNames...)...)
	out, ok := follow(t, lines, false, plan, time.Minute)
	var want strings.Builder
	for _, name := range historyNames {
		want.WriteString("ISLAND_TRIAL history step=" + name + " ok\n")
	}
	want.WriteString("ISLAND_TRIAL history-pass\n")
	if !ok || out != want.String() {
		t.Fatalf("%v:\n%s", ok, out)
	}
	if strings.Join(did, " ") != "restart zip" {
		t.Fatalf("did %v", did)
	}
}

func TestHistoryRunNamesTheStepThatFailed(t *testing.T) {
	fine := func() error { return nil }
	up := func(context.Context) error { return nil }
	for name, c := range map[string]struct {
		lines   []string
		restart func(context.Context) error
		zips    func() error
		want    string
	}{
		"said by the driver": {append(said("open", "first"), "qml: ISLAND_HISTORY fail second no-answer"), up, fine,
			"step=second why=no-answer"},
		"no reason": {append([]string{"qml: ISLAND_HISTORY ok open", "qml: ISLAND_HISTORY fail first"},
			said(historyNames[2:]...)...), up, fine, "step=first why=fail"},
		"out of order":  {said("open", "second"), up, fine, "step=first why=order"},
		"journal ended": {said("open"), up, fine, "step=first why=eof"},
		"no restart": {said(historyNames...), func(context.Context) error { return errors.New("unit") }, fine,
			"step=restart why=unit"},
		"bad zip":        {said(historyNames...), up, func() error { return errors.New("zip-names") }, "step=zip why=zip-names"},
		"no free words":  {[]string{"ISLAND_HISTORY fail open Secret Title of mine"}, up, fine, "step=open why=fail"},
		"delete is last": {said(historyNames[:len(historyNames)-1]...), up, fine, "step=delete why=eof"},
	} {
		out, ok := follow(t, c.lines, false, historyPlan(c.restart, c.zips), time.Minute)
		if ok || !strings.HasSuffix(out, "ISLAND_TRIAL failed=history "+c.want+"\n") || strings.Contains(out, "history-pass") {
			t.Errorf("%s: %v:\n%s", name, ok, out)
		}
	}
}

// A restart that hangs, as systemctl can: only its context or 700 ms end it.
func TestHistoryRunRestartEndsWithTheTimeOfItsStepAndOfTheRun(t *testing.T) {
	fine := func() error { return nil }
	hang := func(ctx context.Context) error {
		select {
		case <-ctx.Done():
			return errors.New("restart-command")
		case <-time.After(700 * time.Millisecond):
			return nil
		}
	}
	for _, c := range []struct {
		step, total time.Duration
		want        string
	}{
		{time.Minute, 100 * time.Millisecond, "step=restart why=total"},
		{100 * time.Millisecond, time.Minute, "step=restart why=restart-command"},
	} {
		plan := historyPlan(hang, fine)
		for i := range plan {
			if plan[i].name == "restart" {
				plan[i].limit = c.step
			}
		}
		began := time.Now()
		out, ok := follow(t, said(historyNames...), true, plan, c.total)
		if took := time.Since(began); ok || took > 500*time.Millisecond ||
			!strings.HasSuffix(out, "step=copy ok\nISLAND_TRIAL failed=history "+c.want+"\n") {
			t.Errorf("after %v, %v:\n%s", took, ok, out)
		}
	}
}

func TestHistoryRunLimitsEveryStepAndTheWhole(t *testing.T) {
	fine := func() error { return nil }
	up := func(context.Context) error { return nil }
	plan := historyPlan(up, fine)
	var sum time.Duration
	for i := range plan {
		if plan[i].run == nil && (plan[i].limit < 5*time.Second || plan[i].limit > 45*time.Second) {
			t.Errorf("%s has %v", plan[i].name, plan[i].limit)
		}
		sum += plan[i].limit
		plan[i].limit = 20 * time.Millisecond
	}
	// run.sh counts its limit from its own start, so the preparation and the
	// boot come out of it: the run has to end by itself inside what is left.
	host := hostLimit(t)
	if historyTotal+45*time.Second > host || historyTotal < 90*time.Second || sum == 0 {
		t.Errorf("total %v, run.sh stops at %v", historyTotal, host)
	}
	lines := append(said("open"), "qml: ISLAND_HISTORY wait first answering", "qml: ISLAND_HISTORY wait second other")
	if out, ok := follow(t, lines, true, plan, time.Minute); ok || !strings.HasSuffix(out, "failed=history step=first why=answering\n") {
		t.Errorf("%v:\n%s", ok, out)
	}
	if out, ok := follow(t, nil, true, historyPlan(up, fine), 20*time.Millisecond); ok || !strings.HasSuffix(out, "failed=history step=open why=total\n") {
		t.Errorf("%v:\n%s", ok, out)
	}
}

// hostLimit is when run.sh gives up on a history-check, counted from its start.
// The caller allows 170 s, and the script still has to report and clean up.
func hostLimit(t *testing.T) time.Duration {
	t.Helper()
	script, err := os.ReadFile("kde/interactive/run.sh")
	if err != nil {
		t.Fatal(err)
	}
	found := regexp.MustCompile(`(?m)^    limit=(\d+)$\n    extra_cmdline=" island\.demo=1"$`).
		FindSubmatch(script)
	if found == nil || !bytes.Contains(script, []byte("((SECONDS < limit))")) {
		t.Fatal("run.sh has no limit counted from its start")
	}
	seconds, _ := strconv.Atoi(string(found[1]))
	if seconds > 160 {
		t.Errorf("run.sh stops at %d s", seconds)
	}
	return time.Duration(seconds) * time.Second
}

// historyZip is what the guest would download, made by the real store.
func historyZip(t *testing.T, change func(q *[]string, title *string)) string {
	t.Helper()
	store, err := history.Open(filepath.Join(t.TempDir(), "history"), time.Now)
	if err != nil {
		t.Fatal(err)
	}
	defer store.Close()
	questions, title := []string{demoQ1, demoQ3, demoQ2}, demoTitle
	if change != nil {
		change(&questions, &title)
	}
	ask := func(chat, question string, earlier []string, resumed bool) string {
		chat, _, err := store.BeginTurn(chat, "gemini-4-hydrogen", "medium", question, nil)
		if err != nil {
			t.Fatal(err)
		}
		answer := history.Message{Role: "assistant", Text: demoAnswer(question, earlier, resumed), Status: "done"}
		if _, err := store.EndTurn(chat, answer); err != nil {
			t.Fatal(err)
		}
		return chat
	}
	first := ask("", questions[0], nil, false)
	if questions[1] != "" {
		ask(first, questions[1], questions[:1], true)
	}
	ask("", questions[2], nil, false)
	if err := store.Rename(first, title); err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(t.TempDir(), "all.zip")
	if err := store.ExportZip(context.Background(), nil, path, nil); err != nil {
		t.Fatal(err)
	}
	return path
}

// rewrite copies a zip, changing or dropping entries.
func rewrite(t *testing.T, from string, change func(name, text string) (string, string)) string {
	t.Helper()
	r, err := zip.OpenReader(from)
	if err != nil {
		t.Fatal(err)
	}
	defer r.Close()
	path := filepath.Join(t.TempDir(), "changed.zip")
	f, err := os.Create(path)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	w := zip.NewWriter(f)
	write := func(name, text string) {
		if name == "" {
			return
		}
		e, err := w.Create(name)
		if err != nil {
			t.Fatal(err)
		}
		_, _ = io.WriteString(e, text)
	}
	for _, entry := range r.File {
		src, err := entry.Open()
		if err != nil {
			t.Fatal(err)
		}
		data, _ := io.ReadAll(src)
		src.Close()
		write(change(entry.Name, string(data)))
	}
	write(change("", ""))
	if err := w.Close(); err != nil {
		t.Fatal(err)
	}
	return path
}

func TestHistoryZip(t *testing.T) {
	good := historyZip(t, nil)
	if err := checkHistoryZip(good); err != nil {
		t.Fatalf("good zip: %v", err)
	}
	keep := func(name, text string) (string, string) { return name, text }
	if err := checkHistoryZip(rewrite(t, good, keep)); err != nil {
		t.Fatalf("copied zip: %v", err)
	}
	edit := func(mark, old, new string) string {
		return rewrite(t, good, func(name, text string) (string, string) {
			if strings.Contains(name, mark) {
				if !strings.Contains(text, old) {
					t.Fatalf("%s has no %q", name, old)
				}
				text = strings.ReplaceAll(text, old, new)
			}
			return name, text
		})
	}
	text := filepath.Join(t.TempDir(), "text.zip")
	if err := os.WriteFile(text, []byte("not a zip"), 0600); err != nil {
		t.Fatal(err)
	}
	for name, c := range map[string]struct{ path, want string }{
		"not there": {filepath.Join(t.TempDir(), "none.zip"), "zip-open"},
		"not a zip": {text, "zip-open"},
		"one entry": {rewrite(t, good, func(name, text string) (string, string) {
			if strings.Contains(name, demoTitle) {
				return "", ""
			}
			return name, text
		}), "zip-entries"},
		"three entries": {rewrite(t, good, func(name, text string) (string, string) {
			if name == "" {
				return "more.md", "x"
			}
			return name, text
		}), "zip-entries"},
		"not renamed":      {historyZip(t, func(_ *[]string, title *string) { *title = "Tên khác" }), "zip-names"},
		"not continued":    {historyZip(t, func(q *[]string, _ *string) { (*q)[1] = "" }), "zip-content"},
		"forgotten":        {edit(demoTitle, "Mình nhớ 1 câu trước", "Mình nhớ 0 câu trước"), "zip-content"},
		"not reopened":     {edit(demoTitle, "Mở lại phiên: có.", "Mở lại phiên: không."), "zip-content"},
		"history resent":   {edit(demoTitle, "«"+demoQ3+"»", "«"+demoQ1+" "+demoQ3+"»"), "zip-content"},
		"cut long answer":  {edit(demoQ2, demoEnd, ""), "zip-content"},
		"stopped answer":   {edit(demoQ2, demoEnd, demoEnd+"\n*Đã dừng.*"), "zip-content"},
		"other title line": {edit(demoTitle, "# "+demoTitle, "# Khác"), "zip-content"},
	} {
		if err := checkHistoryZip(c.path); err == nil || err.Error() != c.want {
			t.Errorf("%s: %v, want %s", name, err, c.want)
		}
	}
}
