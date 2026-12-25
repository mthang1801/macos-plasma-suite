// Test-only host end of the P0.5H serial link. Each channel carries at most
// one CONNECT request. No TCP listener, TLS termination or request logging.
package main

import (
	"context"
	"fmt"
	"net"
	"os"
	"strconv"
	"sync"
	"syscall"
	"time"

	"github.com/mthang1801/macos-plasma-suite/island-ai/tests/internal/trialtunnel"
)

// QEMU listens inside the launcher's 0700 scratch directory. Authenticate
// the peer before processing any bytes from its serial port.
func peer(c *net.UnixConn, pid int) bool {
	raw, err := c.SyscallConn()
	if err != nil {
		return false
	}
	valid := false
	err = raw.Control(func(fd uintptr) {
		id, err := syscall.GetsockoptUcred(int(fd), syscall.SOL_SOCKET, syscall.SO_PEERCRED)
		valid = err == nil && int(id.Pid) == pid && int(id.Uid) == os.Getuid()
	})
	return err == nil && valid
}

// say writes the tunnel's own lines beside those of this program.
func say(line string) { fmt.Println("ISLAND_ACP " + line) }

func run(pid int, mode string) bool {
	if mode != "kde" && mode != "fixture" && mode != "reject" && mode != "tls" && mode != "login" && mode != "prompt" {
		return false
	}
	limit := 11 * time.Minute
	if mode == "kde" {
		limit = 16 * time.Minute
	}
	ctx, cancel := context.WithTimeout(context.Background(), limit)
	defer cancel()
	ready, stop := context.WithTimeout(ctx, 20*time.Second)
	defer stop()
	var group sync.WaitGroup
	var first sync.Once
	ports := 12
	if mode == "kde" {
		ports = 60
	}
	for i := 1; i <= ports; i++ {
		path := fmt.Sprintf("lane%d", i)
		var c *net.UnixConn
		for {
			conn, err := net.DialUnix("unix", nil, &net.UnixAddr{Name: path, Net: "unix"})
			if err == nil {
				c = conn
				break
			}
			if ready.Err() != nil {
				return false
			}
			time.Sleep(25 * time.Millisecond)
		}
		if !peer(c, pid) {
			c.Close()
			return false
		}
		group.Go(func() {
			kind := mode
			if mode == "kde" {
				if i > 12 {
					if failure := trialtunnel.Channel(ctx, c, "browser", say); failure != "" && i == 13 {
						fmt.Println("ISLAND_ACP browser_probe=" + failure)
					}
					return
				}
				kind = "prompt"
			}
			if failure := trialtunnel.Channel(ctx, c, kind, say); failure != "" {
				first.Do(func() {
					fmt.Println("ISLAND_ACP bridge_failure=" + failure)
					cancel()
				})
			}
		})
	}
	group.Wait()
	return ctx.Err() == nil
}

func main() {
	if len(os.Args) != 3 || os.Getuid() == 0 {
		os.Exit(2)
	}
	pid, err := strconv.Atoi(os.Args[1])
	if err != nil || pid <= 1 || !run(pid, os.Args[2]) {
		os.Exit(1)
	}
}
