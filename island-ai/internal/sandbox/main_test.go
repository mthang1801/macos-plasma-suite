package sandbox

import (
	"encoding/json"
	"fmt"
	"net"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"syscall"
	"testing"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/sandboxtest"
)

// The test program is also what runs inside the sandbox, and the stand-in for
// agy there.
func TestMain(m *testing.M) {
	switch os.Args[0] {
	case Program:
		syscall.Exit(inner(os.Args[1:]))
	case Agy:
		sandboxtest.RunAgy()
	}
	if os.Getenv("SANDBOX_TEST_HELPER") != "" {
		helper()
	}
	if os.Getenv("SANDBOX_TEST_KEYS") != "" {
		os.Exit(keyOwner(os.Getenv("SANDBOX_TEST_OUTER")))
	}
	os.Exit(m.Run())
}

func inner(args []string) int {
	switch {
	case len(args) == 1 && args[0] == "list":
		return list()
	case len(args) == 1 && args[0] == "keys":
		return keys()
	case len(args) == 1 && args[0] == "sockets":
		return sockets()
	case len(args) == 1 && args[0] == "alg":
		fmt.Println(errName(algSocket()))
		return 0
	case len(args) > 2 && args[0] == "worker" && args[1] == "clean":
		EndWithMaker()
		return CleanInside(args[2:], os.Stdout)
	case len(args) == 3 && args[0] == "worker" && args[1] == "probe":
		EndWithMaker()
		return Probe(args[2], os.Stdout)
	case len(args) == 2 && args[0] == "spawn":
		// As the worker does: it starts the CLI and stays.
		EndWithMaker()
		signal.Ignore(syscall.SIGTERM, syscall.SIGINT, syscall.SIGHUP)
		if err := exec.Command(Agy, args[1]).Run(); err != nil {
			return fail(err)
		}
		return 0
	}
	return 2
}

func fail(err error) int {
	fmt.Fprintln(os.Stderr, err)
	return 1
}

type seen struct {
	UID        int
	Dirs       map[string][]string
	Env        []string
	Passwd     string
	Interfaces []string
	Processes  int
	Writable   []string
	Files      []string // open ones that are files of somewhere
	Hostname   string
	Init       []string // the command line of its first process
	Namespaces bool     // a user namespace could be made
}

func list() int {
	s := seen{UID: os.Getuid(), Dirs: map[string][]string{}, Env: os.Environ()}
	for fd := 3; fd < 64; fd++ {
		if to, err := os.Readlink("/proc/self/fd/" + strconv.Itoa(fd)); err == nil && strings.HasPrefix(to, "/") {
			s.Files = append(s.Files, to)
		}
	}
	slices.Sort(s.Env)
	for _, dir := range []string{"/", "/bin", "/etc", "/home", "/home/island", "/link", "/tmp", "/workspace", "/dev"} {
		entries, err := os.ReadDir(dir)
		if err != nil {
			continue
		}
		s.Dirs[dir] = []string{}
		for _, e := range entries {
			s.Dirs[dir] = append(s.Dirs[dir], e.Name())
		}
	}
	passwd, _ := os.ReadFile("/etc/passwd")
	s.Passwd = string(passwd)
	interfaces, _ := net.Interfaces()
	for _, i := range interfaces {
		s.Interfaces = append(s.Interfaces, i.Name)
	}
	proc, _ := os.ReadDir("/proc")
	for _, e := range proc {
		if _, err := strconv.Atoi(e.Name()); err == nil {
			s.Processes++
		}
	}
	s.Hostname, _ = os.Hostname()
	first, _ := os.ReadFile("/proc/1/cmdline")
	s.Init = strings.Split(strings.TrimSuffix(string(first), "\x00"), "\x00")
	nested := exec.Command(Program, "nothing")
	nested.SysProcAttr = &syscall.SysProcAttr{Cloneflags: syscall.CLONE_NEWUSER}
	if err := nested.Start(); err == nil {
		s.Namespaces = true
		_ = nested.Wait()
	}
	for _, path := range []string{"/new", "/workspace/new", "/dev/new", "/link/new", "/bin/agy", Program, "/ca.pem", "/etc/passwd", "/home/island/new", "/tmp/new"} {
		f, err := os.OpenFile(path, os.O_WRONLY|os.O_CREATE, 0600)
		if err == nil {
			f.Close()
			s.Writable = append(s.Writable, path)
		}
	}
	return fail2(json.NewEncoder(os.Stdout).Encode(s))
}

func fail2(err error) int {
	if err != nil {
		return 1
	}
	return 0
}

// helper stands for the service: it starts a sandbox and waits to be killed.
func helper() {
	var p Paths
	if err := json.Unmarshal([]byte(os.Getenv("SANDBOX_TEST_HELPER")), &p); err != nil {
		os.Exit(1)
	}
	if bus := os.Getenv("SANDBOX_TEST_BUS"); bus != "" {
		if _, err := Door(context_(), bus, filepath.Join(p.Egress, "bus"), nil); err != nil {
			os.Exit(1)
		}
	}
	cmd := Command(context_(), p, false, "spawn", os.Getenv("SANDBOX_TEST_MARK"))
	if err := cmd.Start(); err != nil {
		os.Exit(1)
	}
	_ = cmd.Wait()
	os.Exit(1)
}

// paths makes what a sandbox is made of, in a folder of the test's own.
func paths(t *testing.T, mode string) Paths {
	t.Helper()
	sandboxtest.Require(t)
	dir, err := os.MkdirTemp("", "sb")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.RemoveAll(dir) })
	self, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	p := Paths{Self: self, Agy: sandboxtest.Agy(t, dir, mode), CA: filepath.Join(dir, "ca.pem"),
		Home: filepath.Join(dir, "home"), Egress: filepath.Join(dir, "egress")}
	for _, d := range []string{p.Home, p.Egress} {
		if err := os.Mkdir(d, 0700); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.WriteFile(p.CA, []byte("certificates"), 0644); err != nil {
		t.Fatal(err)
	}
	return p
}

func lines(t *testing.T, s string) []string {
	t.Helper()
	return strings.Fields(s)
}

func itoa(n int) string { return strconv.Itoa(n) }

func kill(pid int)             { _ = syscall.Kill(pid, syscall.SIGKILL) }
func mkfifo(path string) error { return syscall.Mkfifo(path, 0700) }
