// Package sandbox makes the bubblewrap sandbox of the CLI, the door to the
// password store beside it, and the checks of what goes into it.
package sandbox

import (
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"

	"golang.org/x/sys/unix"
)

// Where things are inside the sandbox. It holds nothing else but /dev, /proc,
// an empty /tmp and /workspace, /etc/passwd of one made-up line and the system's
// libraries.
const (
	Program   = "/island-ai"
	Agy       = "/bin/agy"
	InnerHome = "/home/island"

	innerLink = "/link"
	innerCA   = "/ca.pem"
	// The descriptor inside of a pipe that only the maker holds the other end of.
	lifeline = 3
)

// CLIArgs runs the CLI as an ACP agent with a home of Island's own and nothing
// of the owner's settings, rules or plugins.
var CLIArgs = []string{Agy, "acp", "--app-data-dir=island", "--gemini-dir=.gemini", "--include-default-customizations=false"}

// Paths names what a sandbox is made of.
type Paths struct {
	Self   string // this program
	Agy    string // the CLI
	CA     string // certificates; "" is none
	Home   string // the CLI's home, kept; "" is an empty one that is not kept
	Egress string // the folder with the sockets; "" is no way out
	// AgyFile, if set, is Agy as it was opened, and is what the sandbox gets.
	AgyFile *os.File
	// Store, if set, is a folder of the CLI's that is bound where
	// "conversations" looks, and nowhere else.
	Store string
}

// The descriptors bwrap is given, in the order of ExtraFiles.
const (
	fdPasswd = lifeline + 1 + iota
	fdFilter
	fdArgs
	fdAgy
)

// Command runs Program with args in a sandbox. door lets the CLI find the bus
// socket in Egress. The whole sandbox dies when ctx ends and with the caller,
// for which Program calls EndWithMaker first.
func Command(ctx context.Context, p Paths, door bool, args ...string) *exec.Cmd {
	passwd, err := memory("passwd", fmt.Appendf(nil, "island:x:%d:%d:Island:%s:/bin/false\n", os.Getuid(), os.Getgid(), InnerHome))
	filter, ferr := keyFilter()
	rules, rerr := memory("seccomp", filter)
	theirs, ours, perr := os.Pipe()
	options := []string{
		"--unshare-all", "--unshare-user", "--disable-userns", "--die-with-parent", "--new-session", "--cap-drop", "ALL",
		"--hostname", "island",
		"--seccomp", strconv.Itoa(fdFilter),
		"--ro-bind-try", "/lib64", "/lib64",
		"--ro-bind-data", strconv.Itoa(fdPasswd), "/etc/passwd",
		"--proc", "/proc",
		// What needs no system call: the lists of keys.
		"--ro-bind-try", "/dev/null", "/proc/keys", "--ro-bind-try", "/dev/null", "/proc/key-users",
		"--dev", "/dev", "--tmpfs", "/tmp",
		"--dir", "/workspace", "--chdir", "/workspace",
		"--ro-bind", p.Self, Program,
	}
	if p.Home == "" {
		options = append(options, "--tmpfs", InnerHome)
	} else {
		options = append(options, "--bind", p.Home, InnerHome)
	}
	if p.Store != "" {
		options = append(options, "--bind", p.Store, InnerHome+"/.gemini/antigravity-cli")
	}
	if p.AgyFile != nil {
		options = append(options, "--ro-bind-fd", strconv.Itoa(fdAgy), Agy)
	} else {
		options = append(options, "--ro-bind", p.Agy, Agy)
	}
	if p.Egress != "" {
		options = append(options, "--ro-bind", p.Egress, innerLink)
	}
	if p.CA != "" {
		options = append(options, "--ro-bind", p.CA, innerCA)
	}
	options = append(options, "--remount-ro", "/") // last: it needs the mounts
	// The options go through a descriptor: the first process in the sandbox
	// keeps its command line, which must not name anything of the owner's.
	list, aerr := memory("args", []byte(strings.Join(options, "\x00")+"\x00"))
	extra := []*os.File{theirs, passwd, rules, list} // descriptor 3 onwards
	if p.AgyFile != nil {
		extra = append(extra, p.AgyFile)
	}
	err = errors.Join(err, ferr, rerr, perr, aerr)
	cmd := exec.CommandContext(ctx, bwrap(), append([]string{"--args", strconv.Itoa(fdArgs), "--", Program}, args...)...)
	cmd.Env = []string{"HOME=" + InnerHome, "PATH=/bin", "USER=island", "LANG=C",
		"XDG_CONFIG_HOME=" + InnerHome + "/.config", "SSL_CERT_FILE=" + innerCA}
	if door {
		cmd.Env = append(cmd.Env, "DBUS_SESSION_BUS_ADDRESS=unix:path="+innerLink+"/bus")
	}
	cmd.ExtraFiles = extra
	cmd.WaitDelay = 5 * time.Second
	// Killing bubblewrap is not enough: while it still makes the sandbox, its
	// processes inside do not yet die with it. Until they have a session of
	// their own they are in its group; after that the closed pipe ends them.
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	cmd.Cancel = func() error {
		_ = ours.Close()
		if syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL) != nil {
			return os.ErrProcessDone
		}
		return nil
	}
	if err != nil {
		cmd.Err = err
	}
	return cmd
}

// memory is a file of data that no path names, ready to be read. The
// /etc/passwd made this way names the caller's user ID and nobody: the real one
// holds the owner's name.
func memory(name string, data []byte) (*os.File, error) {
	fd, err := unix.MemfdCreate(name, unix.MFD_CLOEXEC)
	if err != nil {
		return nil, err
	}
	f := os.NewFile(uintptr(fd), name)
	if _, err := f.Write(data); err != nil {
		f.Close()
		return nil, err
	}
	if _, err := f.Seek(0, io.SeekStart); err != nil {
		f.Close()
		return nil, err
	}
	return f, nil
}

// fixed is the first of places that is a program. A search of PATH would take
// whatever is put first.
func fixed(name string) string {
	for _, dir := range []string{"/usr/bin", "/bin"} {
		path := filepath.Join(dir, name)
		if info, err := os.Stat(path); err == nil && info.Mode().IsRegular() {
			return path
		}
	}
	return filepath.Join("/usr/bin", name)
}

func bwrap() string { return fixed("bwrap") }

// Where the usual distributions keep their certificates.
var caPlaces = []string{
	"/etc/pki/tls/certs/ca-bundle.crt",                  // Fedora
	"/etc/ssl/certs/ca-certificates.crt",                // Debian, Arch
	"/etc/ssl/ca-bundle.pem",                            // openSUSE
	"/etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem", // RHEL
	"/etc/ssl/cert.pem",
}

// CA finds the system's certificates.
func CA() (string, error) {
	for _, path := range caPlaces {
		if info, err := os.Stat(path); err == nil && info.Mode().IsRegular() {
			return path, nil
		}
	}
	return "", errors.New("no certificates found")
}

var errUnsafe = errors.New("unsafe folder")

// own reports whether info is of this user.
func own(info os.FileInfo) bool {
	st, ok := info.Sys().(*syscall.Stat_t)
	return ok && int(st.Uid) == os.Getuid()
}

// private makes dir if it is not there and takes it only as this user's own
// folder, not a link to one, that no one else may enter.
func private(dir string) error {
	if err := os.Mkdir(dir, 0700); err != nil && !errors.Is(err, os.ErrExist) {
		return err
	}
	info, err := os.Lstat(dir)
	if err != nil {
		return err
	}
	if !info.IsDir() || !own(info) {
		return errUnsafe
	}
	return os.Chmod(dir, 0700)
}

// Egress makes the empty folder for the two sockets below runtimeDir, in place
// of whatever is there, and returns it. The sandbox sees that folder, so it
// holds nothing else.
func Egress(runtimeDir string) (string, error) {
	if !filepath.IsAbs(runtimeDir) {
		return "", errUnsafe
	}
	base := filepath.Join(runtimeDir, "island-ai")
	if err := private(base); err != nil {
		return "", err
	}
	egress := filepath.Join(base, "egress")
	// A link is removed, not followed.
	if err := os.RemoveAll(egress); err != nil {
		return "", err
	}
	if err := os.Mkdir(egress, 0700); err != nil {
		return "", err
	}
	return egress, os.Chmod(egress, 0700)
}

// EndWithMaker is for Program inside a sandbox, before it starts anything: once
// the one who made the sandbox ends it or is gone, every process in it is
// killed. Outside of a sandbox it does nothing.
func EndWithMaker() {
	// The second process of a namespace whose first is bubblewrap: kill(-1)
	// reaches nothing beyond it.
	if first, err := os.ReadFile("/proc/1/comm"); err != nil || string(first) != "bwrap\n" || os.Getpid() != 2 {
		return
	}
	end := func() {
		for range 3 {
			_ = syscall.Kill(-1, syscall.SIGKILL)
			time.Sleep(10 * time.Millisecond)
		}
		os.Exit(1)
	}
	unix.CloseOnExec(lifeline)
	gone := []unix.PollFd{{Fd: lifeline}} // a hang-up is always told of
	if n, err := unix.Poll(gone, 0); err == nil && n > 0 {
		end()
	}
	go func() {
		for {
			if n, err := unix.Poll(gone, -1); n > 0 || err != nil && err != unix.EINTR {
				end()
			}
		}
	}()
}
