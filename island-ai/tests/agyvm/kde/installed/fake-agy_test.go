package main

import (
	"bufio"
	"encoding/json"
	"io"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/godbus/dbus/v5"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/sandboxtest"
)

// env is what a test hands the stand-in instead of its own environment.
type env map[string]string

func (e env) get(name string) string { return e[name] }

func call(t *testing.T, e env, args ...string) (int, string) {
	t.Helper()
	var out, errs strings.Builder
	code := run(args, strings.NewReader(""), &out, &errs, e.get)
	return code, out.String() + errs.String()
}

// store is a password store on a private bus: one item, locked or not.
type store struct {
	mu     sync.Mutex
	items  int
	locked bool
	made   []map[string]string
}

func (s *store) set(items int, locked bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.items, s.locked = items, locked
}

func (s *store) SearchItems(want map[string]string) ([]dbus.ObjectPath, []dbus.ObjectPath, *dbus.Error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	none := []dbus.ObjectPath{}
	if want["app"] != itemApp || s.items == 0 {
		return none, none, nil
	}
	item := []dbus.ObjectPath{"/org/freedesktop/secrets/collection/test/1"}
	if s.locked {
		return none, item, nil
	}
	return item, none, nil
}

func secretBus(t *testing.T, s *store) string {
	t.Helper()
	address := sandboxtest.Bus(t)
	conn := sandboxtest.Own(t, address, "org.freedesktop.secrets")
	err := conn.ExportMethodTable(map[string]any{"SearchItems": s.SearchItems}, "/org/freedesktop/secrets", "org.freedesktop.Secret.Service")
	if err != nil {
		t.Fatal(err)
	}
	return address
}

func TestVersion(t *testing.T) {
	code, said := call(t, env{}, "--version")
	if code != 0 || !strings.Contains(said, version) {
		t.Fatal(code, said)
	}
}

func TestAcpHelp(t *testing.T) {
	code, said := call(t, env{}, "acp", "--help")
	if code != 0 || !strings.Contains(said, "--gemini-dir") {
		t.Fatal(code, said)
	}
}

func TestUnknownCommandFails(t *testing.T) {
	for _, args := range [][]string{{}, {"logout"}, {"conversations"}, {"conversations", "clean", "--gemini-dir=x", "a"}, {"acp", "--nonsense"}} {
		if code, _ := call(t, env{"HOME": t.TempDir()}, args...); code != 2 {
			t.Errorf("%v: %d", args, code)
		}
	}
}

func TestLoginStatus(t *testing.T) {
	s := &store{}
	e := env{"HOME": t.TempDir(), "DBUS_SESSION_BUS_ADDRESS": secretBus(t, s)}
	if _, said := call(t, e, "login", "--status"); !strings.Contains(said, "not signed in") {
		t.Fatal(said)
	}
	s.set(1, false)
	if _, said := call(t, e, "login", "--status"); strings.Contains(said, "not") || !strings.Contains(said, "signed in") {
		t.Fatal(said)
	}
	s.set(1, true)
	if _, said := call(t, e, "login", "--status"); !strings.Contains(said, "not signed in") {
		t.Fatal(said)
	}
	if _, said := call(t, env{}, "login", "--status"); !strings.Contains(said, "not signed in") {
		t.Fatal("with no bus:", said)
	}
}

const (
	one = "11111111-2222-4333-8444-555555555555"
	two = "11111111-9999-4333-8444-555555555555"
)

func kept(t *testing.T, home string, ids ...string) string {
	t.Helper()
	root := filepath.Join(home, ".gemini", "antigravity-cli")
	for _, id := range ids {
		for _, name := range []string{"conversations/" + id + ".db", "brain/" + id + "/transcript"} {
			path := filepath.Join(root, name)
			if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(path, []byte("x"), 0600); err != nil {
				t.Fatal(err)
			}
		}
	}
	return root
}

func there(path string) bool { _, err := os.Stat(path); return err == nil }

func TestCleanRemovesOneAndLeavesBrain(t *testing.T) {
	home := t.TempDir()
	root := kept(t, home, one, two)
	if code, said := call(t, env{"HOME": home}, "conversations", "clean", "--yes", one); code != 0 {
		t.Fatal(code, said)
	}
	if there(root+"/conversations/"+one+".db") || !there(root+"/conversations/"+two+".db") {
		t.Fatal("the wrong conversation")
	}
	if !there(root + "/brain/" + one + "/transcript") {
		t.Fatal("the real agy leaves brain/<id>")
	}
}

func TestCleanTakesAPrefixAndFailsWhenNotOne(t *testing.T) {
	home := t.TempDir()
	root := kept(t, home, one, two)
	for _, id := range []string{"11111111", "33333333"} {
		if code, _ := call(t, env{"HOME": home}, "conversations", "clean", "--yes", id); code != 1 {
			t.Fatal(id, code)
		}
	}
	if code, _ := call(t, env{"HOME": home}, "conversations", "clean", "--yes", "11111111-2"); code != 0 || there(root+"/conversations/"+one+".db") {
		t.Fatal("a prefix of one is that one", code)
	}
}

func TestList(t *testing.T) {
	home := t.TempDir()
	kept(t, home, one, two)
	code, said := call(t, env{"HOME": home}, "conversations", "list")
	if code != 0 || !strings.Contains(said, one) || !strings.Contains(said, two) {
		t.Fatal(code, said)
	}
}

// client is a stand-in that runs "acp" and is talked to.
type client struct {
	t     *testing.T
	in    *io.PipeWriter
	lines chan map[string]any
	code  chan int
	id    int
}

func start(t *testing.T, e env) *client {
	t.Helper()
	inR, inW := io.Pipe()
	outR, outW := io.Pipe()
	a := &client{t: t, in: inW, lines: make(chan map[string]any, 256), code: make(chan int, 1)}
	go func() {
		a.code <- run([]string{"acp", "--app-data-dir=island", "--gemini-dir=.gemini", "--include-default-customizations=false"}, inR, outW, io.Discard, e.get)
		outW.Close()
	}()
	go func() {
		s := bufio.NewScanner(outR)
		s.Buffer(make([]byte, 4096), 8<<20)
		for s.Scan() {
			var frame map[string]any
			if json.Unmarshal(s.Bytes(), &frame) == nil {
				a.lines <- frame
			}
		}
		close(a.lines)
	}()
	t.Cleanup(func() { inW.Close() })
	return a
}

func (a *client) send(method string, params any) int {
	a.id++
	data, _ := json.Marshal(map[string]any{"jsonrpc": "2.0", "id": a.id, "method": method, "params": params})
	if _, err := a.in.Write(append(data, '\n')); err != nil {
		a.t.Fatal(err)
	}
	return a.id
}

// reply reads up to the answer to request id and gives the text streamed before it.
func (a *client) reply(id int) (map[string]any, string) {
	a.t.Helper()
	var text strings.Builder
	for {
		select {
		case f, ok := <-a.lines:
			if !ok {
				a.t.Fatal("it ended")
			}
			if f["method"] == "session/update" {
				update := f["params"].(map[string]any)["update"].(map[string]any)
				if content, ok := update["content"].(map[string]any); ok {
					text.WriteString(content["text"].(string))
				}
				continue
			}
			if f["id"] != float64(id) {
				a.t.Fatal("unexpected", f)
			}
			return f, text.String()
		case <-time.After(10 * time.Second):
			a.t.Fatal("no answer")
		}
	}
}

func result(t *testing.T, f map[string]any) map[string]any {
	t.Helper()
	r, ok := f["result"].(map[string]any)
	if !ok {
		t.Fatal(f)
	}
	return r
}

func errorCode(f map[string]any) float64 {
	e, _ := f["error"].(map[string]any)
	code, _ := e["code"].(float64)
	return code
}

func open(a *client) string {
	a.t.Helper()
	a.reply(a.send("initialize", map[string]any{"protocolVersion": 1}))
	f, _ := a.reply(a.send("session/new", map[string]any{}))
	return result(a.t, f)["sessionId"].(string)
}

func ask(a *client, session, text string) int {
	return a.send("session/prompt", map[string]any{"sessionId": session, "prompt": []any{map[string]any{"type": "text", "text": text}}})
}

func withSignIn(t *testing.T) env {
	t.Helper()
	return env{"HOME": t.TempDir(), "DBUS_SESSION_BUS_ADDRESS": secretBus(t, &store{items: 1})}
}

func TestSignedOutWithNoDoor(t *testing.T) {
	a := start(t, env{"HOME": t.TempDir()})
	f, _ := a.reply(a.send("initialize", map[string]any{"protocolVersion": 1}))
	caps := result(t, f)["agentCapabilities"].(map[string]any)
	if caps["loadSession"] != true || caps["promptCapabilities"].(map[string]any)["image"] != true {
		t.Fatal(caps)
	}
	f, _ = a.reply(a.send("session/new", map[string]any{}))
	if errorCode(f) != -32000 {
		t.Fatal(f)
	}
}

func TestBadBuildOffersNoPictures(t *testing.T) {
	flaw = "noimage"
	defer func() { flaw = "" }()
	a := start(t, env{"HOME": t.TempDir()})
	f, _ := a.reply(a.send("initialize", map[string]any{"protocolVersion": 1}))
	caps := result(t, f)["agentCapabilities"].(map[string]any)
	if caps["promptCapabilities"].(map[string]any)["image"] != false {
		t.Fatal(caps)
	}
}

func TestPromptKeepsTheConversationForALaterRun(t *testing.T) {
	e := withSignIn(t)
	a := start(t, e)
	session := open(a)
	f, text := a.reply(ask(a, session, "q1 xin chào"))
	if result(t, f)["stopReason"] != "end_turn" || !strings.Contains(text, "Đáp q1 ") || !strings.Contains(text, "lượt 1.") || !strings.HasSuffix(text, "Hết q1.") {
		t.Fatal(text)
	}
	a.in.Close()
	<-a.code
	root := filepath.Join(e["HOME"], ".gemini", "island")
	for _, name := range []string{"conversations/" + session + ".db", "brain/" + session + "/transcript", "log/" + session + ".log"} {
		if !there(filepath.Join(root, name)) {
			t.Fatal("no", name)
		}
	}
	b := start(t, e)
	b.reply(b.send("initialize", map[string]any{"protocolVersion": 1}))
	f, _ = b.reply(b.send("session/load", map[string]any{"sessionId": session}))
	result(t, f)
	_, text = b.reply(ask(b, session, "q2 nữa"))
	if !strings.Contains(text, "lượt 2.") {
		t.Fatal(text)
	}
	f, _ = b.reply(b.send("session/load", map[string]any{"sessionId": one}))
	if errorCode(f) != -32002 {
		t.Fatal(f)
	}
}

func TestCancelEndsASlowAnswer(t *testing.T) {
	a := start(t, withSignIn(t))
	session := open(a)
	began := time.Now()
	id := ask(a, session, "q3 [slow=30]")
	<-a.lines // the first piece
	if _, err := io.WriteString(a.in, `{"jsonrpc":"2.0","method":"session/cancel","params":{"sessionId":"`+session+`"}}`+"\n"); err != nil {
		t.Fatal(err)
	}
	f, text := a.reply(id)
	if result(t, f)["stopReason"] != "cancelled" || strings.Contains(text, "Hết q3") || time.Since(began) > 5*time.Second {
		t.Fatal(f, text)
	}
}

func TestDirectives(t *testing.T) {
	a := start(t, withSignIn(t))
	session := open(a)
	_, text := a.reply(ask(a, session, "q4 [big=40]"))
	if len(text) < 40<<10 || !strings.HasSuffix(text, "Hết q4.") {
		t.Fatal(len(text))
	}
	began := time.Now()
	_, text = a.reply(ask(a, session, "q5 [quiet=1]"))
	if time.Since(began) < time.Second || !strings.Contains(text, "Hết q5.") {
		t.Fatal(text)
	}
	_, text = a.reply(ask(a, session, "q6 [net]"))
	if !strings.Contains(text, "mạng: fail") {
		t.Fatal("with no proxy:", text)
	}
}

func TestSetConfigOption(t *testing.T) {
	a := start(t, withSignIn(t))
	session := open(a)
	f, _ := a.reply(a.send("session/set_config_option", map[string]any{"sessionId": session, "configId": "model", "value": "gemini-4-helium"}))
	options := result(t, f)["configOptions"].([]any)
	if options[0].(map[string]any)["currentValue"] != "gemini-4-helium" {
		t.Fatal(options)
	}
}

func TestLoginRefusesOutsideTrial(t *testing.T) {
	t.Setenv("ISLAND_TRIAL_SANDBOX", "")
	code, text := call(t, env{}, "login")
	if code == 0 || !strings.Contains(text, "not the trial's") {
		t.Fatal(code, text)
	}
}

func TestAnswerIdentifiesModelAndAttachments(t *testing.T) {
	a := start(t, env{"HOME": t.TempDir()})
	session := one
	a.reply(a.send("session/set_config_option", map[string]any{"sessionId": session, "configId": "model", "value": "gemini-4-helium"}))
	_, text := a.reply(a.send("session/prompt", map[string]any{"sessionId": session, "prompt": []any{
		map[string]string{"type": "text", "text": "q-files"},
		map[string]string{"type": "image", "data": "YQ=="},
		map[string]any{"type": "resource", "resource": map[string]string{"text": "trial-note"}},
	}}))
	for _, word := range []string{"gemini-4-helium", "trial-note", "image=1"} {
		if !strings.Contains(text, word) {
			t.Error(word, text)
		}
	}
}

func TestStreamHasDistinctOrderedPieces(t *testing.T) {
	a := start(t, env{"HOME": t.TempDir()})
	_, text := a.reply(ask(a, one, "q-reopen [slow=2]"))
	if !strings.Contains(text, "part01 part02 ") {
		t.Fatal(text)
	}
}
