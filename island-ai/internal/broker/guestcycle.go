//go:build guestcycle

package broker

// What the test VM's cycle tests drive a broker by, in place of Serve. Only
// they are built with this tag.

import (
	"context"
	"errors"
	"os"

	"github.com/godbus/dbus/v5"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/history"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/voice"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/worker"
)

// Bare is a broker that has nothing but the bus: no history, settings or staging.
func Bare(bus *dbus.Conn, c Config) *Broker {
	return &Broker{view: trialView{State: "login"}, name: c.BusName, limit: c.Limit, logf: c.Log, bus: bus,
		note: c.Note, other: c.Other, plain: c.PlainModel}
}

// Attach gives it the line to a worker and what ends one; nil leaves what it has.
func (t *Broker) Attach(pipe *os.File, cancel context.CancelFunc) {
	if pipe != nil {
		t.pipe = pipe
	}
	if cancel != nil {
		t.cancel = cancel
	}
}

// Handle takes what a worker says.
func (t *Broker) Handle(e worker.Event) bool { return t.event(e) }

// FakeAudio stands in for the screen locker and the microphone, which record
// runs.
func (t *Broker) FakeAudio(record []string) {
	t.lockSubscribed = true
	t.microphoneCmd = func(context.Context, []string) string { return "none" }
	t.recorder = voice.New(record, nil)
}

// FakeChoices offers what the scripted session does not: models and clips.
func (t *Broker) FakeChoices(models, efforts []acp.Choice) {
	t.mu.Lock()
	defer t.mu.Unlock()
	t.hasCatalog, t.catalogDirty, t.hasAudioCap = true, true, true
	t.view.Models, t.view.Efforts = models, efforts
}

// Hold serves on the bus with the history in historyDir for as long as run does.
func (t *Broker) Hold(ctx context.Context, bus *dbus.Conn, historyDir string, run func() int) int {
	return t.hold(ctx, bus, historyDir, run)
}

// Stored is how many conversations the history holds.
func (t *Broker) Stored() (int, error) {
	t.mu.Lock()
	store := t.hist
	t.mu.Unlock()
	if store == nil {
		return 0, errors.New("history unavailable")
	}
	page, err := store.List(history.Query{Limit: 1})
	return page.Total, err
}

// Shown is the conversation in view and the number of blocks of its page.
func (t *Broker) Shown() (chat string, blocks int) {
	t.mu.Lock()
	defer t.mu.Unlock()
	return t.chat, len(t.panel.blocks)
}
