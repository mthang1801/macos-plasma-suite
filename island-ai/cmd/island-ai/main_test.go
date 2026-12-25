package main

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"

	"github.com/godbus/dbus/v5"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/broker"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/sandbox"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/sandboxtest"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/worker"
)

// The test program is the program: in the sandbox, as the service and as the
// stand-in for agy.
func TestMain(m *testing.M) {
	switch os.Args[0] {
	case sandbox.Program:
		// Without the runtime's last steps, as in sandboxtest.RunAgy.
		syscall.Exit(run(os.Args[1:], os.Stdout, os.Stderr))
	case sandbox.Agy:
		sandboxtest.RunAgy()
	}
	// A helper that ran agy on the host, outside the sandbox, is noted too.
	if sandboxtest.Standin() {
		sandboxtest.RunAgy()
	}
	if os.Getenv("ISLAND_AI_TEST_MAIN") != "" {
		if v := os.Getenv("ISLAND_AI_TEST_MEMORY"); v != "" {
			free, _ := strconv.ParseUint(v, 10, 64)
			memoryAvailable = func() (uint64, error) { return free, nil }
		}
		if d, err := time.ParseDuration(os.Getenv("ISLAND_AI_TEST_CHECK_LIMIT")); err == nil {
			sandbox.CheckLimit = d
		}
		// An update that comes just when the CLI has been opened, once.
		if update := os.Getenv("ISLAND_AI_TEST_UPDATE"); update != "" {
			agy := os.Getenv("ISLAND_AI_TEST_AGY")
			afterOpen = sync.OnceFunc(func() { _ = os.Rename(update, agy) })
		}
		if ca := os.Getenv("ISLAND_AI_TEST_CA"); ca != "" {
			certificates = func() (string, error) { return ca, nil }
		}
		os.Exit(run(os.Args[1:], os.Stdout, os.Stderr))
	}
	os.Exit(m.Run())
}

type buffer struct {
	sync.Mutex
	b bytes.Buffer
}

func (b *buffer) Write(p []byte) (int, error) {
	b.Lock()
	defer b.Unlock()
	return b.b.Write(p)
}

func (b *buffer) String() string {
	b.Lock()
	defer b.Unlock()
	return b.b.String()
}

// island is a desktop of the test's own: folders, a bus with a password store
// and a plasmashell, and an agy for the helper to run.
type island struct {
	dir, bus, agy string
	shell         *dbus.Conn
	log           *buffer
	env           []string
}

func newIsland(t *testing.T, mode string) *island {
	t.Helper()
	sandboxtest.Require(t)
	dir, err := os.MkdirTemp("", "island")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.RemoveAll(dir) })
	i := &island{dir: dir, bus: sandboxtest.Bus(t), log: &buffer{}}
	sandboxtest.Own(t, i.bus, "org.freedesktop.secrets")
	i.shell = sandboxtest.Own(t, i.bus, "org.kde.plasmashell")
	for _, d := range []string{"home", "run", "state/island-ai"} {
		if err := os.MkdirAll(filepath.Join(dir, d), 0700); err != nil {
			t.Fatal(err)
		}
	}
	i.env = []string{"ISLAND_AI_TEST_MAIN=1", "PATH=/usr/bin", "HOME=" + i.path("home"),
		"XDG_STATE_HOME=" + i.path("state"), "XDG_RUNTIME_DIR=" + i.path("run"), "DBUS_SESSION_BUS_ADDRESS=" + i.bus,
		"ISLAND_AI_TEST_CA=" + i.path("ca.pem"), "GORACE=atexit_sleep_ms=0"}
	if err := os.WriteFile(i.path("ca.pem"), []byte("certificates"), 0644); err != nil {
		t.Fatal(err)
	}
	i.agy = i.path("agy")
	i.put(t, mode)
	if err := os.WriteFile(i.path("state/island-ai/agy.path"), []byte(i.agy+"\n"), 0600); err != nil {
		t.Fatal(err)
	}
	return i
}

func (i *island) path(name string) string { return filepath.Join(i.dir, name) }

// put installs a fake agy of mode, as an update would.
func (i *island) put(t *testing.T, mode string) {
	t.Helper()
	if err := os.Rename(sandboxtest.Agy(t, i.dir, mode), i.agy); err != nil {
		t.Fatal(err)
	}
}

func (i *island) command(args ...string) *exec.Cmd {
	cmd := exec.Command(os.Args[0], args...)
	cmd.Env = i.env
	return cmd
}

type service struct {
	cmd  *exec.Cmd
	over chan struct{}
	code int
}

func (i *island) serve(t *testing.T) *service {
	t.Helper()
	s := &service{cmd: i.command("serve"), over: make(chan struct{})}
	s.cmd.Stdout, s.cmd.Stderr = i.log, i.log
	if err := s.cmd.Start(); err != nil {
		t.Fatal(err)
	}
	go func() {
		_ = s.cmd.Wait()
		s.code = s.cmd.ProcessState.ExitCode()
		close(s.over)
	}()
	t.Cleanup(func() { s.stop(t) })
	i.until(t, "the name is not owned", func() bool {
		var owned bool
		_ = i.shell.BusObject().Call("org.freedesktop.DBus.NameHasOwner", 0, broker.Name).Store(&owned)
		return owned
	})
	return s
}

// stop ends the service as systemd does and returns its exit code.
func (s *service) stop(t *testing.T) int {
	t.Helper()
	_ = s.cmd.Process.Signal(syscall.SIGTERM)
	select {
	case <-s.over:
	case <-time.After(10 * time.Second):
		t.Error("SIGTERM does not end the service")
		_ = s.cmd.Process.Kill()
		<-s.over
	}
	return s.code
}

func (i *island) until(t *testing.T, what string, done func() bool) {
	t.Helper()
	for deadline := time.Now().Add(20 * time.Second); !done(); time.Sleep(10 * time.Millisecond) {
		if time.Now().After(deadline) {
			t.Fatal(what, "\n", i.log.String())
		}
	}
}

func (i *island) call(request string) (string, error) {
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	var reply string
	err := i.shell.Object(broker.Name, "/Chat").CallWithContext(ctx, broker.Name+".Dispatch", 0, request).Store(&reply)
	return reply, err
}

type view struct {
	State, Lock string
	raw         string
}

func (i *island) view(t *testing.T) view {
	t.Helper()
	raw, err := i.call("poll:0:0")
	if err != nil {
		t.Fatal(err, "\n", i.log.String())
	}
	v := view{raw: raw}
	if err := json.Unmarshal([]byte(raw), &v); err != nil {
		t.Fatal(err, raw)
	}
	return v
}

// see waits until the view is as wanted.
func (i *island) see(t *testing.T, what string, want func(view) bool) view {
	t.Helper()
	var v view
	for deadline := time.Now().Add(20 * time.Second); ; time.Sleep(10 * time.Millisecond) {
		if v = i.view(t); want(v) {
			return v
		}
		if time.Now().After(deadline) {
			t.Fatal(what, ": ", v.raw, "\n", i.log.String())
		}
	}
}

func (i *island) ask(t *testing.T, text string) view {
	t.Helper()
	if _, err := i.call("send:" + text); err != nil {
		t.Fatal(err, "\n", i.log.String())
	}
	return i.see(t, "no answer", func(v view) bool { return v.State == "ready" && strings.Contains(v.raw, "Đáp: "+text) })
}

// own names a file of this island as a sandbox's mounts and a command line
// both show it.
func (i *island) own(name string) string { return filepath.Base(i.dir) + "/" + name }

// sandboxes are the processes of the running sandbox.
func (i *island) sandboxes() []int { return sandboxtest.Running(i.own("state/island-ai/cli")) }

func (i *island) egress() string { return i.path("run/island-ai/egress") }

// A turn goes through the whole of it, and nothing of its text is in the log.
func TestLogHasNoContent(t *testing.T) {
	i := newIsland(t, "")
	service := i.serve(t)
	// Only the desktop's shell is answered.
	var reply string
	err := sandboxtest.Own(t, i.bus, "").Object(broker.Name, "/Chat").Call(broker.Name+".Dispatch", 0, "poll:0:0").Store(&reply)
	if err == nil || err.Error() != "org.freedesktop.DBus.Error.AccessDenied" {
		t.Fatal("another program is answered:", err, reply)
	}
	at := time.Now()
	i.ask(t, "MARKED-SECRET-WORDS")
	t.Log("from the message to its answer", time.Since(at))
	// The CLI had it, in its own home, which holds what Island set.
	if said, err := os.ReadFile(i.path("state/island-ai/cli/said")); err != nil || !strings.Contains(string(said), "MARKED") {
		t.Fatal(err, string(said))
	}
	settings, err := os.ReadFile(i.path("state/island-ai/cli/.gemini/island/settings.json"))
	if err != nil || !strings.Contains(string(settings), `"useG1Credits":false`) {
		t.Fatal(err, string(settings))
	}
	// Its way out is the proxy, which refused a host that is not on the list
	// and did not write its name down.
	if answer, err := os.ReadFile(i.path("state/island-ai/cli/proxy")); err != nil || !strings.HasPrefix(string(answer), "HTTP/1.1 403") {
		t.Fatal("no way out:", err, string(answer))
	}
	// Both sockets are there while the CLI runs, and only they.
	entries, err := os.ReadDir(i.egress())
	if err != nil || len(entries) != 2 || entries[0].Name() != "bus" || entries[1].Name() != "proxy" {
		t.Fatal(entries, err)
	}
	for _, name := range []string{"status", "statm"} {
		data, _ := os.ReadFile("/proc/" + strconv.Itoa(service.cmd.Process.Pid) + "/" + name)
		for _, line := range strings.Split(string(data), "\n") {
			if strings.HasPrefix(line, "VmRSS") {
				t.Log("the helper with a run:", line)
			}
		}
	}
	// A changed file of settings is put right before the next start.
	if err := os.WriteFile(i.path("state/island-ai/cli/.gemini/island/settings.json"), []byte(`{"useG1Credits":true}`), 0600); err != nil {
		t.Fatal(err)
	}
	if code := service.stop(t); code != 0 {
		t.Fatal("exit", code)
	}
	if _, err := os.Lstat(i.egress()); !os.IsNotExist(err) {
		t.Fatal("the sockets stay:", err)
	}
	service = i.serve(t)
	i.ask(t, "MARKED-again")
	if settings, err = os.ReadFile(i.path("state/island-ai/cli/.gemini/island/settings.json")); err != nil || !strings.Contains(string(settings), `"useG1Credits":false`) {
		t.Fatal("not put right:", err, string(settings))
	}
	service.stop(t)
	log := i.log.String()
	t.Log("the log:\n" + log)
	for _, secret := range []string{"MARKED", "Đáp", "SECRET", "refused.example", i.dir} {
		if strings.Contains(log, secret) {
			t.Error("the log holds", secret)
		}
	}
	if !strings.Contains(log, "tunnel=policy") {
		t.Error("the refused connection is not logged")
	}
	if !strings.Contains(log, "turn tools=1 kind=read asked=0") {
		t.Error("the tools of the turn are not logged")
	}
}

// The door is part of the run: without it the CLI is stopped and the run is
// lost; the next message gets a new one.
func TestDoorGoneStopsWorker(t *testing.T) {
	i := newIsland(t, "")
	i.serve(t)
	i.ask(t, "một")
	doors := sandboxtest.Running(filepath.Join(i.egress(), "bus"))
	if len(doors) != 1 || len(i.sandboxes()) == 0 {
		t.Fatal("doors", doors, "sandbox", i.sandboxes())
	}
	_ = syscall.Kill(doors[0], syscall.SIGKILL)
	i.until(t, "the sandbox stays without its door", func() bool { return len(i.sandboxes()) == 0 })
	i.see(t, "the run is not over", func(v view) bool { return v.State == "idle" })
	i.ask(t, "hai")
	// Three losses in a minute stop it, as with any death of the CLI.
	for range 2 {
		for _, pid := range sandboxtest.Running(filepath.Join(i.egress(), "bus")) {
			_ = syscall.Kill(pid, syscall.SIGKILL)
		}
		v := i.see(t, "the run is not over", func(v view) bool { return v.State == "idle" || v.State == "stopped" })
		if v.State == "idle" {
			i.ask(t, "ba")
		}
	}
	i.see(t, "lost runs are not counted", func(v view) bool { return v.State == "stopped" })
}

func TestFailedCheckLocksSending(t *testing.T) {
	i := newIsland(t, "")
	before := i.serve(t)
	i.ask(t, "trước đó")
	before.stop(t)
	// An update brings a CLI that does not pass.
	i.put(t, "noimage")
	i.serve(t)
	if _, err := i.call("send:xin chào"); err != nil {
		t.Fatal(err)
	}
	v := i.see(t, "not locked", func(v view) bool { return v.State == "stopped" })
	if v.Lock != "check" || !strings.Contains(v.raw, "agy 9.9.9 chưa dùng được với Island.") {
		t.Fatal(v.Lock, v.raw)
	}
	if len(i.sandboxes()) != 0 {
		t.Fatal("something runs")
	}
	if _, err := i.call("send:lại"); err == nil {
		t.Fatal("sending is not locked")
	}
	// The history is still there to read.
	if list, err := i.call("history:{}"); err != nil || !strings.Contains(list, `"Total":1`) {
		t.Fatal("history:", err, list)
	}
	if kept, err := os.ReadFile(i.path("state/island-ai/agy.check")); err != nil || !strings.HasPrefix(string(kept), "abilities 9.9.9 sha256:") {
		t.Fatal(err, string(kept))
	}
	// Trying again checks again, and finds what is there now.
	i.put(t, "")
	if _, err := i.call("retry"); err != nil {
		t.Fatal(err)
	}
	i.see(t, "still locked", func(v view) bool { return v.Lock == "" && v.State == "ready" })
	i.ask(t, "sau khi sửa")
	if kept, err := os.ReadFile(i.path("state/island-ai/agy.check")); err != nil || !strings.HasPrefix(string(kept), "ok 9.9.9 sha256:") {
		t.Fatal(err, string(kept))
	}
}

func TestWhatLocksSending(t *testing.T) {
	for _, c := range []struct {
		name, lock, notice string
		spoil              func(t *testing.T, i *island)
	}{
		{"no path", "agy-missing", "Chưa tìm thấy agy.", func(t *testing.T, i *island) {
			_ = os.Remove(i.path("state/island-ai/agy.path"))
		}},
		{"no file", "agy-missing", "Chưa tìm thấy agy.", func(t *testing.T, i *island) { _ = os.Remove(i.agy) }},
		{"open to others", "check", "agy chưa dùng được với Island.", func(t *testing.T, i *island) { _ = os.Chmod(i.agy, 0722) }},
		{"a file with a name outside the home", "home", "Thư mục riêng của Gemini không an toàn.", func(t *testing.T, i *island) {
			_ = os.MkdirAll(i.path("state/island-ai/cli"), 0700)
			_ = os.WriteFile(i.path("outside"), nil, 0600)
			_ = os.Link(i.path("outside"), i.path("state/island-ai/cli/in"))
		}},
	} {
		t.Run(c.name, func(t *testing.T) {
			i := newIsland(t, "")
			c.spoil(t, i)
			i.serve(t)
			if _, err := i.call("send:xin"); err != nil {
				t.Fatal(err)
			}
			v := i.see(t, "not locked", func(v view) bool { return v.State == "stopped" })
			if v.Lock != c.lock || !strings.Contains(v.raw, c.notice) {
				t.Fatal(v.Lock, v.raw)
			}
		})
	}
}

// With little memory nothing is started, and nothing is counted or locked.
func TestMemory(t *testing.T) {
	i := newIsland(t, "")
	i.env = append(i.env, "ISLAND_AI_TEST_MEMORY="+strconv.Itoa(1<<30+1<<29-1))
	i.serve(t)
	for range 4 {
		if _, err := i.call("send:xin"); err != nil {
			t.Fatal(err)
		}
		v := i.see(t, "started", func(v view) bool { return v.State == "idle" })
		if v.Lock != "" || !strings.Contains(v.raw, "Máy đang thiếu bộ nhớ, chưa mở được Gemini.") {
			t.Fatal(v.raw)
		}
	}
	if _, err := os.Lstat(i.path("state/island-ai/cli")); !os.IsNotExist(err) {
		t.Fatal("a start was begun")
	}
}

func TestMemoryEnough(t *testing.T) {
	i := newIsland(t, "")
	i.env = append(i.env, "ISLAND_AI_TEST_MEMORY="+strconv.Itoa(1<<30+1<<29))
	i.serve(t)
	i.ask(t, "đủ")
}

func TestMemInfo(t *testing.T) {
	got, err := parseMemInfo(strings.NewReader("MemTotal:       32000000 kB\nMemFree:          100 kB\nMemAvailable:    1572864 kB\n"))
	if err != nil || got != 1572864*1024 {
		t.Fatal(got, err)
	}
	for _, bad := range []string{"", "MemFree: 1 kB\n", "MemAvailable: much kB\n"} {
		if got, err := parseMemInfo(strings.NewReader(bad)); err == nil {
			t.Error(bad, got)
		}
	}
	if free, err := memoryAvailable(); err != nil || free == 0 {
		t.Fatal(free, err)
	}
}

// The name is one helper's; a second one leaves with 77 and touches nothing.
func TestSecondInstanceLeaves(t *testing.T) {
	i := newIsland(t, "")
	i.serve(t)
	i.ask(t, "một")
	second := i.command("serve")
	done := make(chan error, 1)
	if err := second.Start(); err != nil {
		t.Fatal(err)
	}
	go func() { done <- second.Wait() }()
	select {
	case <-done:
	case <-time.After(5 * time.Second):
		_ = second.Process.Kill()
		t.Fatal("it waits for the name")
	}
	if code := second.ProcessState.ExitCode(); code != 77 {
		t.Fatal("exit", code)
	}
	if entries, err := os.ReadDir(i.egress()); err != nil || len(entries) != 2 {
		t.Fatal("the first one's sockets:", entries, err)
	}
	i.ask(t, "hai")
}

// SIGTERM ends the service and all of a run at once, also while the CLI is
// being checked.
func TestSigtermEndsAll(t *testing.T) {
	for mode, running := range map[string]func(*island) bool{
		"": func(i *island) bool { return len(i.sandboxes()) > 0 },
		// A check's sandbox is given this island's certificates.
		"hang": func(i *island) bool { return len(sandboxtest.Running(i.own("ca.pem"))) > 0 },
	} {
		i := newIsland(t, mode)
		service := i.serve(t)
		if mode == "" {
			i.ask(t, "xin")
		} else if _, err := i.call("send:xin"); err != nil {
			t.Fatal(err)
		}
		i.until(t, "nothing runs", func() bool { return running(i) })
		at := time.Now()
		if code := service.stop(t); code != 0 {
			t.Fatal(mode, "exit", code)
		}
		if took := time.Since(at); took > 3*time.Second {
			t.Error(mode, "took", took)
		}
		sandboxtest.Gone(t, i.own(""))
		if _, err := os.Lstat(i.egress()); !os.IsNotExist(err) {
			t.Error(mode, "the sockets stay:", err)
		}
	}
}

// The service killed outright leaves no sandbox and no door.
func TestKilledServiceLeavesNothing(t *testing.T) {
	i := newIsland(t, "")
	service := i.serve(t)
	i.ask(t, "xin")
	if len(i.sandboxes()) == 0 {
		t.Fatal("nothing runs")
	}
	_ = service.cmd.Process.Kill()
	<-service.over
	sandboxtest.Gone(t, i.own(""))
}

func TestCheckCommand(t *testing.T) {
	i := newIsland(t, "")
	say := func(want string, code int) {
		t.Helper()
		cmd := i.command("check")
		var out buffer
		cmd.Stdout = &out // the answer; stderr may hold the toolchain's remarks
		_ = cmd.Run()
		if out.String() != want+"\n" || cmd.ProcessState.ExitCode() != code {
			t.Fatalf("%q, exit %d, want %q, %d", out.String(), cmd.ProcessState.ExitCode(), want, code)
		}
	}
	say("ok 9.9.9", 0)
	i.put(t, "noimage")
	say("failed abilities", 1)
	// It checks, whatever was found before.
	i.put(t, "")
	say("ok 9.9.9", 0)
	// A version it does not tell is not made up.
	i.put(t, "noversion")
	say("ok", 0)
	_ = os.Remove(i.path("state/island-ai/agy.path"))
	say("failed agy-missing", 1)
}

func TestCommandLine(t *testing.T) {
	var out, errs buffer
	if code := run([]string{"version"}, &out, &errs); code != 0 || out.String() != "island-ai "+version+"\n" {
		t.Fatal(code, out.String())
	}
	for _, args := range [][]string{nil, {"serv"}, {"serve", "x"}, {"check", "x"}, {"worker"}, {"worker", "run"}} {
		if code := run(args, &out, &errs); code != 64 {
			t.Error(args, code)
		}
	}
}

// Without its folders or its bus the service says so and ends; the unit does
// not start it again for folders that are missing.
func TestServeWithoutItsPlace(t *testing.T) {
	dir := t.TempDir()
	for _, c := range []struct {
		env  []string
		code int
		word string
	}{
		{nil, 78, "failed=folders"},
		{[]string{"XDG_RUNTIME_DIR=" + dir}, 69, "failed=bus"},
	} {
		cmd := exec.Command(os.Args[0], "serve")
		cmd.Env = append([]string{"ISLAND_AI_TEST_MAIN=1", "HOME=" + dir, "GORACE=atexit_sleep_ms=0"}, c.env...)
		var errs buffer
		cmd.Stderr = &errs
		_ = cmd.Run()
		if cmd.ProcessState.ExitCode() != c.code || !strings.HasPrefix(errs.String(), c.word+"\n") {
			t.Error(cmd.ProcessState.ExitCode(), errs.String())
		}
	}
}

// Outside of the sandbox the worker does nothing: it would run the CLI with the
// network open and write settings for it.
func TestWorkerRefusesOutsideTheSandbox(t *testing.T) {
	var out buffer
	if _, err := os.Lstat(sandbox.InnerHome); err == nil {
		t.Skip("there is a " + sandbox.InnerHome + " here")
	}
	homes := []string{sandbox.InnerHome, t.TempDir()}
	if sandbox.Offline() {
		homes = homes[1:] // the network cannot tell this place from the sandbox
	}
	for _, home := range homes {
		t.Setenv("HOME", home)
		if err := work("", "", &out); !errors.Is(err, errOutside) {
			t.Fatal(home, err)
		}
	}
	if code := run([]string{"worker", "run", "", ""}, &out, &out); code != 1 || out.String() != "ISLAND_ACP session_failure=transport\n" {
		t.Fatal(code, out.String())
	}
}

// The helper's proxy behind the worker's relay, as they are in a run. Only hosts
// that are refused are asked for, so nothing is dialled.
func TestTheHelpersProxyTakesMany(t *testing.T) {
	const places = 32
	socket := filepath.Join(t.TempDir(), "proxy")
	h := &helper{log: func(string) {}}
	ctx, cancel := context.WithCancel(t.Context())
	stop, err := h.proxy(ctx, socket)
	if err != nil {
		t.Fatal(err)
	}
	address, wait, err := worker.Relay(ctx, socket, 0)
	if err != nil {
		t.Fatal(err)
	}
	defer func() { cancel(); wait(); stop() }()
	open := func() net.Conn {
		c, err := net.Dial("tcp4", address)
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { c.Close() })
		return c
	}
	refused := func(c net.Conn, within time.Duration) (string, error) {
		c.SetReadDeadline(time.Now().Add(within))
		return bufio.NewReader(c).ReadString('\n')
	}
	const ask = "CONNECT refused.example:443 HTTP/1.1\r\n\r\n"
	// These say nothing yet and keep their places.
	var held []net.Conn
	for range places - 1 {
		held = append(held, open())
	}
	time.Sleep(200 * time.Millisecond)
	last := open()
	io.WriteString(last, ask)
	if line, err := refused(last, 3*time.Second); !strings.HasPrefix(line, "HTTP/1.1 403") {
		t.Fatalf("connection %d is not answered: %q %v", places, line, err)
	}
	held = append(held, open()) // the place that answer left
	time.Sleep(200 * time.Millisecond)
	surplus := open()
	io.WriteString(surplus, ask)
	if line, err := refused(surplus, 300*time.Millisecond); err == nil || !strings.Contains(err.Error(), "timeout") {
		t.Fatalf("the surplus does not wait: %q %v", line, err)
	}
	held[0].Close()
	if line, err := refused(surplus, 3*time.Second); !strings.HasPrefix(line, "HTTP/1.1 403") {
		t.Fatalf("the surplus is not served: %q %v", line, err)
	}
}

func TestAgyReplacedAtTheStart(t *testing.T) {
	i := newIsland(t, "")
	i.env = append(i.env, "ISLAND_AI_TEST_UPDATE="+sandboxtest.Agy(t, i.dir, "banner"), "ISLAND_AI_TEST_AGY="+i.agy)
	i.serve(t)
	i.ask(t, "xin")
	kept, err := os.ReadFile(i.path("state/island-ai/agy.check"))
	if err != nil || !strings.HasPrefix(string(kept), "ok 9.9.9 ") {
		t.Fatal(err, string(kept))
	}
	if log := i.log.String(); strings.Contains(log, "check=start") {
		t.Fatal(log)
	}
}

// A check that did not end in time says nothing about the CLI: nothing is
// locked or stored, and the next message checks again.
func TestSlowCheckDoesNotLock(t *testing.T) {
	i := newIsland(t, "hang")
	i.env = append(i.env, "ISLAND_AI_TEST_CHECK_LIMIT=500ms")
	i.serve(t)
	if _, err := i.call("send:xin"); err != nil {
		t.Fatal(err)
	}
	const notice = "Máy đang bận, chưa kiểm tra xong agy. Thử lại sau."
	v := i.see(t, "no notice", func(v view) bool { return strings.Contains(v.raw, notice) })
	time.Sleep(700 * time.Millisecond) // no check is started again by itself
	if n := strings.Count(i.log.String(), "check=timeout"); n != 1 {
		t.Fatal(n, i.log.String())
	}
	if v.Lock != "" || strings.Contains(v.raw, "chưa dùng được") {
		t.Fatal(v.raw)
	}
	if kept, err := os.ReadFile(i.path("state/island-ai/agy.check")); !os.IsNotExist(err) {
		t.Fatal("kept:", string(kept))
	}
	i.put(t, "")
	i.ask(t, "lại")
}

// An agy that never answers the check is given up on at the third time in a row
// for the same file: else every message would cost the whole wait, for ever.
// "Thử lại" and another file count from the start.
func TestHangingAgyLocksAtTheThird(t *testing.T) {
	i := newIsland(t, "hang")
	i.env = append(i.env, "ISLAND_AI_TEST_CHECK_LIMIT=500ms")
	i.serve(t)
	checks := 0
	// timesOut does what starts a check and waits until it was given up.
	timesOut := func(request string) view {
		t.Helper()
		if _, err := i.call(request); err != nil {
			t.Fatal(err)
		}
		checks++
		i.until(t, "no check", func() bool {
			return strings.Count(i.log.String(), "session-failed=timeout")+strings.Count(i.log.String(), "session-failed=check") >= checks
		})
		return i.view(t)
	}
	free := func(request string) {
		t.Helper()
		if v := timesOut(request); v.Lock != "" {
			t.Fatal("locked at check", checks, v.raw, "\n", i.log.String())
		}
	}
	locks := func(request string) {
		t.Helper()
		timesOut(request)
		i.see(t, "not locked", func(v view) bool {
			return v.Lock == "check" && strings.Contains(v.raw, "chưa dùng được với Island.")
		})
	}
	free("send:một")
	free("send:hai")
	i.put(t, "hang") // another file
	free("send:ba")
	free("send:bốn")
	locks("send:năm")
	free("retry")
	free("send:sáu")
	locks("send:bảy")
	if n := strings.Count(i.log.String(), "check=timeout"); n != 8 {
		t.Fatal(n, "checks\n", i.log.String())
	}
}
