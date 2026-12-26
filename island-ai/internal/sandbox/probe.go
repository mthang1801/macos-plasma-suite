package sandbox

import (
	"context"
	"encoding/binary"
	"encoding/json"
	"errors"
	"io"
	"net"
	"os"
	"os/exec"
	"reflect"
	"regexp"
	"strings"
	"syscall"
	"time"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/worker"
)

func namespaces() string {
	var ids []string
	for _, name := range []string{"mnt", "net", "pid", "ipc"} {
		id, err := os.Readlink("/proc/self/ns/" + name)
		if err != nil {
			return ""
		}
		ids = append(ids, id)
	}
	return strings.Join(ids, ",")
}

// Offline reports that there is no network card here, only the loopback.
func Offline() bool {
	devices, err := net.Interfaces()
	return err == nil && len(devices) == 1 && devices[0].Flags&net.FlagLoopback != 0
}

// alone reports that nothing of the desktop is to be had from here. outer names
// the namespaces of the one who made the sandbox.
func alone(outer string) bool {
	parent, child := strings.Split(outer, ","), strings.Split(namespaces(), ",")
	if !Offline() || len(parent) != 4 || len(child) != 4 {
		return false
	}
	for i, id := range child {
		if parent[i] == id {
			return false
		}
	}
	for _, path := range []string{"/usr", "/run", "/root", "/var", innerLink} {
		if _, err := os.Lstat(path); !errors.Is(err, os.ErrNotExist) {
			return false
		}
	}
	for _, key := range []string{"DBUS_SESSION_BUS_ADDRESS", "WAYLAND_DISPLAY", "DISPLAY", "SSH_AUTH_SOCK", "GOOGLE_API_KEY", "GEMINI_API_KEY"} {
		if _, set := os.LookupEnv(key); set {
			return false
		}
	}
	for _, path := range []string{InnerHome, "/workspace"} {
		if entries, err := os.ReadDir(path); err != nil || len(entries) > 0 {
			return false
		}
	}
	return true
}

// Probe is Verify's program inside the sandbox. It writes its verdict to out.
func Probe(outer string, out io.Writer) int {
	var v verdict
	v.Version, v.Word = probe(outer)
	if json.NewEncoder(out).Encode(v) != nil {
		return 1
	}
	return 0
}

var versionNumber = regexp.MustCompile(`\b[0-9]{1,4}\.[0-9]{1,4}\.[0-9]{1,6}\b`)

func probe(outer string) (version, word string) {
	if !alone(outer) {
		return "", "containment"
	}
	ask := exec.Command(Agy, "--version")
	answer, err := ask.StdoutPipe()
	if err != nil || ask.Start() != nil {
		return "", "version"
	}
	said, _ := io.ReadAll(io.LimitReader(answer, 4096))
	_, _ = io.Copy(io.Discard, answer)
	// The number is for the notices: a text without one fails nothing.
	version = string(versionNumber.Find(said))
	if ask.Wait() != nil {
		return version, "version"
	}
	return version, speak()
}

// speak starts the CLI as a run does and opens a session, which it must refuse
// for want of a sign-in, after having read the settings, whose values it must
// leave as they are.
func speak() string {
	syscall.Umask(0077)
	if worker.WriteSettings(InnerHome) != nil {
		return "settings"
	}
	watch, err := syscall.InotifyInit1(syscall.IN_CLOEXEC | syscall.IN_NONBLOCK)
	if err != nil {
		return "settings"
	}
	defer syscall.Close(watch)
	if _, err := syscall.InotifyAddWatch(watch, InnerHome+"/.gemini/island/settings.json", syscall.IN_ACCESS); err != nil {
		return "settings"
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	cli := exec.CommandContext(ctx, CLIArgs[0], CLIArgs[1:]...)
	cli.WaitDelay = time.Second
	from, err := cli.StdoutPipe()
	if err != nil {
		return "start"
	}
	to, err := cli.StdinPipe()
	if err != nil || cli.Start() != nil {
		return "start"
	}
	client := acp.New(from, to)
	err = client.Open(ctx, "")
	abilities := client.Capabilities()
	client.Close()
	cancel()
	_ = cli.Wait()
	switch {
	case !errors.Is(err, acp.ErrSignIn):
		return "sign-in"
	case !abilities.Image || !abilities.LoadSession:
		return "abilities"
	case !accessed(watch) || !kept(InnerHome+"/.gemini/island/settings.json"):
		return "settings"
	}
	return ""
}

// accessed reports that the watched file was read. Other events come too, such
// as the watch's end when the file is taken away.
func accessed(watch int) bool {
	var events [4096]byte
	for {
		n, err := syscall.Read(watch, events[:])
		if err != nil || n < syscall.SizeofInotifyEvent {
			return false
		}
		// The watch is on a file, so no event carries a name: each is the
		// header alone, with its mask after the watch's number.
		for at := 0; at+syscall.SizeofInotifyEvent <= n; at += syscall.SizeofInotifyEvent {
			if binary.NativeEndian.Uint32(events[at+4:])&syscall.IN_ACCESS != 0 {
				return true
			}
		}
	}
}

// kept reports that the settings still say all that Island wrote, however they
// are laid out. A CLI may add keys of its own beside Island's; a value of
// Island's, the permissions with all in them among them, has to be as it was,
// and no other credit key may be turned on.
func kept(path string) bool {
	data, err := os.ReadFile(path)
	var now, ours map[string]any
	if err != nil || json.Unmarshal(data, &now) != nil || json.Unmarshal([]byte(worker.Settings), &ours) != nil {
		return false
	}
	for key, value := range ours {
		if !reflect.DeepEqual(now[key], value) {
			return false
		}
	}
	for key, value := range now {
		if _, own := ours[key]; own {
			continue
		}
		if strings.Contains(strings.ToLower(key), "credit") && creditActive(value) || hasCredit(value) {
			return false
		}
	}
	return true
}

// hasCredit reports whether v holds, at any depth, a key naming "credit" with
// an active value at any depth below it.
func hasCredit(v any) bool {
	switch x := v.(type) {
	case map[string]any:
		for key, value := range x {
			if strings.Contains(strings.ToLower(key), "credit") && creditActive(value) || hasCredit(value) {
				return true
			}
		}
	case []any:
		for _, elem := range x {
			if hasCredit(elem) {
				return true
			}
		}
	}
	return false
}

// creditActive reports whether v holds true, a non-zero number, or a non-empty
// string, directly or at any depth inside an object or array.
func creditActive(v any) bool {
	switch x := v.(type) {
	case bool:
		return x
	case float64:
		return x != 0
	case string:
		return x != ""
	case map[string]any:
		for _, value := range x {
			if creditActive(value) {
				return true
			}
		}
	case []any:
		for _, elem := range x {
			if creditActive(elem) {
				return true
			}
		}
	}
	return false
}
