package main

import (
	"bufio"
	"encoding/json"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/godbus/dbus/v5"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/sandboxtest"
)

// driver answers commands as the widget in plasmashell does.
func driver(t *testing.T, address, name string, answer func(map[string]any) map[string]any) {
	t.Helper()
	bus := sandboxtest.Own(t, address, "")
	stop := make(chan struct{})
	done := make(chan struct{})
	t.Cleanup(func() { close(stop); <-done })
	go func() {
		defer close(done)
		object := bus.Object(busName, busPath)
		for {
			select {
			case <-stop:
				return
			case <-time.After(10 * time.Millisecond):
			}
			var raw string
			if object.Call(busName+".Next", 0, name).Store(&raw) != nil || raw == "" {
				continue
			}
			var command struct {
				ID      uint32
				Command map[string]any
			}
			if json.Unmarshal([]byte(raw), &command) != nil {
				continue
			}
			data, _ := json.Marshal(answer(command.Command))
			object.Call(busName+".Done", 0, name, command.ID, string(data))
		}
	}()
}

func served(t *testing.T) (address string, client *dbus.Conn) {
	t.Helper()
	address = sandboxtest.Bus(t)
	server := sandboxtest.Own(t, address, "")
	if _, err := newController(server, address); err != nil {
		t.Fatal(err)
	}
	return address, sandboxtest.Own(t, address, "")
}

func TestCommandGoesToADriverAndComesBack(t *testing.T) {
	address, client := served(t)
	driver(t, address, "Virtual-1", func(c map[string]any) map[string]any { return map[string]any{"got": c["op"], "text": c["text"]} })
	out, err := runUI(client, "", 5*time.Second, []string{"type", "text=xin chào = 2"})
	if err != nil || out != `{"got":"type","text":"xin chào = 2"}` {
		t.Fatal(out, err)
	}
}

func TestEveryDriverAnswersAll(t *testing.T) {
	address, client := served(t)
	for _, name := range []string{"Virtual-1", "Virtual-2"} {
		driver(t, address, name, func(map[string]any) map[string]any { return map[string]any{"ok": true} })
	}
	for deadline := time.Now().Add(5 * time.Second); ; time.Sleep(20 * time.Millisecond) {
		out, err := runUI(client, "*", 5*time.Second, []string{"state"})
		if err == nil && out == `[{"driver":"Virtual-1","result":{"ok":true}},{"driver":"Virtual-2","result":{"ok":true}}]` {
			return
		}
		if time.Now().After(deadline) {
			t.Fatal(out, err)
		}
	}
}

// A panel that was taken away has a driver that asked a moment ago and will not
// ask again: it must not cost the others their answer.
func TestADriverThatIsGoneDoesNotFailTheOthers(t *testing.T) {
	address, client := served(t)
	driver(t, address, "Virtual-2#live", func(map[string]any) map[string]any { return map[string]any{"ok": true} })
	if _, err := runUI(client, "Virtual-2#live", 5*time.Second, []string{"state"}); err != nil {
		t.Fatal(err)
	}
	gone := sandboxtest.Own(t, address, "")
	var raw string
	if err := gone.Object(busName, busPath).Call(busName+".Next", 0, "Virtual-1#gone").Store(&raw); err != nil {
		t.Fatal(err)
	}
	began := time.Now()
	out, err := runUI(client, "*", 20*time.Second, []string{"state"})
	if err != nil || out != `[{"driver":"Virtual-2#live","result":{"ok":true}}]` || time.Since(began) > 6*time.Second {
		t.Fatal(out, err, time.Since(began))
	}
}

// Asked alone, one that is gone is known as soon as no driver at all is.
func TestOneDriverThatIsGoneIsKnownSoon(t *testing.T) {
	address, client := served(t)
	gone := sandboxtest.Own(t, address, "")
	var raw string
	if err := gone.Object(busName, busPath).Call(busName+".Next", 0, "gone").Store(&raw); err != nil {
		t.Fatal(err)
	}
	began := time.Now()
	_, err := runUI(client, "gone", 20*time.Second, []string{"state"})
	if err == nil || !strings.Contains(err.Error(), "NoDriver") || time.Since(began) > 6*time.Second {
		t.Fatal(err, time.Since(began))
	}
}

// A step asks the driver many times. With none there, as when plasmashell is
// gone, each question must not take as long as a slow command may.
func TestNoDriverIsKnownSoon(t *testing.T) {
	_, client := served(t)
	began := time.Now()
	_, err := runUI(client, "", 20*time.Second, []string{"state"})
	if err == nil || !strings.Contains(err.Error(), "NoDriver") || time.Since(began) > 6*time.Second {
		t.Fatal(err, time.Since(began))
	}
}

func TestNoDriverIsAnError(t *testing.T) {
	_, client := served(t)
	if out, err := runUI(client, "", 200*time.Millisecond, []string{"state"}); err == nil {
		t.Fatal(out)
	}
}

func TestAnErrorOfTheDriverIsAnError(t *testing.T) {
	address, client := served(t)
	driver(t, address, "a", func(map[string]any) map[string]any { return map[string]any{"error": "no-button"} })
	out, err := runUI(client, "", 5*time.Second, []string{"click", "name=aiSend"})
	if err == nil || !strings.Contains(out, "no-button") {
		t.Fatal(out, err)
	}
}

func TestNotificationsOfTheHelperAreRecorded(t *testing.T) {
	address, client := served(t)
	sink := sandboxtest.Own(t, address, "org.freedesktop.Notifications")
	err := sink.ExportMethodTable(map[string]any{"Notify": func(string, uint32, string, string, string, []string, map[string]dbus.Variant, int32) (uint32, *dbus.Error) {
		return 7, nil
	}}, "/org/freedesktop/Notifications", "org.freedesktop.Notifications")
	if err != nil {
		t.Fatal(err)
	}
	sender := sandboxtest.Own(t, address, "")
	for _, app := range []string{"Other", "Island AI"} {
		call := sender.Object("org.freedesktop.Notifications", "/org/freedesktop/Notifications").Call("org.freedesktop.Notifications.Notify", 0,
			app, uint32(0), "", "Gemini đã trả lời xong", "", []string{}, map[string]dbus.Variant{}, int32(-1))
		if call.Err != nil {
			t.Fatal(call.Err)
		}
	}
	for deadline := time.Now().Add(5 * time.Second); ; time.Sleep(20 * time.Millisecond) {
		var out string
		if err := client.Object(busName, busPath).Call(busName+".Notified", 0).Store(&out); err != nil {
			t.Fatal(err)
		}
		if out == `[{"summary":"Gemini đã trả lời xong","body":""}]` {
			return
		}
		if time.Now().After(deadline) {
			t.Fatal(out)
		}
	}
}

func TestUpstreamAnswersPing(t *testing.T) {
	l, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	go upstream(l)
	c, err := net.Dial("tcp4", l.Addr().String())
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	_ = c.SetDeadline(time.Now().Add(5 * time.Second))
	c.Write([]byte("PING\n"))
	if line, err := bufio.NewReader(c).ReadString('\n'); line != "PONG\n" {
		t.Fatal(line, err)
	}
}

func TestPasswordHashIsAsPamMakesIt(t *testing.T) {
	// PBKDF2-HMAC-SHA512, 50000 rounds, 56 bytes: what kwallet-pam hands over.
	a, b := pamHash("island", make([]byte, 56)), pamHash("island", append([]byte{1}, make([]byte, 55)...))
	if len(a) != 56 || string(a) == string(b) {
		t.Fatal(len(a))
	}
}

func TestSignalsAGroupAtTheFirstChange(t *testing.T) {
	dir := t.TempDir()
	child := exec.Command("sleep", "30")
	child.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	if err := child.Start(); err != nil {
		t.Fatal(err)
	}
	ready, done := make(chan struct{}), make(chan error, 1)
	go func() {
		done <- onChange([]string{dir}, 5*time.Second, ready, func() error { return syscall.Kill(-child.Process.Pid, syscall.SIGKILL) })
	}()
	<-ready
	if err := os.WriteFile(filepath.Join(dir, "a"), nil, 0600); err != nil {
		t.Fatal(err)
	}
	if err := <-done; err != nil {
		t.Fatal(err)
	}
	if err := child.Wait(); err == nil || !strings.Contains(err.Error(), "killed") {
		t.Fatal(err)
	}
	if err := onChange([]string{dir}, 50*time.Millisecond, nil, func() error { t.Error("called"); return nil }); err == nil {
		t.Fatal("no time-out")
	}
}

func TestMonitorRecordsBothFields(t *testing.T) {
	c := &controller{}
	c.record([]any{"Other", uint32(0), "", "ignored", "ignored"})
	c.record([]any{"Island AI", uint32(0), "", "Gemini đã trả lời xong", "q-private"})
	got, _ := c.Notified()
	if got != `[{"summary":"Gemini đã trả lời xong","body":"q-private"}]` {
		t.Fatal(got)
	}
}

func TestMonitorKeepsTheBody(t *testing.T) {
	typ := reflect.TypeOf(controller{}.notified).Elem()
	if typ.Kind() != reflect.Struct {
		t.Fatalf("only %s recorded", typ)
	}
	if _, ok := typ.FieldByName("Body"); !ok {
		t.Fatal("notification body missing")
	}
}

func TestPopupObservationNeedsAnObserverAndNoWindow(t *testing.T) {
	c := &controller{}
	if quiet, _ := c.Quiet(); quiet {
		t.Error("no observer")
	}
	c.Observe("ready")
	if quiet, _ := c.Quiet(); !quiet {
		t.Error("no popup")
	}
	c.Observe("popup")
	c.Observe("ready")
	if quiet, _ := c.Quiet(); quiet {
		t.Error("lost popup")
	}
}

func TestPopupRequiresARealWindow(t *testing.T) {
	for _, event := range []string{"ready", "unsupported", "popup"} {
		c := &controller{}
		c.Observe("ready")
		c.Observe(event)
		seen, _ := c.Popup()
		if seen != (event == "popup") {
			t.Fatal(event, seen)
		}
	}
}
