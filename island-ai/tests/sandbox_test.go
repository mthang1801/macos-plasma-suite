package tests

import (
	"net"
	"os"
	"os/exec"
	"testing"
)

func TestOfflineBoundary(t *testing.T) {
	if os.Getenv("HOME") != "/home/test" || os.Getenv("XDG_RUNTIME_DIR") != "/run/test" || os.Getenv("DBUS_SESSION_BUS_ADDRESS") == "" {
		t.Fatal("private home, XDG and session bus required")
	}
	for _, name := range []string{"WAYLAND_DISPLAY", "DISPLAY", "SSH_AUTH_SOCK", "GOOGLE_API_KEY", "ISLAND_HOST_CANARY"} {
		if os.Getenv(name) != "" {
			t.Fatalf("inherited %s", name)
		}
	}
	if _, err := exec.LookPath("agy"); err == nil {
		t.Fatal("real CLI visible")
	}
	ifaces, err := net.Interfaces()
	if err != nil || len(ifaces) != 1 || ifaces[0].Flags&net.FlagLoopback == 0 {
		t.Fatalf("network not private: %v %v", ifaces, err)
	}
	for _, p := range []string{"/run/user", "/run/dbus", "/root", "/sys", "/src/.git"} {
		if _, err := os.Stat(p); !os.IsNotExist(err) {
			t.Fatalf("unexpected mount %s", p)
		}
	}
}
