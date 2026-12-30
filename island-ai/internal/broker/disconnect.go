package broker

import (
	"errors"
	"os"
	"path/filepath"

	"github.com/godbus/dbus/v5"
)

// Disconnecting is the desktop's sign-out. It ends the CLI and removes what it
// kept, and the broker stays: the conversations are kept, closed to the tab
// until the owner connects again. The sign-in belongs to agy and is not touched.

const stateOff = "disconnected"

// offLocked reports that the owner has disconnected.
func (t *Broker) offLocked() bool { return t.desk != nil && t.desk.off }

// markPath names the file that keeps a disconnect across restarts.
func (t *Broker) markPath() string {
	if t.prefDir == "" {
		return ""
	}
	return filepath.Join(t.prefDir, "island-ai", stateOff)
}

// resumeOff takes up a disconnect of an earlier run of the helper, and finishes
// a removal that was cut short. It comes before the first request.
func (t *Broker) resumeOff() bool {
	if t.desk == nil {
		return false
	}
	path := t.markPath()
	if path == "" {
		return false
	}
	if _, err := os.Lstat(path); errors.Is(err, os.ErrNotExist) {
		return false
	}
	removed := t.removeCLI()
	t.mu.Lock()
	defer t.mu.Unlock()
	t.desk.off, t.desk.unfinished = true, !removed
	t.view.State = stateOff
	return true
}

// removeCLI removes the CLI's folder and the ID that names it.
func (t *Broker) removeCLI() bool {
	var err error
	if t.desk.Forget != nil {
		err = t.desk.Forget()
	}
	if err == nil && t.prefDir != "" {
		err = os.Remove(filepath.Join(t.prefDir, "island-ai", "cli.id"))
		if errors.Is(err, os.ErrNotExist) {
			err = nil
		}
	}
	if err != nil {
		t.log("disconnect=unfinished")
	}
	return err == nil
}

// writeMark writes the disconnect mark and reports whether it is kept.
// It runs before the CLI is removed, and again after if the first try failed.
func (t *Broker) writeMark() bool {
	path := t.markPath()
	if path == "" {
		return true
	}
	err := os.MkdirAll(filepath.Dir(path), 0700)
	if err == nil {
		err = os.WriteFile(path, nil, 0600)
	}
	return err == nil
}

func (t *Broker) disconnect() (string, *dbus.Error) {
	d := t.desk
	d.switching.Lock()
	defer d.switching.Unlock()
	t.mu.Lock()
	if t.closing {
		t.mu.Unlock()
		return "", busError("Ended")
	}
	d.off = true // from here on nothing starts and nothing is read
	t.syncCompactBusyLocked()
	s := t.sup
	s.wanted = false
	if lt := t.live; lt != nil {
		lt.stopped = true
		if lt.asked != nil { // its write has not returned
			t.turn = turnStatus{lt.asked.p.token, turnRefused, reasonCancelled}
			lt.asked = nil
		}
	}
	t.refuseLocked(t.pending, reasonCancelled)
	t.opening = nil
	t.pendingModel, t.pendingReset = false, false
	t.view.State = stateOff
	t.cancelExportLocked()
	t.closeNoteLocked()
	t.loseLocked(s.run, true)
	t.stopCleanLocked()
	t.mu.Unlock()
	marked := t.writeMark()
	t.cancelVoice()
	s.done.Wait() // the CLI is gone before its folder is
	removed := t.removeCLI()
	// Removing the CLI's home frees space if the disk was full on the first try.
	if !marked && !t.writeMark() {
		t.log("disconnect=unmarked")
	}

	// Under histMu: a turn that was being recorded has been given up.
	t.histMu.Lock()
	defer t.histMu.Unlock()
	t.endExport()
	if removed { // and with it every copy that waited
		t.dropCopies()
	}
	t.mu.Lock()
	d.unfinished, d.trouble = !removed, trouble{}
	dir, paths := t.takeStageCleanupLocked()
	t.view = trialView{State: stateOff, Used: t.view.Used, ShareAccepted: t.view.ShareAccepted, Items: []stagedItem{}}
	t.forgetViewLocked()
	t.hasCatalog, t.catalogDirty = false, false
	t.copying.chat, t.copying.msg, t.copying.text = "", 0, ""
	t.held, t.heldFresh, t.spent = "", false, ""
	s.stopped, s.lock, s.cold, s.deaths = false, "", false, nil
	t.rev++
	reply := t.replyLocked()
	t.mu.Unlock()
	removeStageFiles(dir, paths)
	return reply, nil
}

func (t *Broker) connect() (string, *dbus.Error) {
	d := t.desk
	d.switching.Lock()
	defer d.switching.Unlock()
	t.mu.Lock()
	off, unfinished := d.off, d.unfinished
	t.mu.Unlock()
	if off && unfinished {
		unfinished = !t.removeCLI()
	}
	var id string
	if off && !unfinished {
		if path := t.markPath(); path != "" {
			if err := os.Remove(path); err != nil && !errors.Is(err, os.ErrNotExist) {
				t.log("disconnect=marked")
			}
		}
		var kept bool
		if id, kept = cliID(t.prefDir); !kept {
			t.log("cli-id=unavailable")
		}
		t.dropCopies() // the home is gone
	}
	t.mu.Lock()
	defer t.mu.Unlock()
	d.unfinished = unfinished
	if id != "" {
		d.off = false
		t.worker = id
		t.hasAudioCap = true // until a run says otherwise
		t.view.State = t.restingLocked()
		t.rev++
	}
	return t.replyLocked(), nil
}
