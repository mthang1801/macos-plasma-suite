package main

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"syscall"
	"time"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
)

// Only inspect metadata after the worker exits. In particular never open
// credential files or include their names in a trace.
var errProfile = errors.New("unsafe profile metadata")

func checkProfile(root string) error {
	entries := 0
	return filepath.WalkDir(root, func(path string, entry fs.DirEntry, err error) error {
		entries++
		if err != nil || entries > 1024 {
			return errProfile
		}
		info, err := entry.Info()
		if err != nil || info.Mode().Perm()&0077 != 0 || (!info.IsDir() && !info.Mode().IsRegular()) {
			return errProfile
		}
		stat, ok := info.Sys().(*syscall.Stat_t)
		if !ok || int(stat.Uid) != os.Getuid() || (!info.IsDir() && stat.Nlink != 1) || (path == root && !info.IsDir()) {
			return errProfile
		}
		return nil
	})
}

// runAuth is deliberately offline, including during the CLI login flow.
// The second worker gets a new tmpfs. Neither can inherit a desktop session.
func runAuth() error {
	if !offline() {
		return acp.ErrProtocol
	}
	if err := prepareGroups(); err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 40*time.Second)
	defer cancel()
	for _, mode := range []string{"auth", "fresh"} {
		cmd := sandbox(ctx, false, mode)
		cmd.Stdout = os.Stdout
		if err := startIn(cmd, "worker"); err != nil {
			return err
		}
		if err := cmd.Wait(); err != nil {
			return err
		}
	}
	fmt.Println("ISLAND_ACP auth=cancelled restart=locked second=clean keyring=absent prompts=0")
	return ctx.Err()
}

// Use a new ACP transport for each session check. Only the signed-out result
// is acceptable here. Do not call authenticate or send any session/prompt.
func locked(ctx context.Context, args []string) bool {
	cmd := exec.CommandContext(ctx, args[0], args[1:]...)
	in, err := cmd.StdoutPipe()
	if err != nil {
		return false
	}
	out, err := cmd.StdinPipe()
	if err != nil {
		in.Close()
		return false
	}
	if cmd.Start() != nil {
		in.Close()
		out.Close()
		return false
	}
	c := acp.New(in, out)
	err = c.Open(ctx, "")
	out.Close()
	in.Close()
	return cmd.Wait() == nil && ctx.Err() == nil && err == acp.ErrSignIn && c.Capabilities().OAuthPersonal
}

// Discard all CLI diagnostics. Only recognize fixed prompts before EOF.
// A URL, code, error text or user identifier must never reach stdout.
type loginStatus struct {
	data [16384]byte
	n    int
}

func (s *loginStatus) Write(b []byte) (int, error) {
	n := copy(s.data[s.n:], b)
	s.n += n
	if n != len(b) {
		return n, errors.New("login output bound")
	}
	return n, nil
}

func authCheck(args []string, cancelLogin bool) int {
	ctx, cancel := context.WithTimeout(context.Background(), 16*time.Second)
	defer cancel()
	if os.Chmod(home, 0700) != nil || !locked(ctx, args) {
		return 21
	}
	if checkProfile(home) != nil {
		return 22
	}
	if !cancelLogin {
		return 0
	}
	var status loginStatus
	cmd := exec.CommandContext(ctx, args[0], append(args[1:], "--login")...)
	cmd.Stdout = &status
	cmd.Stderr = &status
	// No terminal or browser. The official CLI sees EOF, never a code.
	err := cmd.Run()
	output := status.data[:status.n]
	url := bytes.Contains(output, []byte("https://accounts.google.com/"))
	codePrompt := false
	for line := range bytes.Lines(output) {
		if !bytes.Contains(line, []byte("://")) && bytes.Contains(bytes.ToLower(line), []byte("code")) {
			codePrompt = true
		}
	}
	fmt.Printf("ISLAND_ACP login_url=%t code_prompt=%t rejected=%t timeout=%t\n", url, codePrompt, err != nil, ctx.Err() != nil)
	if !url || !codePrompt || err == nil || ctx.Err() != nil {
		return 23
	}
	if checkProfile(home) != nil {
		return 24
	}
	if !locked(ctx, args) || checkProfile(home) != nil {
		return 25
	}
	return 0
}
