package main

import (
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/godbus/dbus/v5"
)

const busName = "org.example.IslandProbe"
const probePath = "/Probe"
const binary = "/usr/bin/plasmawindowed"
const hidden = "org.example.islandprobe"

type probe struct {
	sync.Mutex
	conn     *dbus.Conn
	desktop  *dbus.Conn
	windows  map[int]bool
	current  *review
	session  login
	attempts int
	result   chan bool
	held     chan string
}

func (p *probe) observe(sender dbus.Sender, pid, state string) *dbus.Error {
	var owner string
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	if p.desktop.BusObject().CallWithContext(ctx, "org.freedesktop.DBus.GetNameOwner", 0, "org.kde.KWin").Store(&owner) != nil || owner != string(sender) {
		return dbus.NewError(busName+".Denied", nil)
	}
	id, err := strconv.Atoi(pid)
	if err == nil && id > 0 {
		p.Lock()
		p.windows[id] = state == "added"
		p.Unlock()
	}
	return nil
}

func (p *probe) challenge(sender dbus.Sender) (string, *dbus.Error) {
	p.Lock()
	defer p.Unlock()
	if p.current == nil {
		return "", nil
	}
	token := p.current.issue(sender)
	if token == "" {
		fmt.Println("WINDOW_DECLINED challenge")
	}
	return token, nil
}

func (p *probe) prove(sender dbus.Sender, token string) (bool, *dbus.Error) {
	p.Lock()
	defer p.Unlock()
	if p.current == nil || p.current.peer != sender {
		return false, nil
	}
	if p.held != nil {
		select {
		case p.held <- token:
		default:
		}
		return false, nil
	}
	ok := p.current.consume(sender, token, p.session)
	p.attempts++
	fmt.Printf("WINDOW_DECISION %d %t\n", p.attempts, ok)
	if ok != (p.attempts == 2) || p.attempts == 3 {
		select {
		case p.result <- p.attempts == 3 && !ok:
		default:
		}
	}
	return ok, nil
}

// The caller holds the probe lock and has not waited for this child. Until
// Wait, the PID cannot be recycled. Only KWin can supply the window evidence.
func (p *probe) matches(sender dbus.Sender, pid int, unit string) bool {
	var owner uint32
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	if p.conn.BusObject().CallWithContext(ctx, "org.freedesktop.DBus.GetConnectionUnixProcessID", 0, string(sender)).Store(&owner) != nil || int(owner) != pid {
		return false
	}
	proc := fmt.Sprintf("/proc/%d/", pid)
	exe, err := os.Readlink(proc + "exe")
	if err != nil || exe != binary || !p.windows[pid] {
		return false
	}
	cg, err := os.ReadFile(proc + "cgroup")
	if err != nil || !strings.HasPrefix(string(cg), "0::/user.slice/") || !strings.HasSuffix(string(cg), "/islandprobe.slice/"+unit+".scope\n") {
		return false
	}
	weight, err := os.ReadFile("/sys/fs/cgroup" + strings.TrimSpace(string(cg[3:])) + "/cpu.weight")
	return err == nil && strings.TrimSpace(string(weight)) == "200"
}

func pss(pid int) int {
	b, err := os.ReadFile(fmt.Sprintf("/proc/%d/smaps_rollup", pid))
	if err == nil {
		for line := range strings.Lines(string(b)) {
			var n int
			if _, err := fmt.Sscanf(line, "Pss: %d kB", &n); err == nil {
				return n
			}
		}
	}
	return 0
}

func (p *probe) launch(ctx context.Context, index int, plugin string) (*exec.Cmd, error) {
	unit := fmt.Sprintf("islandprobe%d", index)
	args := []string{"--user", "--quiet", "--scope", "--unit=" + unit, "--slice=islandprobe.slice", "--property=CPUWeight=200"}
	if addr := os.Getenv("WINDOW_BUS"); addr != "" {
		args = append(args, "/usr/bin/env", "DBUS_SESSION_BUS_ADDRESS="+addr, "XDG_CONFIG_HOME="+os.Getenv("XDG_RUNTIME_DIR")+"/probe-config")
		if index != 1 {
			args = append(args, "QT_QUICK_BACKEND=software")
		}
	}
	cmd := exec.Command("/usr/bin/systemd-run", append(args, binary, plugin)...)
	cmd.Stderr = os.Stderr
	p.Lock()
	defer p.Unlock()
	if err := cmd.Start(); err != nil {
		return nil, err
	}
	p.session = login{"guest", uint64(index)}
	p.attempts = 0
	p.result = make(chan bool, 1)
	p.held = nil
	if plugin == "org.example.islandpending" {
		p.held = make(chan string, 1)
	}
	p.current = newReview(ctx, p.session, func(sender dbus.Sender) bool { return p.matches(sender, cmd.Process.Pid, unit) })
	return cmd, nil
}

func (p *probe) trial(ctx context.Context, index int, plugin string) (*exec.Cmd, error) {
	cmd, err := p.launch(ctx, index, plugin)
	if err != nil {
		return nil, err
	}
	pid := cmd.Process.Pid
	select {
	case ok := <-p.result:
		if !ok {
			return cmd, errors.New("unexpected proof sequence")
		}
		time.Sleep(1200 * time.Millisecond)
		mem := pss(pid)
		if mem <= 0 {
			return cmd, errors.New("PSS unavailable")
		}
		fmt.Printf("WINDOW_VERIFIED %d pid=%d pss_kib=%d\n", index, pid, mem)
		return cmd, nil
	case <-time.After(8 * time.Second):
		p.Lock()
		defer p.Unlock()
		exe, _ := os.Readlink(fmt.Sprintf("/proc/%d/exe", pid))
		fmt.Printf("WINDOW_TIMEOUT %d exe=%t kwin=%t challenge=%t proofs=%d\n", index, exe == binary, p.windows[pid], p.current.peer != "", p.attempts)
		return cmd, errors.New("no proof")
	}
}

func closeChild(cmd *exec.Cmd) {
	if cmd != nil {
		cmd.Process.Kill()
		cmd.Wait()
	}
}

// This applet returns its unmodified proof for a deferred decision. The
// same proof must fail once its process has exited and lost its bus name.
func (p *probe) death(ctx context.Context) error {
	cmd, err := p.launch(ctx, 5, "org.example.islandpending")
	if err != nil {
		return err
	}
	select {
	case token := <-p.held:
		closeChild(cmd)
		p.Lock()
		defer p.Unlock()
		if token == "" || token != p.current.token || p.current.consume(p.current.peer, token, p.session) {
			return errors.New("death check")
		}
		fmt.Println("WINDOW_DEAD denied")
		return nil
	case <-time.After(8 * time.Second):
		closeChild(cmd)
		return errors.New("pending review timeout")
	}
}

func (p *probe) broken(ctx context.Context) error {
	cmd, err := p.launch(ctx, 6, "org.example.islandbroken")
	if err != nil {
		return err
	}
	defer closeChild(cmd)
	time.Sleep(3 * time.Second)
	p.Lock()
	defer p.Unlock()
	if p.current.peer != "" || p.attempts != 0 {
		return errors.New("broken import received challenge")
	}
	fmt.Println("WINDOW_BROKEN denied")
	return nil
}

func checkRuntime(path string) error {
	if _, err := exec.LookPath(path); err != nil {
		return errors.New("runtime unavailable")
	}
	return nil
}

func exercise() error {
	if checkRuntime("/run/island/missing") == nil {
		return errors.New("missing runtime control")
	}
	fmt.Println("WINDOW_MISSING denied")
	if err := checkRuntime(binary); err != nil {
		return err
	}
	bus, err := dbus.ConnectSessionBus()
	if err != nil {
		return err
	}
	defer bus.Close()
	p := &probe{desktop: bus, conn: bus, windows: make(map[int]bool)}
	if err := bus.ExportMethodTable(map[string]any{"Observe": p.observe}, probePath, busName); err != nil {
		return err
	}
	if owner, err := bus.RequestName(busName, dbus.NameFlagDoNotQueue); err != nil || owner != dbus.RequestNameReplyPrimaryOwner {
		return errors.New("bus unavailable")
	}
	private := os.Getenv("WINDOW_BUS")
	if private != "" {
		conn, err := dbus.Connect(private)
		if err != nil {
			return errors.New("private bus")
		}
		defer conn.Close()
		p.conn = conn
		if owner, err := conn.RequestName(busName, dbus.NameFlagDoNotQueue); err != nil || owner != dbus.RequestNameReplyPrimaryOwner {
			return errors.New("private name")
		}
	}
	api := map[string]any{"Challenge": p.challenge, "Prove": p.prove}
	if private == "" {
		api["Observe"] = p.observe
	}
	if err := p.conn.ExportMethodTable(api, probePath, busName); err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 60*time.Second)
	defer cancel()
	kwin := bus.Object("org.kde.KWin", "/Scripting")
	var id int32
	if err := kwin.CallWithContext(ctx, "org.kde.kwin.Scripting.loadScript", 0, "/run/island/observe.js", "windowprobe").Store(&id); err != nil || id < 0 {
		return errors.New("observer load")
	}
	script := bus.Object("org.kde.KWin", dbus.ObjectPath(fmt.Sprintf("/Scripting/Script%d", id)))
	if err := script.CallWithContext(ctx, "org.kde.kwin.Script.run", 0).Err; err != nil {
		return errors.New("observer start")
	}
	defer kwin.Call("org.kde.kwin.Scripting.unloadScript", 0, "windowprobe")
	if private == "" {
		fmt.Println("WINDOW_MODE shared")
		first, err := p.trial(ctx, 1, hidden)
		if err != nil {
			closeChild(first)
			return err
		}
		duplicate, err := p.launch(ctx, 2, hidden)
		if err != nil {
			closeChild(first)
			return err
		}
		time.Sleep(2 * time.Second)
		p.Lock()
		_, readErr := os.Readlink(fmt.Sprintf("/proc/%d/exe", duplicate.Process.Pid))
		forwarded := os.IsNotExist(readErr) && p.windows[first.Process.Pid] && p.current.peer == ""
		p.Unlock()
		closeChild(duplicate)
		closeChild(first)
		fmt.Printf("WINDOW_SECOND blocked=%t\n", forwarded)
		if !forwarded {
			return errors.New("duplicate behavior changed")
		}
		return nil
	}
	fmt.Println("WINDOW_MODE private")
	// Hold the bus, applet and scope settings fixed. Compare Qt Quick
	// backends before starting the independent desktop control.
	for i := 1; i <= 2; i++ {
		child, err := p.trial(ctx, i, hidden)
		closeChild(child)
		if err != nil {
			return err
		}
	}
	// This unrelated widget stays in the test runner's scope. Never
	// move it, signal it or count it toward the managed UI's PSS.
	control := exec.Command(binary, "org.example.islandvisible")
	if err := control.Start(); err != nil {
		return err
	}
	time.Sleep(3 * time.Second)
	p.Lock()
	other := p.windows[control.Process.Pid]
	p.Unlock()
	fmt.Printf("WINDOW_CONTROL independent=%t\n", other)
	for i := 3; i <= 4; i++ {
		child, err := p.trial(ctx, i, hidden)
		closeChild(child)
		if err != nil {
			return err
		}
	}
	if err := p.death(ctx); err != nil {
		return err
	}
	if err := p.broken(ctx); err != nil {
		return err
	}
	p.Lock()
	survives := p.windows[control.Process.Pid]
	p.Unlock()
	if !other || !survives {
		return errors.New("control window missing")
	}
	fmt.Println("WINDOW_DONE")
	return nil
}

func main() {
	cmdline, _ := os.ReadFile("/proc/cmdline")
	if os.Getuid() == 0 || os.Args[0] != "/run/island/windowprobe" || !strings.Contains(string(cmdline), "island.window=1") || os.Getenv("XDG_SESSION_TYPE") != "wayland" {
		os.Exit(2)
	}
	if err := exercise(); err != nil {
		fmt.Println("WINDOW_BLOCKED", err)
		os.Exit(1)
	}
}
