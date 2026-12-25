package sandbox

// The removal of the CLI's copy of a deleted conversation. The CLI does it, in a
// sandbox of its own with no way out and the door to the password store closed.
// "conversations" takes no flags that name a home: it looks in
// .gemini/antigravity-cli, so Island's folder is bound there, over an empty home
// that is thrown away. What the CLI leaves is Island's to remove.

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"os/exec"
	"path"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"syscall"
	"time"
)

var (
	// CleanLimit bounds one call of Clean, CleanEach each conversation in it, so
	// that one which hangs does not keep the others.
	CleanLimit = 40 * time.Second
	CleanEach  = 4 * time.Second // agy takes well under a second
)

// The CLI's own folder below its home, as CLIArgs names it.
const store = ".gemini/island"

// Clean runs "conversations clean" of the CLI for each of ids on the folder it
// keeps in p.Home. tried reports for which the CLI had its turn, or had nothing
// to take one at; done for which it said it removed it. It returns soon after
// ctx ends. The CLI takes an ID for the beginning of one, so only a UUID in full
// reaches a command line: any other has no turn.
func Clean(ctx context.Context, p Paths, ids []string) (tried, done []bool) {
	tried, done = make([]bool, len(ids)), make([]bool, len(ids))
	args := []string{"worker", "clean", strconv.FormatInt(CleanEach.Milliseconds(), 10)}
	var at []int // of the ids that are handed on
	for i, id := range ids {
		if fullID(id) {
			args, at = append(args, id), append(at, i)
		}
	}
	if len(at) == 0 || p.Home == "" {
		return tried, done
	}
	// What is bound has to be folders of the home itself: a link would bind
	// what it names.
	for _, name := range []string{".gemini", store} {
		info, err := os.Lstat(filepath.Join(p.Home, name))
		if errors.Is(err, fs.ErrNotExist) {
			for _, i := range at {
				tried[i] = true
			}
			return tried, done
		}
		if err != nil || !info.IsDir() {
			return tried, done
		}
	}
	bounded, cancel := context.WithTimeout(ctx, CleanLimit)
	defer cancel()
	p.Store, p.Home, p.Egress = filepath.Join(p.Home, store), "", ""
	cmd := Command(bounded, p, false, args...)
	out, err := cmd.StdoutPipe()
	if err != nil || cmd.Start() != nil {
		return tried, done
	}
	// A line for each as it is over: those count even if a later one hangs. None
	// does once the call has ended: as all is killed the CLI may die first, and
	// the turn that was cut off still be written.
	for lines := bufio.NewScanner(io.LimitReader(out, 64<<10)); lines.Scan(); {
		var n int
		var word string
		if _, err := fmt.Sscan(lines.Text(), &n, &word); err == nil && bounded.Err() == nil && n >= 0 && n < len(at) {
			tried[at[n]], done[at[n]] = true, word == "ok"
		}
	}
	_, _ = io.Copy(io.Discard, out)
	_ = cmd.Wait()
	return tried, done
}

// CleanInside is Clean's program inside the sandbox: args are the time for one
// conversation in milliseconds and the IDs, and it writes "N ok" or "N no" for
// the Nth ID once the CLI is over with it, and nothing for one that is no UUID.
// Nothing the CLI prints is read.
func CleanInside(args []string, out io.Writer) int {
	// Elsewhere this would run the CLI on the owner's desktop.
	if os.Getenv("HOME") != InnerHome || !Offline() || len(args) < 1 {
		return 1
	}
	each, err := strconv.Atoi(args[0])
	if err != nil {
		return 1
	}
	syscall.Umask(0077)
	for n, id := range args[1:] {
		if !fullID(id) {
			continue
		}
		word := "no"
		ctx, cancel := context.WithTimeout(context.Background(), time.Duration(each)*time.Millisecond)
		cli := exec.CommandContext(ctx, Agy, "conversations", "clean", "--yes", id)
		cli.WaitDelay = time.Second
		if cli.Run() == nil {
			word = "ok"
		}
		cancel()
		fmt.Fprintln(out, n, word)
	}
	return 0
}

// Holds reports that the CLI's folder in home still has the conversation id
// itself, or that this cannot be told.
func Holds(home, id string) bool {
	root, err := os.OpenRoot(home)
	if err != nil {
		return !errors.Is(err, fs.ErrNotExist)
	}
	defer root.Close()
	for _, kind := range []string{".db", ".pb"} {
		if _, err := root.Lstat(path.Join(store, "conversations", id+kind)); !errors.Is(err, fs.ErrNotExist) {
			return true
		}
	}
	return false
}

// fullID reports that id is a UUID in full: a name that holds it is of that
// session, not of another by chance.
func fullID(id string) bool {
	if len(id) != 36 {
		return false
	}
	for i := range len(id) {
		switch c := id[i]; {
		case i == 8 || i == 13 || i == 18 || i == 23:
			if c != '-' {
				return false
			}
		case c < '0' || c > '9' && c < 'A' || c > 'F' && c < 'a' || c > 'f':
			return false
		}
	}
	return true
}

// Far past what a home holds.
const maxNames, maxDeep = 200_000, 64

// Left counts, for each of ids, the names below home that hold it. Only folders
// are opened, no link is followed and nothing is read. all is false if not every
// name was looked at.
func Left(ctx context.Context, home string, ids []string) (left []int, all bool) {
	left = make([]int, len(ids))
	root, err := openHome(home)
	if errors.Is(err, fs.ErrNotExist) {
		return left, true
	}
	if err != nil {
		return left, false
	}
	defer root.Close()
	all = walk(ctx, root, func(_, name string) {
		for i, id := range ids {
			if strings.Contains(name, id) {
				left[i]++
			}
		}
	})
	return left, all
}

// Sweep removes every name below home that carries one of ids, with what is in
// it. Only UUIDs count: for any other the names are left alone. Nothing is read
// and no link is followed. It reports that every name was looked at.
func Sweep(ctx context.Context, home string, ids []string) (all bool) {
	var full []string
	for _, id := range ids {
		if fullID(id) {
			full = append(full, id)
		}
	}
	if len(full) == 0 {
		return true
	}
	root, err := openHome(home)
	if err != nil {
		return errors.Is(err, fs.ErrNotExist)
	}
	defer root.Close()
	var found []string
	all = walk(ctx, root, func(at, _ string) {
		if slices.ContainsFunc(full, func(id string) bool { return strings.Contains(at, id) }) {
			found = append(found, at)
		}
	})
	// A folder is seen before what is in it, so backwards it is empty in time.
	for _, at := range slices.Backward(found) {
		if ctx.Err() != nil {
			return false
		}
		_ = root.Remove(at)
	}
	return all
}

func openHome(home string) (*os.Root, error) {
	info, err := os.Lstat(home)
	if err != nil {
		return nil, err
	}
	if !info.IsDir() {
		return nil, errors.New("not a folder")
	}
	return os.OpenRoot(home)
}

// walk calls see with the path and the name of everything below root, a folder
// before what is in it. It reports that it came to all of it.
func walk(ctx context.Context, root *os.Root, see func(at, name string)) bool {
	type folder struct {
		path string
		deep int
	}
	seen := 0
	for todo := []folder{{".", 0}}; len(todo) > 0; {
		d := todo[len(todo)-1]
		todo = todo[:len(todo)-1]
		f, err := root.OpenFile(d.path, os.O_RDONLY|syscall.O_DIRECTORY|syscall.O_NOFOLLOW, 0)
		if err != nil {
			return false
		}
		for more := true; more; {
			entries, err := f.ReadDir(256)
			seen += len(entries)
			switch {
			case ctx.Err() != nil || seen > maxNames || err != nil && err != io.EOF:
				f.Close()
				return false
			case err == io.EOF:
				more = false
			}
			for _, e := range entries {
				at := path.Join(d.path, e.Name())
				see(at, e.Name())
				if !e.IsDir() {
					continue
				}
				if d.deep == maxDeep {
					f.Close()
					return false
				}
				todo = append(todo, folder{at, d.deep + 1})
			}
		}
		f.Close()
	}
	return true
}
