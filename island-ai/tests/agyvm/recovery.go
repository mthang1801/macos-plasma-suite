package main

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"syscall"
	"time"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/resource"
)

const workerDir = groupRoot + "worker/"
const deltaFrame = `{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"load","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"%s"}}}}` + "\n"

// A new namespace and a single named prompt per turn. At no point does
// this peer have a real CLI, credential, host directory or proxy.
func faultWorker(mode string) error {
	if _, err := os.Stat("/bin/agy"); !os.IsNotExist(err) {
		return acp.ErrProtocol
	}
	marker, err := os.OpenFile(home+"/previous", os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
	if err != nil {
		return err
	}
	marker.Close()
	in := bufio.NewScanner(os.Stdin)
	expect := func(method string, id int) bool {
		var msg struct {
			Method string
			ID     int
			Params struct {
				SessionID string
				Prompt    []struct{ Text string }
			}
		}
		if !in.Scan() || json.Unmarshal(in.Bytes(), &msg) != nil || msg.Method != method || msg.ID != id {
			return false
		}
		if method == "session/prompt" {
			return msg.Params.SessionID == "load" && len(msg.Params.Prompt) == 1 && msg.Params.Prompt[0].Text == mode
		}
		return method != "session/cancel" || msg.Params.SessionID == "load"
	}
	if !expect("initialize", 1) {
		return acp.ErrProtocol
	}
	fmt.Print(helloFrame)
	if !expect("session/new", 2) {
		return acp.ErrProtocol
	}
	fmt.Print(sessionFrame)
	if !expect("session/prompt", 3) {
		return acp.ErrProtocol
	}
	if mode != "timeout" {
		fmt.Printf(deltaFrame, mode)
	}
	switch mode {
	case "fresh":
		fmt.Println(`{"jsonrpc":"2.0","id":3,"result":{"stopReason":"end_turn"}}`)
	case "worker-crash":
		os.Exit(43)
	case "service-crash":
		// EOF without end_turn is the only acceptable client exit here.
	case "timeout", "hung":
		if !expect("session/cancel", 0) {
			return acp.ErrProtocol
		}
		if mode == "hung" {
			fmt.Fprintln(os.Stderr, "ISLAND_ACP hung=cancel-received")
			time.Sleep(20 * time.Second)
			return acp.ErrProtocol
		}
	case "pressure":
		// Touch a finite amount of anonymous memory only in the guest. No
		// attempt to exhaust VM RAM or the group's hard limit.
		data, err := syscall.Mmap(-1, 0, 24<<20, syscall.PROT_READ|syscall.PROT_WRITE, syscall.MAP_PRIVATE|syscall.MAP_ANON)
		if err != nil {
			return err
		}
		defer syscall.Munmap(data)
		// Keep the reader responsive while the kernel throttles faults.
		exit := make(chan struct{})
		finished := make(chan struct{})
		go func() {
			defer close(finished)
			for i := 0; i < len(data); i += os.Getpagesize() {
				select {
				case <-exit:
					return
				default:
					data[i] = 1
				}
			}
		}()
		defer func() { close(exit); <-finished }()
		if !expect("session/cancel", 0) {
			return acp.ErrProtocol
		}
	default:
		return acp.ErrProtocol
	}
	if in.Scan() || in.Err() != nil {
		return acp.ErrProtocol
	}
	return nil
}

func faultClient(mode string) error {
	ctx, stop := context.WithTimeout(context.Background(), 6*time.Second)
	defer stop()
	// Inherited fd 0 starts as a blocking pipe. Re-wrap a nonblocking
	// descriptor so closing the ACP reader interrupts a pending Scan.
	fd, err := syscall.Dup(0)
	if err != nil {
		return err
	}
	if err = syscall.SetNonblock(fd, true); err != nil {
		syscall.Close(fd)
		return err
	}
	input := os.NewFile(uintptr(fd), "acp-replies")
	defer input.Close()
	c := acp.New(input, os.Stdout)
	if err := c.Open(ctx, ""); err != nil {
		return err
	}
	if _, err := c.Select(ctx, "fixture"); err != nil {
		return err
	}
	high, err := counter(workerDir, "memory.events", "high ")
	if err != nil {
		return err
	}
	if mode == "timeout" || mode == "hung" {
		var expire context.CancelFunc
		ctx, expire = context.WithTimeout(ctx, 500*time.Millisecond)
		defer expire()
	}
	chunks := 0
	err = c.Prompt(ctx, acp.Turn{Text: mode, Delta: func(text string) error {
		chunks++
		if chunks != 1 || text != mode {
			return errors.New("unexpected delta")
		}
		if mode == "service-crash" {
			os.Exit(44)
		}
		if mode == "pressure" {
			// Sample only during this bounded fault injection. Never rely on
			// the throttled worker to acknowledge that allocation finished.
			for ctx.Err() == nil {
				n, err := counter(workerDir, "memory.events", "high ")
				if err != nil {
					return err
				}
				if n > high {
					stop()
					return nil
				}
				time.Sleep(5 * time.Millisecond)
			}
		}
		return nil
	}})
	switch mode {
	case "fresh":
		if err == nil && chunks == 1 {
			return nil
		}
		return acp.ErrProtocol
	case "pressure":
		if err != context.Canceled || chunks != 1 {
			return acp.ErrProtocol
		}
	case "worker-crash":
		if err != acp.ErrProtocol || chunks != 1 {
			return acp.ErrProtocol
		}
	case "timeout", "hung":
		if err != context.DeadlineExceeded || mode == "timeout" && chunks != 0 || mode == "hung" && chunks != 1 {
			return acp.ErrProtocol
		}
	default:
		return acp.ErrProtocol
	}
	// A broken session must not accept another prompt or write a retry.
	if c.Prompt(context.Background(), acp.Turn{Text: "must-not-send"}) != acp.ErrChooseModel {
		return acp.ErrProtocol
	}
	return nil
}

func runRecovery() error {
	if err := prepareGroups(); err != nil {
		return err
	}
	if err := os.WriteFile(workerDir+"memory.high", []byte("16777216"), 0); err != nil {
		return err
	}
	if n, err := counter(workerDir, "memory.high", ""); err != nil || n != 16<<20 {
		return errors.New("worker watermark")
	}
	// A persistent unprivileged echo service outside /ai must answer on
	// the same pipes before and after every failure. Never restart it.
	ctx, cancel := context.WithTimeout(context.Background(), 40*time.Second)
	defer cancel()
	guard := exec.CommandContext(ctx, "/init", "guard")
	guard.SysProcAttr = &syscall.SysProcAttr{Credential: &syscall.Credential{Uid: 1000, Gid: 1000}}
	send, err := guard.StdinPipe()
	if err != nil {
		return err
	}
	recv, err := guard.StdoutPipe()
	if err != nil {
		return err
	}
	if err = guard.Start(); err != nil {
		return err
	}
	defer func() { send.Close(); guard.Wait() }()
	ping := func() error {
		if _, err := send.Write([]byte{1}); err != nil {
			return err
		}
		var reply [1]byte
		if _, err := io.ReadFull(recv, reply[:]); err != nil || reply[0] != 1 {
			return errors.New("guard stopped")
		}
		return nil
	}
	if err := ping(); err != nil {
		return err
	}
	before, err := os.ReadDir("/proc/self/fd")
	if err != nil {
		return err
	}
	for _, mode := range []string{"pressure", "worker-crash", "service-crash", "timeout", "hung"} {
		if err := recoveryPair(mode); err != nil {
			return fmt.Errorf("%s: %w", mode, err)
		}
		if err := ping(); err != nil {
			return err
		}
		if mode == "pressure" {
			if err := os.WriteFile(workerDir+"memory.high", []byte("max"), 0); err != nil {
				return err
			}
		}
		time.Sleep(100 * time.Millisecond)
		if n, err := counter(groupRoot, "pids.current", ""); err != nil || n != 0 {
			return errors.New("unexpected restart")
		}
		snap, err := resource.Measure(os.DirFS("/proc"), os.DirFS("/cg"), "ai/worker")
		if err != nil || (resource.Budget{Startup: 512 << 20, Reserve: 512 << 20, LimitedPSI: 1, CriticalPSI: 5}).Decide(snap) == resource.Critical {
			return errors.New("recovery preflight")
		}
		if err := recoveryPair("fresh"); err != nil {
			return fmt.Errorf("fresh: %w", err)
		}
		if err := ping(); err != nil {
			return err
		}
		fmt.Printf("ISLAND_ACP fault=%s remaining=0 recovered=1\n", mode)
	}
	after, err := os.ReadDir("/proc/self/fd")
	if err != nil || len(after) != len(before) {
		return fmt.Errorf("supervisor fds %d -> %d", len(before), len(after))
	}
	for _, event := range []string{"max ", "oom ", "oom_kill "} {
		if n, err := counter(groupRoot, "memory.events", event); err != nil || n != 0 {
			return errors.New("unexpected memory event")
		}
	}
	high, err := counter(workerDir, "memory.events", "high ")
	if err != nil || high == 0 {
		return errors.New("no pressure")
	}
	peak, err := counter(groupRoot, "memory.peak", "")
	if err != nil || peak < 16<<20 || peak > 512<<20 {
		return errors.New("unexpected peak")
	}
	fmt.Printf("ISLAND_ACP guard=alive fd_delta=0 high=%d peak_bytes=%d oom=0 remaining=0\n", high, peak)
	return nil
}

func recoveryPair(mode string) error {
	ctx, cancel := context.WithTimeout(context.Background(), 9*time.Second)
	defer cancel()
	client := exec.CommandContext(ctx, "/init", "recover", mode)
	client.Env = []string{"GOMAXPROCS=2"}
	action := mode
	if action == "fresh" {
		action = "recovered"
	}
	worker := sandbox(ctx, false, action)
	worker.Stderr = os.Stdout
	start := time.Now()
	if err := startPair(client, worker); err != nil {
		return err
	}
	clientErr := client.Wait()
	cleanup := time.Now()
	done := make(chan error, 1)
	go func() { done <- worker.Wait() }()
	var workerErr error
	forced := false
	select {
	case workerErr = <-done:
	case <-time.After(3 * time.Second):
		// Target only this worker subtree, after the cooperative grace.
		if err := os.WriteFile(workerDir+"cgroup.kill", []byte("1"), 0); err != nil {
			return err
		}
		forced = true
		workerErr = <-done
	}
	if err := drainGroup(); err != nil {
		return err
	}
	elapsed := time.Since(start)
	clean := time.Since(cleanup)
	clientOK := clientErr == nil
	workerOK := workerErr == nil
	if mode == "service-crash" {
		clientOK = client.ProcessState.ExitCode() == 44
	}
	if mode == "worker-crash" {
		workerOK = worker.ProcessState.ExitCode() == 43
	}
	if mode == "hung" {
		workerOK = worker.ProcessState.Sys().(syscall.WaitStatus).Signal() == syscall.SIGKILL
	}
	if !clientOK || !workerOK || forced != (mode == "hung") || ctx.Err() != nil || elapsed > 5*time.Second {
		return fmt.Errorf("client=%v worker=%v forced=%t", clientErr, workerErr, forced)
	}
	fmt.Printf("ISLAND_ACP pair=%s elapsed_us=%d cleanup_us=%d forced=%t\n", mode, elapsed.Microseconds(), clean.Microseconds(), forced)
	return nil
}
