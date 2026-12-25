package main

import (
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"syscall"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/sandbox"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/worker"
)

// inside is the program in the sandbox: "run MODEL EFFORT" drives the CLI for
// the helper over stdin and stdout, "probe" is the check of a new CLI and
// "clean" removes its copies of deleted conversations.
func inside(args []string, out io.Writer) int {
	switch {
	case len(args) == 2 && args[0] == "probe":
		sandbox.EndWithMaker()
		return sandbox.Probe(args[1], out)
	case len(args) > 2 && args[0] == "clean":
		sandbox.EndWithMaker()
		return sandbox.CleanInside(args[1:], out)
	case len(args) == 3 && args[0] == "run":
		sandbox.EndWithMaker()
		if err := work(args[1], args[2], out); err != nil {
			fmt.Fprintln(out, "ISLAND_ACP session_failure="+worker.Failure(err))
			return 1
		}
		return 0
	}
	return usage
}

var errOutside = errors.New("not in the sandbox")

func work(model, effort string, out io.Writer) error {
	// Elsewhere this would write settings and run the CLI with the network open.
	if os.Getenv("HOME") != sandbox.InnerHome || !sandbox.Offline() {
		return errOutside
	}
	syscall.Umask(0077)
	ctx := context.Background()
	proxy, _, err := worker.Relay(ctx, "/link/proxy", 0)
	if err != nil {
		return err
	}
	if err := os.Setenv("HTTPS_PROXY", "http://"+proxy); err != nil {
		return err
	}
	if err := worker.WriteSettings(sandbox.InnerHome); err != nil {
		return err
	}
	return worker.CountedSession(ctx, os.Stdin, out, sandbox.CLIArgs, worker.Preferred(model, effort), worker.Budget{})
}
