package main

import (
	"bufio"
	"context"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/godbus/dbus/v5"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/broker"
	"golang.org/x/sys/unix"
)

// TestHistoryRehearsal is the history run with no VM, started by
// kde/history-check/rehearse.sh: this broker on a private session bus, the real
// tab in qmltestrunner where plasmashell would be, and a new qmltestrunner for
// the restart of plasmashell.
func TestHistoryRehearsal(t *testing.T) {
	tab, runner := os.Getenv("ISLAND_REHEARSE_TAB"), os.Getenv("ISLAND_QMLTESTRUNNER")
	if tab == "" || runner == "" {
		t.Skip("for rehearse.sh")
	}
	bus, err := dbus.ConnectSessionBus()
	if err != nil {
		t.Fatal(err)
	}
	defer bus.Close()
	pair, err := unix.Socketpair(unix.AF_UNIX, unix.SOCK_STREAM|unix.SOCK_CLOEXEC|unix.SOCK_NONBLOCK, 0)
	if err != nil {
		t.Fatal(err)
	}
	pipe, child := os.NewFile(uintptr(pair[0]), "ui"), os.NewFile(uintptr(pair[1]), "worker")
	b := broker.New(bus, broker.Config{
		BusName:    trialName,
		StateDir:   t.TempDir(),
		RuntimeDir: t.TempDir(),
		Limit:      trialLimit,
		Log:        trialLog,
		Owner:      func(dbus.Sender) bool { return true },
		Start: func(work context.Context, _, _ string) (*broker.Run, error) {
			done := make(chan error, 1)
			go func() {
				agent := newDemoAgent(20*time.Millisecond, os.Getenv("ISLAND_DEMO_FORGET") == "1")
				done <- demoWorker(work, child, child, 0, agent)
				_ = unix.Shutdown(pair[1], unix.SHUT_RDWR)
			}()
			context.AfterFunc(work, func() { _ = unix.Shutdown(pair[0], unix.SHUT_RDWR) })
			return &broker.Run{Pipe: pipe, Wait: func() error { return <-done }}, nil
		},
	})
	ctx, quit := context.WithCancel(context.Background())
	held := make(chan struct{})
	go func() {
		defer close(held)
		b.Serve(ctx)
	}()
	defer func() {
		quit()
		<-held
		_ = child.Close()
	}()

	lines := make(chan string, 256)
	var shell *exec.Cmd
	stop := func() {
		if shell != nil {
			_ = shell.Process.Kill()
			_ = shell.Wait()
			shell = nil
		}
	}
	start := func() error {
		journal, out := io.Pipe()
		shell = exec.Command(runner, "-input", tab)
		shell.Stdout, shell.Stderr = out, out
		shell.WaitDelay = time.Second
		if err := shell.Start(); err != nil {
			return err
		}
		go func() {
			scanner := bufio.NewScanner(journal)
			scanner.Buffer(make([]byte, 4096), 1<<20)
			for scanner.Scan() {
				line := scanner.Text()
				if !strings.Contains(line, "ISLAND_HISTORY wait") {
					os.Stderr.WriteString("tab: " + line + "\n")
				}
				lines <- line
			}
		}()
		return nil
	}
	defer stop()
	if err := start(); err != nil {
		t.Fatal(err)
	}
	restart := func(context.Context) error {
		stop()
		return start()
	}
	checkZip := func() error { return checkHistoryZip(filepath.Join(os.Getenv("HOME"), demoZip)) }
	began := time.Now()
	if !followHistory(lines, os.Stdout, historyPlan(restart, checkZip), historyTotal) {
		t.Fatalf("failed after %v", time.Since(began))
	}
	t.Logf("passed in %v", time.Since(began))
}
