package worker

import (
	"context"
	"io"
	"os"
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
		return watched(ctx, args, func(fromCLI io.ReadCloser, toCLI io.WriteCloser, ended <-chan struct{}) error {
			state.ended = ended
			c := acp.New(fromCLI, toCLI)
			defer c.Close()
			return Connect(ctx, c, out, &state, func(Prompter) error { return send(prompter(c)) })
		})
	})
}

// Exchange runs args for as long as exchange talks to it over its pipes.
func Exchange(ctx context.Context, args []string, exchange func(io.ReadCloser, io.WriteCloser) error) error {
	return watched(ctx, args, func(in io.ReadCloser, out io.WriteCloser, _ <-chan struct{}) error {
		return exchange(in, out)
	})
}

// watched is Exchange that also says when the process has ended.
func watched(ctx context.Context, args []string, exchange func(io.ReadCloser, io.WriteCloser, <-chan struct{}) error) error {
	turnCtx, cancel := context.WithCancel(ctx)
	defer cancel()
	cmd := exec.CommandContext(turnCtx, args[0], args[1:]...)
	// The pipes are not cmd's, whose Wait would close them: it runs beside the
	// exchange.
	in, childOut, err := os.Pipe()
	if err != nil {
		return err
	}
	childIn, out, err := os.Pipe()
	if err != nil {
		in.Close()
		childOut.Close()
		return err
	}
	cmd.Stdin, cmd.Stdout = childIn, childOut
	err = cmd.Start()
	childIn.Close()
	childOut.Close()
	if err != nil {
		in.Close()
		out.Close()
		return err
	}
	ended := make(chan struct{})
	var waitErr error
	go func() {
		defer close(ended)
		waitErr = cmd.Wait()
	}()

	err = exchange(in, out, ended)
	out.Close()
	in.Close()
	if err != nil {
		cancel()
	}
	<-ended
	if err != nil {
		return err
	}
	return waitErr
}
