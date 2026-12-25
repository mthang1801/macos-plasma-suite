package sandbox

import (
	"context"
	"errors"
	"os"
	"os/exec"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/godbus/dbus/v5"
)

// Door lets the sandbox reach the password store of the bus at busAddr, and
// nothing else of it, through a proxy that listens at socket. The store is not
// read-only through it: what is inside can also make, change and delete items. It ends with ctx,
// with stop and with this process: the proxy watches a pipe whose other end only
// this process holds. gone, if not nil, is called if it ends by itself. stop
// waits for it and removes the socket.
func Door(ctx context.Context, busAddr, socket string, gone func()) (stop func(), err error) {
	if !strings.HasPrefix(busAddr, "unix:") {
		return nil, errors.New("not a bus address")
	}
	// The proxy would listen for a bus that is not there, too.
	there, err := dbus.Dial(busAddr)
	if err != nil {
		return nil, errors.New("the bus is not there")
	}
	_ = there.Close()
	_ = os.Remove(socket) // a stale one
	ours, theirs, err := os.Pipe()
	if err != nil {
		return nil, err
	}
	// Not --talk: the program that owns the name has other objects on the same
	// connection (its wallet interface, the portal's secrets, Quit). Only the
	// store's tree may be called and heard.
	const store = "org.freedesktop.secrets=*@/org/freedesktop/secrets/*"
	cmd := exec.CommandContext(ctx, fixed("xdg-dbus-proxy"), "--fd=3", busAddr, socket, "--filter", "--call="+store, "--broadcast="+store)
	cmd.Env = []string{}
	cmd.ExtraFiles = []*os.File{theirs}
	err = cmd.Start()
	theirs.Close()
	if err != nil {
		ours.Close()
		return nil, err
	}
	// It writes a byte once it listens.
	_ = ours.SetReadDeadline(time.Now().Add(5 * time.Second))
	if _, err := ours.Read(make([]byte, 1)); err != nil {
		_ = cmd.Process.Kill()
		_ = cmd.Wait()
		ours.Close()
		return nil, errors.New("the door did not open")
	}
	made, _ := os.Lstat(socket)
	var asked atomic.Bool
	over := make(chan struct{})
	go func() {
		_ = cmd.Wait()
		close(over)
		if !asked.Load() && ctx.Err() == nil && gone != nil {
			gone()
		}
	}()
	return sync.OnceFunc(func() {
		asked.Store(true)
		ours.Close() // which ends it
		select {
		case <-over:
		case <-time.After(time.Second):
			_ = cmd.Process.Kill()
			<-over
		}
		// Not one that a later door has put there.
		if now, err := os.Lstat(socket); err == nil && made != nil && os.SameFile(made, now) {
			_ = os.Remove(socket)
		}
	}), nil
}
