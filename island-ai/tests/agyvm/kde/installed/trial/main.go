// Command trial is the hand of the VM trial of the installed product, inside the
// guest. The product has no part of it and no code for it.
//
//	trial serve                  takes commands for the driver widgets and
//	                             records the helper's notifications
//	trial ui [--on NAME|--all] [--timeout S] OP [key=value...]
//	trial notified               the notifications of "Island AI" so far
//	trial secret init|lock|unlock|status|store|clear|stop
//	trial fakestore              a password store of its own, for rehearsal
//	trial key esc|enter          a key press of a keyboard of its own (root)
//	trial notifyd                a notification server, for rehearse.sh
//	trial dns ADDRESS IP         a name server: every name is at IP
//	trial upstream ADDRESS       answers PING with PONG: a Google host's stand-in
//	trial watch --signal int|stop|kill --group PGID|--pid PID [--timeout S] FOLDER...
//	                             signals the group or process at the first change
package main

import (
	"errors"
	"flag"
	"fmt"
	"io"
	"net"
	"net/netip"
	"os"
	"strconv"
	"syscall"
	"time"

	"github.com/godbus/dbus/v5"
)

func main() { os.Exit(run(os.Args[1:], os.Stdout, os.Stderr)) }

func run(args []string, out, errs io.Writer) int {
	if len(args) == 0 {
		fmt.Fprintln(errs, "usage: trial serve|ui|notified|secret|key|upstream|watch")
		return 2
	}
	err := func() error {
		switch args[0] {
		case "serve", "notifyd", "fakestore":
			if !inTrial() {
				return errors.New("not the trial's guest: no service started")
			}
		}
		switch args[0] {
		case "serve":
			return serve()
		case "fakestore":
			bus, err := dbus.ConnectSessionBus()
			if err != nil {
				return err
			}
			defer bus.Close()
			if _, err := newStore(bus); err != nil {
				return err
			}
			<-bus.Context().Done()
			return nil
		case "notifyd":
			bus, err := dbus.ConnectSessionBus()
			if err != nil {
				return err
			}
			defer bus.Close()
			if _, err := newNotifier(bus); err != nil {
				return err
			}
			<-bus.Context().Done()
			return nil
		case "dns":
			addr, err := netip.ParseAddr(args[2])
			if err != nil {
				return err
			}
			c, err := net.ListenPacket("udp4", args[1])
			if err != nil {
				return err
			}
			nameServer(c, addr)
			return nil
		case "upstream":
			l, err := net.Listen("tcp4", args[1])
			if err != nil {
				return err
			}
			upstream(l)
			return nil
		case "key":
			code, ok := map[string]uint16{"esc": keyEsc, "enter": keyEnter}[args[1]]
			if !ok {
				return errors.New("no such key")
			}
			return pressKey(code)
		case "secret":
			said, err := wallet(args[1])
			if said != "" {
				fmt.Fprintln(out, said)
			}
			return err
		case "watch":
			f := flag.NewFlagSet("watch", flag.ContinueOnError)
			name := f.String("signal", "kill", "int, stop or kill")
			pid := f.Int("pid", 0, "one process")
			group := f.Int("group", 0, "process group")
			timeout := f.Int("timeout", 60, "seconds")
			if err := f.Parse(args[1:]); err != nil {
				return err
			}
			signal, ok := map[string]syscall.Signal{"int": syscall.SIGINT, "stop": syscall.SIGSTOP, "kill": syscall.SIGKILL}[*name]
			target := *pid
			if *group > 1 && *pid == 0 {
				target = -*group
			} else if *pid <= 1 || *group != 0 {
				target = 0
			}
			if !ok || target == 0 || f.NArg() == 0 {
				return errors.New("watch needs --signal int|stop|kill, --group or --pid and folders")
			}
			return onChange(f.Args(), time.Duration(*timeout)*time.Second, nil, func() error { return syscall.Kill(target, signal) })
		}
		bus, err := dbus.ConnectSessionBus()
		if err != nil {
			return err
		}
		defer bus.Close()
		switch args[0] {
		case "notified":
			var said string
			if err := bus.Object(busName, busPath).Call(busName+".Notified", 0).Store(&said); err != nil {
				return err
			}
			fmt.Fprintln(out, said)
			return nil
		case "ui":
			target, timeout, rest := "", 20*time.Second, args[1:]
			for len(rest) > 1 {
				if rest[0] == "--on" {
					target, rest = rest[1], rest[2:]
				} else if rest[0] == "--all" {
					target, rest = "*", rest[1:]
				} else if rest[0] == "--timeout" {
					seconds, err := strconv.Atoi(rest[1])
					if err != nil {
						return err
					}
					timeout, rest = time.Duration(seconds)*time.Second, rest[2:]
				} else {
					break
				}
			}
			if len(rest) == 1 && rest[0] == "--all" {
				return errors.New("no command")
			}
			said, err := runUI(bus, target, timeout, rest)
			if said != "" {
				fmt.Fprintln(out, said)
			}
			return err
		}
		return errors.New("no such command")
	}()
	if err != nil {
		fmt.Fprintln(errs, "trial:", err)
		return 1
	}
	return 0
}
