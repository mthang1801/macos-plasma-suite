package main

import (
	"bufio"
	"context"
	"encoding/json"
	"io"
	"os"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
)

const (
	trialLimit  = 5
	trialInput  = 4096
	trialOutput = 32 << 10
)

type trialEvent struct{ Kind, Value string }
type prompter interface {
	Prompt(context.Context, acp.Turn) error
}

func validText(s string) bool {
	return len(s) <= trialInput && utf8.ValidString(s) && strings.TrimSpace(s) != "" && !strings.ContainsRune(s, 0)
}

// The host sets the previous reservation count in the guest kernel command
// line. Both sides of the sandbox read it independently and fail closed.
func initialUsed() int {
	args, _ := os.ReadFile("/proc/cmdline")
	for _, arg := range strings.Fields(string(args)) {
		if raw, ok := strings.CutPrefix(arg, "island.used="); ok {
			if n, err := strconv.Atoi(raw); err == nil && n >= 0 && n < trialLimit {
				return n
			}
		}
	}
	return trialLimit
}

// Keep the budget and the private input reader outside disposable ACP
// processes. Only the explicit reset control (JSON null) can replace one.
func dialog(ctx context.Context, r io.Reader, w io.Writer, used int, run func(context.Context, func(prompter) error) error) error {
	lines := bufio.NewScanner(r)
	out := json.NewEncoder(w)
	for used < trialLimit {
		start := used
		reason := "protocol"
		err := run(ctx, func(client prompter) error {
			err := readTurns(ctx, lines, out, client, &used)
			if c, ok := client.(*acp.Client); ok && c.FailureStage() != "" {
				reason = c.FailureStage()
			}
			return err
		})
		if err == nil || ctx.Err() != nil || start == used {
			return err
		}
		switch err {
		case context.DeadlineExceeded:
			reason = "timeout"
		case acp.ErrSessionGone:
			reason = "session"
		case acp.ErrProtocol:
		default:
			return err // Includes quota, permissions, authentication and access.
		}
		if err := out.Encode(trialEvent{"interrupted", reason}); err != nil {
			return err
		}
		if used == trialLimit {
			return nil
		}
		if !lines.Scan() || lines.Text() != "null" {
			return acp.ErrDenied
		}
	}
	return nil
}

func readTurns(ctx context.Context, lines *bufio.Scanner, out *json.Encoder, client prompter, used *int) error {
	for *used < trialLimit {
		if !lines.Scan() {
			return lines.Err()
		}
		var text string
		if ctx.Err() != nil || json.Unmarshal(lines.Bytes(), &text) != nil || !validText(text) {
			return acp.ErrDenied
		}
		*used++
		remaining := trialOutput
		turnCtx, stop := context.WithTimeout(ctx, 65*time.Second)
		err := client.Prompt(turnCtx, acp.Turn{Text: text, Delta: func(delta string) error {
			if len(delta) > remaining {
				return acp.ErrProtocol
			}
			remaining -= len(delta)
			for len(delta) > 0 {
				n := min(len(delta), 4096)
				for n < len(delta) && n > 0 && !utf8.RuneStart(delta[n]) {
					n--
				}
				if n == 0 {
					return acp.ErrProtocol
				}
				if err := out.Encode(trialEvent{"delta", delta[:n]}); err != nil {
					return err
				}
				delta = delta[n:]
			}
			return nil
		}})
		stop()
		if err != nil {
			return err
		}
		kind := "done"
		if remaining == trialOutput {
			kind = "empty"
		}
		if err := out.Encode(trialEvent{kind, ""}); err != nil {
			return err
		}
	}
	return nil
}

// FD 0 belongs to the CLI login terminal. FD 1 is a duplex socketpair
// reserved for the guest UI. Neither descriptor is passed to ACP.
func manualSession(ctx context.Context, c *acp.Client, term io.Writer, send func(prompter) error) error {
	setup, stop := context.WithTimeout(ctx, 35*time.Second)
	defer stop()
	if err := c.Open(setup, ""); err != nil {
		return err
	}
	model, err := c.Select(setup, "")
	if err != nil {
		return err
	}
	if !strings.HasPrefix(model, "gemini-") {
		return acp.ErrChooseModel
	}
	if err := json.NewEncoder(os.Stdout).Encode(trialEvent{"ready", model}); err != nil {
		return err
	}
	io.WriteString(term, "\nReady. Minimize Konsole, click Dynamic Island at the top, then AI. Leave this terminal open.\n")
	return send(c)
}
