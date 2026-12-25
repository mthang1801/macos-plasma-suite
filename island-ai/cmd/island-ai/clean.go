package main

import (
	"context"
	"errors"
	"fmt"
	"io/fs"
	"os"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/broker"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/sandbox"
)

// clean is the broker's Clean. The CLI removes the conversation; what else in
// its home carries the ID of it is Island's to remove, the home being its own.
// A copy is gone if the CLI had its turn and no name holds the ID any more, or,
// for one of an earlier home, if no name held it to begin with. No file is read.
func (h *helper) clean(ctx context.Context, copies []broker.Copy) []bool {
	gone := make([]bool, len(copies))
	home := h.file("cli")
	if _, err := os.Lstat(home); errors.Is(err, fs.ErrNotExist) {
		for i := range gone {
			gone[i] = true
		}
		return gone
	}
	// As before a start: what the CLI left closed is opened again, and a link
	// that leads out is removed.
	if ctx.Err() != nil || sandbox.CheckHome(home) != nil {
		return gone
	}
	ids := make([]string, len(copies))
	for i, c := range copies {
		ids[i] = c.ID
	}
	before, all := sandbox.Left(ctx, home, ids)
	var run []string
	var at []int // of the copies in run
	for i, c := range copies {
		if c.Old && all && before[i] == 0 {
			gone[i] = true
			continue
		}
		run, at = append(run, c.ID), append(at, i)
	}
	if len(run) == 0 {
		return gone
	}
	tried, done := h.runClean(ctx, run)
	// One of this home that the CLI did not remove, though no name showed it (an
	// Old one like that had no turn): a CLI that names its files by something
	// else would look like this.
	unseen := 0
	for k, i := range at {
		if all && before[i] == 0 && tried[k] && !done[k] {
			unseen++
		}
	}
	if unseen > 0 {
		h.log(fmt.Sprintf("clean=unseen n=%d", unseen))
	}
	if sandbox.CheckHome(home) != nil {
		return gone
	}
	// What the CLI left goes where it removed the conversation, or no longer has
	// it. Where it failed and still has it, nothing is touched. A start that
	// cuts this short loses nothing: the next try finds the CLI without it.
	var sweep []string
	for k, id := range run {
		if tried[k] && (done[k] || !sandbox.Holds(home, id)) {
			sweep = append(sweep, id)
		}
	}
	sandbox.Sweep(ctx, home, sweep)
	left, all := sandbox.Left(ctx, home, run)
	names := 0
	for k, i := range at {
		names += left[k]
		gone[i] = tried[k] && all && left[k] == 0
	}
	if names > 0 && ctx.Err() == nil {
		h.log(fmt.Sprintf("clean=left names=%d", names))
	}
	return gone
}

// runClean has the CLI that setup named remove ids, in a sandbox without a way
// out or the door.
func (h *helper) runClean(ctx context.Context, ids []string) (tried, done []bool) {
	none := make([]bool, len(ids))
	if free, err := memoryAvailable(); err == nil && free < minMemory {
		h.log("clean=memory")
		return none, none
	}
	p, agy, word := h.program()
	if word != "" {
		h.log("clean=" + word)
		return none, none
	}
	defer agy.Close()
	// One that has changed is checked first, as before a start.
	checking.Lock()
	_, err := h.verify(ctx, p, h.passed())
	checking.Unlock()
	if err != nil || ctx.Err() != nil {
		return none, none
	}
	p.Home = h.file("cli")
	return sandbox.Clean(ctx, p, ids)
}
