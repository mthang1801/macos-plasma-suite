package main

import (
	"fmt"
	"os"
	"strings"
	"syscall"
	"time"
)

// A test input, not proof that the runtime honors its permission settings.
const settings = `{"agentMode":"","toolPermission":"strict","useG1Credits":false,"permissions":{"deny":["read_file(*)","write_file(*)","command(*)","unsandboxed(*)","read_url(*)","execute_url(*)"]}}`

// Since 1.5.32 the CLI stores prompt media as files and reads them back when
// it sends the turn. Since 1.5.30 its ACP server applies these deny rules. The
// media run tests whether read_file(*) is what hides attachments. Without the
// rule strict mode still asks before a read, and the probe rejects every ask.
func settingsFor(mode string) string {
	if mode == "media" {
		return strings.Replace(settings, `"read_file(*)",`, "", 1)
	}
	return settings
}

// Check the actual worker namespaces and replace this process in place.
// Interactive login is confined to the dedicated prompt worker.
func check() int {
	if len(os.Args) != 3 || os.Getuid() != 1000 || os.Getgid() != 1000 || !offline() {
		return 1
	}
	parent, child := strings.Split(os.Args[1], ","), strings.Split(namespaces(), ",")
	if len(parent) != 4 || len(child) != 4 {
		return 2
	}
	for i, id := range child {
		if parent[i] == id {
			return 3
		}
	}
	for _, path := range []string{"/run/user", "/run/dbus", "/root", "/bin/bwrap", "/canary"} {
		if _, err := os.Lstat(path); !os.IsNotExist(err) {
			return 4
		}
	}
	for _, key := range []string{"DBUS_SESSION_BUS_ADDRESS", "WAYLAND_DISPLAY", "DISPLAY", "SSH_AUTH_SOCK", "GOOGLE_API_KEY", "GEMINI_API_KEY"} {
		if _, ok := os.LookupEnv(key); ok {
			return 5
		}
	}
	for _, path := range []string{home, "/workspace"} {
		if entries, err := os.ReadDir(path); err != nil || len(entries) > 0 {
			return 6
		}
	}
	if _, err := os.Stat("/outside"); err == nil {
		return leak
	} else if !os.IsNotExist(err) {
		return 7
	}
	args := []string{"/bin/agy"}
	switch os.Args[2] {
	case "echo":
		return echoSession()
	case "fixture", "tls":
		return linkCheck(os.Args[2], nil)
	case "pressure", "worker-crash", "service-crash", "timeout", "hung", "recovered":
		mode := os.Args[2]
		if mode == "recovered" {
			mode = "fresh"
		}
		if faultWorker(mode) != nil {
			return 45
		}
		return 0
	case "stream":
		if streamFixture(os.Stdin, os.Stdout, loadTurns, 40*time.Millisecond) != nil {
			return 15
		}
		return 0
	case "local", "denied", "shared", "revoked":
		return checkMCP(os.Args[2])
	case "egress", "missing":
		if err := exerciseBridge(os.Args[2] == "missing"); err != nil {
			fmt.Println("ISLAND_ACP worker-failed", err)
			return 11
		}
		return 0
	case "version":
		args = append(args, "--version")
	case "tools", "acp", "auth", "fresh", "login", "prompt", "manual", "media":
		const profile = home + "/.gemini/island"
		syscall.Umask(0077)
		if os.MkdirAll(profile, 0700) != nil || os.WriteFile(profile+"/settings.json", []byte(settingsFor(os.Args[2])), 0600) != nil {
			return 8
		}
		args = append(args, "acp", "--app-data-dir=island", "--gemini-dir=.gemini", "--include-default-customizations=false")
		if os.Args[2] == "tools" {
			return toolCheck(args)
		}
		if os.Args[2] == "manual" || os.Args[2] == "media" || os.Args[2] == "prompt" || os.Args[2] == "login" {
			return linkCheck(os.Args[2], args)
		}
		if os.Args[2] != "acp" {
			return authCheck(args, os.Args[2] == "auth")
		}
	default:
		return 9
	}
	syscall.Exec(args[0], args, os.Environ())
	return 10
}
