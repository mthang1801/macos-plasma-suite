// Linux guest init for the P0.5 probes. No disk or network device.
package main

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"os/exec"
	"regexp"
	"strings"
	"syscall"
	"time"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
)

const (
	home        = "/home/probe"
	guestMarker = "island.acp=isolated"
	leak        = 42
)

func inGuest() bool {
	args, err := os.ReadFile("/proc/cmdline")
	return err == nil && strings.Contains(" "+strings.TrimSpace(string(args))+" ", " "+guestMarker+" ")
}

func main() {
	if os.Args[0] == kdeRunner && len(os.Args) == 2 {
		switch os.Args[1] {
		case "interactive":
			os.Exit(interactive())
		case "voice":
			os.Exit(voiceCheck())
		case "history-run":
			os.Exit(historyRun())
		}
		os.Exit(kde(os.Args[1]))
	}
	if os.Args[0] == "/check" && inGuest() {
		if len(os.Args) == 2 && os.Args[1] == "discover" {
			os.Exit(discoveryHelper())
		}
		os.Exit(check())
	}
	if os.Args[0] == "/init" && os.Getuid() == 1000 && inGuest() {
		if len(os.Args) == 2 && os.Args[1] == "guard" {
			if _, err := io.Copy(os.Stdout, os.Stdin); err != nil {
				os.Exit(1)
			}
			return
		}
		if len(os.Args) == 3 && os.Args[1] == "recover" {
			if faultClient(os.Args[2]) != nil {
				os.Exit(1)
			}
			return
		}
		if len(os.Args) == 2 && (os.Args[1] == "load" || os.Args[1] == "cold" || os.Args[1] == "hold") {
			if err := loadClient(os.Args[1]); err != nil {
				os.Exit(1)
			}
			return
		}
		fixture := runEgress
		if _, err := os.Stat("/mcp"); err == nil {
			fixture = runMCP
		}
		if err := fixture(); err != nil {
			fmt.Println("ISLAND_ACP fixture-failed", err)
			os.Exit(1)
		}
		return
	}
	if os.Getpid() != 1 || os.Getuid() != 0 || os.Args[0] != "/init" {
		os.Exit(2)
	}
	if syscall.Mount("proc", "/proc", "proc", 0, "") != nil || !inGuest() {
		panic("guest marker")
	}
	if syscall.Mount("devtmpfs", "/dev", "devtmpfs", 0, "") != nil {
		panic("guest devices")
	}
	run := probe
	if _, err := os.Stat("/bin/agy"); os.IsNotExist(err) {
		run = func() error {
			cmd := exec.Command("/init")
			cmd.SysProcAttr = &syscall.SysProcAttr{Credential: &syscall.Credential{Uid: 1000, Gid: 1000}}
			cmd.Env = []string{"GOMAXPROCS=2"}
			cmd.Stdout = os.Stdout
			return cmd.Run()
		}
	}
	if _, err := os.Stat("/link-mode"); err == nil {
		run = runLink
	}
	if _, err := os.Stat("/recovery"); err == nil {
		run = runRecovery
	}
	if _, err := os.Stat("/tools"); err == nil {
		run = runTools
	}
	if _, err := os.Stat("/auth"); err == nil {
		run = runAuth
	}
	if _, err := os.Stat("/load"); err == nil {
		run = func() error { _, err := os.Stat("/bin/agy"); return runLoad(err == nil) }
	}
	if err := run(); err == nil {
		fmt.Println("ISLAND_ACP PASS")
	} else {
		fmt.Println("ISLAND_ACP BLOCKED", err)
	}
	syscall.Reboot(syscall.LINUX_REBOOT_CMD_POWER_OFF)
	select {}
}

func offline() bool {
	devices, err := net.Interfaces()
	return err == nil && len(devices) == 1 && devices[0].Flags&net.FlagLoopback != 0
}

func namespaces() string {
	var ids []string
	for _, name := range []string{"mnt", "net", "pid", "ipc"} {
		id, err := os.Readlink("/proc/self/ns/" + name)
		if err != nil {
			return ""
		}
		ids = append(ids, id)
	}
	return strings.Join(ids, ",")
}

// Every invocation receives a new, empty profile. The control deliberately
// exposes a synthetic guest file. The worker must reject it before exec.
func sandbox(ctx context.Context, control bool, action string) *exec.Cmd {
	probe, cli, ca := "/init", "/bin/agy", "/ca.pem"
	if os.Args[0] == kdeRunner {
		probe, cli, ca = kdeRunner, "/run/island/agy", "/run/island/ca.pem"
	}
	flags := []string{
		"--unshare-all", "--die-with-parent", "--new-session", "--cap-drop", "ALL",
		"--ro-bind", "/lib64", "/lib64",
		"--ro-bind", "/etc/passwd", "/etc/passwd", "--proc", "/proc", "--dev", "/dev",
		"--tmpfs", "/tmp", "--dir", home, "--dir", "/workspace", "--chdir", "/workspace",
		"--ro-bind", probe, "/check",
	}
	switch action {
	case "fixture", "tls", "login", "prompt", "manual", "media", "egress", "missing":
		flags = append(flags, "--ro-bind", bridgeDir, "/link")
	}
	if action == "manual" || action == "media" || action == "tls" || action == "prompt" || action == "login" {
		flags = append(flags, "--ro-bind", ca, "/ca.pem")
	}
	switch action {
	case "tools", "control", "version", "acp", "auth", "fresh", "login", "prompt", "manual", "media":
		flags = append(flags, "--ro-bind", cli, "/bin/agy")
	}
	if action == "media" {
		flags = append(flags, "--ro-bind", "/run/island/samples", mediaSamplesDir)
	}
	if control {
		flags = append(flags, "--ro-bind", "/canary", "/outside")
	}
	flags = append(flags, "--", "/check", namespaces(), action)
	cmd := exec.CommandContext(ctx, "/bin/bwrap", flags...)
	cmd.Env = []string{"HOME=" + home, "PATH=/bin", "USER=probe", "LANG=C", "XDG_CONFIG_HOME=" + home + "/.config"}
	if os.Getuid() == 0 {
		cmd.SysProcAttr = &syscall.SysProcAttr{Credential: &syscall.Credential{Uid: 1000, Gid: 1000}}
	}
	return cmd
}

func probe() error {
	if !offline() || os.WriteFile("/canary", []byte("synthetic"), 0644) != nil {
		return acp.ErrProtocol
	}
	ctx, cancel := context.WithTimeout(context.Background(), 25*time.Second)
	defer cancel()
	var exit *exec.ExitError
	err := sandbox(ctx, true, "control").Run()
	if !errors.As(err, &exit) || exit.ExitCode() != leak {
		fmt.Printf("ISLAND_ACP containment-control-failed status=%v\n", err)
		return acp.ErrProtocol
	}
	fmt.Println("ISLAND_ACP synthetic-leak=blocked")
	v := sandbox(ctx, false, "version")
	r, err := v.StdoutPipe()
	if err != nil {
		return err
	}
	if err = v.Start(); err != nil {
		return err
	}
	version, err := io.ReadAll(io.LimitReader(r, 256))
	r.Close()
	if v.Wait() != nil || err != nil || len(version) == 256 {
		return acp.ErrProtocol
	}
	id := regexp.MustCompile(`\b[0-9]+\.[0-9]+\.[0-9]+\b`).Find(version)
	fmt.Printf("ISLAND_ACP version=%s\n", id)
	expected, err := os.ReadFile("/cli-version")
	if err != nil || len(id) == 0 || string(id) != string(expected) {
		return acp.ErrProtocol
	}

	cmd := sandbox(ctx, false, "acp")
	in, err := cmd.StdoutPipe()
	if err != nil {
		return err
	}
	out, err := cmd.StdinPipe()
	if err != nil {
		in.Close()
		return err
	}
	if err = cmd.Start(); err != nil {
		in.Close()
		out.Close()
		return err
	}
	c := acp.New(in, out)
	err = c.Open(ctx, "")
	caps := c.Capabilities()
	out.Close()
	in.Close()
	wait := cmd.Wait()
	fmt.Printf("ISLAND_ACP image=%t load=%t oauth=%t terminal=%t\n", caps.Image, caps.LoadSession, caps.OAuthPersonal, caps.TerminalLogin)
	if err != acp.ErrSignIn || !caps.Image || !caps.LoadSession || !caps.OAuthPersonal || caps.TerminalLogin || wait != nil || ctx.Err() != nil {
		fmt.Printf("ISLAND_ACP unexpected-result exit=%d\n", cmd.ProcessState.ExitCode())
		return acp.ErrProtocol
	}
	fmt.Println("ISLAND_ACP session=new sign-in-required")
	return nil
}
