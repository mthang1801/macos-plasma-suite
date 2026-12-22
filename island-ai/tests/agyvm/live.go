package main

import (
	"context"
	"fmt"
	"io"
	"os"
	"os/exec"
	"time"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
	"golang.org/x/sys/unix"
)

// Keep the private serial terminal separate from the status-only console.
func setupTerminal() bool {
	t, err := unix.IoctlGetTermios(0, unix.TCGETS)
	if err != nil {
		return false
	}
	t.Lflag |= unix.ICANON
	t.Lflag &^= unix.ECHO | unix.ECHONL
	t.Iflag |= unix.ICRNL
	t.Oflag |= unix.OPOST | unix.ONLCR
	if unix.IoctlSetTermios(0, unix.TCSETS, t) != nil {
		return false
	}
	current, err := unix.IoctlGetTermios(0, unix.TCGETS)
	return err == nil && current.Lflag&(unix.ECHO|unix.ECHONL) == 0
}

// The CLI has exited. Discard any pending input before offering a separate
// one-turn choice. No reply, invalid input or a timeout means zero prompts.
func confirmTurn(term *os.File) bool {
	if !setupTerminal() || unix.IoctlSetInt(0, unix.TCFLSH, unix.TCIFLUSH) != nil {
		return false
	}
	if _, err := io.WriteString(term, "\nACP session opened. Input is hidden. Within 60 seconds:\n1 + Enter = send ONE Gemini test: "+testPrompt+"\n0 + Enter = finish without a prompt.\n"); err != nil {
		return false
	}
	return readConsent(term, time.Now().Add(time.Minute))
}

func readConsent(term *os.File, deadline time.Time) bool {
	fds := []unix.PollFd{{Fd: int32(term.Fd()), Events: unix.POLLIN}}
	for time.Now().Before(deadline) {
		n, err := unix.Poll(fds, max(0, int(time.Until(deadline).Milliseconds())))
		if err == unix.EINTR {
			continue
		}
		if err != nil || n != 1 || fds[0].Revents&unix.POLLIN == 0 {
			return false
		}
		var choice [3]byte
		n, err = term.Read(choice[:])
		return err == nil && n == 2 && choice[0] == '1' && choice[1] == '\n'
	}
	return false
}

func personal(ctx context.Context, addr string, args []string, mode string) int {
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
	// Keep credentials on the CLI terminal. Only an explicit choice after
	// a failed interactive login may start one new authorization flow.
	for attempt := 0; ; attempt++ {
		if mode != "media" {
			fmt.Println("ISLAND_ACP phase=login")
		}
		login := exec.CommandContext(ctx, args[0], append(args[1:], "--login")...)
		login.Stdin, login.Stdout, login.Stderr = term, term, term
		if login.Run() == nil {
			break
		}
		if (mode != "manual" && mode != "media") || attempt != 0 || ctx.Err() != nil || !setupTerminal() ||
			unix.IoctlSetInt(0, unix.TCFLSH, unix.TCIFLUSH) != nil {
			return 43
		}
		io.WriteString(term, "\nIf the CLI reported invalid_grant, type 1 + Enter within 2 minutes for a NEW link. Input is hidden. For access or quota errors type 0 to stop.\n")
		if !readConsent(term, time.Now().Add(2*time.Minute)) || ctx.Err() != nil ||
			checkProfile(home) != nil || !locked(ctx, args) {
			return 43
		}
		io.WriteString(term, "\nUse only the NEW link below. Paste its new code once with Ctrl+Shift+V, then Enter.\n")
	}
	if checkProfile(home) != nil {
		return 44
	}
	if mode != "media" {
		fmt.Println("ISLAND_ACP phase=login-exited private=verified")
	}
	io.WriteString(term, "\nChecking a new ACP session in the same private profile...\n")
	var ask func() bool
	if mode == "prompt" {
		ask = func() bool { return confirmTurn(term) }
	}
	limit := 130 * time.Second
	if mode == "manual" || mode == "media" {
		limit = 40 * time.Minute
	}
	turnCtx, stop := context.WithTimeout(ctx, limit)
	defer stop()
	state := initialModelPref()
	run := func(ctx context.Context, send func(prompter) error) error {
		return liveExchange(ctx, args, func(in io.ReadCloser, out io.WriteCloser) error {
			if mode == "manual" {
				return manualSessionWithState(ctx, acp.New(in, out), term, &state, send)
			}
			return verifySession(ctx, in, out, ask)
		})
	}
	var turnErr error
	if mode == "manual" {
		turnErr = dialogWithState(turnCtx, os.Stdout, os.Stdout, initialUsed(), &state, run)
	} else if mode == "media" {
		checked := false
		turnErr = retryMediaSetup(turnCtx, mediaSetupWait, func(sent *bool) error {
			return liveExchange(turnCtx, args, func(in io.ReadCloser, out io.WriteCloser) error {
				return mediaProbe(turnCtx, acp.New(in, out), term, sent, &checked)
			})
		})
	} else {
		turnErr = run(turnCtx, nil)
	}
	if turnErr != nil || turnCtx.Err() != nil {
		reason := "transport"
		switch turnErr {
		case acp.ErrSignIn:
			reason = "sign-in"
		case acp.ErrDenied, acp.ErrEntitlement, acp.ErrSuspended:
			reason = "access"
		case acp.ErrQuota:
			reason = "quota"
		case acp.ErrChooseModel:
			reason = "model"
		case acp.ErrProtocol:
			reason = "protocol"
		}
		if turnCtx.Err() != nil {
			reason = "timeout"
		}
		if mode == "media" {
			writeMediaLine(os.Stdout, "ISLAND_MEDIA session="+reason)
		} else {
			fmt.Println("ISLAND_ACP session_failure=" + reason)
		}
		return 46
	}
	if checkProfile(home) != nil {
		return 47
	}
	io.WriteString(term, "\nSession check complete. Discarding the VM profile...\n")
	return 0
}

func liveExchange(ctx context.Context, args []string, exchange func(io.ReadCloser, io.WriteCloser) error) error {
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
