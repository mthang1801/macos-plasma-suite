package main

import (
	"bufio"
	"context"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"os/exec"
	"strings"
	"sync/atomic"
	"syscall"
	"time"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/tunnel"
)

const kdeRunner = "/run/island/probe"

// Virtio character devices cannot rely on TCP sendfile/splice support.
func copySerial(dst io.Writer, src io.Reader) {
	io.CopyBuffer(struct{ io.Writer }{dst}, struct{ io.Reader }{src}, make([]byte, 16<<10))
}

// A single-use channel has no filesystem, network or clipboard connection
// to the host desktop. The host enforces destinations independently.
func serialRelay(c net.Conn, index int32, header string) {
	path := fmt.Sprintf("/dev/vport0p%d", index)
	if os.Args[0] == kdeRunner {
		path = fmt.Sprintf("/run/island/lane%d", index)
	}
	port, err := os.OpenFile(path, os.O_RDWR|syscall.O_NONBLOCK, 0)
	if err != nil {
		return
	}
	defer port.Close()
	if header != "" {
		if _, err := io.WriteString(port, header); err != nil {
			return
		}
	}
	c.SetDeadline(time.Now().Add(80 * time.Second))
	closed := make(chan struct{})
	go func() { defer close(closed); copySerial(port, c); port.Close() }()
	copySerial(c, port)
	c.Close()
	<-closed
}

// Parse only CONNECT and rebuild the tunnel preamble without browser
// headers. No TLS termination, login URLs, account identifiers or cookies.
func browserTarget(r io.Reader) string {
	req, err := http.ReadRequest(bufio.NewReader(io.LimitReader(r, 8192)))
	if err != nil || req.Method != "CONNECT" || req.ContentLength != 0 || len(req.TransferEncoding) != 0 {
		return ""
	}
	host, port, err := net.SplitHostPort(req.RequestURI)
	if err != nil || port != "443" || !strings.HasSuffix(host, ".google.com") && !strings.HasSuffix(host, ".gstatic.com") && !strings.HasSuffix(host, ".googleapis.com") && host != "lh3.googleusercontent.com" && host != "antigravity.google" {
		return ""
	}
	return req.RequestURI
}

func kde(action string) int {
	if os.Getuid() != 1000 || !inGuest() || !offline() || (action != "prompt" && action != "login" && action != "preflight") {
		return 70
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Minute)
	defer cancel()
	if os.Mkdir(bridgeDir, 0700) != nil {
		return 71
	}
	defer os.RemoveAll(bridgeDir)
	l, err := net.Listen("unix", bridgeDir+"/proxy")
	if err != nil {
		return 72
	}
	defer l.Close()
	var cli, browser atomic.Int32
	if action != "preflight" {
		// The preflight used the first lane on each transport.
		cli.Store(1)
		browser.Store(8)
	}
	go serve(ctx, l, func(_ context.Context, c net.Conn) {
		if n := cli.Add(1); n <= 12 {
			serialRelay(c, n, "")
		}
	})
	web, err := net.Listen("tcp4", "127.0.0.1:18983")
	if err != nil {
		return 73
	}
	defer web.Close()
	go tunnel.Serve(ctx, web, 8, func(_ context.Context, c net.Conn) {
		c.SetDeadline(time.Now().Add(4 * time.Second))
		name := browserTarget(c)
		if name == "" {
			io.WriteString(c, "HTTP/1.1 403 Forbidden\r\n\r\n")
			return
		}
		if action == "preflight" && name != "accounts.google.com:443" {
			io.WriteString(c, "HTTP/1.1 403 Forbidden\r\n\r\n")
			return
		}
		if n := browser.Add(1); n <= 48 && (action != "preflight" || n <= 8) {
			serialRelay(c, 12+n, "CONNECT "+name+" HTTP/1.1\r\nHost: "+name+"\r\n\r\n")
		}
	})
	if action == "preflight" {
		if err := sandbox(ctx, false, "fresh").Run(); err != nil {
			if e, ok := err.(*exec.ExitError); ok {
				fmt.Printf("ISLAND_ACP worker_exit=%d\n", e.ExitCode())
			}
			return 77
		}
		fmt.Println("ISLAND_ACP kde=signed-out")
		if err := sandbox(ctx, false, "tls").Run(); err != nil {
			return 78
		}
		fmt.Println("ISLAND_ACP kde=cli-tls")
		if os.Setenv("SSL_CERT_FILE", "/run/island/ca.pem") != nil {
			return 79
		}
		if !probeLane(ctx, web.Addr().String(), "tls", "accounts.google.com") {
			return 79
		}
		fmt.Println("ISLAND_ACP kde=browser-tls")
		// Only a temporary, empty profile and a fixed public text URL.
		// No sign-in surface, credential capture, page contents or screenshots.
		profile, err := os.MkdirTemp("", "island-browser-check-")
		if err != nil {
			return 80
		}
		defer os.RemoveAll(profile)
		prefs, err := os.ReadFile("/run/island/user.js")
		if err != nil || os.WriteFile(profile+"/user.js", prefs, 0600) != nil {
			return 80
		}
		probeCtx, stop := context.WithTimeout(ctx, 30*time.Second)
		defer stop()
		firefox := exec.CommandContext(probeCtx, "/usr/bin/firefox", "--headless", "--no-remote", "--profile", profile, "https://accounts.google.com/robots.txt")
		if firefox.Start() != nil {
			return 80
		}
		for browser.Load() < 2 && probeCtx.Err() == nil {
			time.Sleep(100 * time.Millisecond)
		}
		if browser.Load() >= 2 {
			time.Sleep(3 * time.Second)
		}
		stop()
		firefox.Wait()
		if browser.Load() < 2 {
			return 81
		}
		fmt.Println("ISLAND_ACP kde=firefox-connect")
		return 0
	}
	fmt.Println("ISLAND_ACP kde=ready")
	cmd := sandbox(ctx, false, action)
	cmd.Stdin, cmd.Stdout = os.Stdin, os.Stdout
	if err := cmd.Run(); err != nil {
		if cmd.ProcessState != nil {
			fmt.Printf("ISLAND_ACP worker_exit=%d\n", cmd.ProcessState.ExitCode())
		}
		return 74
	}
	if cli.Load() < 2 || cli.Load() > 12 {
		return 75
	}
	if sandbox(ctx, false, "fresh").Run() != nil {
		return 76
	}
	fmt.Println("ISLAND_ACP logout=discarded fresh=locked")
	fmt.Println("ISLAND_ACP PASS")
	return 0
}
