package broker

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/godbus/dbus/v5"
)

const compactHarnessName = "com.macosglass.CompactOpenerTest"

const compactOpenerQML = `import QtQuick
import QtTest
import org.kde.plasma.workspace.dbus as DBus

TestCase {
    id: test
    name: "CompactOpener"
    property var asked: ({ one: 0, two: 0 })

    Component {
        id: island
        AiOpener {
            required property string tag
            onOpenRequested: test.asked[tag] += 1
        }
    }

    function step(cmd) {
        let done = false
        let failed = ""
        const cb = call => {
            if (!call || call.isError)
                failed = call && call.errorName ? (call.errorName + ": " + call.errorMessage) : "dbus error"
            if (call)
                call.destroy()
            done = true
        }
        DBus.SessionBus.asyncCall({
            service: "` + compactHarnessName + `",
            path: "/Harness",
            iface: "` + compactHarnessName + `",
            member: "Step",
            signature: "(s)",
            arguments: [cmd]
        }, cb, cb)
        tryVerify(() => done, 10000, "harness step timed out: " + cmd)
        compare(failed, "", "harness step failed: " + cmd)
    }

    function test_busy_filtering_and_owner_loss() {
        const one = createTemporaryObject(island, test, { tag: "one" })
        const two = createTemporaryObject(island, test, { tag: "two" })
        // Ensure watchers are registered on the private bus and never activate Name.service.
        wait(50)
        step("no-activation")

        compare(typeof one.busy, "boolean", "AiOpener must expose bool property busy")
        compare(one.busy, false, "AiOpener.busy must default to false")
        compare(two.busy, false)

        // Unrelated sender is ignored.
        step("unrelated-true")
        wait(150)
        compare(one.busy, false)
        compare(two.busy, false)

        // Claiming the bus name without emitting keeps busy false (old/idle helper).
        step("claim-first")
        wait(150)
        compare(one.busy, false)
        compare(two.busy, false)

        // Wrong path, wrong interface, and malformed payloads from the real owner are ignored.
        step("bad-while-false")
        wait(150)
        compare(one.busy, false)
        compare(two.busy, false)

        // Single bool true from owner on /Chat updates all openers without opening a tab.
        step("emit-true-1")
        tryVerify(() => one.busy === true && two.busy === true, 5000, "valid true did not set busy")
        compare(asked.one, 0)
        compare(asked.two, 0)

        // Unrelated sender, wrong path/interface, and malformed payloads must not clear busy.
        step("bad-while-true")
        wait(150)
        compare(one.busy, true)
        compare(two.busy, true)

        // Single bool false clears busy.
        step("emit-false-1")
        tryVerify(() => one.busy === false && two.busy === false, 5000, "valid false did not clear busy")

        // Losing owner by disconnect resets busy to false without activating Name.service.
        step("emit-true-2")
        tryVerify(() => one.busy === true && two.busy === true, 5000)
        step("close-first")
        tryVerify(() => one.busy === false && two.busy === false, 5000, "owner disconnect did not reset busy")
        step("no-activation")

        // New owner works; releasing the name resets busy and rejects subsequent stale emissions.
        step("claim-second")
        wait(100)
        compare(one.busy, false)
        step("emit-true-second")
        tryVerify(() => one.busy === true && two.busy === true, 5000)
        step("release-second")
        tryVerify(() => one.busy === false && two.busy === false, 5000, "ReleaseName did not reset busy")
        step("stale-true-after-release")
        wait(150)
        compare(one.busy, false, "stale emission after ReleaseName must be ignored")
        compare(two.busy, false)

        // Reclaiming keeps OpenRequested working for only the chosen Island.
        step("reclaim-and-open")
        tryVerify(() => asked.one === 1, 5000, "OpenRequested failed after reclaim")
        compare(asked.two, 0)
        compare(one.busy, false)
        step("no-activation")
    }
}
`

const compactExistingOwnerQML = `import QtQuick
import QtTest
import org.kde.plasma.workspace.dbus as DBus

TestCase {
    id: test
    name: "CompactOpenerExisting"

    Component {
        id: island
        AiOpener {}
    }

    function step(cmd) {
        let done = false
        let failed = ""
        const cb = call => {
            if (!call || call.isError)
                failed = call && call.errorName ? (call.errorName + ": " + call.errorMessage) : "dbus error"
            if (call)
                call.destroy()
            done = true
        }
        DBus.SessionBus.asyncCall({
            service: "` + compactHarnessName + `",
            path: "/Harness",
            iface: "` + compactHarnessName + `",
            member: "Step",
            signature: "(s)",
            arguments: [cmd]
        }, cb, cb)
        tryVerify(() => done, 10000, "harness step timed out: " + cmd)
        compare(failed, "", "harness step failed: " + cmd)
    }

    function test_starts_false_with_existing_owner_and_resets() {
        const opener = createTemporaryObject(island, test)
        wait(50)
        step("no-activation")
        compare(typeof opener.busy, "boolean", "AiOpener must expose bool property busy")
        compare(opener.busy, false, "AiOpener.busy must start false with an already-running owner")
        wait(150)
        compare(opener.busy, false)

        step("emit-true")
        tryVerify(() => opener.busy === true, 5000)
        step("drop-owner")
        tryVerify(() => opener.busy === false, 5000, "owner loss did not reset busy")
        step("no-activation")
    }
}
`

type compactHarness struct {
	mu   sync.Mutex
	step func(string) error
}

func (h *compactHarness) Step(cmd string) (string, *dbus.Error) {
	h.mu.Lock()
	defer h.mu.Unlock()
	if err := h.step(cmd); err != nil {
		return "", dbus.MakeFailedError(err)
	}
	return "ok", nil
}

func dbusPing(c *dbus.Conn) error {
	return c.BusObject().Call("org.freedesktop.DBus.Peer.Ping", 0).Err
}

func waitNoOwner(c *dbus.Conn, name string) error {
	deadline := time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) {
		var owner string
		err := c.BusObject().Call("org.freedesktop.DBus.GetNameOwner", 0, name).Store(&owner)
		if err != nil {
			return nil
		}
		time.Sleep(15 * time.Millisecond)
	}
	return fmt.Errorf("bus name %s still owned", name)
}

func runCompactOpenerTest(t *testing.T, qmlName, qmlBody string, setup func(address, started string) func(string) error) {
	t.Helper()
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
	write(qmlName, qmlBody)
	started := filepath.Join(dir, "started")
	write(Name+".service", "[D-BUS Service]\nName="+Name+"\nExec=/usr/bin/touch "+started+"\n")
	address := ownBus(t, dir)

	hConn, err := dbus.Connect(address)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = hConn.Close() })

	stepFn := setup(address, started)
	h := &compactHarness{step: stepFn}
	if err := hConn.Export(h, "/Harness", compactHarnessName); err != nil {
		t.Fatal(err)
	}
	reply, err := hConn.RequestName(compactHarnessName, dbus.NameFlagDoNotQueue)
	if err != nil || reply != dbus.RequestNameReplyPrimaryOwner {
		t.Fatalf("claim harness name: reply=%v err=%v", reply, err)
	}

	cmd := exec.Command(runner, "-input", filepath.Join(dir, qmlName))
	cmd.Env = []string{
		"PATH=/usr/bin",
		"LANG=C.UTF-8",
		"HOME=" + dir,
		"XDG_RUNTIME_DIR=" + dir,
		"DBUS_SESSION_BUS_ADDRESS=" + address,
		"QT_QPA_PLATFORM=offscreen",
		"QT_QUICK_BACKEND=software",
	}
	var out strings.Builder
	cmd.Stdout, cmd.Stderr = &out, &out
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	over := make(chan error, 1)
	go func() { over <- cmd.Wait() }()

	select {
	case err := <-over:
		if err != nil || !strings.Contains(out.String(), "PASS   : ") {
			t.Fatalf("%v\n%s", err, out.String())
		}
	case <-time.After(45 * time.Second):
		_ = cmd.Process.Kill()
		// Wait for cmd.Wait (and its stdout/stderr copy) before reading out.
		select {
		case <-over:
			t.Fatalf("qmltestrunner timed out\n%s", out.String())
		case <-time.After(5 * time.Second):
			t.Fatal("qmltestrunner timed out")
		}
	}
	if _, err := os.Lstat(started); !os.IsNotExist(err) {
		t.Fatalf("helper service was activated: %v", err)
	}
}

func TestCompactOpenerBusyFilteringAndOwnerLoss(t *testing.T) {
	runCompactOpenerTest(t, "tst_compact_opener.qml", compactOpenerQML, func(address, started string) func(string) error {
		dial := func() (*dbus.Conn, error) {
			c, err := dbus.Connect(address)
			if err == nil {
				t.Cleanup(func() { _ = c.Close() })
			}
			return c, err
		}
		impostor, err := dial()
		if err != nil {
			t.Fatal(err)
		}
		if _, err := impostor.RequestName("com.macosglass.UnrelatedSender", dbus.NameFlagDoNotQueue); err != nil {
			t.Fatal(err)
		}
		var helper1, helper2 *dbus.Conn
		sig := Name + "." + compactBusySignal

		checkNoActivation := func() error {
			time.Sleep(200 * time.Millisecond)
			if _, err := os.Lstat(started); !os.IsNotExist(err) {
				return fmt.Errorf("Name.service was activated: %v", err)
			}
			return nil
		}

		return func(cmd string) error {
			switch cmd {
			case "no-activation":
				return checkNoActivation()
			case "unrelated-true":
				if err := impostor.Emit("/Chat", sig, true); err != nil {
					return err
				}
				return dbusPing(impostor)
			case "claim-first":
				var err error
				helper1, err = dial()
				if err != nil {
					return err
				}
				reply, err := helper1.RequestName(Name, dbus.NameFlagDoNotQueue)
				if err != nil || reply != dbus.RequestNameReplyPrimaryOwner {
					return fmt.Errorf("claim-first reply=%v err=%v", reply, err)
				}
				return dbusPing(helper1)
			case "bad-while-false":
				for _, call := range []error{
					helper1.Emit("/Other", sig, true),
					helper1.Emit("/Chat/Sub", sig, true),
					helper1.Emit("/Chat", "com.macosglass.Other."+compactBusySignal, true),
					helper1.Emit("/Chat", sig),
					helper1.Emit("/Chat", sig, "true"),
					helper1.Emit("/Chat", sig, int32(1)),
					helper1.Emit("/Chat", sig, true, "extra"),
				} {
					if call != nil {
						return call
					}
				}
				return dbusPing(helper1)
			case "emit-true-1", "emit-true-2":
				if err := helper1.Emit("/Chat", sig, true); err != nil {
					return err
				}
				return dbusPing(helper1)
			case "bad-while-true":
				if err := impostor.Emit("/Chat", sig, false); err != nil {
					return err
				}
				if err := dbusPing(impostor); err != nil {
					return err
				}
				for _, call := range []error{
					helper1.Emit("/Other", sig, false),
					helper1.Emit("/Chat/Sub", sig, false),
					helper1.Emit("/Chat", "com.macosglass.Other."+compactBusySignal, false),
					helper1.Emit("/Chat", sig),
					helper1.Emit("/Chat", sig, ""),
					helper1.Emit("/Chat", sig, "false"),
					helper1.Emit("/Chat", sig, int32(0)),
					helper1.Emit("/Chat", sig, false, "extra"),
				} {
					if call != nil {
						return call
					}
				}
				return dbusPing(helper1)
			case "emit-false-1":
				if err := helper1.Emit("/Chat", sig, false); err != nil {
					return err
				}
				return dbusPing(helper1)
			case "close-first":
				if err := helper1.Close(); err != nil {
					return err
				}
				return waitNoOwner(impostor, Name)
			case "claim-second":
				var err error
				helper2, err = dial()
				if err != nil {
					return err
				}
				reply, err := helper2.RequestName(Name, dbus.NameFlagDoNotQueue)
				if err != nil || reply != dbus.RequestNameReplyPrimaryOwner {
					return fmt.Errorf("claim-second reply=%v err=%v", reply, err)
				}
				return dbusPing(helper2)
			case "emit-true-second":
				if err := helper2.Emit("/Chat", sig, true); err != nil {
					return err
				}
				return dbusPing(helper2)
			case "release-second":
				if _, err := helper2.ReleaseName(Name); err != nil {
					return err
				}
				return waitNoOwner(impostor, Name)
			case "stale-true-after-release":
				// Former owner is now unrelated; emitting true must stay rejected.
				if err := helper2.Emit("/Chat", sig, true); err != nil {
					return err
				}
				return dbusPing(helper2)
			case "reclaim-and-open":
				reply, err := helper2.RequestName(Name, dbus.NameFlagDoNotQueue)
				if err != nil || reply != dbus.RequestNameReplyPrimaryOwner {
					return fmt.Errorf("reclaim reply=%v err=%v", reply, err)
				}
				if err := helper2.Emit("/Chat", Name+"."+openSignal); err != nil {
					return err
				}
				return dbusPing(helper2)
			default:
				return fmt.Errorf("unknown step %q", cmd)
			}
		}
	})
}

func TestCompactOpenerStartsWithExistingOwner(t *testing.T) {
	runCompactOpenerTest(t, "tst_compact_opener_existing.qml", compactExistingOwnerQML, func(address, started string) func(string) error {
		helper, err := dbus.Connect(address)
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = helper.Close() })
		observer, err := dbus.Connect(address)
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = observer.Close() })
		reply, err := helper.RequestName(Name, dbus.NameFlagDoNotQueue)
		if err != nil || reply != dbus.RequestNameReplyPrimaryOwner {
			t.Fatalf("claim existing owner: reply=%v err=%v", reply, err)
		}
		if err := dbusPing(helper); err != nil {
			t.Fatal(err)
		}
		sig := Name + "." + compactBusySignal
		return func(cmd string) error {
			switch cmd {
			case "emit-true":
				if err := helper.Emit("/Chat", sig, true); err != nil {
					return err
				}
				return dbusPing(helper)
			case "drop-owner":
				if err := helper.Close(); err != nil {
					return err
				}
				return waitNoOwner(observer, Name)
			case "no-activation":
				time.Sleep(200 * time.Millisecond)
				if _, err := os.Lstat(started); !os.IsNotExist(err) {
					return fmt.Errorf("Name.service was activated: %v", err)
				}
				return nil
			default:
				return fmt.Errorf("unknown step %q", cmd)
			}
		}
	})
}
