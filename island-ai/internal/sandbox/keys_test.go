package sandbox

import (
	"encoding/binary"
	"encoding/json"
	"errors"
	"os"
	"os/exec"
	"runtime"
	"strings"
	"syscall"
	"testing"
	"time"

	"golang.org/x/sys/unix"
)

const canary = "island-test-canary"

// keyOwner stands for a desktop session whose keyrings hold something: it runs
// in a user namespace of its own, so its user keyring is a new one, and joins a
// session keyring of its own. Nothing of the real user's keys is touched.
func keyOwner(outer string) int {
	runtime.LockOSThread() // a session keyring is the thread's
	if ns, err := os.Readlink("/proc/self/ns/user"); err != nil || ns == outer {
		return fail(errors.New("not in a namespace of its own"))
	}
	if _, _, errno := unix.Syscall(unix.SYS_KEYCTL, unix.KEYCTL_JOIN_SESSION_KEYRING, 0, 0); errno != 0 {
		return fail(errno)
	}
	for ring, name := range map[int]string{unix.KEY_SPEC_SESSION_KEYRING: "-s", unix.KEY_SPEC_USER_KEYRING: "-u"} {
		if _, err := unix.AddKey("user", canary+name, []byte("secret"+name), ring); err != nil {
			return fail(err)
		}
	}
	// As a login does: the session keyring holds the user's.
	if _, err := unix.KeyctlInt(unix.KEYCTL_LINK, unix.KEY_SPEC_USER_KEYRING, unix.KEY_SPEC_SESSION_KEYRING, 0, 0); err != nil {
		return fail(err)
	}
	var p Paths
	if err := json.Unmarshal([]byte(os.Getenv("SANDBOX_TEST_KEYS")), &p); err != nil {
		return fail(err)
	}
	cmd := Command(context_(), p, false, "keys")
	cmd.Stdout, cmd.Stderr = os.Stdout, os.Stderr
	if err := cmd.Run(); err != nil {
		return fail(err)
	}
	return 0
}

type keysSeen struct {
	Read   []string          // canaries whose contents were had
	Calls  map[string]string // each system call → its error
	Listed []string          // files of /proc that list keys and are not masked
}

// keys tries, inside the sandbox, to get at what keyOwner put there.
func keys() int {
	s := keysSeen{Calls: map[string]string{}}
	note := func(call string, err error) {
		s.Calls[call] = "ok"
		var errno syscall.Errno
		if errors.As(err, &errno) {
			s.Calls[call] = unix.ErrnoName(errno)
		}
	}
	for _, ring := range []int{unix.KEY_SPEC_SESSION_KEYRING, unix.KEY_SPEC_USER_KEYRING} {
		for _, name := range []string{"-s", "-u"} {
			id, err := unix.KeyctlSearch(ring, "user", canary+name, 0)
			note("search", err)
			if err != nil {
				continue
			}
			buf := make([]byte, 64)
			if n, err := unix.KeyctlBuffer(unix.KEYCTL_READ, id, buf, 0); err == nil {
				s.Read = append(s.Read, string(buf[:n]))
			}
		}
	}
	_, err := unix.KeyctlGetKeyringID(unix.KEY_SPEC_USER_KEYRING, false)
	note("keyctl", err)
	_, err = unix.RequestKey("user", canary+"-s", "", 0)
	note("request_key", err)
	_, err = unix.AddKey("user", "island-test-added", []byte("x"), unix.KEY_SPEC_PROCESS_KEYRING)
	note("add_key", err)
	if runtime.GOARCH == "amd64" {
		// The same call by its x32 number.
		_, _, errno := unix.Syscall(unix.SYS_KEYCTL|0x40000000, unix.KEYCTL_GET_KEYRING_ID, ^uintptr(2), 0)
		note("x32 keyctl", errno)
	}
	for _, path := range []string{"/proc/keys", "/proc/key-users"} {
		// Its contents are never read here: it would list the real keys.
		if info, err := os.Stat(path); err == nil && info.Mode()&os.ModeCharDevice == 0 {
			s.Listed = append(s.Listed, path)
		}
	}
	return fail2(json.NewEncoder(os.Stdout).Encode(s))
}

// bubblewrap does not separate the kernel's keyrings: what the desktop session
// keeps there must not be had from the sandbox.
func TestSandboxCannotReachKeyrings(t *testing.T) {
	p := paths(t, "")
	raw, err := json.Marshal(p)
	if err != nil {
		t.Fatal(err)
	}
	ns, err := os.Readlink("/proc/self/ns/user")
	if err != nil {
		t.Fatal(err)
	}
	owner := exec.Command(os.Args[0])
	owner.Env = append(os.Environ(), "SANDBOX_TEST_KEYS="+string(raw), "SANDBOX_TEST_OUTER="+ns)
	owner.SysProcAttr = &syscall.SysProcAttr{Cloneflags: syscall.CLONE_NEWUSER,
		UidMappings: []syscall.SysProcIDMap{{ContainerID: os.Getuid(), HostID: os.Getuid(), Size: 1}},
		GidMappings: []syscall.SysProcIDMap{{ContainerID: os.Getgid(), HostID: os.Getgid(), Size: 1}}}
	var out, errs strings.Builder
	owner.Stdout, owner.Stderr = &out, &errs
	done := make(chan error, 1)
	if err := owner.Start(); err != nil {
		if os.Getenv("ISLAND_AI_NEED_SANDBOX") == "1" {
			t.Fatal(err)
		}
		t.Skip("NOT TESTED: no user namespace: ", err)
	}
	go func() { done <- owner.Wait() }()
	select {
	case err = <-done:
	case <-time.After(20 * time.Second):
		_ = owner.Process.Kill()
		err = <-done
	}
	if err != nil {
		t.Fatal(err, errs.String())
	}
	var s keysSeen
	if err := json.Unmarshal([]byte(out.String()), &s); err != nil {
		t.Fatal(err, out.String(), errs.String())
	}
	if len(s.Read) != 0 {
		t.Error("read in the sandbox:", s.Read)
	}
	calls := []string{"search", "keyctl", "request_key", "add_key"}
	if runtime.GOARCH == "amd64" {
		calls = append(calls, "x32 keyctl")
	}
	for _, call := range calls {
		if s.Calls[call] != "ENOSYS" {
			t.Errorf("%s: %q, want ENOSYS", call, s.Calls[call])
		}
	}
	if len(s.Listed) != 0 {
		t.Error("keys are listed by", s.Listed)
	}
}

// The filter itself, for what a test cannot call: other architectures' system
// calls, which would pass a filter that only looks at numbers.
func TestKeyFilter(t *testing.T) {
	raw, err := keyFilter()
	if err != nil || len(raw)%8 != 0 {
		t.Fatal(len(raw), err)
	}
	verdict := func(arch, nr uint32) uint32 {
		data := make([]byte, 64)
		binary.NativeEndian.PutUint32(data[0:], nr)
		binary.NativeEndian.PutUint32(data[4:], arch)
		var a uint32
		for pc := 0; pc*8 < len(raw); pc++ {
			code := binary.NativeEndian.Uint16(raw[pc*8:])
			jt, jf := int(raw[pc*8+2]), int(raw[pc*8+3])
			k := binary.NativeEndian.Uint32(raw[pc*8+4:])
			jump := func(yes bool) {
				if yes {
					pc += jt
				} else {
					pc += jf
				}
			}
			switch code {
			case unix.BPF_LD | unix.BPF_W | unix.BPF_ABS:
				a = binary.NativeEndian.Uint32(data[k:])
			case unix.BPF_JMP | unix.BPF_JEQ | unix.BPF_K:
				jump(a == k)
			case unix.BPF_JMP | unix.BPF_JGE | unix.BPF_K:
				jump(a >= k)
			case unix.BPF_RET | unix.BPF_K:
				return k
			default:
				t.Fatal("instruction", code)
			}
		}
		t.Fatal("no verdict")
		return 0
	}
	const refused = unix.SECCOMP_RET_ERRNO | uint32(unix.ENOSYS)
	native := map[string]uint32{"amd64": unix.AUDIT_ARCH_X86_64, "arm64": unix.AUDIT_ARCH_AARCH64}[runtime.GOARCH]
	for _, nr := range []uint32{unix.SYS_ADD_KEY, unix.SYS_REQUEST_KEY, unix.SYS_KEYCTL, 0x40000000 | unix.SYS_KEYCTL, 0x40000000} {
		if got := verdict(native, nr); got != refused {
			t.Errorf("system call %#x: %#x", nr, got)
		}
	}
	for _, nr := range []uint32{unix.SYS_READ, unix.SYS_OPENAT, unix.SYS_EXECVE, unix.SYS_CLONE, unix.SYS_IO_URING_SETUP, unix.SYS_KEYCTL + 1, unix.SYS_ADD_KEY - 1} {
		if got := verdict(native, nr); got != unix.SECCOMP_RET_ALLOW {
			t.Errorf("system call %d: %#x", nr, got)
		}
	}
	for _, arch := range []uint32{unix.AUDIT_ARCH_I386, unix.AUDIT_ARCH_ARM, 0} {
		if got := verdict(arch, unix.SYS_READ); got != unix.SECCOMP_RET_KILL_PROCESS {
			t.Errorf("architecture %#x: %#x", arch, got)
		}
	}
}
