package broker

import (
	"github.com/godbus/dbus/v5"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/pref"
)

func (t *Broker) quickActionsDir() (string, bool) {
	t.mu.Lock()
	defer t.mu.Unlock()
	if t.desk == nil || t.signedOut || t.closing || t.prefDir == "" {
		return "", false
	}
	return t.prefDir, true
}

func (t *Broker) listQuickActions() (string, *dbus.Error) {
	t.prefMu.Lock()
	defer t.prefMu.Unlock()
	dir, ok := t.quickActionsDir()
	if !ok {
		return "", invalidAction()
	}
	list, err := pref.LoadQuickActions(dir)
	if err != nil {
		return "", invalidAction()
	}
	data, err := pref.MarshalQuickActions(list)
	if err != nil || len(data) > replyLimit {
		return "", invalidAction()
	}
	return string(data), nil
}

func (t *Broker) saveQuickActions(raw string) (string, *dbus.Error) {
	var req struct {
		Templates *[]pref.QuickAction
	}
	if !decodeStrictObject(raw, min(replyLimit, pref.MaxQuickActionsBytes), &req) || req.Templates == nil {
		return "", invalidAction()
	}
	list, err := pref.NormalizeQuickActions(*req.Templates)
	if err != nil {
		return "", invalidAction()
	}
	t.prefMu.Lock()
	defer t.prefMu.Unlock()
	dir, ok := t.quickActionsDir()
	if !ok {
		return "", invalidAction()
	}
	saved, err := pref.SaveQuickActions(dir, list)
	if err != nil {
		return "", invalidAction()
	}
	data, err := pref.MarshalQuickActions(saved)
	if err != nil || len(data) > replyLimit {
		return "", invalidAction()
	}
	return string(data), nil
}
