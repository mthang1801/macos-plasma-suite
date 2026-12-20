package main

import (
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/resource"
)

const hierarchy = "/cg/"
const groupRoot = hierarchy + "ai/"

// Only PID 1 in the disposable initramfs can enter this path. The host
// hierarchy and the desktop user session are never mounted in this guest.
func prepareGroups() error {
	if os.Getpid() != 1 || !inGuest() || !offline() {
		return errors.New("guest required")
	}
	if err := os.Mkdir("/cg", 0755); err != nil {
		return err
	}
	if err := syscall.Mount("none", "/cg", "cgroup2", 0, ""); err != nil {
		return err
	}
	for _, name := range []string{"ai", "ai/service", "ai/worker"} {
		if err := os.Mkdir(hierarchy+name, 0755); err != nil {
			return err
		}
	}
	for _, dir := range []string{hierarchy, groupRoot} {
		if err := os.WriteFile(dir+"cgroup.subtree_control", []byte("+cpu +memory +pids"), 0); err != nil {
			return err
		}
	}
	// A negative control tightens only the disposable parent. Both
	// children still have memory.max=max, as in the positive control.
	maxBytes := "1073741824"
	if _, err := os.Stat("/pressure-parent"); err == nil {
		maxBytes = "402653184"
	} else if !os.IsNotExist(err) {
		return err
	}
	for file, value := range map[string]string{
		"memory.high": "671088640", "memory.max": maxBytes, "pids.max": "256",
		"service/cpu.weight": "100", "worker/cpu.weight": "50", "worker/cpu.max": "50000 100000",
	} {
		if err := os.WriteFile(groupRoot+file, []byte(value), 0); err != nil {
			return err
		}
		if data, err := os.ReadFile(groupRoot + file); err != nil || strings.TrimSpace(string(data)) != value {
			return fmt.Errorf("invalid %s", file)
		}
	}
	for _, file := range []string{"cpu.max", "service/cpu.max"} {
		if data, err := os.ReadFile(groupRoot + file); err != nil || !strings.HasPrefix(string(data), "max ") {
			return fmt.Errorf("unexpected limit %s", file)
		}
	}
	snap, err := resource.Measure(os.DirFS("/proc"), os.DirFS("/cg"), "ai/worker")
	if err != nil {
		return err
	}
	fmt.Printf("ISLAND_ACP available_kib=%d headroom_kib=%d psi_full=%.2f\n", snap.Available>>10, snap.Remaining>>10, snap.FullAvg10)
	// Conservative fixture preflight only. No production calibration implied.
	if (resource.Budget{Startup: 512 << 20, Reserve: 512 << 20, LimitedPSI: 1, CriticalPSI: 5}).Decide(snap) == resource.Critical {
		// The parent peak captures even a short-lived child that exited
		// before the refusal. Collect evidence before returning the error.
		if err := reportGroup("ai"); err != nil {
			return err
		}
		return errors.New("insufficient headroom")
	}
	return nil
}

func startIn(cmd *exec.Cmd, group string) error {
	fd, err := os.Open(groupRoot + group)
	if err != nil {
		return err
	}
	defer fd.Close()
	cmd.SysProcAttr = &syscall.SysProcAttr{UseCgroupFD: true, CgroupFD: int(fd.Fd()), Credential: &syscall.Credential{Uid: 1000, Gid: 1000}}
	if err = cmd.Start(); err != nil {
		return err
	}
	data, err := os.ReadFile(fmt.Sprintf("/proc/%d/cgroup", cmd.Process.Pid))
	if err != nil || strings.TrimSpace(string(data)) != "0::/ai/"+group {
		cmd.Process.Kill()
		cmd.Wait()
		return errors.New("wrong group")
	}
	return nil
}

func counter(dir, file, key string) (uint64, error) {
	data, err := os.ReadFile(dir + file)
	if err != nil {
		return 0, err
	}
	for line := range strings.Lines(string(data)) {
		if val, ok := strings.CutPrefix(line, key); ok {
			return strconv.ParseUint(strings.TrimSpace(val), 10, 64)
		}
	}
	return 0, fmt.Errorf("missing %s %s", file, key)
}

func reportGroup(name string) error {
	dir := groupRoot
	if name != "ai" {
		dir += name + "/"
	}
	row := "ISLAND_ACP group=" + name
	for _, entry := range []string{"cpu.stat usage_usec", "cpu.stat nr_throttled", "cpu.stat throttled_usec", "memory.peak", "pids.peak", "pids.current", "memory.events high", "memory.events max", "memory.events oom", "memory.events oom_kill"} {
		file, key, ok := strings.Cut(entry, " ")
		if ok {
			key += " "
		}
		value, err := counter(dir, file, key)
		if err != nil {
			return err
		}
		row += fmt.Sprintf(" %s=%d", strings.ReplaceAll(entry, " ", "."), value)
		if (strings.HasPrefix(file, "memory.events") || file == "pids.current") && value != 0 {
			return errors.New(row)
		}
	}
	fmt.Println(row)
	return nil
}

func runLoad(cold bool) error {
	if err := prepareGroups(); err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 80*time.Second)
	defer cancel()
	mode, action := "load", "stream"
	if cold {
		mode, action = "cold", "acp"
		if _, err := os.Stat("/hold"); err == nil {
			mode = "hold"
		}
	}
	client := exec.CommandContext(ctx, "/init", mode)
	client.Env = []string{"GOMAXPROCS=2"}
	client.Stderr = os.Stdout
	worker := sandbox(ctx, false, action)
	start := time.Now()
	if err := startPair(client, worker); err != nil {
		return err
	}
	finished := make(chan error, 1)
	go func() { finished <- errors.Join(client.Wait(), worker.Wait()) }()
	ticker := time.NewTicker(time.Second)
	defer ticker.Stop()
	var samples int
	for {
		select {
		case err := <-finished:
			if err != nil {
				return err
			}
			fmt.Printf("ISLAND_ACP mode=%s elapsed_us=%d samples=%d\n", mode, time.Since(start).Microseconds(), samples)
			if mode != "cold" && samples < 60 {
				return errors.New("short trace")
			}
			if err := drainGroup(); err != nil {
				return err
			}
			for _, g := range []string{"service", "worker", "ai"} {
				if err := reportGroup(g); err != nil {
					return err
				}
			}
			return nil
		case <-ticker.C:
			if mode == "hold" && !workerPresent() {
				return errors.New("CLI missing during hold")
			}
			cpu, e1 := counter(groupRoot, "cpu.stat", "usage_usec ")
			mem, e2 := counter(groupRoot, "memory.current", "")
			tasks, e3 := counter(groupRoot, "pids.current", "")
			if err := errors.Join(e1, e2, e3); err != nil {
				return err
			}
			samples++
			fmt.Printf("ISLAND_ACP sample_us=%d cpu_us=%d memory=%d tasks=%d\n", time.Since(start).Microseconds(), cpu, mem, tasks)
		}
	}
}

// A sleeping client or surviving bwrap supervisor alone is not an idle CLI.
// Inspect executable identity in the guest, never arguments or environment.
func workerPresent() bool {
	pids, err := os.ReadFile(groupRoot + "worker/cgroup.procs")
	if err != nil {
		return false
	}
	for pid := range strings.FieldsSeq(string(pids)) {
		if exe, err := os.Readlink("/proc/" + pid + "/exe"); err == nil && exe == "/bin/agy" {
			return true
		}
	}
	return false
}

// Start the two unprivileged peers with private ACP pipes. PID 1 must not
// retain a pipe end that masks EOF when either peer exits.
func startPair(client, worker *exec.Cmd) error {
	input, requests, err := os.Pipe()
	if err != nil {
		return err
	}
	defer input.Close()
	defer requests.Close()
	output, replies, err := os.Pipe()
	if err != nil {
		return err
	}
	defer output.Close()
	defer replies.Close()
	worker.Stdin, worker.Stdout = input, replies
	client.Stdin, client.Stdout = output, requests
	if err = startIn(worker, "worker"); err != nil {
		return err
	}
	if err = startIn(client, "service"); err != nil {
		worker.Process.Kill()
		worker.Wait()
		return err
	}
	return nil
}

func drainGroup() error {
	// The kernel may still account an exiting task after wait(2).
	drained := time.Now()
	for {
		// Reap orphaned grandchildren adopted by this guest init only
		// after both direct children have been waited for.
		for {
			var status syscall.WaitStatus
			pid, err := syscall.Wait4(-1, &status, syscall.WNOHANG, nil)
			if err == syscall.ECHILD || pid == 0 {
				break
			}
			if err != nil {
				return err
			}
			fmt.Printf("ISLAND_ACP adopted_exit=%d\n", status.ExitStatus())
		}
		n, err := counter(groupRoot, "pids.current", "")
		if err != nil {
			return err
		}
		if n == 0 {
			break
		}
		if time.Since(drained) >= 3*time.Second {
			return errors.New("tasks remain after exit")
		}
		time.Sleep(5 * time.Millisecond)
	}
	fmt.Printf("ISLAND_ACP drain_us=%d\n", time.Since(drained).Microseconds())
	return nil
}
