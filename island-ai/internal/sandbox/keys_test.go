package sandbox

import (
	"context"
	"encoding/binary"
	"encoding/json"
	"errors"
	"maps"
	"net"
	"os"
	"os/exec"
	"runtime"
	"strings"
	"syscall"
	"testing"
	"time"
	"unsafe"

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

// algSocket makes a socket of the kernel's cryptography, through which a key of
// a keyring can be used without any call of the keyrings.
func algSocket() error {
	fd, err := unix.Socket(unix.AF_ALG, unix.SOCK_SEQPACKET|unix.SOCK_CLOEXEC, 0)
	if err == nil {
		unix.Close(fd)
	}
	return err
}

func errName(err error) string {
	var errno syscall.Errno
	if errors.As(err, &errno) {
		return unix.ErrnoName(errno)
	}
	if err != nil {
		return err.Error()
	}
	return "ok"
}

// sockets tries, inside the sandbox, the ways round the filter and what the CLI
// needs.
func sockets() int {
	s := map[string]string{"alg": errName(algSocket())}
	thread := make(chan error)
	go func() {
		runtime.LockOSThread() // ends with the goroutine: one not used before or after
		thread <- algSocket()
	}()
	s["alg in a thread"] = errName(<-thread)
	said, err := exec.Command(Program, "alg").Output()
	if err != nil {
		return fail2(err)
	}
	s["alg in a child"] = strings.TrimSpace(string(said))
	params := make([]byte, 120) // struct io_uring_params
	_, _, errno := unix.Syscall(unix.SYS_IO_URING_SETUP, 1, uintptr(unsafe.Pointer(&params[0])), 0)
	s["io_uring_setup"] = unix.ErrnoName(errno)
	for _, c := range [][2]string{{"tcp4", "127.0.0.1:0"}, {"unix", "/tmp/socket"}} {
		s[c[0]] = errName(talk(c[0], c[1]))
	}
	pair, err := unix.Socketpair(unix.AF_UNIX, unix.SOCK_STREAM|unix.SOCK_CLOEXEC, 0)
	if err == nil {
		unix.Close(pair[0])
		unix.Close(pair[1])
	}
	s["socketpair"] = errName(err)
	s["getpid"] = errName(nil)
	if pid, _, errno := unix.Syscall(unix.SYS_GETPID, 0, 0, 0); errno != 0 || int(pid) != os.Getpid() {
		s["getpid"] = "wrong"
	}
	return fail2(json.NewEncoder(os.Stdout).Encode(s))
}

func talk(network, address string) error {
	l, err := net.Listen(network, address)
	if err != nil {
		return err
	}
	defer l.Close()
	c, err := net.Dial(network, l.Addr().String())
	if err != nil {
		return err
	}
	defer c.Close()
	far, err := l.Accept()
	if err != nil {
		return err
	}
	return far.Close()
}

func TestSandboxSockets(t *testing.T) {
	if err := algSocket(); err != nil {
		t.Skip("NOT TESTED: this kernel has no AF_ALG: ", err)
	}
	ctx, cancel := context.WithTimeout(t.Context(), 20*time.Second)
	defer cancel()
	out, err := Command(ctx, paths(t, ""), false, "sockets").Output()
	if err != nil {
		t.Fatal(err)
	}
	var got map[string]string
	if err := json.Unmarshal(out, &got); err != nil {
		t.Fatal(err, string(out))
	}
	want := map[string]string{"alg": "EAFNOSUPPORT", "alg in a thread": "EAFNOSUPPORT", "alg in a child": "EAFNOSUPPORT",
		"io_uring_setup": "ENOSYS", "tcp4": "ok", "unix": "ok", "socketpair": "ok", "getpid": "ok"}
	if !maps.Equal(got, want) {
		t.Errorf("%v, want %v", got, want)
	}
}

// The filter itself, for what a test cannot call: other architectures' system
// calls, which would pass a filter that only looks at numbers.
func TestKeyFilter(t *testing.T) {
	raw, err := keyFilter()
	if err != nil || len(raw)%8 != 0 {
		t.Fatal(len(raw), err)
	}
	verdict := func(arch, nr uint32, args ...uint64) uint32 {
		data := make([]byte, 64)
		for i, arg := range args {
			binary.NativeEndian.PutUint64(data[16+8*i:], arg)
		}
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
	for _, nr := range []uint32{unix.SYS_ADD_KEY, unix.SYS_REQUEST_KEY, unix.SYS_KEYCTL, unix.SYS_IO_URING_SETUP, 0x40000000 | unix.SYS_KEYCTL, 0x40000000 | unix.SYS_SOCKET, 0x40000000} {
		if got := verdict(native, nr); got != refused {
			t.Errorf("system call %#x: %#x", nr, got)
		}
	}
	// AF_ALG and AF_VSOCK as syscall numbers catch a short Jf on SYS_SOCKET
	// falling into the family checks with the syscall number still in A.
	for _, nr := range []uint32{unix.SYS_READ, unix.SYS_OPENAT, unix.SYS_EXECVE, unix.SYS_CLONE, unix.SYS_SOCKETPAIR, unix.SYS_GETPID, unix.SYS_KEYCTL + 1, unix.SYS_ADD_KEY - 1, unix.AF_ALG, unix.AF_VSOCK} {
		if got := verdict(native, nr); got != unix.SECCOMP_RET_ALLOW {
			t.Errorf("system call %d: %#x", nr, got)
		}
	}
	// The kernel takes the low word of the family.
	for _, family := range []uint64{unix.AF_ALG, unix.AF_ALG | 1<<32, unix.AF_VSOCK, unix.AF_VSOCK | 1<<32} {
		if got := verdict(native, unix.SYS_SOCKET, family); got != unix.SECCOMP_RET_ERRNO|uint32(unix.EAFNOSUPPORT) {
			t.Errorf("socket %#x: %#x", family, got)
		}
	}
	for _, family := range []uint64{unix.AF_UNIX, unix.AF_INET, unix.AF_INET6, unix.AF_NETLINK, uint64(unix.AF_ALG) << 32, uint64(unix.AF_VSOCK) << 32} {
		if got := verdict(native, unix.SYS_SOCKET, family); got != unix.SECCOMP_RET_ALLOW {
			t.Errorf("socket %#x: %#x", family, got)
		}
	}
	// Another call whose first argument happens to be that number.
	for _, fd := range []uint64{unix.AF_ALG, unix.AF_VSOCK} {
		if got := verdict(native, unix.SYS_READ, fd); got != unix.SECCOMP_RET_ALLOW {
			t.Errorf("read of descriptor %d: %#x", fd, got)
		}
	}
	for _, arch := range []uint32{unix.AUDIT_ARCH_I386, unix.AUDIT_ARCH_ARM, 0} {
		if got := verdict(arch, unix.SYS_READ); got != unix.SECCOMP_RET_KILL_PROCESS {
			t.Errorf("architecture %#x: %#x", arch, got)
		}
	}
}
