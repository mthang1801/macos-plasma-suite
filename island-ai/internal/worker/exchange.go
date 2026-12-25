package worker

import (
	"context"
	"io"
	"os/exec"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
)

// Session is the worker of a real CLI. It reads the broker's messages from in,
// writes events to out and starts args, which speaks ACP, whenever the session
// has to be made anew. ready, if not nil, is called once a session is open.
func Session(ctx context.Context, in io.Reader, out io.Writer, args []string, state ModelState, budget Budget, ready func()) error {
	return session(ctx, in, out, args, state, budget, func(c *acp.Client) Prompter {
		if ready != nil {
			ready()
		}
		return c
	})
}

// session is Session with what takes the messages, given each open client.
func session(ctx context.Context, in io.Reader, out io.Writer, args []string, state ModelState, budget Budget, prompter func(*acp.Client) Prompter) error {
	return Dialog(ctx, in, out, budget, &state, func(ctx context.Context, send func(Prompter) error) error {
		return Exchange(ctx, args, func(fromCLI io.ReadCloser, toCLI io.WriteCloser) error {
			c := acp.New(fromCLI, toCLI)
			defer c.Close()
			return Connect(ctx, c, out, &state, func(Prompter) error { return send(prompter(c)) })
		})
	})
}

// Exchange runs args for as long as exchange talks to it over its pipes.
func Exchange(ctx context.Context, args []string, exchange func(io.ReadCloser, io.WriteCloser) error) error {
	turnCtx, cancel := context.WithCancel(ctx)
	defer cancel()
	cmd := exec.CommandContext(turnCtx, args[0], args[1:]...)
	in, err := cmd.StdoutPipe()
	if err != nil {
		return err
	}
	out, err := cmd.StdinPipe()
	if err != nil {
		in.Close()
		return err
	}
	if err := cmd.Start(); err != nil {
		in.Close()
		out.Close()
		return err
	}

	err = exchange(in, out)
	out.Close()
	in.Close()
	if err != nil {
		cancel()
	}
	waitErr := cmd.Wait()
	if err != nil {
		return err
	}
	return waitErr
}
