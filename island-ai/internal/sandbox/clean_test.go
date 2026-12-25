package sandbox

import (
	"context"
	"net"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/sandboxtest"
)

const (
	one, two = "0f8b2c1a-5d3e-4f7a-9b10-2c3d4e5f6a7b", "1a2b3c4d-5e6f-4a1b-8c2d-9e0f1a2b3c4d"
	third    = "ffffffff-0000-4000-8000-000000000003"
)

func write(t *testing.T, path, text string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(text), 0600); err != nil {
		t.Fatal(err)
	}
}

// keep writes what the stand-in keeps of a conversation: its own file, and one
// that its "conversations clean" leaves behind.
func keep(t *testing.T, home string, ids ...string) {
	t.Helper()
	for _, id := range ids {
		write(t, filepath.Join(home, ".gemini", "island", "conversations", id+".db"), "text")
		write(t, filepath.Join(home, ".gemini", "island", "brain", id, "transcript"), "text")
	}
}

func left(t *testing.T, home string, ids ...string) []int {
	t.Helper()
	n, all := Left(context.Background(), home, ids)
	if !all {
		t.Fatal("not all was looked at")
	}
	return n
}

// calls are the arguments of every "conversations clean" the stand-in saw.
func calls(t *testing.T, home string) string {
	t.Helper()
	data, err := os.ReadFile(filepath.Join(home, ".gemini", "island", "argv"))
	if err != nil && !os.IsNotExist(err) {
		t.Fatal(err)
	}
	return string(data)
}

func clean(t *testing.T, p Paths, ids []string, tried, done []bool) {
	t.Helper()
	gotTried, gotDone := Clean(t.Context(), p, ids)
	if !slices.Equal(gotTried, tried) || !slices.Equal(gotDone, done) {
		t.Fatal("tried", gotTried, "done", gotDone)
	}
}

// The removal runs with no network card, no way out and no door, whatever the
// paths of a run would give. Of the home the CLI sees its own folder alone ("argv"
// is the stand-in's note in the home that is thrown away), at
// the place where "conversations" looks, and nothing is left in the home for it.
func TestCleanRunsShutIn(t *testing.T) {
	p := paths(t, "")
	for _, name := range []string{"proxy", "bus"} {
		l, err := net.Listen("unix", filepath.Join(p.Egress, name))
		if err != nil {
			t.Fatal(err)
		}
		defer l.Close()
	}
	keep(t, p.Home, one, two, third)
	write(t, filepath.Join(p.Home, ".gemini", "island", "settings.json"), "{}")
	write(t, filepath.Join(p.Home, "said"), "text")
	clean(t, p, []string{one, two}, []bool{true, true}, []bool{true, true})
	env, err := os.ReadFile(filepath.Join(p.Home, ".gemini", "island", "cleanenv"))
	want := `bus="" proxy="" link=false cards=[lo] home=[.gemini argv] gemini=[antigravity-cli] settings=true` + "\n"
	if err != nil || string(env) != want {
		t.Fatal(err, string(env))
	}
	// The command the CLI takes, once for each.
	const command = "conversations clean --yes "
	if got := calls(t, p.Home); got != command+one+"\n"+command+two+"\n" {
		t.Fatal(got)
	}
	if got := left(t, p.Home, one, two, third); !slices.Equal(got, []int{1, 1, 2}) {
		t.Fatal("the CLI leaves the folder of each:", got)
	}
	if _, err := os.Lstat(filepath.Join(p.Home, ".gemini", "antigravity-cli")); !os.IsNotExist(err) {
		t.Fatal("a place to mount is left in the home", err)
	}
}

func TestCleanThatFails(t *testing.T) {
	p := paths(t, "refusesclean")
	keep(t, p.Home, one)
	clean(t, p, []string{one}, []bool{true}, []bool{false})
	if got := left(t, p.Home, one); got[0] != 2 {
		t.Fatal(got)
	}
	// And the same for a conversation the CLI does not have.
	p = paths(t, "")
	keep(t, p.Home, one)
	clean(t, p, []string{two}, []bool{true}, []bool{false})
}

// With no folder of its own the CLI has nothing; one that is a link is not gone
// through.
func TestCleanWithoutTheFolder(t *testing.T) {
	p := paths(t, "")
	clean(t, p, []string{one}, []bool{true}, []bool{false})
	// What is short of an ID has no turn even then.
	clean(t, p, []string{one[:8]}, []bool{false}, []bool{false})
	if err := os.Mkdir(filepath.Join(p.Home, ".gemini"), 0700); err != nil {
		t.Fatal(err)
	}
	clean(t, p, []string{one}, []bool{true}, []bool{false})
	outside := t.TempDir()
	write(t, filepath.Join(outside, "conversations", one+".db"), "text")
	if err := os.Symlink(outside, filepath.Join(p.Home, ".gemini", "island")); err != nil {
		t.Fatal(err)
	}
	clean(t, p, []string{one}, []bool{false}, []bool{false})
	if _, err := os.Lstat(filepath.Join(outside, "conversations", one+".db")); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Lstat(filepath.Join(outside, "cleanenv")); !os.IsNotExist(err) {
		t.Fatal("the CLI ran on what a link names", err)
	}
}

// The CLI takes an ID for the beginning of one, so that anything short of an ID
// could name another conversation: only a UUID in full reaches it.
func TestCleanTakesOnlyIDs(t *testing.T) {
	p := paths(t, "")
	keep(t, p.Home, one, two)
	ids := []string{"--all", "../x", "a/b", "", "abc-1", one[:1], one[:8], one[:35], two}
	want := make([]bool, len(ids))
	want[len(ids)-1] = true
	clean(t, p, ids, want, want)
	if got := calls(t, p.Home); got != "conversations clean --yes "+two+"\n" {
		t.Fatal(got)
	}
	if got := left(t, p.Home, one); got[0] != 2 {
		t.Fatal("another conversation was taken:", got)
	}
}

// The program inside holds to that by itself: of the others it says nothing.
func TestCleanInsideTakesOnlyIDs(t *testing.T) {
	p := paths(t, "")
	keep(t, p.Home, one, two)
	home := p.Home
	p.Store, p.Home, p.Egress = filepath.Join(home, store), "", ""
	out, err := Command(t.Context(), p, false, "worker", "clean", "4000", one[:8], "abc-1", two).Output()
	if err != nil || string(out) != "2 ok\n" {
		t.Fatalf("%v %q", err, out)
	}
	if got := left(t, home, one); got[0] != 2 {
		t.Fatal("another conversation was taken:", got)
	}
}

// One that hangs does not keep the others from being removed.
func TestCleanOfOneThatHangs(t *testing.T) {
	was := CleanEach
	CleanEach = time.Second
	t.Cleanup(func() { CleanEach = was })
	p := paths(t, "hangone")
	const hung = "deadbeef-0000-4000-8000-000000000004"
	keep(t, p.Home, hung, two)
	clean(t, p, []string{hung, two}, []bool{true, true}, []bool{false, true})
}

func TestCleanThatHangsIsStopped(t *testing.T) {
	was := CleanLimit
	CleanLimit = time.Second
	t.Cleanup(func() { CleanLimit = was })
	p := paths(t, "hangclean")
	keep(t, p.Home, one)
	at := time.Now()
	clean(t, p, []string{one}, []bool{false}, []bool{false})
	if took := time.Since(at); took > 4*time.Second {
		t.Fatal(took)
	}
	if calls(t, p.Home) == "" {
		t.Fatal("it did not run")
	}
	sandboxtest.Gone(t, filepath.Base(filepath.Dir(p.Home))+"/home")
}

// A start waits for the removal to be over: that takes no time to speak of.
func TestCleanStopsWhenTold(t *testing.T) {
	p := paths(t, "hangclean")
	keep(t, p.Home, one)
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	over := make(chan []bool, 1)
	go func() {
		tried, _ := Clean(ctx, p, []string{one, two})
		over <- tried
	}()
	for deadline := time.Now().Add(10 * time.Second); calls(t, p.Home) == ""; time.Sleep(5 * time.Millisecond) {
		if time.Now().After(deadline) {
			t.Fatal("it does not run")
		}
	}
	at := time.Now()
	cancel()
	select {
	case tried := <-over:
		t.Log("stopped in", time.Since(at))
		if !slices.Equal(tried, []bool{false, false}) || time.Since(at) > time.Second {
			t.Fatal(tried, time.Since(at))
		}
	case <-time.After(10 * time.Second):
		t.Fatal("it goes on")
	}
	sandboxtest.Gone(t, filepath.Base(filepath.Dir(p.Home))+"/home")
}

// What carries the ID of a conversation is removed, wherever in the home it is,
// if the ID is a UUID: no other name can hold that by chance.
func TestSweep(t *testing.T) {
	home, outside := t.TempDir(), t.TempDir()
	at := func(name string) string { return filepath.Join(home, filepath.FromSlash(name)) }
	gone := []string{"brain/" + one + "/deep/er/file", "implicit/" + one + ".pb", "log/cli-" + one + ".log", one}
	stay := []string{"brain/" + two + "/file", "log/abc-1.log", "log/history", "conversations/" + one[:35] + ".db"}
	for _, name := range append(slices.Clone(gone), stay...) {
		write(t, at(name), one) // what is in a file counts for nothing
	}
	// A link that carries the ID goes, not what it names; none is gone through.
	write(t, filepath.Join(outside, "target"), "text")
	write(t, filepath.Join(outside, one), "text")
	for name, to := range map[string]string{"log/" + one + ".link": filepath.Join(outside, "target"),
		"elsewhere": outside, "brain/" + one + "/out": outside} {
		if err := os.Symlink(to, at(name)); err != nil {
			t.Fatal(err)
		}
	}
	if err := mkfifo(at("log/pipe-" + one)); err != nil {
		t.Fatal(err)
	}
	if !Sweep(context.Background(), home, []string{one, "abc-1"}) {
		t.Fatal("not all")
	}
	if got := left(t, home, one, "abc-1", two); !slices.Equal(got, []int{0, 1, 1}) {
		t.Fatal(got)
	}
	for _, name := range stay {
		if _, err := os.Lstat(at(name)); err != nil {
			t.Error(err)
		}
	}
	for _, name := range []string{"target", one} {
		if _, err := os.Lstat(filepath.Join(outside, name)); err != nil {
			t.Error("a link was followed:", err)
		}
	}
}

func TestSweepTakesOnlyUUIDs(t *testing.T) {
	for _, id := range []string{"abc-1", "session-1", "", ".", "..", "brain", one[1:], one + "0", strings.Replace(one, "-", "_", 1), strings.Replace(one, "0", "g", 1)} {
		if fullID(id) {
			t.Errorf("%q is taken for a UUID", id)
		}
	}
	for _, id := range []string{one, strings.ToUpper(one), third} {
		if !fullID(id) {
			t.Errorf("%q is a UUID", id)
		}
	}
	home := t.TempDir()
	write(t, filepath.Join(home, "brain", "x"), "")
	if !Sweep(context.Background(), home, []string{"brain", ""}) || left(t, home, "brain")[0] != 1 {
		t.Fatal("removed by a name that is no ID")
	}
}

// Whether the CLI still has the conversation is told by its own file.
func TestHolds(t *testing.T) {
	home := t.TempDir()
	if Holds(home, one) {
		t.Fatal("of an empty home")
	}
	write(t, filepath.Join(home, ".gemini", "island", "brain", one, "transcript"), "")
	write(t, filepath.Join(home, ".gemini", "island", "conversations", one+".db-wal"), "")
	if Holds(home, one) {
		t.Fatal("of what is left over")
	}
	for _, name := range []string{one + ".db", two + ".pb"} {
		write(t, filepath.Join(home, ".gemini", "island", "conversations", name), "")
	}
	if !Holds(home, one) || !Holds(home, two) {
		t.Fatal("not found")
	}
}

// Outside of the sandbox it would run the CLI on the owner's desktop.
func TestCleanInsideOnlyInTheSandbox(t *testing.T) {
	var out strings.Builder
	if code := CleanInside([]string{"1000", one}, &out); code == 0 || out.Len() != 0 {
		t.Fatal(code, out.String())
	}
}

func TestLeftCountsNames(t *testing.T) {
	home, outside := t.TempDir(), t.TempDir()
	keep(t, home, "abc-1", "abc-2")
	write := func(path, text string) {
		t.Helper()
		if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(text), 0600); err != nil {
			t.Fatal(err)
		}
	}
	write(filepath.Join(home, "logs", "cli-abc-1.log"), "")
	// Only names count: nothing is read.
	write(filepath.Join(home, "logs", "history"), "abc-3 abc-3")
	// No link is followed, and a link is a name like any other.
	write(filepath.Join(outside, "abc-4.db"), "")
	for link, to := range map[string]string{"folder": outside, "abc-5": "logs", "up": ".."} {
		if err := os.Symlink(to, filepath.Join(home, link)); err != nil {
			t.Fatal(err)
		}
	}
	if err := mkfifo(filepath.Join(home, "logs", "pipe-abc-6")); err != nil {
		t.Fatal(err)
	}
	got := left(t, home, "abc-1", "abc-2", "abc-3", "abc-4", "abc-5", "abc-6")
	if !slices.Equal(got, []int{3, 2, 0, 0, 1, 1}) {
		t.Fatal(got)
	}
	// A home that is not there holds nothing.
	if got := left(t, filepath.Join(home, "none"), "abc-1"); got[0] != 0 {
		t.Fatal(got)
	}
}

// A search that did not see everything says so.
func TestLeftIsBounded(t *testing.T) {
	home := t.TempDir()
	deep := home
	for range maxDeep + 1 {
		deep = filepath.Join(deep, "d")
	}
	if err := os.MkdirAll(deep, 0700); err != nil {
		t.Fatal(err)
	}
	if _, all := Left(context.Background(), home, []string{"abc-1"}); all {
		t.Fatal("too deep, and said to be all")
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if _, all := Left(ctx, t.TempDir(), []string{"abc-1"}); all {
		t.Fatal("told to end, and said to be all")
	}
	// A link in the home's place is not gone through.
	link := filepath.Join(t.TempDir(), "home")
	if err := os.Symlink(t.TempDir(), link); err != nil {
		t.Fatal(err)
	}
	if _, all := Left(context.Background(), link, []string{"abc-1"}); all {
		t.Fatal("a link for a home")
	}
}
