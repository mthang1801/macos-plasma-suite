package main

import (
	"errors"
	"fmt"
	"go/ast"
	"go/build/constraint"
	"go/parser"
	"go/token"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"testing"

	"github.com/godbus/dbus/v5"
)

// A bus of dbus-run-session. A desktop's is in /run/user.
var testBusAddress = regexp.MustCompile(`^unix:(path|abstract)=/tmp/dbus-[A-Za-z0-9]+(,guid=[0-9a-f]+)?$`)

// busRefusal says why a test must not use the session bus at address, or nil. It
// may in the test VM, whose kernel command line says so, and on a bus of
// dbus-run-session where ISLAND_QA_BUS=1 says that it is there for the test.
func busRefusal(cmdline, marker, address string) error {
	if slices.Contains(strings.Fields(cmdline), "island.qa=1") || marker == "1" && testBusAddress.MatchString(address) {
		return nil
	}
	return errors.New("refused: not in the test VM and not on a private test bus (ISLAND_QA_BUS=1 dbus-run-session)")
}

// requireTestBus stops a test that would reach the bus of somebody's desktop.
func requireTestBus(t *testing.T) {
	t.Helper()
	cmdline, _ := os.ReadFile("/proc/cmdline")
	if err := busRefusal(string(cmdline), os.Getenv("ISLAND_QA_BUS"), os.Getenv("DBUS_SESSION_BUS_ADDRESS")); err != nil {
		t.Fatal(err)
	}
}

// testSessionBus is a connection of its own to the session bus, if the test may
// use it.
func testSessionBus(t *testing.T) *dbus.Conn {
	t.Helper()
	requireTestBus(t)
	c, err := dbus.ConnectSessionBus()
	if err != nil {
		t.Fatal(err)
	}
	return c
}

func TestBusRefusal(t *testing.T) {
	const (
		desktop = "BOOT_IMAGE=/vmlinuz root=UUID=1 rw rhgb quiet"
		vm      = "root=LABEL=ISLAND43 rw island.qa=1 console=tty0 quiet"
		private = "unix:path=/tmp/dbus-0SeKPT4ndg,guid=92c210480c69dbef494836ed6b2dff05"
		owner   = "unix:path=/run/user/1000/bus"
	)
	for _, c := range []struct {
		name, cmdline, marker, address string
		allowed                        bool
	}{
		{"desktop", desktop, "", owner, false},
		{"desktop with the marker", desktop, "1", owner, false},
		{"desktop, marker, no address", desktop, "1", "", false},
		{"private address without the marker", desktop, "", private, false},
		{"another marker", desktop, "yes", private, false},
		{"autolaunch", desktop, "1", "autolaunch:", false},
		{"a second address", desktop, "1", private + ";" + owner, false},
		{"out of /tmp again", desktop, "1", "unix:path=/tmp/dbus-x/../../run/user/1000/bus", false},
		{"another socket in /tmp", desktop, "1", "unix:path=/tmp/bus", false},
		{"word that only starts like the VM's", "rw island.qa=10", "", owner, false},
		{"word that only ends like the VM's", "rw xisland.qa=1", "", owner, false},
		{"test VM", vm, "", owner, true},
		{"dbus-run-session", desktop, "1", private, true},
		{"dbus-run-session, abstract", desktop, "1", "unix:abstract=/tmp/dbus-Ab3,guid=0f", true},
		{"dbus-run-session, no guid", desktop, "1", "unix:path=/tmp/dbus-Ab3", true},
	} {
		if err := busRefusal(c.cmdline, c.marker, c.address); (err == nil) != c.allowed {
			t.Errorf("%s: refusal %v, allowed %v", c.name, err, c.allowed)
		}
	}
}

// busDials says where a source reaches for a bus without asking first.
func busDials(set *token.FileSet, file *ast.File) (found []string) {
	names := map[string]bool{}
	for _, spec := range file.Imports {
		if spec.Path.Value != `"github.com/godbus/dbus/v5"` {
			continue
		}
		name := "dbus"
		if spec.Name != nil {
			name = spec.Name.Name
		}
		// Without a name, its calls cannot be told from others.
		if name == "." {
			found = append(found, fmt.Sprintf("%s: dbus imported without a name", set.Position(spec.Pos())))
		}
		names[name] = true
	}
	ast.Inspect(file, func(n ast.Node) bool {
		s, ok := n.(*ast.SelectorExpr)
		if !ok {
			return true
		}
		if x, ok := s.X.(*ast.Ident); ok && names[x.Name] && slices.ContainsFunc([]string{"Connect", "Dial", "SessionBus"},
			func(prefix string) bool { return strings.HasPrefix(s.Sel.Name, prefix) }) {
			found = append(found, fmt.Sprintf("%s: %s.%s", set.Position(s.Pos()), x.Name, s.Sel.Name))
		}
		return true
	})
	return found
}

func TestBusDials(t *testing.T) {
	const godbus = `"github.com/godbus/dbus/v5"`
	for _, c := range []struct {
		name, imports, body string
		found               int
	}{
		{"session bus", godbus, "dbus.ConnectSessionBus()", 1},
		{"shared session bus", godbus, "dbus.SessionBus()", 1},
		{"private session bus", godbus, "dbus.SessionBusPrivate()", 1},
		{"an address", godbus, "dbus.Connect(a)", 1},
		{"dial", godbus, "dbus.Dial(a)", 1},
		{"dial with a handler", godbus, "dbus.DialHandler(a, nil, nil)", 1},
		{"as a value", godbus, "f := dbus.ConnectSessionBus; f()", 1},
		{"another name", "bus " + godbus, "bus.ConnectSessionBus()", 1},
		{"no name", ". " + godbus, "ConnectSessionBus()", 1},
		{"not the bus", godbus, "dbus.ObjectPath(a); testSessionBus(t)", 0},
		{"another package of that name", `dbus "example.org/dbus"`, "dbus.Connect(a)", 0},
	} {
		set := token.NewFileSet()
		file, err := parser.ParseFile(set, c.name, "package p\nimport "+c.imports+"\nfunc f() { "+c.body+" }\n", 0)
		if err != nil {
			t.Fatal(err)
		}
		if found := busDials(set, file); len(found) != c.found {
			t.Errorf("%s: %q, want %d", c.name, found, c.found)
		}
	}
}

// The tests behind the tag, and the rehearsal, reach the session bus by
// testSessionBus only, which refuses first.
func TestBusTestsAskBeforeTheBus(t *testing.T) {
	files, err := filepath.Glob("*_test.go")
	if err != nil {
		t.Fatal(err)
	}
	tagged, rehearsal := 0, false
	for _, name := range files {
		set := token.NewFileSet()
		file, err := parser.ParseFile(set, name, nil, parser.ParseComments)
		if err != nil {
			t.Fatal(err)
		}
		switch {
		case behindGuestcycle(t, file):
			tagged++
		case name == "rehearsal_test.go":
			rehearsal = true
		default:
			continue
		}
		for _, dial := range busDials(set, file) {
			t.Error(dial)
		}
	}
	if tagged == 0 || !rehearsal {
		t.Fatalf("%d files behind the tag read, rehearsal %v", tagged, rehearsal)
	}
}

func behindGuestcycle(t *testing.T, file *ast.File) bool {
	for _, group := range file.Comments {
		for _, c := range group.List {
			if c.Pos() < file.Package && constraint.IsGoBuild(c.Text) {
				expr, err := constraint.Parse(c.Text)
				if err != nil {
					t.Fatal(err)
				}
				return !expr.Eval(func(tag string) bool { return tag != "guestcycle" })
			}
		}
	}
	return false
}
