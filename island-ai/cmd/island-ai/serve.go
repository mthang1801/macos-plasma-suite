package main

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"os/signal"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/godbus/dbus/v5"
	"golang.org/x/sys/unix"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/broker"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/sandbox"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/tunnel"
)

const (
	// With less memory than this free the CLI is not started.
	minMemory     = 3 << 29 // 1.5 GiB
	memoryNotice  = "Máy đang thiếu bộ nhớ, chưa mở được Gemini."
	missingNotice = "Chưa tìm thấy agy. Chạy lại scripts/setup-island-ai.sh."
	homeNotice    = "Thư mục riêng của Gemini không an toàn."
	caNotice      = "Không tìm thấy chứng chỉ của hệ thống."
	busyNotice    = "Máy đang bận, chưa kiểm tra xong agy. Thử lại sau."
)

// certificates finds the system's; a test has none to rely on.
var certificates = sandbox.CA

var memoryAvailable = func() (uint64, error) {
	f, err := os.Open("/proc/meminfo")
	if err != nil {
		return 0, err
	}
	defer f.Close()
	return parseMemInfo(f)
}

// afterOpen lets a test replace the CLI once it is open, as an update may.
var afterOpen = func() {}

// parseMemInfo returns MemAvailable in bytes.
func parseMemInfo(r io.Reader) (uint64, error) {
	for s := bufio.NewScanner(r); s.Scan(); {
		if f := strings.Fields(s.Text()); len(f) == 3 && f[0] == "MemAvailable:" && f[2] == "kB" {
			kb, err := strconv.ParseUint(f[1], 10, 54)
			return kb << 10, err
		}
	}
	return 0, errors.New("no MemAvailable")
}

type helper struct {
	state   string // $XDG_STATE_HOME
	runtime string // $XDG_RUNTIME_DIR
	bus     string // the address of the session bus
	log     func(line string)
}

// newHelper takes the folders from the environment. Lines of log are fixed
// words: nothing of a conversation, a file or a path.
func newHelper(errs io.Writer) (*helper, error) {
	var mu sync.Mutex
	h := &helper{state: os.Getenv("XDG_STATE_HOME"), runtime: os.Getenv("XDG_RUNTIME_DIR"), bus: os.Getenv("DBUS_SESSION_BUS_ADDRESS"),
		log: func(line string) {
			mu.Lock()
			defer mu.Unlock()
			fmt.Fprintln(errs, line)
		}}
	if !filepath.IsAbs(h.state) {
		h.state = filepath.Join(os.Getenv("HOME"), ".local", "state")
	}
	if !filepath.IsAbs(h.state) || !filepath.IsAbs(h.runtime) {
		return nil, errors.New("no folders")
	}
	if h.bus == "" {
		h.bus = "unix:path=" + filepath.Join(h.runtime, "bus")
	}
	return h, nil
}

func (h *helper) file(name string) string { return filepath.Join(h.state, "island-ai", name) }

func serve(errs io.Writer) int {
	syscall.Umask(0077)
	signal.Ignore(syscall.SIGPIPE)
	h, err := newHelper(errs)
	if err != nil {
		fmt.Fprintln(errs, "failed=folders")
		return 78
	}
	bus, err := dbus.Connect(h.bus)
	if err != nil {
		h.log("failed=bus")
		return 69
	}
	defer bus.Close()
	ctx, stop := broker.SignalContext()
	defer stop()
	var checkUpdate func(context.Context) (string, string)
	// Test helper processes set ISLAND_AI_TEST_MAIN and must never hit external hosts.
	if os.Getenv("ISLAND_AI_TEST_MAIN") == "" {
		updater := &cliUpdater{
			state:  h.state,
			goos:   runtime.GOOS,
			goarch: runtime.GOARCH,
			now:    time.Now,
			log:    h.log,
			passed: h.passed,
		}
		checkUpdate = updater.check
	}
	// Owner is left to the broker: only plasmashell may call.
	return broker.New(bus, broker.Config{
		BusName:      broker.Name,
		StateDir:     h.state,
		RuntimeDir:   h.runtime,
		ReleaseAfter: broker.ReleaseAfter,
		Log:          h.log,
		Start:        h.start,
		Desktop:      &broker.Desktop{Forget: h.forget, SignIn: h.signIn, Clean: h.clean, CheckUpdate: checkUpdate},
	}).Serve(ctx)
}

// program opens the CLI that setup named and finds what its sandbox needs. The
// word says what is missing.
func (h *helper) program() (sandbox.Paths, *os.File, string) {
	var p sandbox.Paths
	name, err := os.ReadFile(h.file("agy.path"))
	if err != nil {
		return p, nil, "agy-missing"
	}
	p.Agy = strings.TrimSpace(string(name))
	agy, err := sandbox.OpenAgy(p.Agy)
	var unfit *sandbox.CheckError
	switch {
	case errors.As(err, &unfit):
		return p, nil, unfit.Word
	case err != nil:
		return p, nil, "agy-missing"
	}
	p.AgyFile = agy
	afterOpen()
	if p.CA, err = certificates(); err != nil {
		agy.Close()
		return p, nil, "ca"
	}
	if p.Self, err = os.Executable(); err != nil {
		agy.Close()
		return p, nil, "start"
	}
	return p, agy, ""
}

// keep stores what the last check found, "ok" or the word of its failure.
func (h *helper) keep(word, id string) {
	path := h.file("agy.check")
	f, err := os.CreateTemp(filepath.Dir(path), "agy.check-")
	if err == nil {
		_, werr := f.WriteString(word + " " + id + "\n")
		if err = errors.Join(werr, f.Close()); err == nil {
			err = os.Rename(f.Name(), path)
		}
		if err != nil {
			_ = os.Remove(f.Name())
		}
	}
	if err != nil {
		h.log("check-not-kept") // it is done again next time
	}
}

// passed is the id of the CLI that passed last, "" if the last check did not.
func (h *helper) passed() string {
	kept, _ := os.ReadFile(h.file("agy.check"))
	id, ok := strings.CutPrefix(strings.TrimSpace(string(kept)), "ok ")
	if !ok {
		return ""
	}
	return id
}

// verify checks p's CLI if it has changed since it last passed.
func (h *helper) verify(ctx context.Context, p sandbox.Paths, last string) (id string, err error) {
	id, err = sandbox.Verify(ctx, p, last)
	var failed *sandbox.CheckError
	switch {
	case errors.As(err, &failed):
		// Out of time is not the CLI's fault: it is checked again next time.
		if failed.Word != "timeout" {
			h.keep(failed.Word, id)
		}
		h.log("check=" + failed.Word)
	case err == nil && id != last:
		h.keep("ok", id)
		h.log("check=ok")
	}
	return id, err
}

func locked(word, notice string) *broker.Refused {
	return &broker.Refused{Word: word, Notice: notice, Lock: true}
}

func checkNotice(version string) string {
	if version != "" {
		version += " "
	}
	return "agy " + version + "chưa dùng được với Island."
}

// slow counts the checks of one file, told by its id with the stamp, that did
// not end in time one after another. The supervisor starts one run at a time.
var slow struct {
	id    string
	times int
}

// checked opens the CLI and checks it if it has changed. An update that comes
// between the two is met by opening the new one, once. A check that does not end
// in time locks nothing, unless it is the third in a row for the same file: that
// CLI does not answer, and each message would wait for it again. The count then
// starts anew, for "Thử lại". The caller closes agy.
func (h *helper) checked(ctx context.Context) (p sandbox.Paths, agy *os.File, err error) {
	checking.Lock()
	defer checking.Unlock()
	busy := &broker.Refused{Word: "timeout", Notice: busyNotice} // nothing is locked
	for again := false; ; again = true {
		p, agy, word := h.program()
		switch word {
		case "":
		case "agy-missing":
			return p, nil, h.refuse(locked(word, missingNotice))
		case "ca":
			return p, nil, h.refuse(locked(word, caNotice))
		default:
			return p, nil, h.refuse(locked("check", checkNotice("")))
		}
		p.Home = h.file("cli")
		if sandbox.CheckHome(p.Home) != nil {
			agy.Close()
			return p, nil, h.refuse(locked("home", homeNotice))
		}
		id, err := h.verify(ctx, p, h.passed())
		if !again && (errors.Is(err, sandbox.ErrReplaced) || err == nil && sandbox.Replaced(agy, p.Agy)) {
			agy.Close()
			continue
		}
		var failed *sandbox.CheckError
		late := errors.As(err, &failed) && failed.Word == "timeout"
		if !late || id != slow.id {
			slow.id, slow.times = id, 0
		}
		if err == nil {
			return p, agy, nil
		}
		agy.Close()
		if late {
			if slow.times++; slow.times < 3 {
				return p, nil, h.refuse(busy)
			}
			slow.times = 0
		}
		switch {
		case errors.Is(err, sandbox.ErrReplaced):
			return p, nil, h.refuse(busy)
		case failed != nil:
			refused := locked("check", checkNotice(sandbox.Version(id)))
			refused.Version = sandbox.Version(id)
			return p, nil, h.refuse(refused)
		}
		return p, nil, err
	}
}

// start is the broker's Start: a sandbox with the CLI, the proxy that is its
// way out and the door to the password store. All of it lasts as long as the run.
func (h *helper) start(ctx context.Context, model, effort string) (run *broker.Run, err error) {
	if free, err := memoryAvailable(); err == nil && free < minMemory {
		h.log("refused=memory")
		return nil, &broker.Refused{Word: "memory", Notice: memoryNotice}
	}
	p, agy, err := h.checked(ctx)
	if err != nil {
		return nil, err
	}
	defer agy.Close()

	var undo []func()
	end := func() {
		for i := len(undo) - 1; i >= 0; i-- {
			undo[i]()
		}
	}
	defer func() {
		if run == nil {
			h.log("failed=start")
			end()
		}
	}()
	ctx, cancel := context.WithCancel(ctx)
	undo = append(undo, cancel)
	if p.Egress, err = sandbox.Egress(h.runtime); err != nil {
		return nil, err
	}
	undo = append(undo, func() { _ = os.RemoveAll(p.Egress) })
	stopProxy, err := h.proxy(ctx, filepath.Join(p.Egress, "proxy"))
	if err != nil {
		return nil, err
	}
	undo = append(undo, stopProxy)
	// One door for each run: it is there only while a CLI is, and a lost one
	// takes its run with it, so nothing has to start it again.
	closeDoor, err := sandbox.Door(ctx, h.bus, filepath.Join(p.Egress, "bus"), func() {
		h.log("door-lost")
		cancel()
	})
	if err != nil {
		return nil, err
	}
	undo = append(undo, closeDoor)

	pair, err := unix.Socketpair(unix.AF_UNIX, unix.SOCK_STREAM|unix.SOCK_CLOEXEC, 0)
	if err != nil {
		return nil, err
	}
	// Without this, Close would not free a read or a write that waits.
	_ = unix.SetNonblock(pair[0], true)
	pipe, child := os.NewFile(uintptr(pair[0]), "ui"), os.NewFile(uintptr(pair[1]), "worker")
	defer child.Close()
	cmd := sandbox.Command(ctx, p, true, "worker", "run", model, effort)
	cmd.Stdin, cmd.Stdout = child, child
	if err := cmd.Start(); err != nil {
		pipe.Close()
		return nil, err
	}
	return &broker.Run{Pipe: pipe, Wait: func() error {
		defer end()
		return cmd.Wait()
	}}, nil
}

func (h *helper) refuse(r *broker.Refused) error {
	h.log("refused=" + r.Word)
	return r
}

// proxy serves the way out at socket until stop or the end of ctx.
func (h *helper) proxy(ctx context.Context, socket string) (stop func(), err error) {
	l, err := net.Listen("unix", socket)
	if err != nil {
		return nil, err
	}
	ctx, cancel := context.WithCancel(ctx)
	over := make(chan struct{})
	go func() {
		defer close(over)
		_ = tunnel.Serve(ctx, l, tunnel.Slots, func(ctx context.Context, c net.Conn) {
			if reason := tunnel.Channel(ctx, c, h.log); reason != "" {
				h.log("tunnel=" + reason)
			}
		})
	}()
	return func() { cancel(); <-over }, nil
}

// check checks the CLI that setup named, whatever was found before, and prints
// "ok VERSION", "ok" if it tells none, or "failed WORD".
func check(out io.Writer) int {
	syscall.Umask(0077)
	h, err := newHelper(io.Discard)
	word := "folders"
	var id string
	if err == nil {
		var p sandbox.Paths
		var agy *os.File
		if p, agy, word = h.program(); word == "" {
			defer agy.Close()
			ctx, stop := broker.SignalContext()
			defer stop()
			id, err = h.verify(ctx, p, "")
			var failed *sandbox.CheckError
			switch {
			case errors.As(err, &failed):
				word = failed.Word
			case err != nil:
				word = "start"
			}
		}
	}
	if word != "" {
		fmt.Fprintln(out, "failed "+word)
		return 1
	}
	fmt.Fprintln(out, strings.TrimSpace("ok "+sandbox.Version(id)))
	return 0
}
