package main

// A notification server for rehearse.sh, where no plasmashell is. In the VM the
// real one is Plasma's and "Mở" is taken through its own model.

import (
	"errors"
	"sync"

	"github.com/godbus/dbus/v5"
)

const (
	noteName = "org.freedesktop.Notifications"
	notePath = dbus.ObjectPath("/org/freedesktop/Notifications")
)

type notifier struct {
	bus  *dbus.Conn
	mu   sync.Mutex
	last uint32
}

func (n *notifier) Notify(string, uint32, string, string, string, []string, map[string]dbus.Variant, int32) (uint32, *dbus.Error) {
	n.mu.Lock()
	defer n.mu.Unlock()
	n.last++
	return n.last, nil
}

func (n *notifier) CloseNotification(uint32) *dbus.Error { return nil }

// Open takes "Mở" on the last notification.
func (n *notifier) Open() *dbus.Error {
	n.mu.Lock()
	defer n.mu.Unlock()
	if n.last == 0 {
		return dbus.MakeFailedError(errors.New("no notification"))
	}
	if err := n.bus.Emit(notePath, noteName+".ActionInvoked", n.last, "default"); err != nil {
		return dbus.MakeFailedError(err)
	}
	return nil
}

func newNotifier(bus *dbus.Conn) (*notifier, error) {
	n := &notifier{bus: bus}
	if err := bus.ExportMethodTable(map[string]any{"Notify": n.Notify, "CloseNotification": n.CloseNotification, "Open": n.Open}, notePath, noteName); err != nil {
		return nil, err
	}
	if r, err := bus.RequestName(noteName, dbus.NameFlagDoNotQueue); err != nil || r != dbus.RequestNameReplyPrimaryOwner {
		return nil, errors.New("there is a notification server already")
	}
	return n, nil
}
