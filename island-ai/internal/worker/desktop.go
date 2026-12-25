package worker

// What the worker on the desktop does beyond what the trials' workers do.

import (
	"context"
	"fmt"
	"io"
	"os"
	"path/filepath"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
)

// counted follows each turn with a line of numbers: the tools it asked for.
type counted struct {
	*acp.Client
	out io.Writer
}

func (c counted) Prompt(ctx context.Context, t acp.Turn) error {
	err := c.Client.Prompt(ctx, t)
	r := c.TurnReport()
	if _, werr := fmt.Fprintf(c.out, "ISLAND_ACP turn tools=%d kind=%s asked=%d\n", r.Tools, r.Tool, r.Asked); err == nil {
		err = werr
	}
	return err
}

// CountedSession is Session with the count of tools after every turn.
func CountedSession(ctx context.Context, in io.Reader, out io.Writer, args []string, state ModelState, budget Budget) error {
	return session(ctx, in, out, args, state, budget, func(c *acp.Client) Prompter { return counted{c, out} })
}

// WriteSettings puts Island's settings into the CLI's home, in place of
// whatever is there. No link is followed to write them.
func WriteSettings(home string) error {
	dir := home
	for _, name := range []string{".gemini", "island"} {
		dir = filepath.Join(dir, name)
		if info, err := os.Lstat(dir); err == nil && !info.IsDir() {
			if err := os.Remove(dir); err != nil {
				return err
			}
		}
		if err := os.MkdirAll(dir, 0700); err != nil {
			return err
		}
		if err := os.Chmod(dir, 0700); err != nil {
			return err
		}
	}
	file := filepath.Join(dir, "settings.json")
	if info, err := os.Lstat(file); err == nil && info.IsDir() {
		if err := os.RemoveAll(file); err != nil {
			return err
		}
	}
	f, err := os.CreateTemp(dir, ".settings-*") // mode 0600
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	defer f.Close()
	if _, err := f.WriteString(Settings); err != nil {
		return err
	}
	if err := f.Close(); err != nil {
		return err
	}
	return os.Rename(f.Name(), file)
}
