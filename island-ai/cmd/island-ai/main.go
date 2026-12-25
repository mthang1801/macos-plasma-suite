// Command island-ai is the helper of the AI tab on the desktop.
//
//	island-ai serve     the service, started over D-Bus
//	island-ai check     checks the agy that setup named
//	island-ai version
//
// "worker" is the same program as it runs inside the sandbox.
package main

import (
	"fmt"
	"io"
	"os"
)

// version is set when the program is built.
var version = "dev"

const usage = 64 // a wrong command line

func run(args []string, out, errs io.Writer) int {
	switch {
	case len(args) == 1 && args[0] == "serve":
		return serve(errs)
	case len(args) == 1 && args[0] == "check":
		return check(out)
	case len(args) == 1 && args[0] == "version":
		fmt.Fprintln(out, "island-ai "+version)
		return 0
	case len(args) > 1 && args[0] == "worker":
		return inside(args[1:], out)
	}
	fmt.Fprintln(errs, "usage: island-ai serve|check|version")
	return usage
}

func main() { os.Exit(run(os.Args[1:], os.Stdout, os.Stderr)) }
