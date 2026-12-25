package main

import (
	"context"
	"encoding/json"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/broker"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/sandbox"
)

type shown struct {
	Chat, Run         string
	Unclean, Cleaning bool
}

func (i *island) shown(t *testing.T) (s shown) {
	t.Helper()
	if err := json.Unmarshal([]byte(i.view(t).raw), &s); err != nil {
		t.Fatal(err)
	}
	return s
}

func (i *island) delete(t *testing.T, chat string) {
	t.Helper()
	if _, err := i.call(fmt.Sprintf(`chat-delete:{"IDs":[%q],"Run":%q}`, chat, i.shown(t).Run)); err != nil {
		t.Fatal(err, "\n", i.log.String())
	}
}

// sessionOf is the CLI's ID of the conversation that was asked text.
func (i *island) sessionOf(t *testing.T, text string) string {
	t.Helper()
	found, _ := filepath.Glob(i.path("state/island-ai/cli/.gemini/island/conversations/*.db"))
	for _, path := range found {
		if data, err := os.ReadFile(path); err == nil && string(data) == text {
			return strings.TrimSuffix(filepath.Base(path), ".db")
		}
	}
	t.Fatal("no conversation of", text, found)
	return ""
}

// named counts the names in the CLI's home that hold id.
func (i *island) named(t *testing.T, id string) (n int) {
	t.Helper()
	err := filepath.WalkDir(i.path("state/island-ai/cli"), func(path string, d fs.DirEntry, err error) error {
		if err == nil && strings.Contains(d.Name(), id) {
			n++
		}
		return err
	})
	if err != nil {
		t.Fatal(err)
	}
	return n
}

// cleanCalls are the removals the CLI was asked for, as it noted them.
func (i *island) cleanCalls() (calls []string) {
	noted, _ := os.ReadFile(i.path("state/island-ai/cli/.gemini/island/argv"))
	for _, line := range strings.Split(string(noted), "\n") {
		if strings.Contains(line, "conversations") {
			calls = append(calls, line)
		}
	}
	return calls
}

func (i *island) queued(t *testing.T) string {
	t.Helper()
	data, err := os.ReadFile(i.path("state/island-ai/clean.json"))
	if err != nil && !os.IsNotExist(err) {
		t.Fatal(err)
	}
	return string(data)
}

const cleanCommand = "conversations clean --yes "

// The stand-in keeps a conversation under this many names, its "conversations
// clean" removes four of them.
const keptNames = 7

// Two conversations in the CLI's home, then a helper that is idle.
func twoConversations(t *testing.T, mode string) (i *island, one, two, chat1, chat2 string) {
	t.Helper()
	i = newIsland(t, mode)
	before := i.serve(t)
	i.ask(t, "bí-mật-một")
	chat1 = i.shown(t).Chat
	if _, err := i.call("chat-new"); err != nil {
		t.Fatal(err)
	}
	i.ask(t, "bí-mật-hai")
	chat2 = i.shown(t).Chat
	one, two = i.sessionOf(t, "bí-mật-một"), i.sessionOf(t, "bí-mật-hai")
	before.stop(t)
	return i, one, two, chat1, chat2
}

// Deleting removes the CLI's copy too, and only that one.
func TestDeletedCopyIsRemoved(t *testing.T) {
	i := newIsland(t, "")
	running := i.serve(t)
	i.ask(t, "bí-mật-một")
	chat := i.shown(t).Chat
	if _, err := i.call("chat-new"); err != nil {
		t.Fatal(err)
	}
	i.ask(t, "bí-mật-hai")
	one, two := i.sessionOf(t, "bí-mật-một"), i.sessionOf(t, "bí-mật-hai")
	// The CLI is on, and the home is its own until it is let go.
	i.delete(t, chat)
	time.Sleep(200 * time.Millisecond)
	if i.named(t, one) != keptNames || len(i.cleanCalls()) != 0 || !strings.Contains(i.queued(t), one) {
		t.Fatal("beside a run:", i.cleanCalls(), i.queued(t))
	}
	running.stop(t)
	// The next helper has no CLI running: it removes what waits, and no CLI is
	// started for anything else.
	i.serve(t)
	i.until(t, "still queued", func() bool { return i.queued(t) == "" })
	if i.named(t, one) != 0 || i.named(t, two) != keptNames {
		t.Fatal("left", i.named(t, one), "kept", i.named(t, two))
	}
	if got := i.cleanCalls(); !slices.Equal(got, []string{cleanCommand + one}) {
		t.Fatal(got)
	}
	env, err := os.ReadFile(i.path("state/island-ai/cli/.gemini/island/cleanenv"))
	want := `bus="" proxy="" link=false cards=[lo] home=[.gemini argv] gemini=[antigravity-cli] settings=true` + "\n"
	if err != nil || string(env) != want {
		t.Fatal(err, string(env))
	}
	if i.shown(t).Unclean || len(i.sandboxes()) != 0 {
		t.Fatal(i.view(t).raw, i.sandboxes())
	}
	for _, secret := range []string{one, two, "bí-mật", i.dir} {
		if strings.Contains(i.log.String(), secret) {
			t.Error("the log holds", secret)
		}
	}
}

// With a session ID that is no UUID the CLI is not asked, as it would take it for
// the beginning of one, and nothing is removed by name: what is there is said. A
// CLI that fails for any other reason than not having the conversation has not
// let go of it: nothing is touched.
func TestWhatIsLeftIsSaid(t *testing.T) {
	for mode, calls := range map[string]int{"oddids": 0, "refusesclean": 1} {
		t.Run(mode, func(t *testing.T) {
			i, one, _, chat, _ := twoConversations(t, mode)
			i.serve(t)
			i.delete(t, chat)
			i.until(t, "not said", func() bool { return i.shown(t).Unclean })
			i.until(t, "goes on", func() bool { return !i.shown(t).Cleaning })
			if !strings.Contains(i.queued(t), one) || i.named(t, one) != keptNames || len(i.cleanCalls()) != calls {
				t.Fatal(i.named(t, one), i.queued(t), i.cleanCalls())
			}
			log := i.log.String()
			if !strings.Contains(log, "clean=left names="+strconv.Itoa(keptNames)+"\n") || !strings.Contains(log, "clean=failed n=1\n") || strings.Contains(log, "clean=unseen") {
				t.Fatal(log)
			}
			if strings.Contains(log, one) || strings.Contains(log, i.dir) {
				t.Fatal("the log holds the ID or a path:", log)
			}
		})
	}
}

// A try that was cut short after the CLI had removed the conversation: it says it
// has none, and what still carries the ID is removed all the same.
func TestCopyTheCLINoLongerHas(t *testing.T) {
	i, one, two, chat, _ := twoConversations(t, "")
	own := i.path("state/island-ai/cli/.gemini/island/conversations/" + one + ".db")
	for _, name := range []string{own, own + "-wal", own + "-shm"} {
		if err := os.Remove(name); err != nil {
			t.Fatal(err)
		}
	}
	i.serve(t)
	i.delete(t, chat)
	i.until(t, "still queued", func() bool { return i.queued(t) == "" })
	if i.named(t, one) != 0 || i.named(t, two) != keptNames || i.shown(t).Unclean || len(i.cleanCalls()) != 1 {
		t.Fatal(i.named(t, one), i.shown(t), i.cleanCalls(), i.log.String())
	}
}

// A message goes first: it does not wait for a removal that hangs.
func TestSendDuringCleanIsNotDelayed(t *testing.T) {
	// What the same first message of an idle helper takes with nothing to remove.
	i, _, _, _, _ := twoConversations(t, "hangclean")
	i.serve(t)
	at := time.Now()
	i.ask(t, "thường")
	usual := time.Since(at)
	j, _, _, chat, _ := twoConversations(t, "hangclean")
	j.serve(t)
	j.delete(t, chat)
	j.until(t, "no removal", func() bool {
		_, err := os.Stat(j.path("state/island-ai/cli/.gemini/island/cleanenv"))
		return err == nil
	})
	if !j.shown(t).Cleaning {
		t.Fatal("it does not hang")
	}
	at = time.Now()
	j.ask(t, "thường")
	during := time.Since(at)
	t.Log("answer without a removal", usual, "during one", during)
	if during > usual+time.Second {
		t.Error("the message waited")
	}
	if v := j.shown(t); v.Unclean || v.Cleaning || j.queued(t) == "" {
		t.Error("stopped, and to be done later:", v, j.queued(t))
	}
}

// A CLI that has changed is checked before it is run on the home.
func TestCleanWithACLIThatDoesNotPass(t *testing.T) {
	i, one, _, chat, _ := twoConversations(t, "")
	i.put(t, "noimage")
	i.serve(t)
	i.delete(t, chat)
	i.until(t, "not said", func() bool { return i.shown(t).Unclean })
	if len(i.cleanCalls()) != 0 || i.named(t, one) != keptNames || !strings.Contains(i.log.String(), "check=abilities") {
		t.Fatal(i.cleanCalls(), i.log.String())
	}
}

// What needs no run of the CLI gets none, and what cannot be run is not done.
func TestCleanOfTheHelper(t *testing.T) {
	i := newIsland(t, "")
	h := i.helper(t)
	ctx := context.Background()
	home := i.path("state/island-ai/cli")
	const (
		full  = "0f8b2c1a-5d3e-4f7a-9b10-2c3d4e5f6a7b"
		nine  = "99999999-0000-4000-8000-000000000009"
		other = "11111111-0000-4000-8000-000000000001"
	)
	var said []string
	h.log = func(line string) { said = append(said, line) }
	// unseen is what was said, since it was last asked, of copies the CLI did not
	// know and no name showed.
	unseen := func() (lines []string) {
		for _, line := range said {
			if strings.HasPrefix(line, "clean=unseen") {
				lines = append(lines, line)
			}
		}
		said = nil
		return lines
	}
	keep := func(name string) string {
		path := filepath.Join(home, ".gemini", "island", filepath.FromSlash(name))
		if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, nil, 0600); err != nil {
			t.Fatal(err)
		}
		return path
	}
	clean := func(want bool, c broker.Copy, calls ...string) {
		t.Helper()
		before := len(i.cleanCalls())
		if got := h.clean(ctx, []broker.Copy{c}); !slices.Equal(got, []bool{want}) {
			t.Fatal(c, "gone", got)
		}
		var made []string
		for _, id := range calls {
			made = append(made, cleanCommand+id)
		}
		if got := i.cleanCalls()[before:]; !slices.Equal(got, made) {
			t.Fatal(c, "calls", got)
		}
	}
	// No home, nothing in it.
	clean(true, broker.Copy{ID: "abc-1"})
	if _, err := os.Lstat(home); !os.IsNotExist(err) {
		t.Fatal("a home was made for it", err)
	}
	// Nor in one without the CLI's folder.
	if err := os.MkdirAll(home, 0700); err != nil {
		t.Fatal(err)
	}
	clean(true, broker.Copy{ID: full})
	unseen()
	// Of an earlier home, and nothing here is named after it: the CLI is not
	// asked. It would know nothing of the ID.
	keep("log/other.log")
	clean(true, broker.Copy{ID: "abc-2", Old: true})
	// With something named after it, it is removed like any other.
	keep("conversations/" + nine + ".db")
	clean(true, broker.Copy{ID: nine, Old: true}, nine)
	if got := unseen(); got != nil {
		t.Fatal(got)
	}
	// The CLI has no such conversation and nothing is named after it: gone, and
	// noted, as a CLI that names its files otherwise would look the same.
	clean(true, broker.Copy{ID: full}, full)
	if got := unseen(); !slices.Equal(got, []string{"clean=unseen n=1"}) {
		t.Fatal(got)
	}
	if got := h.clean(ctx, []broker.Copy{{ID: full}, {ID: other}}); !slices.Equal(got, []bool{true, true}) {
		t.Fatal(got)
	}
	if got := unseen(); !slices.Equal(got, []string{"clean=unseen n=2"}) {
		t.Fatal(got)
	}
	// It has none, but its ID is on a name: of a UUID that name goes, of any
	// other ID it stays, and so does the copy.
	left := keep("brain/" + full + "/transcript")
	clean(true, broker.Copy{ID: full}, full)
	if _, err := os.Lstat(filepath.Dir(left)); !os.IsNotExist(err) {
		t.Fatal("left", err)
	}
	keep("brain/abc-9/transcript")
	clean(false, broker.Copy{ID: "abc-9"})
	// What is short of an ID is never handed to the CLI.
	whole := keep("conversations/" + full + ".db")
	clean(false, broker.Copy{ID: full[:8]})
	if err := os.Remove(whole); err != nil {
		t.Fatal("the conversation it begins was taken:", err)
	}

	// Short of memory, without the CLI, or told to end: nothing is run, nothing
	// is removed and nothing is said to be gone.
	left = keep("brain/" + full + "/transcript")
	was := memoryAvailable
	memoryAvailable = func() (uint64, error) { return 1 << 29, nil }
	clean(false, broker.Copy{ID: full})
	// Nor is one gone because no name shows it: the CLI has not had its turn.
	clean(false, broker.Copy{ID: other})
	memoryAvailable = was
	over, cancel := context.WithCancel(ctx)
	cancel()
	if got := h.clean(over, []broker.Copy{{ID: full}}); !slices.Equal(got, []bool{false}) {
		t.Fatal(got)
	}
	if err := os.Remove(i.path("state/island-ai/agy.path")); err != nil {
		t.Fatal(err)
	}
	clean(false, broker.Copy{ID: full})
	if _, err := os.Lstat(left); err != nil {
		t.Fatal("removed with no run of the CLI", err)
	}
	if got := unseen(); got != nil {
		t.Fatal("of what was not tried:", got)
	}
	// Every copy of a batch has its turn within the time of one sandbox, and
	// that within the broker's.
	if broker.CleanBatch*sandbox.CleanEach >= sandbox.CleanLimit || sandbox.CleanLimit >= time.Minute {
		t.Fatal(broker.CleanBatch, sandbox.CleanEach, sandbox.CleanLimit)
	}
}
