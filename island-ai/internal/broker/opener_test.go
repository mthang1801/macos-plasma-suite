package broker

import (
	"bufio"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/godbus/dbus/v5"
)

const openerQML = `import QtQuick
import QtTest

TestCase {
    id: test
    name: "Opener"
    property var asked: ({ one: 0, two: 0 })

    Component {
        id: island
        AiOpener {
            required property string tag
            onOpenRequested: test.asked[tag] += 1
        }
    }

    // Every Island has one, and one of them answers: the one last used at the AI
    // tab, or else the first.
    function test_oneIslandOpens() {
        const one = createTemporaryObject(island, test, { tag: "one" })
        const two = createTemporaryObject(island, test, { tag: "two" })
        tryVerify(() => asked.one > 0, 15000, "nothing is heard")
        compare(asked.two, 0)
        two.shown = true
        two.shown = false
        let had = asked.one
        tryVerify(() => asked.two > 0, 5000)
        compare(asked.one, had)
        one.shown = true
        had = asked.two
        const before = asked.one
        tryVerify(() => asked.one > before, 5000)
        compare(asked.two, had)
        one.destroy()
        wait(50)
        tryVerify(() => asked.two > had, 5000)
    }
}
`

// ownBus is a bus that activates only what services holds: the machine's own
// services stay out of the test.
func ownBus(t *testing.T, services string) string {
	t.Helper()
	dir, err := os.MkdirTemp("", "bus")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.RemoveAll(dir) })
	config := filepath.Join(dir, "bus.conf")
	if err := os.WriteFile(config, []byte(`<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN"
 "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
<busconfig><type>session</type><listen>unix:path=`+dir+`/s</listen><servicedir>`+services+`</servicedir>
<policy context="default"><allow send_destination="*" eavesdrop="true"/><allow eavesdrop="true"/><allow own="*"/></policy>
</busconfig>`), 0600); err != nil {
		t.Fatal(err)
	}
	daemon := exec.Command("dbus-daemon", "--config-file="+config, "--nofork", "--print-address=1")
	out, err := daemon.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := daemon.Start(); err != nil {
		t.Skip("dbus-daemon:", err)
	}
	t.Cleanup(func() { _ = daemon.Process.Kill(); _ = daemon.Wait() })
	address, err := bufio.NewReader(out).ReadString('\n')
	if err != nil {
		t.Fatal(err)
	}
	return strings.TrimSpace(address)
}

// The Island's part of "Mở": the overlay's AiOpener hears the helper, without
// starting it.
func TestTheIslandHearsOpen(t *testing.T) {
	runner := os.Getenv("ISLAND_QMLTESTRUNNER")
	if runner == "" {
		t.Skip("NOT TESTED: ISLAND_QMLTESTRUNNER names no qmltestrunner")
	}
	dir := t.TempDir()
	write := func(name, text string) {
		t.Helper()
		if err := os.WriteFile(filepath.Join(dir, name), []byte(text), 0700); err != nil {
			t.Fatal(err)
		}
	}
	for _, name := range []string{"AiOpener.qml", "AiOpen.js", "AiBus.js"} {
		data, err := os.ReadFile("../../ui/" + name)
		if err != nil {
			t.Fatal(err)
		}
		write(name, string(data))
	}
	write("tst_opener.qml", openerQML)
	started := filepath.Join(dir, "started")
	write(Name+".service", "[D-BUS Service]\nName="+Name+"\nExec=/usr/bin/touch "+started+"\n")
	address := ownBus(t, dir)

	cmd := exec.Command(runner, "-input", filepath.Join(dir, "tst_opener.qml"))
	cmd.Env = []string{"PATH=/usr/bin", "LANG=C.UTF-8", "HOME=" + dir, "XDG_RUNTIME_DIR=" + dir,
		"DBUS_SESSION_BUS_ADDRESS=" + address, "QT_QPA_PLATFORM=offscreen", "QT_QUICK_BACKEND=software"}
	var out strings.Builder
	cmd.Stdout, cmd.Stderr = &out, &out
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	over := make(chan error, 1)
	go func() { over <- cmd.Wait() }()
	defer func() { _ = cmd.Process.Kill() }()

	// Listening starts no helper.
	time.Sleep(time.Second)
	if _, err := os.Lstat(started); !os.IsNotExist(err) {
		t.Fatal("the helper was started:", err)
	}
	helper, err := dbus.Connect(address)
	if err != nil {
		t.Fatal(err)
	}
	defer helper.Close()
	if _, err := helper.RequestName(Name, dbus.NameFlagDoNotQueue); err != nil {
		t.Fatal(err)
	}
	every := time.NewTicker(100 * time.Millisecond)
	defer every.Stop()
	for deadline := time.After(40 * time.Second); ; {
		select {
		case <-every.C:
			if err := helper.Emit("/Chat", Name+"."+openSignal); err != nil {
				t.Fatal(err)
			}
		case err := <-over:
			if err != nil || !strings.Contains(out.String(), "PASS   : ") {
				t.Fatal(err, "\n", out.String())
			}
			return
		case <-deadline:
			t.Fatal("the runner does not end\n", out.String())
		}
	}
}
