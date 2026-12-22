//go:build guestcycle

package main

import (
	"context"
	"encoding/json"
	"os"
	"testing"
	"time"

	"github.com/godbus/dbus/v5"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/voice"
)

func TestGuestPanel(t *testing.T) {
	if os.Getuid() != 1000 {
		t.Fatal("not guest")
	}
	c, err := dbus.ConnectSessionBus()
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	r, w, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	defer r.Close()
	defer w.Close()
	attach := os.Getenv("ISLAND_QA_ATTACH") == "1"
	limit := 29 * time.Second
	if attach {
		limit = 60 * time.Second
	}
	ctx, cancel := context.WithTimeout(t.Context(), limit)
	defer cancel()
	b := &trial{view: trialView{State: "login"}, bus: c, pipe: w, cancel: cancel}
	if attach {
		// Real staging, no real microphone.
		b = newTrial(trialView{State: "login"}, c, w, cancel, t.TempDir(), "")
		b.lockSubscribed = true
		b.microphoneCmd = func(context.Context, []string) string { return "none" }
		b.recorder = voice.New([]string{"/run/island/fake-record"}, nil)
	}
	if err = c.Export(b, "/Chat", trialName); err != nil {
		t.Fatal(err)
	}
	if _, err = c.RequestName(trialName, dbus.NameFlagDoNotQueue); err != nil {
		t.Fatal(err)
	}
	if !b.event(trialEvent{"ready", "fixture"}) {
		t.Fatal("not ready")
	}
	d := json.NewDecoder(r)
	for i := 0; i < 3; i++ {
		var msg workerMsg
		if err = d.Decode(&msg); err != nil || msg.Kind != "send" || msg.Text != "Kiểm tra 43" {
			t.Fatal("bad smoke request")
		}
		if i == 0 {
			b.event(trialEvent{"delta", "Một phần"})
			b.event(trialEvent{"interrupted", "protocol"})
			var action workerMsg
			if err = d.Decode(&action); err != nil || action.Kind != "reset" {
				t.Fatal("bad recovery")
			}
			b.event(trialEvent{"ready", "fixture"})
		} else {
			for _, s := range []string{"Đã ", "nhận 43", "\n\n## Đo thử\n", "- **Kiểm tra**\n", "```go\n", "fmt.Println(1)\n", "```\n"} {
				if !b.event(trialEvent{"delta", s}) {
					t.Fatal("bad stream")
				}
				time.Sleep(58 * time.Millisecond)
			}
			if i == 2 {
				for range 100 {
					b.event(trialEvent{"delta", "This bounded synthetic text tests UI streaming. 0123456789. "})
					time.Sleep(49 * time.Millisecond)
				}
			}
			if i == 2 && attach {
				b.mu.Lock()
				// A fixture model may not record, so only after the last "ready".
				b.hasCatalog, b.catalogDirty, b.hasAudioCap = true, true, true
				b.view.Models = []acp.Choice{{Value: "gemini-a", Name: "Gemini A", Current: true}, {Value: "gemini-b", Name: "Gemini B"}}
				b.view.Efforts = []acp.Choice{{Value: "low", Name: "Low", Current: true}, {Value: "high", Name: "High"}}
				b.mu.Unlock()
			}
			b.event(trialEvent{"done", ""})
		}
	}
	<-ctx.Done()
}
