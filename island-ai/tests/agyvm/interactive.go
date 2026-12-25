// P0.5N.2. Guest-only test broker, no host D-Bus, disk or prompt logs.
package main

import (
	"context"
	"encoding/json"
	"fmt"
	"net"
	"os"
	"os/signal"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/godbus/dbus/v5"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/broker"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/tunnel"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/worker"
	"github.com/mthang1801/macos-plasma-suite/island-ai/tests/internal/trialtunnel"
	"golang.org/x/sys/unix"
)

const (
	trialName = broker.Name
	// What the scripted session, which offers no choice, calls its model.
	plainModel = "fixture"
	// The messages one run of the VM may send.
	trialLimit      = 5
	workerLineLimit = 32 << 20
)

// trialConfig is what a broker of the trial has and the desktop's does not.
func trialConfig(c broker.Config) broker.Config {
	c.BusName, c.Limit, c.Log = trialName, trialLimit, trialLog
	c.PlainModel = plainModel
	c.LoginHint = loginHint
	c.Note = func(answer string) string { return "saw=" + sampleMarks(answer) }
	c.Other = smokeRequest
	return c
}

const loginHint = "Xác nhận trong Konsole và đăng nhập Google trong Firefox của máy ảo."

// smokeRequest is the self test of the tab telling that its three turns with the
// scripted session are on the page.
func smokeRequest(request, state, model string, used int) string {
	if request == "verified" && model == plainModel && used == 3 && state == "ready" {
		return "smoke-pass"
	}
	return ""
}

// trialLog and acpLog write the lines that the host reads from the console.
func trialLog(line string) { fmt.Println("ISLAND_TRIAL " + line) }

func acpLog(line string) { fmt.Println("ISLAND_ACP " + line) }

func defaultStateDir() string {
	if dir := os.Getenv("XDG_STATE_HOME"); dir != "" && filepath.IsAbs(dir) {
		return dir
	}
	if home, err := os.UserHomeDir(); err == nil && filepath.IsAbs(home) {
		return filepath.Join(home, ".local", "state")
	}
	return ""
}

// initialUsed is what the host says of the messages sent before this boot.
// Without a word of it, none is left.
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

// initialModelPref is the remembered choice, as the broker hands it over.
func initialModelPref() worker.ModelState {
	return worker.Preferred(os.Getenv("ISLAND_MODEL"), os.Getenv("ISLAND_EFFORT"))
}

func interactive() int {
	args, _ := os.ReadFile("/proc/cmdline")
	if !inGuest() || os.Getuid() != 1000 || !strings.Contains(" "+strings.TrimSpace(string(args))+" ", " island.interactive=1 ") {
		return 70
	}
	_, err := os.Stat("/run/island/smoke")
	mode, ok := trialMode(string(args), err == nil)
	if !ok {
		return 70
	}
	alive, quit := broker.SignalContext()
	defer quit()
	// A terminal that has gone must not kill the broker before it closes the
	// store. Notify, unlike Ignore, is not inherited by the sandbox.
	signal.Notify(make(chan os.Signal, 1), syscall.SIGPIPE)
	// The worker's time. The history stays readable after it.
	ctx, cancel := context.WithTimeout(alive, 40*time.Minute)
	defer cancel()
	if os.Mkdir(bridgeDir, 0700) != nil {
		return 71
	}
	defer os.RemoveAll(bridgeDir)
	// The scripted agent reaches nothing, so it gets no way out either.
	if mode != "demo" {
		l, err := net.Listen("unix", bridgeDir+"/proxy")
		if err != nil {
			return 72
		}
		defer l.Close()
		go tunnel.Serve(ctx, l, 4, func(parent context.Context, c net.Conn) {
			if reason := trialtunnel.Channel(parent, c, "interactive", acpLog); reason != "" {
				trialLog("tunnel=" + reason)
			}
		})
	}
	check, stop := context.WithTimeout(ctx, 35*time.Second)
	defer stop()
	for _, step := range preflight(mode) {
		if err := sandbox(check, false, step).Run(); err != nil {
			trialLog("failed=" + step)
			return 73
		}
		trialLog(step)
	}
	if mode == "media" {
		pair, err := unix.Socketpair(unix.AF_UNIX, unix.SOCK_STREAM|unix.SOCK_CLOEXEC, 0)
		if err != nil {
			return 75
		}
		pipe := os.NewFile(uintptr(pair[0]), "ui")
		defer pipe.Close()
		child := os.NewFile(uintptr(pair[1]), "worker")
		defer child.Close()
		cmd := sandbox(ctx, false, "media")
		cmd.Stdin, cmd.Stdout = os.Stdin, child
		if cmd.Start() != nil {
			return 78
		}
		child.Close()
		forwardMediaLines(pipe, os.Stdout)
		pipe.Close()
		if err := cmd.Wait(); err != nil || ctx.Err() != nil {
			return 79
		}
		return 0
	}
	bus, err := dbus.ConnectSessionBus()
	if err != nil {
		return 74
	}
	defer bus.Close()
	pair, err := unix.Socketpair(unix.AF_UNIX, unix.SOCK_STREAM|unix.SOCK_CLOEXEC, 0)
	if err != nil {
		return 75
	}
	pipe := os.NewFile(uintptr(pair[0]), "ui")
	defer pipe.Close()
	child := os.NewFile(uintptr(pair[1]), "worker")
	defer child.Close()
	used := initialUsed()
	if used >= trialLimit {
		return 80
	}
	trialLog("used=" + strconv.Itoa(used))
	until, _ := ctx.Deadline()
	var b *broker.Broker
	b = broker.New(bus, trialConfig(broker.Config{
		StateDir:   defaultStateDir(),
		RuntimeDir: os.Getenv("XDG_RUNTIME_DIR"),
		Used:       used,
		Until:      until,
		Start: func(work context.Context, model, effort string) (*broker.Run, error) {
			// The way out ends with the worker.
			context.AfterFunc(work, cancel)
			// A locked screen ends recording and playback.
			if mode == "manual" {
				b.WatchScreenLock()
			}
			cmd := sandbox(work, false, mode)
			if mode == "manual" && model != "" {
				cmd.Env = append(cmd.Env, "ISLAND_MODEL="+model)
				if effort != "" {
					cmd.Env = append(cmd.Env, "ISLAND_EFFORT="+effort)
				}
			}
			cmd.Stdin, cmd.Stdout = os.Stdin, child
			if err := cmd.Start(); err != nil {
				return nil, err
			}
			child.Close()
			return &broker.Run{Pipe: pipe, Wait: cmd.Wait}, nil
		},
	}))
	return b.Serve(alive)
}

// Only the headless fixture can start this action. No CLI or link mounted.
type smokeEcho struct{ interrupted bool }

// The smoke run has one fixed session, whatever is asked for.
func (smokeEcho) NewSession(context.Context) error     { return nil }
func (smokeEcho) Resume(context.Context, string) error { return nil }
func (smokeEcho) SessionID() string                    { return plainModel }

func (s smokeEcho) Prompt(_ context.Context, t acp.Turn) error {
	if t.Text != "Kiểm tra 43" {
		return acp.ErrDenied
	}
	if s.interrupted {
		if err := t.Delta("Một phần"); err != nil {
			return err
		}
		return acp.ErrProtocol
	}
	return t.Delta("Đã nhận 43")
}

func echoSession() int {
	first := true
	budget := worker.Budget{Used: initialUsed(), Limit: trialLimit}
	err := worker.Dialog(context.Background(), os.Stdout, os.Stdout, budget, &worker.ModelState{}, func(ctx context.Context, send func(worker.Prompter) error) error {
		if err := json.NewEncoder(os.Stdout).Encode(worker.Event{Kind: "ready", Value: plainModel}); err != nil {
			return err
		}
		fake := smokeEcho{first}
		first = false
		return send(fake)
	})
	if err != nil {
		return 81
	}
	return 0
}
