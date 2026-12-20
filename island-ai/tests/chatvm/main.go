// Offline guest fixture. This small Markdown subset only describes the
// deterministic benchmark input. Never feed it user or provider content.
package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"github.com/godbus/dbus/v5"
)

const sample = "## Kiểm tra bộ nhớ\n" +
	"Đề xuất thay đổi cho bản thử nghiệm cục bộ.\n" +
	"- Giới hạn số khối đang chờ\n- Dừng khi thu hồi quyền\n" +
	"```go\nfunc fits(n int) bool {\n    return n < limit\n}\n```\n" +
	"```diff\n@@ -1 +1,2 @@\n-const limit = 512\n+const limit = 64\n+const batch = 16\n```\n" +
	"Chỉ xem trước · Chưa áp dụng\n"

type row struct {
	Kind string `json:"kind"`
	Text string `json:"body"`
}
type decoder struct{ pending, fence string }

func (d *decoder) feed(chunk string) ([]row, error) {
	rows := []row{}
	for chunk != "" {
		part, rest, complete := strings.Cut(chunk, "\n")
		if len(part)+len(d.pending) > 512 {
			return nil, errors.New("line too long")
		}
		line := d.pending + part
		if !complete {
			d.pending = line
			break
		}
		d.pending = ""
		chunk = rest
		if !utf8.ValidString(line) {
			return nil, errors.New("invalid UTF-8")
		}
		kind := "text"
		switch {
		case strings.HasPrefix(line, "```"):
			d.fence = strings.TrimPrefix(line, "```")
			continue
		case d.fence == "go":
			kind = "code"
		case d.fence == "diff":
			kind = "hunk"
			if strings.HasPrefix(line, "+") {
				kind = "add"
			}
			if strings.HasPrefix(line, "-") {
				kind = "remove"
			}
		case strings.HasPrefix(line, "## "):
			kind = "heading"
			line = line[3:]
		case strings.HasPrefix(line, "- "):
			kind = "list"
		}
		rows = append(rows, row{kind, line})
	}
	return rows, nil
}

type feed struct {
	mu              sync.Mutex
	static, started bool
	remaining       string
	decoder         decoder
}

func (f *feed) Next() (string, *dbus.Error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	var chunk string
	switch {
	case !f.started:
		f.started = true
		chunk = strings.Repeat(sample, 8)
		if f.static {
			chunk += chunk
		} else {
			f.remaining = chunk
		}
	case f.remaining != "":
		n := strings.IndexByte(f.remaining, '\n') + 1
		chunk, f.remaining = f.remaining[:n], f.remaining[n:]
	default:
		return "", dbus.NewError("org.example.Chat.End", nil)
	}
	rows, err := f.decoder.feed(chunk)
	if err != nil {
		return "", dbus.MakeFailedError(err)
	}
	data, err := json.Marshal(rows)
	if err != nil {
		return "", dbus.MakeFailedError(err)
	}
	return string(data), nil
}

func run() error {
	addr := os.Getenv("WINDOW_BUS")
	if !strings.HasPrefix(addr, "unix:") || os.Getenv("MACOS_GLASS_SANDBOX") != "1" || len(os.Args) != 3 {
		return errors.New("guest only")
	}
	conn, err := dbus.Connect(addr)
	if err != nil {
		return err
	}
	defer conn.Close()
	renderer, mode := os.Args[1], os.Args[2]
	const name = "org.example.IslandChat"
	length := 22 * time.Second
	soak := mode == "cycle" || mode == "pilot" || mode == "soak" || mode == "control"
	if soak {
		if err = conn.Export(&burstFeed{}, "/Burst", name); err != nil {
			return err
		}
		if mode == "soak" {
			length = 61 * time.Minute
		}
	}
	if err = conn.Export(&feed{static: mode == "static" || soak}, "/Feed", name); err != nil {
		return err
	}
	if reply, err := conn.RequestName(name, dbus.NameFlagDoNotQueue); err != nil || reply != dbus.RequestNameReplyPrimaryOwner {
		return errors.New("private bus unavailable")
	}
	ctx, cancel := context.WithTimeout(context.Background(), length)
	defer cancel()
	args := []string{"--user", "--quiet", "--scope", "--unit=islandchat-" + renderer + "-" + mode, "--slice=islandprobe.slice", "--property=CPUWeight=200",
		"/usr/bin/env", "DBUS_SESSION_BUS_ADDRESS=" + addr, "XDG_CONFIG_HOME=" + os.Getenv("XDG_RUNTIME_DIR") + "/chat-config", "QML_IMPORT_PATH=/run/island/modules", "M17NDIR=/run/island/m17n"}
	if _, err := os.Stat("/run/island/order"); err == nil {
		args = append(args, "ISLAND_CHAT_MODE="+mode)
	}
	if renderer == "software" {
		args = append(args, "QT_QUICK_BACKEND=software")
	}
	cmd := exec.CommandContext(ctx, "/usr/bin/systemd-run", append(args, "/usr/bin/plasmawindowed", "org.example.islandprobe")...)
	cmd.Stderr = os.Stderr
	return cmd.Run()
}

func main() {
	if err := run(); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
