package main

import (
	"context"
	"fmt"
	"io"
	"os"
	"os/exec"
	"time"

	"golang.org/x/sys/unix"
)

// The only process connected to the login terminal for input is the
// unmodified CLI. The terminal is separate from the status-only console.
func setupTerminal() bool {
	t, err := unix.IoctlGetTermios(0, unix.TCGETS)
	if err != nil {
		return false
	}
	t.Lflag &^= unix.ECHO | unix.ECHONL
	t.Iflag |= unix.ICRNL
	t.Oflag |= unix.OPOST | unix.ONLCR
	if unix.IoctlSetTermios(0, unix.TCSETS, t) != nil {
		return false
	}
	current, err := unix.IoctlGetTermios(0, unix.TCGETS)
	return err == nil && current.Lflag&(unix.ECHO|unix.ECHONL) == 0
}

func personal(ctx context.Context, addr string, args []string) int {
	if !setupTerminal() {
		return 40
	}
	if os.Chmod(home, 0700) != nil || !locked(ctx, args) || checkProfile(home) != nil {
		return 41
	}
	if os.Setenv("HTTPS_PROXY", "http://"+addr) != nil || os.Setenv("SSL_CERT_FILE", "/ca.pem") != nil {
		return 42
	}
	term := os.Stdin
	io.WriteString(term, "\nIsland AI VM | Google personal test | Enter the authorization code ONLY in the official CLI below.\n")
	fmt.Println("ISLAND_ACP phase=login")
	login := exec.CommandContext(ctx, args[0], append(args[1:], "--login")...)
	login.Stdin, login.Stdout, login.Stderr = term, term, term
	if login.Run() != nil {
		return 43
	}
	if checkProfile(home) != nil {
		return 44
	}
	fmt.Println("ISLAND_ACP phase=login-exited private=verified")
	io.WriteString(term, "\nChecking a new ACP session in the same private profile...\n")
	term.Close()
	turnCtx, stop := context.WithTimeout(ctx, 65*time.Second)
	defer stop()
	cmd := exec.CommandContext(turnCtx, args[0], args[1:]...)
	in, err := cmd.StdoutPipe()
	if err != nil {
		return 45
	}
	out, err := cmd.StdinPipe()
	if err != nil {
		in.Close()
		return 45
	}
	if cmd.Start() != nil {
		in.Close()
		out.Close()
		return 45
	}
	turnErr := oneTurn(turnCtx, in, out)
	out.Close()
	in.Close()
	waitErr := cmd.Wait()
	if turnErr != nil || waitErr != nil || turnCtx.Err() != nil {
		return 46
	}
	if checkProfile(home) != nil {
		return 47
	}
	fmt.Println("ISLAND_ACP model=gemini prompts=1 response=verified")
	return 0
}
