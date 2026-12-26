// Command fake-agy stands in for agy in the VM trial of the installed product:
// ~/.local/bin/agy there. No network of its own, no account. Like the real one
// it is signed in only if the password store has its item, which in the sandbox
// it reaches through the door.
//
// "conversations" behaves as agy 1.6.4 was found to: it takes none of the flags
// of "acp", knows only $HOME/.gemini/antigravity-cli, takes an ID for the
// beginning of one, fails for one that begins none or several, and leaves
// brain/<id>.
//
// Words in a prompt steer an answer:
//
//	[slow=N]   one piece a second for N seconds
//	[quiet=N]  nothing at all for N seconds
//	[big=N]    N KiB of text
//	[net]      asks a Google host through HTTPS_PROXY and says whether it answered
package main

import (
	"bufio"
	"crypto/rand"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/godbus/dbus/v5"
)

// Set when a build of another version, or a bad one, is wanted:
// -ldflags "-X main.version=9.9.2 -X main.flaw=noimage".
var (
	version = "9.9.1"
	flaw    = ""
)

const (
	itemApp  = "island-fake-agy" // the attribute "app" of the item of a sign-in
	netHost  = "cloudcode-pa.googleapis.com"
	loginURL = "https://accounts.google.com/"

	storeName  = "org.freedesktop.secrets"
	storePath  = dbus.ObjectPath("/org/freedesktop/secrets")
	storeIface = "org.freedesktop.Secret."
)

type getenv func(string) string

func main() {
	// The browser stand-in of "login": it only stays.
	if len(os.Args) == 2 && os.Args[1] == "island-browser-standin" {
		time.Sleep(10 * time.Minute)
		return
	}
	os.Exit(run(os.Args[1:], os.Stdin, os.Stdout, os.Stderr, os.Getenv))
}

func run(args []string, in io.Reader, out, errs io.Writer, env getenv) int {
	switch {
	case len(args) == 1 && args[0] == "--version":
		fmt.Fprintln(out, version)
		return 0
	case len(args) == 2 && args[0] == "acp" && args[1] == "--help":
		fmt.Fprintln(out, "Usage: agy acp [--app-data-dir=NAME] [--gemini-dir=DIR] [--include-default-customizations=BOOL]")
		return 0
	case len(args) >= 1 && args[0] == "acp":
		dirs := map[string]string{"--app-data-dir": "antigravity-cli", "--gemini-dir": ".gemini", "--include-default-customizations": "true"}
		for _, a := range args[1:] {
			name, value, ok := strings.Cut(a, "=")
			if _, known := dirs[name]; !ok || !known {
				fmt.Fprintln(errs, "flags provided but not defined:", name)
				return 2
			}
			dirs[name] = value
		}
		return serve(filepath.Join(env("HOME"), dirs["--gemini-dir"], dirs["--app-data-dir"]), in, out, env)
	case len(args) == 2 && args[0] == "login" && args[1] == "--status":
		if bus := connect(env); bus != nil {
			defer bus.Close()
			if found, _ := items(bus); len(found) > 0 {
				fmt.Fprintln(out, "signed in")
				return 0
			}
		}
		fmt.Fprintln(out, "not signed in")
		return 0
	case len(args) == 1 && args[0] == "login":
		return login(out, errs, env)
	case len(args) >= 2 && args[0] == "conversations":
		return conversations(args[1:], in, out, errs, env)
	}
	fmt.Fprintln(errs, "usage: agy [--version|acp|login|conversations]")
	return 2
}

// ---- the sign-in ----

func connect(env getenv) *dbus.Conn {
	address := env("DBUS_SESSION_BUS_ADDRESS")
	if address == "" {
		return nil
	}
	bus, err := dbus.Connect(address)
	if err != nil {
		return nil
	}
	return bus
}

// items are the unlocked and the locked items of the sign-in.
func items(bus *dbus.Conn) (unlocked, locked []dbus.ObjectPath) {
	err := bus.Object(storeName, storePath).Call(storeIface+"Service.SearchItems", 0, map[string]string{"app": itemApp}).Store(&unlocked, &locked)
	if err != nil {
		return nil, nil
	}
	return unlocked, locked
}

// signedIn asks as a client of the password store does: for a locked item it
// has the store ask the owner, and waits for the answer.
func signedIn(env getenv, wait time.Duration) bool {
	bus := connect(env)
	if bus == nil {
		return false
	}
	defer bus.Close()
	unlocked, locked := items(bus)
	if len(unlocked) > 0 {
		return true
	}
	if len(locked) == 0 {
		return false
	}
	signals := make(chan *dbus.Signal, 8)
	bus.Signal(signals)
	_ = bus.AddMatchSignal(dbus.WithMatchInterface(storeIface+"Prompt"), dbus.WithMatchMember("Completed"))
	var done []dbus.ObjectPath
	var prompt dbus.ObjectPath
	if bus.Object(storeName, storePath).Call(storeIface+"Service.Unlock", 0, locked).Store(&done, &prompt) != nil {
		return false
	}
	if prompt == "/" {
		return len(done) > 0
	}
	if bus.Object(storeName, prompt).Call(storeIface+"Prompt.Prompt", 0, "").Err != nil {
		return false
	}
	timeout := time.After(wait)
	for {
		select {
		case s := <-signals:
			if s == nil || s.Path != prompt || len(s.Body) < 1 {
				continue
			}
			dismissed, _ := s.Body[0].(bool)
			unlocked, _ := items(bus)
			return !dismissed && len(unlocked) > 0
		case <-timeout:
			return false
		}
	}
}

type secret struct {
	Session     dbus.ObjectPath
	Parameters  []byte
	Value       []byte
	ContentType string
}

// signIn stores the item of a sign-in in the default collection.
func signIn(bus *dbus.Conn) error {
	store := bus.Object(storeName, storePath)
	var ignored dbus.Variant
	var session dbus.ObjectPath
	if err := store.Call(storeIface+"Service.OpenSession", 0, "plain", dbus.MakeVariant("")).Store(&ignored, &session); err != nil {
		return err
	}
	properties := map[string]dbus.Variant{
		storeIface + "Item.Label":      dbus.MakeVariant("fake agy"),
		storeIface + "Item.Attributes": dbus.MakeVariant(map[string]string{"app": itemApp}),
	}
	var item, prompt dbus.ObjectPath
	return bus.Object(storeName, storePath+"/aliases/default").Call(storeIface+"Collection.CreateItem", 0, properties,
		secret{session, []byte{}, []byte("not a real token"), "text/plain"}, true).Store(&item, &prompt)
}

func inTrial() bool {
	words, _ := os.ReadFile("/proc/cmdline")
	return os.Getenv("ISLAND_TRIAL_SANDBOX") == "1" || slices.Contains(strings.Fields(string(words)), "island.installed=1")
}

// login stores the sign-in and opens a page as agy may: once with xdg-open and
// once with a program of its own as the child that a browser would be.
func login(out, errs io.Writer, env getenv) int {
	if !inTrial() {
		fmt.Fprintln(errs, "not the trial's guest: no login")
		return 1
	}
	bus := connect(env)
	if bus == nil {
		fmt.Fprintln(errs, "no session bus")
		return 1
	}
	defer bus.Close()
	if err := signIn(bus); err != nil {
		fmt.Fprintln(errs, "the password store refused:", err)
		return 1
	}
	fmt.Fprintln(out, "Opening "+loginURL)
	page := exec.Command("xdg-open", loginURL)
	page.Stdin, page.Stdout, page.Stderr = nil, nil, nil
	_ = page.Start()
	if self, err := os.Executable(); err == nil {
		_ = exec.Command(self, "island-browser-standin").Start()
	}
	time.Sleep(5 * time.Second) // long enough to be seen
	fmt.Fprintln(out, "Signed in.")
	return 0
}

// ---- "conversations" ----

func conversations(args []string, in io.Reader, out, errs io.Writer, env getenv) int {
	root := filepath.Join(env("HOME"), ".gemini", "antigravity-cli")
	var ids []string
	entries, _ := os.ReadDir(filepath.Join(root, "conversations"))
	for _, e := range entries {
		kind := filepath.Ext(e.Name())
		if id := strings.TrimSuffix(e.Name(), kind); (kind == ".db" || kind == ".pb") && !slices.Contains(ids, id) {
			ids = append(ids, id)
		}
	}
	switch {
	case len(args) == 1 && args[0] == "list":
		for _, id := range ids {
			fmt.Fprintln(out, id)
		}
		return 0
	case args[0] != "clean":
		fmt.Fprintln(errs, "usage: agy conversations list|clean [--yes] ID")
		return 2
	}
	rest, yes := args[1:], false
	if len(rest) > 0 && rest[0] == "--yes" {
		rest, yes = rest[1:], true
	}
	if len(rest) != 1 || strings.HasPrefix(rest[0], "-") || rest[0] == "" {
		fmt.Fprintln(errs, "flags provided but not defined")
		return 2
	}
	var found []string
	for _, id := range ids {
		if strings.HasPrefix(id, rest[0]) {
			found = append(found, id)
		}
	}
	if len(found) != 1 {
		fmt.Fprintf(errs, "Error: conversation %q not found\n", rest[0])
		return 1
	}
	if !yes {
		fmt.Fprint(out, "Delete? [y/N] ")
		var answer string
		if _, err := fmt.Fscan(in, &answer); err != nil || answer != "y" {
			return 1
		}
	}
	for _, name := range []string{"conversations/%s.db", "conversations/%s.db-wal", "conversations/%s.db-shm", "conversations/%s.pb", "annotations/%s.pbtxt"} {
		_ = os.Remove(filepath.Join(root, fmt.Sprintf(name, found[0])))
	}
	return 0
}

// ---- "acp" ----

type agent struct {
	dir string // the CLI's folder
	env getenv

	mu       sync.Mutex // the output and the fields below
	out      *json.Encoder
	model    string
	effort   string
	stops    map[string]chan struct{}
	answered sync.WaitGroup
}

func (a *agent) write(v map[string]any) {
	v["jsonrpc"] = "2.0"
	a.mu.Lock()
	defer a.mu.Unlock()
	_ = a.out.Encode(v)
}

func (a *agent) reply(id json.RawMessage, result any) {
	a.write(map[string]any{"id": id, "result": result})
}

func (a *agent) refuse(id json.RawMessage, code int, message string) {
	a.write(map[string]any{"id": id, "error": map[string]any{"code": code, "message": message}})
}

func (a *agent) say(session, text string) {
	a.write(map[string]any{"method": "session/update", "params": map[string]any{"sessionId": session,
		"update": map[string]any{"sessionUpdate": "agent_message_chunk", "content": map[string]any{"type": "text", "text": text}}}})
}

func (a *agent) options() []any {
	a.mu.Lock()
	defer a.mu.Unlock()
	choices := func(pairs ...string) (all []any) {
		for i := 0; i < len(pairs); i += 2 {
			all = append(all, map[string]any{"value": pairs[i], "name": pairs[i+1]})
		}
		return all
	}
	return []any{
		map[string]any{"id": "model", "category": "model", "type": "select", "currentValue": a.model,
			"options": choices("gemini-4-hydrogen", "Gemini 4 Hydrogen", "gemini-4-helium", "Gemini 4 Helium")},
		map[string]any{"id": "thought_level", "category": "thought_level", "type": "select", "currentValue": a.effort,
			"options": choices("medium", "Medium", "high", "High")},
	}
}

var sessionID = regexp.MustCompile(`^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$`)

func newID() string {
	var b [16]byte
	_, _ = rand.Read(b[:])
	b[6], b[8] = b[6]&0x0f|0x40, b[8]&0x3f|0x80
	return fmt.Sprintf("%x-%x-%x-%x-%x", b[0:4], b[4:6], b[6:8], b[8:10], b[10:])
}

// keep adds a line to what the CLI keeps of a session, in all the places that
// deleting a conversation has to reach.
func (a *agent) keep(session, line string) int {
	for _, name := range []string{"conversations/%s.db", "annotations/%s.pbtxt", "brain/%s/transcript", "implicit/%s.pb", "log/%s.log"} {
		path := filepath.Join(a.dir, fmt.Sprintf(name, session))
		_ = os.MkdirAll(filepath.Dir(path), 0700)
		if f, err := os.OpenFile(path, os.O_WRONLY|os.O_APPEND|os.O_CREATE, 0600); err == nil {
			_, _ = fmt.Fprintln(f, strings.ReplaceAll(line, "\n", " "))
			_ = f.Close()
		}
	}
	data, _ := os.ReadFile(filepath.Join(a.dir, "conversations", session+".db"))
	return strings.Count(string(data), "\n")
}

func serve(dir string, in io.Reader, out io.Writer, env getenv) int {
	a := &agent{dir: dir, env: env, out: json.NewEncoder(out), model: "gemini-4-hydrogen", effort: "medium", stops: map[string]chan struct{}{}}
	// The real one reads its settings, and the product's check looks for that.
	_, _ = os.ReadFile(filepath.Join(dir, "settings.json"))
	lines := bufio.NewScanner(in)
	lines.Buffer(make([]byte, 64<<10), 64<<20)
	for lines.Scan() {
		var f struct {
			ID     json.RawMessage
			Method string
			Params struct {
				SessionID, ConfigID, Value string
				Prompt                     []struct {
					Type, Text, Data string
					Resource         struct{ Text string }
				}
			}
		}
		if json.Unmarshal(lines.Bytes(), &f) != nil {
			return 4
		}
		switch f.Method {
		case "initialize":
			a.reply(f.ID, map[string]any{"protocolVersion": 1,
				"agentCapabilities": map[string]any{"loadSession": true,
					"promptCapabilities": map[string]any{"image": flaw != "noimage", "audio": true, "embeddedContext": true}},
				"authMethods": []any{map[string]any{"id": "oauth-personal"}}})
		case "session/new", "session/load", "session/resume":
			if !signedIn(env, 2*time.Minute) {
				a.refuse(f.ID, -32000, "Authentication required")
				continue
			}
			id := f.Params.SessionID
			if f.Method == "session/new" {
				id = newID()
			} else if _, err := os.Stat(filepath.Join(dir, "conversations", id+".db")); !sessionID.MatchString(id) || err != nil {
				a.refuse(f.ID, -32002, "session not found")
				continue
			}
			a.reply(f.ID, map[string]any{"sessionId": id, "configOptions": a.options()})
		case "session/set_config_option":
			a.mu.Lock()
			if f.Params.ConfigID == "model" {
				a.model = f.Params.Value
			} else {
				a.effort = f.Params.Value
			}
			a.mu.Unlock()
			a.reply(f.ID, map[string]any{"configOptions": a.options()})
		case "session/prompt":
			var text []string
			files, images := 0, 0
			var note string
			for _, block := range f.Params.Prompt {
				if block.Type == "text" {
					text = append(text, block.Text)
				} else {
					files++
					if block.Type == "image" && block.Data != "" {
						images++
					}
					if block.Type == "resource" && block.Resource.Text == "trial-note" {
						note = "trial-note"
					}
				}
			}
			stop := make(chan struct{})
			a.mu.Lock()
			a.stops[f.Params.SessionID] = stop
			detail := fmt.Sprintf("model=%s image=%d %s", a.model, images, note)
			a.mu.Unlock()
			a.answered.Add(1)
			go a.answer(f.ID, f.Params.SessionID, strings.Join(text, " "), files, detail, stop)
		case "session/cancel":
			a.mu.Lock()
			if stop := a.stops[f.Params.SessionID]; stop != nil {
				close(stop)
				delete(a.stops, f.Params.SessionID)
			}
			a.mu.Unlock()
		default:
			a.refuse(f.ID, -32601, "no such method")
		}
	}
	return 0
}

var directive = regexp.MustCompile(`\[(slow|quiet|big|net)(?:=([0-9]{1,5}))?\]`)

// answer starts with "Đáp <tag>" and ends with "Hết <tag>.", where tag is the
// first word of the prompt: a test tells a whole answer from a cut one.
func (a *agent) answer(id json.RawMessage, session, text string, files int, detail string, stop chan struct{}) {
	defer a.answered.Done()
	turn := a.keep(session, text)
	tag := "?"
	if words := strings.Fields(text); len(words) > 0 {
		tag = words[0]
	}
	cancelled := func() { a.reply(id, map[string]any{"stopReason": "cancelled"}) }
	// pause waits for d and reports that the turn goes on.
	pause := func(d time.Duration) bool {
		select {
		case <-stop:
			return false
		case <-time.After(d):
			return true
		}
	}
	var steps [][]string
	steps = directive.FindAllStringSubmatch(text, -1)
	number := func(s []string) int { n, _ := strconv.Atoi(s[2]); return n }
	for _, s := range steps {
		if s[1] == "quiet" && !pause(time.Duration(number(s))*time.Second) {
			cancelled()
			return
		}
	}
	head := fmt.Sprintf("Đáp %s của agy %s, lượt %d.", tag, version, turn)
	if files > 0 {
		head += fmt.Sprintf(" Có %d tệp.", files)
	}
	a.say(session, head+" "+detail+"\n\n")
	for _, s := range steps {
		switch s[1] {
		case "slow":
			for i := range number(s) {
				if !pause(time.Second) {
					cancelled()
					return
				}
				if tag == "q-reopen" {
					a.say(session, fmt.Sprintf("part%02d ", i+1))
				} else {
					a.say(session, ". ")
				}
			}
		case "big":
			piece := strings.Repeat("Đoạn chữ dài để thử bộ nhớ và đĩa. ", 24) + "\n\n"
			for said := 0; said < number(s)<<10; said += len(piece) {
				a.say(session, piece)
			}
		case "net":
			a.say(session, "mạng: "+a.net()+"\n\n")
		}
	}
	a.say(session, "Hết "+tag+".")
	a.reply(id, map[string]any{"stopReason": "end_turn"})
}

// net sends a line to a Google host through the proxy and expects one back: in
// the VM a stand-in of the guest answers there.
func (a *agent) net() string {
	address, ok := strings.CutPrefix(a.env("HTTPS_PROXY"), "http://")
	if !ok {
		return "fail no-proxy"
	}
	c, err := net.DialTimeout("tcp4", address, 2*time.Second)
	if err != nil {
		return "fail proxy"
	}
	defer c.Close()
	_ = c.SetDeadline(time.Now().Add(8 * time.Second))
	_, _ = io.WriteString(c, "CONNECT "+netHost+":443 HTTP/1.1\r\nHost: "+netHost+":443\r\n\r\n")
	r := bufio.NewReader(c)
	status, err := r.ReadString('\n')
	if err != nil || !strings.Contains(status, " 200 ") {
		return "fail refused"
	}
	if _, err := r.ReadString('\n'); err != nil {
		return "fail refused"
	}
	_, _ = io.WriteString(c, "PING\n")
	if line, err := r.ReadString('\n'); err != nil || line != "PONG\n" {
		return "fail upstream"
	}
	return "ok"
}
