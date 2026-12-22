package main

import (
	"bufio"
	"context"
	"crypto/tls"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"sync/atomic"
	"syscall"
	"time"
)

// The guest has no NIC. Each connection consumes one pre-opened, single-use
// virtio serial lane to the restricted host bridge. No guest route or DNS.
func runLink() error {
	data, err := os.ReadFile("/link-mode")
	mode := string(data)
	if err != nil || !offline() || (mode != "fixture" && mode != "tls" && mode != "login" && mode != "prompt") {
		return errors.New("invalid guest")
	}
	if err := prepareGroups(); err != nil {
		return err
	}
	if os.Mkdir(bridgeDir, 0700) != nil || os.Chown(bridgeDir, 1000, 1000) != nil {
		return errors.New("private link")
	}
	l, err := net.Listen("unix", bridgeDir+"/proxy")
	if err != nil {
		return err
	}
	defer l.Close()
	if os.Chown(bridgeDir+"/proxy", 1000, 1000) != nil {
		return errors.New("link ownership")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 9*time.Minute)
	defer cancel()
	var used atomic.Int32
	done := make(chan error, 1)
	go func() {
		done <- serve(ctx, l, func(parent context.Context, c net.Conn) {
			i := used.Add(1)
			if i > 12 {
				return
			}
			serialRelay(c, i, "")
		})
	}()
	cmd := sandbox(ctx, false, mode)
	cmd.Stdout = os.Stdout
	if mode == "login" || mode == "prompt" || mode == "fixture" {
		term, err := os.OpenFile("/dev/ttyS1", os.O_RDWR|syscall.O_NOCTTY, 0)
		if err != nil {
			return errors.New("private terminal unavailable")
		}
		defer term.Close()
		cmd.Stdin = term
	}
	if err := startIn(cmd, "worker"); err != nil {
		return err
	}
	err = cmd.Wait()
	cancel()
	serverErr := <-done
	fmt.Printf("ISLAND_ACP lanes=%d\n", used.Load())
	if err != nil {
		return err
	}
	if serverErr != nil || used.Load() < 1 || used.Load() > 12 {
		return errors.New("transport")
	}
	if mode == "login" || mode == "prompt" {
		// A local logout drops the entire tmpfs and its ACLs with the worker.
		// A new namespace receives neither that profile nor a serial link.
		freshCtx, stop := context.WithTimeout(context.Background(), 15*time.Second)
		defer stop()
		next := sandbox(freshCtx, false, "fresh")
		if err := startIn(next, "worker"); err != nil {
			return err
		}
		if err := next.Wait(); err != nil {
			return err
		}
		fmt.Println("ISLAND_ACP logout=discarded fresh=locked")
	}
	fmt.Printf("ISLAND_ACP link=%s verified\n", mode)
	return nil
}

func linkCheck(mode string, args []string) int {
	limit := 9 * time.Minute
	if mode == "manual" || mode == "media" {
		limit = 40 * time.Minute
	}
	ctx, cancel := context.WithTimeout(context.Background(), limit)
	defer cancel()
	l, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return 30
	}
	done := make(chan error, 1)
	go func() {
		done <- serve(ctx, l, func(parent context.Context, c net.Conn) {
			up, err := new(net.Dialer).DialContext(parent, "unix", "/link/proxy")
			if err != nil {
				return
			}
			defer up.Close()
			if mode != "manual" && mode != "media" {
				c.SetDeadline(time.Now().Add(80 * time.Second))
			} else {
				deadline, _ := parent.Deadline()
				c.SetDeadline(deadline)
				up.SetDeadline(deadline)
			}
			closed := make(chan struct{})
			go func() { defer close(closed); io.Copy(up, c); up.Close() }()
			io.Copy(c, up)
			c.Close()
			<-closed
		})
	}()
	defer func() { cancel(); <-done }()
	addr := l.Addr().String()
	if mode == "login" || mode == "prompt" || mode == "manual" || mode == "media" {
		return personal(ctx, addr, args, mode)
	}
	if mode == "fixture" {
		if !setupTerminal() {
			return 40
		}
		fmt.Println("ISLAND_ACP terminal=private echo=off")
	}
	if !probeLane(ctx, addr, mode, "oauth2.googleapis.com") {
		return 32
	}
	if mode == "fixture" && !probeLane(ctx, addr, mode, "example.invalid") {
		return 33
	}
	return 0
}

func probeLane(ctx context.Context, addr, mode, host string) bool {
	c, err := net.DialTimeout("tcp4", addr, 2*time.Second)
	if err != nil {
		return false
	}
	defer c.Close()
	c.SetDeadline(time.Now().Add(10 * time.Second))
	fmt.Fprintf(c, "CONNECT %s:443 HTTP/1.1\r\nHost: %s:443\r\n\r\n", host, host)
	r := bufio.NewReaderSize(c, 4096)
	line, err := r.ReadString('\n')
	if err != nil {
		return false
	}
	if host == "example.invalid" {
		return line == "HTTP/1.1 403 Forbidden\r\n"
	}
	if line != "HTTP/1.1 200 Connection Established\r\n" {
		return false
	}
	if line, err := r.ReadString('\n'); err != nil || line != "\r\n" {
		return false
	}
	if mode == "fixture" {
		io.WriteString(c, "ping")
		var b [4]byte
		_, err = io.ReadFull(r, b[:])
		return err == nil && string(b[:]) == "pong"
	}
	if os.Args[0] != kdeRunner && os.Setenv("SSL_CERT_FILE", "/ca.pem") != nil {
		return false
	}
	fmt.Println("ISLAND_ACP probe=connected")
	client := tls.Client(c, &tls.Config{ServerName: host, MinVersion: tls.VersionTLS12})
	defer client.Close()
	if err := client.HandshakeContext(ctx); err != nil {
		var ne net.Error
		var ce *tls.CertificateVerificationError
		switch {
		case errors.As(err, &ce):
			fmt.Println("ISLAND_ACP probe=certificate")
		case errors.As(err, &ne) && ne.Timeout():
			fmt.Println("ISLAND_ACP probe=timeout")
		default:
			fmt.Println("ISLAND_ACP probe=interrupted")
		}
		return false
	}
	return true
}
