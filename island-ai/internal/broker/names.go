package broker

import "github.com/godbus/dbus/v5"

// Name is the bus name and the interface of the helper on the desktop, and of
// the VM trial. The tab has it in ui/AiBus.js: a test keeps the two the same.
const Name = "com.macosglass.IslandAI1"

// busError is a refusal of the helper's own, told from one of the bus by its
// name.
func busError(kind string) *dbus.Error { return dbus.NewError(Name+".Error."+kind, nil) }
