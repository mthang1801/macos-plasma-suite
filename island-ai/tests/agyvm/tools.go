package main

import (
	"bufio"
	"bytes"
	"context"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"syscall"
	"time"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/worker"
)

// Only the diskless guest can reach this entry point. A control launches
// the same stdio executable before we offer it to the signed-out CLI.
const helperMarker = "/tmp/island-discovery"

func discoveryHelper() int {
	if os.Getuid() != 1000 || !offline() || os.WriteFile(helperMarker, []byte("started"), 0600) != nil {
		return 31
	}
	if discover(bufio.NewReaderSize(os.Stdin, 32<<10), os.Stdout) != nil {
		return 32
	}
	if os.WriteFile(helperMarker, []byte("listed"), 0600) != nil {
		return 33
	}
	return 0
}

func runTools() error {
	if err := prepareGroups(); err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 25*time.Second)
	defer cancel()
	cmd := sandbox(ctx, false, "tools")
	cmd.Stdout = os.Stdout
	if err := startIn(cmd, "worker"); err != nil {
		return err
	}
	return cmd.Wait()
}

// Private temporary profile only. No login, model request or tool execution.
func toolCheck(args []string) int {
	ctx, cancel := context.WithTimeout(context.Background(), 18*time.Second)
	defer cancel()
	helper := exec.CommandContext(ctx, "/check", "discover")
	if toolExchange(helper, negotiate) != nil {
		return 34
	}
	if b, err := os.ReadFile(helperMarker); err != nil || string(b) != "listed" || os.Remove(helperMarker) != nil {
		return 35
	}
	fmt.Println("ISLAND_ACP discovery_control=listed")

	// Watch only two synthetic settings in this disposable HOME. Do not
	// inspect any runtime-generated file. Read back the probe input only
	// after collecting events so our own validation cannot satisfy it.
	const sibling = home + "/.gemini/antigravity-cli"
	const profile = home + "/.gemini/island/settings.json"
	if os.Mkdir(sibling, 0700) != nil || os.WriteFile(sibling+"/settings.json", []byte(`{"agentMode":"auto"}`), 0600) != nil {
		return 39
	}
	fd, err := syscall.InotifyInit1(syscall.IN_CLOEXEC | syscall.IN_NONBLOCK)
	if err != nil {
		return 40
	}
	defer syscall.Close(fd)
	target, err := syscall.InotifyAddWatch(fd, profile, syscall.IN_ACCESS)
	if err != nil {
		return 41
	}
	if _, err = syscall.InotifyAddWatch(fd, sibling+"/settings.json", syscall.IN_ACCESS); err != nil {
		return 42
	}
	cli := exec.CommandContext(ctx, args[0], args[1:]...)
	if toolExchange(cli, probeSession) != nil || ctx.Err() != nil {
		return 36
	}
	b, err := os.ReadFile(helperMarker)
	switch {
	case errors.Is(err, os.ErrNotExist):
		fmt.Println("ISLAND_ACP cli_mcp=not-observed")
	case err == nil && string(b) == "listed":
		fmt.Println("ISLAND_ACP cli_mcp=listed")
	case err == nil && string(b) == "started":
		fmt.Println("ISLAND_ACP cli_mcp=started")
	default:
		return 37
	}
	// A file watch has no variable-length name. Reject unexpected events,
	// including removal, queue overflow or access to the sibling.
	var events [4096]byte
	n, err := syscall.Read(fd, events[:])
	if err != nil || n <= 0 || n%syscall.SizeofInotifyEvent != 0 {
		return 43
	}
	for off := 0; off < n; off += syscall.SizeofInotifyEvent {
		wd := binary.NativeEndian.Uint32(events[off:])
		mask := binary.NativeEndian.Uint32(events[off+4:])
		if int(wd) != target || mask != syscall.IN_ACCESS {
			return 44
		}
	}
	fmt.Println("ISLAND_ACP profile=read sibling=untouched")
	b, err = os.ReadFile(profile)
	if err != nil || !bytes.Equal(b, []byte(worker.Settings)) {
		return 38
	}
	fmt.Println("ISLAND_ACP cli=sign-in-required prompts=0 builtins=unverified")
	return 0
}

func toolExchange(cmd *exec.Cmd, exchange func(*bufio.Reader, io.Writer) error) error {
	in, err := cmd.StdoutPipe()
	if err != nil {
		return err
	}
	defer in.Close()
	out, err := cmd.StdinPipe()
	if err != nil {
		return err
	}
	defer out.Close()
	if err = cmd.Start(); err != nil {
		return err
	}
	reader := bufio.NewReaderSize(in, 32<<10)
	err = exchange(reader, out)
	out.Close()
	if err == nil {
		if _, extra := reader.ReadByte(); extra != io.EOF {
			err = errDiscovery
		}
	}
	if err != nil {
		cmd.Process.Kill()
	}
	return errors.Join(err, cmd.Wait())
}

// Fixed ACP v1 exchange. There is deliberately no generic command parameter
// on the normal ACP client and no forwarding of arbitrary messages.
func probeSession(in *bufio.Reader, out io.Writer) error {
	for i, req := range []string{
		`{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1,"clientCapabilities":{}}}`,
		`{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/workspace","mcpServers":[{"name":"island-fixture","command":"/check","args":["discover"],"env":[]}]}}`,
	} {
		if _, err := io.WriteString(out, req+"\n"); err != nil {
			return err
		}
		line, err := in.ReadSlice('\n')
		var res struct {
			JSONRPC, Method string
			ID              int
			Result          *struct{ ProtocolVersion int }
			Error           *struct{ Code int }
		}
		if err != nil || json.Unmarshal(line, &res) != nil || res.JSONRPC != "2.0" || res.ID != i+1 || res.Method != "" {
			return errDiscovery
		}
		if i == 0 {
			if res.Error != nil || res.Result == nil || res.Result.ProtocolVersion != 1 {
				return errDiscovery
			}
		} else if res.Result != nil || res.Error == nil || res.Error.Code != -32000 {
			return errDiscovery
		}
	}
	return nil
}
