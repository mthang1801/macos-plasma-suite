package main

// What needs the kernel or the desktop's password store.

import (
	"crypto/pbkdf2"
	"crypto/rand"
	"crypto/sha512"
	"encoding/binary"
	"errors"
	"fmt"
	"io/fs"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"syscall"
	"time"

	"github.com/godbus/dbus/v5"
	"golang.org/x/sys/unix"
)

// onChange calls act at the first change below one of dirs (not deeper). ready,
// if set, is closed once they are watched.
func onChange(dirs []string, timeout time.Duration, ready chan<- struct{}, act func() error) error {
	fd, err := unix.InotifyInit1(unix.IN_CLOEXEC)
	if err != nil {
		return err
	}
	defer unix.Close(fd)
	const changes = unix.IN_CREATE | unix.IN_DELETE | unix.IN_MOVED_FROM | unix.IN_MOVED_TO | unix.IN_DELETE_SELF | unix.IN_MOVE_SELF
	for _, dir := range dirs {
		if _, err := unix.InotifyAddWatch(fd, dir, changes); err != nil {
			return fmt.Errorf("watch %s: %w", dir, err)
		}
	}
	if ready != nil {
		close(ready)
	}
	deadline := time.Now().Add(timeout)
	for {
		left := time.Until(deadline)
		if left <= 0 {
			return errors.New("nothing changed")
		}
		n, err := unix.Poll([]unix.PollFd{{Fd: int32(fd), Events: unix.POLLIN}}, int(left.Milliseconds())+1)
		if n > 0 {
			return act()
		}
		if err != nil && err != unix.EINTR {
			return err
		}
	}
}

const (
	keyEsc   = 1
	keyEnter = 28
)

// pressKey presses a key on a keyboard made for this one press, as root.
func pressKey(code uint16) error {
	const (
		setEvbit   = 0x40045564
		setKeybit  = 0x40045565
		devSetup   = 0x405c5503
		devCreate  = 0x5501
		devDestroy = 0x5502
		evSyn      = 0
		evKey      = 1
	)
	f, err := os.OpenFile("/dev/uinput", os.O_WRONLY, 0)
	if err != nil {
		return err
	}
	defer f.Close()
	fd := int(f.Fd())
	if err := unix.IoctlSetInt(fd, setEvbit, evKey); err != nil {
		return err
	}
	for _, key := range []int{keyEsc, keyEnter} {
		if err := unix.IoctlSetInt(fd, setKeybit, key); err != nil {
			return err
		}
	}
	// struct uinput_setup: bus, vendor, product, version, name[80], ff_effects_max.
	setup := make([]byte, 92)
	binary.NativeEndian.PutUint16(setup, 3) // USB
	copy(setup[8:], "island-trial-keyboard")
	if _, _, errno := unix.Syscall(unix.SYS_IOCTL, f.Fd(), devSetup, uintptr(unsafePointer(setup))); errno != 0 {
		return errno
	}
	if err := unix.IoctlSetInt(fd, devCreate, 0); err != nil {
		return err
	}
	defer unix.IoctlSetInt(fd, devDestroy, 0)
	time.Sleep(time.Second) // the compositor takes the new keyboard
	event := func(kind, code uint16, value int32) error {
		b := make([]byte, 24) // struct input_event with a zero time
		binary.NativeEndian.PutUint16(b[16:], kind)
		binary.NativeEndian.PutUint16(b[18:], code)
		binary.NativeEndian.PutUint32(b[20:], uint32(value))
		_, err := f.Write(b)
		return err
	}
	for _, value := range []int32{1, 0} {
		if err := errors.Join(event(evKey, code, value), event(evSyn, 0, 0)); err != nil {
			return err
		}
		time.Sleep(80 * time.Millisecond)
	}
	time.Sleep(200 * time.Millisecond)
	return nil
}

// pamHash is what kwallet's PAM module makes of a login password.
func pamHash(password string, salt []byte) []byte {
	key, err := pbkdf2.Key(sha512.New, password, salt, 50000, 56)
	if err != nil {
		panic(err)
	}
	return key
}

const (
	walletName     = "kdewallet"
	walletPassword = "island-trial" // of the wallet of this throwaway guest
	storeName      = "org.freedesktop.secrets"
	storePath      = dbus.ObjectPath("/org/freedesktop/secrets")
)

// inTrial reports the guest of the trial, or a sandbox of its tests: nowhere else
// is anything done to a password store but to ask about it.
func inTrial() bool {
	words, _ := os.ReadFile("/proc/cmdline")
	return os.Getenv("ISLAND_TRIAL_SANDBOX") == "1" || slices.Contains(strings.Fields(string(words)), "island.installed=1")
}

// wallet brings the guest's KWallet into a state: "init" and "unlock" open it
// as a login with a password does (creating it the first time), "lock" locks it,
// "status" says locked, unlocked or absent; "store" and "clear" put the item of
// the stand-in's sign-in there and take it away.
func wallet(what string) (string, error) {
	if what != "status" && !inTrial() {
		return "", errors.New("not the trial's guest: the password store is left alone")
	}
	bus, err := dbus.ConnectSessionBus()
	if err != nil {
		return "", err
	}
	defer bus.Close()
	store := bus.Object(storeName, storePath)
	status := func() string {
		var v dbus.Variant
		err := bus.Object(storeName, storePath+"/aliases/default").Call("org.freedesktop.DBus.Properties.Get", dbus.FlagNoAutoStart,
			"org.freedesktop.Secret.Collection", "Locked").Store(&v)
		if err != nil {
			return "absent"
		}
		if locked, _ := v.Value().(bool); locked {
			return "locked"
		}
		return "unlocked"
	}
	switch what {
	case "status":
		return status(), nil
	case "stop":
		return "", stopStore(bus)
	case "store", "clear":
		return "", signInItem(bus, what == "store")
	case "lock":
		var collection dbus.ObjectPath
		if err := store.Call("org.freedesktop.Secret.Service.ReadAlias", 0, "default").Store(&collection); err != nil {
			return "", err
		}
		var locked []dbus.ObjectPath
		var prompt dbus.ObjectPath
		if err := store.Call("org.freedesktop.Secret.Service.Lock", 0, []dbus.ObjectPath{collection}).Store(&locked, &prompt); err != nil {
			return "", err
		}
		return status(), nil
	case "init", "unlock":
		if err := pamOpen(bus); err != nil {
			return "", err
		}
		for range 100 {
			var collection dbus.ObjectPath
			if store.Call("org.freedesktop.Secret.Service.ReadAlias", 0, "default").Store(&collection) == nil && collection == "/" {
				_ = store.Call("org.freedesktop.Secret.Service.SetAlias", 0, "default", storePath+"/collection/"+walletName).Err
			}
			if status() == "unlocked" {
				return "unlocked", nil
			}
			time.Sleep(200 * time.Millisecond)
		}
		return status(), errors.New("the wallet did not open")
	}
	return "", errors.New("no such command")
}

// pamOpen opens the wallet as a login with a password does. KWallet's PAM module
// starts ksecretd with the hash of the password on a pipe and a socket that takes
// the session's environment; KWallet 6.30 has no call on the bus for this, and a
// ksecretd that runs already would not take the hash, so it is stopped first.
func pamOpen(bus *dbus.Conn) error {
	home, err := os.UserHomeDir()
	if err != nil {
		return err
	}
	salt := filepath.Join(home, ".local", "share", "kwalletd", walletName+".salt")
	data, err := os.ReadFile(salt)
	if errors.Is(err, fs.ErrNotExist) {
		data = make([]byte, 56)
		_, _ = rand.Read(data)
		if err = os.MkdirAll(filepath.Dir(salt), 0700); err == nil {
			err = os.WriteFile(salt, data, 0600)
		}
	}
	if err != nil {
		return err
	}
	if err := stopStore(bus); err != nil {
		return err
	}

	path := filepath.Join(os.Getenv("XDG_RUNTIME_DIR"), "island-trial-pam.socket")
	_ = os.Remove(path)
	listener, err := net.ListenUnix("unix", &net.UnixAddr{Name: path, Net: "unix"})
	if err != nil {
		return err
	}
	defer listener.Close()
	door, err := listener.File()
	if err != nil {
		return err
	}
	defer door.Close()
	// ksecretd waits in accept: the copy of the flag it shares must say so.
	if err := unix.SetNonblock(int(door.Fd()), false); err != nil {
		return err
	}
	hashOut, hashIn, err := os.Pipe()
	if err != nil {
		return err
	}
	defer hashOut.Close()
	defer hashIn.Close()
	// What it says is part of the evidence.
	said, err := os.OpenFile(filepath.Join(home, "ksecretd.log"), os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0600)
	if err != nil {
		return err
	}
	defer said.Close()
	cmd := exec.Command("/usr/bin/ksecretd", "--pam-login", "3", "4")
	cmd.ExtraFiles = []*os.File{hashOut, door}
	cmd.Env = append(os.Environ(), "PAM_KWALLET5_LOGIN="+path)
	cmd.Stdout, cmd.Stderr = said, said
	cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	if err := cmd.Start(); err != nil {
		return err
	}
	defer cmd.Process.Release()
	// As pam_kwallet_init does, and before the hash, so that it waits for both.
	environment, err := net.Dial("unix", path)
	if err != nil {
		return err
	}
	_, err = fmt.Fprintln(environment, strings.Join(os.Environ(), "\n"))
	if err = errors.Join(err, environment.Close()); err != nil {
		return err
	}
	_, err = hashIn.Write(pamHash(walletPassword, data))
	return err
}

// stopStore ends the programs that hold the password store's names, and waits
// until the names are free.
func stopStore(bus *dbus.Conn) error {
	names := []string{storeName, "org.kde.secretservicecompat", "org.kde.kwalletd6"}
	for attempt := range 100 {
		held := false
		for _, name := range names {
			var pid uint32
			if bus.BusObject().Call("org.freedesktop.DBus.GetConnectionUnixProcessID", 0, name).Store(&pid) != nil {
				continue
			}
			held = true
			signal := syscall.SIGTERM
			if attempt > 50 {
				signal = syscall.SIGKILL
			}
			if attempt%50 == 0 || attempt == 51 {
				_ = syscall.Kill(int(pid), signal)
			}
		}
		if !held {
			return nil
		}
		time.Sleep(100 * time.Millisecond)
	}
	return errors.New("the password store would not stop")
}
