package sandbox

import (
	"encoding/binary"
	"errors"
	"runtime"

	"golang.org/x/sys/unix"
)

// keyFilter is the seccomp filter of the sandbox, as bubblewrap reads it. It
// refuses the three system calls of the kernel's keyrings with ENOSYS, as a
// kernel without them would: bubblewrap does not separate keyrings, so a process
// inside could read what the desktop session keeps there.
//
// Two ways round that are closed as well. A socket of the kernel's cryptography
// (AF_ALG) takes a key by its number and uses it, so none can be made, and the
// answer is the one of a kernel without it. AF_VSOCK is refused the same way,
// as a network namespace does not separate it on every kernel. io_uring makes
// sockets without the system call the filter sees, so it is refused, as a
// kernel without it would.
//
// A system call of another architecture's kind ends the process, as its numbers
// mean other calls.
func keyFilter() ([]byte, error) {
	arch := map[string]uint32{"amd64": unix.AUDIT_ARCH_X86_64, "arm64": unix.AUDIT_ARCH_AARCH64}[runtime.GOARCH]
	if arch == 0 {
		return nil, errors.New("no filter for this architecture")
	}
	const (
		load   = unix.BPF_LD | unix.BPF_W | unix.BPF_ABS
		equal  = unix.BPF_JMP | unix.BPF_JEQ | unix.BPF_K
		from   = unix.BPF_JMP | unix.BPF_JGE | unix.BPF_K
		answer = unix.BPF_RET | unix.BPF_K
	)
	// The fields of struct seccomp_data: the number at 0, the architecture at 4,
	// the arguments from 16, 8 bytes each, whose low word comes first on both.
	// A jump counts the instructions it passes over.
	program := []unix.SockFilter{
		{Code: load, K: 4},
		{Code: equal, K: arch, Jt: 1},
		{Code: answer, K: unix.SECCOMP_RET_KILL_PROCESS},
		{Code: load, K: 0},
		{Code: from, K: 0x40000000, Jt: 10}, // x32, the same calls by other numbers: to ENOSYS
		{Code: equal, K: unix.SYS_ADD_KEY, Jt: 9},
		{Code: equal, K: unix.SYS_REQUEST_KEY, Jt: 8},
		{Code: equal, K: unix.SYS_KEYCTL, Jt: 7},
		{Code: equal, K: unix.SYS_IO_URING_SETUP, Jt: 6},
		{Code: equal, K: unix.SYS_SOCKET, Jf: 3}, // any other call: allowed
		{Code: load, K: 16},                      // socket's family
		{Code: equal, K: unix.AF_ALG, Jt: 2},
		{Code: equal, K: unix.AF_VSOCK, Jt: 1},
		{Code: answer, K: unix.SECCOMP_RET_ALLOW},
		{Code: answer, K: unix.SECCOMP_RET_ERRNO | uint32(unix.EAFNOSUPPORT)},
		{Code: answer, K: unix.SECCOMP_RET_ERRNO | uint32(unix.ENOSYS)},
	}
	return binary.Append(nil, binary.NativeEndian, program)
}
