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
// inside could read what the desktop session keeps there. A system call of
// another architecture's kind ends the process, as its numbers mean other calls.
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
	// The fields of struct seccomp_data: the number at 0, the architecture at 4.
	program := []unix.SockFilter{
		{Code: load, K: 4},
		{Code: equal, K: arch, Jt: 1},
		{Code: answer, K: unix.SECCOMP_RET_KILL_PROCESS},
		{Code: load, K: 0},
		{Code: from, K: 0x40000000, Jt: 4}, // x32, the same calls by other numbers
		{Code: equal, K: unix.SYS_ADD_KEY, Jt: 3},
		{Code: equal, K: unix.SYS_REQUEST_KEY, Jt: 2},
		{Code: equal, K: unix.SYS_KEYCTL, Jt: 1},
		{Code: answer, K: unix.SECCOMP_RET_ALLOW},
		{Code: answer, K: unix.SECCOMP_RET_ERRNO | uint32(unix.ENOSYS)},
	}
	return binary.Append(nil, binary.NativeEndian, program)
}
