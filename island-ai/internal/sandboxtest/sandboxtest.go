// Package sandboxtest is what the tests of the sandbox share: a stand-in for
// agy, a private bus and a look at what runs. The program does not import it.
package sandboxtest

import (
	"bufio"
	"encoding/json"
	"fmt"
	"io"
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
	"time"

	"github.com/godbus/dbus/v5"
)

// Require skips a test where no sandbox can be made, as inside another one.
// With ISLAND_AI_NEED_SANDBOX=1 it fails instead, so that a skip is noticed.
func Require(t testing.TB) {
	t.Helper()
	var why string
	for _, program := range []string{"bwrap", "xdg-dbus-proxy", "dbus-daemon"} {
		if _, err := exec.LookPath(program); err != nil {
			why = program + " is not installed"
		}
	}
	if why == "" {
		// The mounts of the sandbox, around a program that does nothing.
		out, err := exec.Command("bwrap", "--unshare-all", "--die-with-parent", "--ro-bind", "/usr", "/usr", "--ro-bind", "/lib64", "/lib64",
			"--proc", "/proc", "--dev", "/dev", "--", "/usr/bin/true").CombinedOutput()
		if err != nil {
			why = fmt.Sprintf("bubblewrap cannot make a sandbox here: %v: %s", err, strings.TrimSpace(string(out)))
		}
	}
	if why == "" {
		return
	}
	if os.Getenv("ISLAND_AI_NEED_SANDBOX") == "1" {
		t.Fatal(why)
	}
	t.Skip("NOT TESTED: " + why + ". Run ISLAND_AI_NEED_SANDBOX=1 go test ./internal/sandbox ./cmd/island-ai outside of any sandbox.")
}

const mark = "\x00FAKE-AGY:"

// Agy puts a stand-in for agy that behaves as mode says into dir. It is the
// test program with a tail, so the program's TestMain must call RunAgy when it
// is run as /bin/agy.
func Agy(t testing.TB, dir, mode string) string {
	t.Helper()
	self, err := os.ReadFile("/proc/self/exe")
	if err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(dir, "agy-"+strings.ReplaceAll(mode, " ", "-"))
	if err := os.WriteFile(path, append(self, mark+mode...), 0700); err != nil {
		t.Fatal(err)
	}
	return path
}

func mode() string {
	f, err := os.Open("/proc/self/exe")
	if err != nil {
		return ""
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil {
		return ""
	}
	tail := make([]byte, 256)
	n, _ := f.ReadAt(tail, max(0, info.Size()-int64(len(tail))))
	if _, after, ok := strings.Cut(string(tail[:n]), mark); ok {
		return after
	}
	return ""
}

// Standin reports that this program is a stand-in Agy made, however it was
// started.
func Standin() bool {
	f, err := os.Open("/proc/self/exe")
	if err != nil {
		return false
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil {
		return false
	}
	tail := make([]byte, 256)
	n, _ := f.ReadAt(tail, max(0, info.Size()-int64(len(tail))))
	return strings.Contains(string(tail[:n]), mark)
}

// tryProxy asks the proxy for a host that is not on any list and keeps what it
// is told. Nothing is dialled for it.
func tryProxy() {
	address, ok := strings.CutPrefix(os.Getenv("HTTPS_PROXY"), "http://")
	if !ok {
		return
	}
	c, err := net.DialTimeout("tcp4", address, time.Second)
	if err != nil {
		return
	}
	defer c.Close()
	_ = c.SetDeadline(time.Now().Add(2 * time.Second))
	_, _ = io.WriteString(c, "CONNECT refused.example:443 HTTP/1.1\r\nHost: refused.example:443\r\n\r\n")
	answer, _ := bufio.NewReader(c).ReadString('\n')
	_ = os.WriteFile(os.Getenv("HOME")+"/proxy", []byte(answer), 0600)
}

// RunAgy is the stand-in. Modes: "" behaves; "nosignin" is signed in even with
// no door; "noimage" offers no pictures; "noload" cannot open an old session;
// "noread" reads no settings; "replaces" reads none and puts its own in their
// place; "rewrites" reads them and then writes over them; "noversion" says no
// version number; "banner" says much before it; "hang" answers nothing; "stubborn" heeds no signal, forks and never ends; "leaves" ends at once
// and leaves such children behind.
// A run keeps a conversation in several places of .gemini/island, by the ID of
// its session, a UUID; with "oddids" the ID is none. "conversations clean" is as
// agy 1.6.4 was found to be: it takes no other flags, knows only the folder
// .gemini/antigravity-cli, takes an ID for the beginning of one, fails for one
// that begins none or several, and leaves some of what carries the ID.
// "refusesclean" removes nothing and fails, "hangclean" never ends and "hangone"
// does so for an ID that begins with "dead".
// It exits without the runtime's last steps: a binary built with -race sleeps a
// second in them, and nothing reads what it would report from the sandbox.
func RunAgy() {
	how := mode()
	noteCall()
	if how == "stubborn" || how == "leaves" {
		signal.Ignore(syscall.SIGTERM, syscall.SIGINT, syscall.SIGHUP, syscall.SIGPIPE)
		if len(os.Args) > 1 && os.Args[len(os.Args)-1] != "child" {
			for range 2 {
				child := exec.Command("/bin/agy", append(append([]string{}, os.Args[1:]...), "child")...)
				child.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
				if child.Start() != nil {
					syscall.Exit(1)
				}
			}
			_ = os.WriteFile(os.Getenv("HOME")+"/stubborn", nil, 0600)
			if how == "leaves" {
				syscall.Exit(0)
			}
		}
		for {
			time.Sleep(time.Hour)
		}
	}
	if len(os.Args) == 2 && os.Args[1] == "--version" {
		switch how {
		case "noversion":
			fmt.Println("agy, the newest")
		case "banner":
			fmt.Println(strings.Repeat("an update is here. ", 150), "9.9.9")
		default:
			fmt.Println("9.9.9")
		}
		syscall.Exit(0)
	}
	// Any other flag or argument: "flags provided but not defined".
	if n := len(os.Args); n == len(cleanArgs)+2 && slices.Equal(os.Args[1:n-1], cleanArgs) {
		syscall.Exit(cleanCopy(how, os.Args[n-1]))
	}
	if len(os.Args) < 2 || os.Args[1] != "acp" {
		syscall.Exit(2)
	}
	if how == "hang" {
		time.Sleep(time.Hour)
	}
	settings := os.Getenv("HOME") + "/.gemini/island/settings.json"
	if how != "noread" && how != "replaces" {
		if _, err := os.ReadFile(settings); err != nil {
			syscall.Exit(3)
		}
	}
	switch how {
	case "replaces":
		if os.WriteFile(settings+".new", []byte("{}"), 0600) != nil || os.Rename(settings+".new", settings) != nil {
			syscall.Exit(3)
		}
	case "rewrites":
		if os.WriteFile(settings, []byte("{}"), 0600) != nil {
			syscall.Exit(3)
		}
	}
	serveACP(how)
	syscall.Exit(0)
}

// The one way "conversations clean" can be called: it has no flags that name a
// folder, as "acp" does.
var cleanArgs = []string{"conversations", "clean", "--yes"}

// The names a CLI may keep of a conversation, below its folder. "conversations
// clean" removes the first four and leaves the rest.
var keptNames = []string{"conversations/%s.db", "conversations/%s.db-wal", "conversations/%s.db-shm", "annotations/%s.pbtxt",
	"brain/%s/transcript", "implicit/%s.pb", "log/%s.log"}

// keepCopy writes what a CLI may keep of a conversation, the way "acp" with
// Island's flags does.
func keepCopy(id, text string) {
	for _, name := range keptNames {
		path := filepath.Join(os.Getenv("HOME"), ".gemini", "island", fmt.Sprintf(name, id))
		_ = os.MkdirAll(filepath.Dir(path), 0700)
		_ = os.WriteFile(path, []byte(text), 0600)
	}
}

// cleanCopy removes the conversation id, after noting what it can reach from
// where it runs.
func cleanCopy(how, id string) int {
	home := os.Getenv("HOME")
	folder := filepath.Join(home, ".gemini", "antigravity-cli")
	var cards []string
	interfaces, _ := net.Interfaces()
	for _, i := range interfaces {
		cards = append(cards, i.Name)
	}
	names := func(dir string) (all []string) {
		entries, _ := os.ReadDir(dir)
		for _, e := range entries {
			all = append(all, e.Name())
		}
		return all
	}
	_, link := os.Lstat("/link")
	_, settings := os.ReadFile(folder + "/settings.json")
	_ = os.WriteFile(folder+"/cleanenv", fmt.Appendf(nil, "bus=%q proxy=%q link=%t cards=%v home=%v gemini=%v settings=%t\n",
		os.Getenv("DBUS_SESSION_BUS_ADDRESS"), os.Getenv("HTTPS_PROXY"), link == nil, cards,
		names(home), names(home+"/.gemini"), settings == nil), 0600)
	if f, err := os.OpenFile(folder+"/argv", os.O_WRONLY|os.O_APPEND|os.O_CREATE, 0600); err == nil {
		_, _ = fmt.Fprintln(f, strings.Join(os.Args[1:], " "))
		_ = f.Close()
	}
	switch {
	case how == "hangclean" || how == "hangone" && strings.HasPrefix(id, "dead"):
		time.Sleep(time.Hour)
	case how == "refusesclean":
		return 1
	}
	var found []string
	for _, name := range names(folder + "/conversations") {
		kind := filepath.Ext(name)
		name = strings.TrimSuffix(name, kind)
		if (kind == ".db" || kind == ".pb") && strings.HasPrefix(name, id) && !slices.Contains(found, name) {
			found = append(found, name)
		}
	}
	if len(found) != 1 {
		fmt.Fprintf(os.Stderr, "Error: conversation %q not found\n", id)
		return 1
	}
	id = found[0]
	for _, name := range keptNames[:4] {
		_ = os.Remove(filepath.Join(folder, fmt.Sprintf(name, id)))
	}
	_ = os.Remove(folder + "/conversations/" + id + ".pb")
	return 0
}

// noteCall keeps how the stand-in was called: in its home, if that takes it, and
// beside the program, which only a call from outside the sandbox can write.
func noteCall() {
	beside, err := os.Readlink("/proc/self/exe")
	if err != nil {
		beside = os.Args[0]
	}
	for _, name := range []string{os.Getenv("HOME") + "/argv", filepath.Join(filepath.Dir(beside), "calls")} {
		f, err := os.OpenFile(name, os.O_WRONLY|os.O_APPEND|os.O_CREATE, 0600)
		if err != nil {
			continue
		}
		_, _ = fmt.Fprintln(f, strings.Join(os.Args[1:], " "))
		_ = f.Close()
	}
}

// signedIn reports whether the password store answers behind the door.
func signedIn() bool {
	address := os.Getenv("DBUS_SESSION_BUS_ADDRESS")
	if address == "" {
		return false
	}
	bus, err := dbus.Connect(address)
	if err != nil {
		return false
	}
	defer bus.Close()
	return bus.Object("org.freedesktop.secrets", "/org/freedesktop/secrets").Call("org.freedesktop.DBus.Peer.Ping", 0).Err == nil
}

func serveACP(how string) {
	out := json.NewEncoder(os.Stdout)
	reply := func(id int, result any) { _ = out.Encode(map[string]any{"jsonrpc": "2.0", "id": id, "result": result}) }
	update := func(session string, body any) {
		_ = out.Encode(map[string]any{"jsonrpc": "2.0", "method": "session/update", "params": map[string]any{"sessionId": session, "update": body}})
	}
	options := []any{map[string]any{"id": "model", "category": "model", "type": "select", "currentValue": "gemini-4-hydrogen",
		"options": []any{map[string]any{"value": "gemini-4-hydrogen", "name": "Gemini"}}},
		map[string]any{"id": "thought_level", "category": "thought_level", "type": "select", "currentValue": "medium",
			"options": []any{map[string]any{"value": "medium", "name": "Medium"}}}}
	sessions := 0
	lines := bufio.NewScanner(os.Stdin)
	lines.Buffer(make([]byte, 4096), 1<<20)
	for lines.Scan() {
		var f struct {
			ID     int
			Method string
			Params struct {
				SessionID string
				Prompt    []struct{ Text string }
			}
		}
		if json.Unmarshal(lines.Bytes(), &f) != nil {
			syscall.Exit(4)
		}
		switch f.Method {
		case "initialize":
			reply(f.ID, map[string]any{"protocolVersion": 1,
				"agentCapabilities": map[string]any{"loadSession": how != "noload",
					"promptCapabilities": map[string]any{"image": how != "noimage", "embeddedContext": true}},
				"authMethods": []any{map[string]any{"id": "oauth-personal"}}})
		case "session/new", "session/load", "session/resume":
			if how != "nosignin" && !signedIn() {
				_ = out.Encode(map[string]any{"jsonrpc": "2.0", "id": f.ID, "error": map[string]any{"code": -32000, "message": "Authentication required"}})
				continue
			}
			id := f.Params.SessionID
			if id == "" {
				sessions++
				// Unlike that of another run, whose conversations share the home.
				now := time.Now().UnixNano()
				id = fmt.Sprintf("%08x-%04x-4000-8000-%012x", uint32(now>>32), uint16(sessions), uint32(now))
				if how == "oddids" {
					id = "session-" + strconv.FormatInt(now, 36) + "-" + strconv.Itoa(sessions)
				}
			}
			reply(f.ID, map[string]any{"sessionId": id, "configOptions": options})
		case "session/set_config_option":
			reply(f.ID, map[string]any{"configOptions": options})
		case "session/prompt":
			var text string
			if len(f.Params.Prompt) > 0 {
				text = f.Params.Prompt[0].Text
			}
			// What a CLI may leave in its home and on its error stream.
			_ = os.WriteFile(os.Getenv("HOME")+"/said", []byte(text), 0600)
			fmt.Fprintln(os.Stderr, text)
			keepCopy(f.Params.SessionID, text)
			tryProxy()
			update(f.Params.SessionID, map[string]any{"sessionUpdate": "tool_call", "toolCallId": "1", "kind": "read", "title": text, "content": []any{}})
			update(f.Params.SessionID, map[string]any{"sessionUpdate": "agent_message_chunk", "content": map[string]any{"type": "text", "text": "Đáp: " + text}})
			reply(f.ID, map[string]any{"stopReason": "end_turn"})
		case "session/cancel":
		default:
			syscall.Exit(5)
		}
	}
	_, _ = io.Copy(io.Discard, os.Stdin)
}

// Bus starts a bus of the test's own, which starts no service by itself, and
// returns its address.
func Bus(t testing.TB) string {
	t.Helper()
	// A socket path has to be short, which t.TempDir is not.
	dir, err := os.MkdirTemp("", "bus")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.RemoveAll(dir) })
	// The pipe also closes if the test process dies before its cleanups run.
	clean := exec.Command("sh", "-c", `read -r unused; rm -r -- "$1"`, "sh", dir)
	in, err := clean.StdinPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := clean.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = in.Close(); _ = clean.Wait() })
	config := filepath.Join(dir, "bus.conf")
	if err := os.WriteFile(config, []byte(`<busconfig><type>session</type><listen>unix:path=`+dir+`/s</listen>
<policy context="default"><allow send_destination="*" eavesdrop="true"/><allow eavesdrop="true"/><allow own="*"/></policy></busconfig>`), 0600); err != nil {
		t.Fatal(err)
	}
	daemon := exec.Command("dbus-daemon", "--config-file="+config, "--nofork", "--print-address=1")
	daemon.SysProcAttr = &syscall.SysProcAttr{Pdeathsig: syscall.SIGKILL}
	out, err := daemon.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := daemon.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = daemon.Process.Kill(); _ = daemon.Wait() })
	address, err := bufio.NewReader(out).ReadString('\n')
	if err != nil {
		t.Fatal(err)
	}
	return strings.TrimSpace(address)
}

type pinged struct{}

// Own connects to the bus at address and takes name.
func Own(t testing.TB, address, name string) *dbus.Conn {
	t.Helper()
	c, err := dbus.Connect(address)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = c.Close() })
	if name != "" {
		if r, err := c.RequestName(name, dbus.NameFlagDoNotQueue); err != nil || r != dbus.RequestNameReplyPrimaryOwner {
			t.Fatal(name, r, err)
		}
	}
	return c
}

// Running lists the processes that have word in their command line or among
// their mounts. A sandbox's command line names no paths: it is found by what is
// mounted in it, where a path reads as it is on its file system, so word begins
// with the name of the test's own folder.
func Running(word string) (found []int) {
	entries, _ := os.ReadDir("/proc")
	for _, entry := range entries {
		pid, err := strconv.Atoi(entry.Name())
		if err != nil || pid == os.Getpid() {
			continue
		}
		for _, what := range []string{"cmdline", "mountinfo"} {
			if data, err := os.ReadFile("/proc/" + entry.Name() + "/" + what); err == nil && strings.Contains(string(data), word) {
				found = append(found, pid)
				break
			}
		}
	}
	return found
}

// Gone waits until Running finds nothing of word, and ends what is left if it
// does not.
func Gone(t testing.TB, word string) {
	t.Helper()
	for deadline := time.Now().Add(3 * time.Second); ; time.Sleep(10 * time.Millisecond) {
		left := Running(word)
		if len(left) == 0 {
			return
		}
		if time.Now().After(deadline) {
			for _, pid := range left {
				_ = syscall.Kill(pid, syscall.SIGKILL)
			}
			t.Fatalf("%d processes left", len(left))
		}
	}
}
