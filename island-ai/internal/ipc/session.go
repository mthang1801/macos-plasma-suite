// Package ipc exercises the Phase 0 wire contract on a private test bus.
// The trusted peer comes from the test harness, never a method argument.
// No production peer attestation or OAuth is implemented here.
package ipc

import (
	"context"
	"crypto/rand"
	"errors"
	"strings"
	"sync"

	"github.com/godbus/dbus/v5"
)

const (
	iface                 = "com.macosglass.IslandAI1"
	path  dbus.ObjectPath = "/com/macosglass/IslandAI1"
)

var denied = dbus.NewError(iface+".Denied", nil)

type Session struct {
	mu         sync.Mutex
	conn       *dbus.Conn
	peer       dbus.Sender
	handle     string
	profile    string
	login      context.Context
	invalidate context.CancelFunc
}

// LoginContext is the parent for tasks belonging to this login generation.
// Derive individual cancellation contexts for Stop and grant revocation.
func (s *Session) LoginContext(handle string) (context.Context, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.login == nil || handle != s.handle || s.login.Err() != nil {
		return nil, errors.New("expired session")
	}
	return s.login, nil
}

// Caller holds s.mu. Reusing the same profile must still rotate the login.
func (s *Session) endLogin() {
	if s.invalidate != nil {
		s.invalidate()
	}
	s.login, s.invalidate = nil, nil
	s.profile, s.handle = "", ""
}

func Export(conn *dbus.Conn, peer string) (*Session, error) {
	if !strings.HasPrefix(peer, ":") {
		return nil, errors.New("unique bus name required")
	}
	s := &Session{conn: conn, peer: dbus.Sender(peer)}
	err := conn.ExportMethodTable(map[string]any{
		"Open": s.open, "SignIn": s.signIn, "SwitchProfile": s.signIn, "Logout": s.logout,
	}, path, iface)
	if err != nil {
		return nil, err
	}
	reply, err := conn.RequestName(iface, dbus.NameFlagDoNotQueue)
	if err != nil {
		return nil, err
	}
	if reply != dbus.RequestNameReplyPrimaryOwner {
		return nil, errors.New("bus name unavailable")
	}
	return s, nil
}

func (s *Session) open(peer dbus.Sender, version uint32, request string) (string, map[string]dbus.Variant, *dbus.Error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if peer != s.peer || version != 1 || len(request) == 0 || len(request) > 128 {
		return "", nil, denied
	}
	s.endLogin()
	s.handle = rand.Text()
	return s.handle, map[string]dbus.Variant{"fixture": dbus.MakeVariant(true)}, nil
}

func (s *Session) signIn(peer dbus.Sender, handle, profile string) (string, *dbus.Error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if peer != s.peer || handle == "" || handle != s.handle || (profile != "profile-A" && profile != "profile-B") {
		return "", denied
	}
	s.endLogin()
	s.login, s.invalidate = context.WithCancel(s.conn.Context())
	s.profile = profile
	s.handle = rand.Text()
	return s.handle, nil
}

func (s *Session) logout(peer dbus.Sender, handle string) (bool, *dbus.Error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if peer != s.peer || handle == "" || handle != s.handle {
		return false, denied
	}
	s.endLogin()
	return true, nil
}

// LocalResult never broadcasts. The sender must still own the same login
// generation when the event is queued, including after a same-name login.
func (s *Session) LocalResult(handle, task string, seq uint32, text string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.profile == "" || s.handle != handle || len(task) == 0 || len(task) > 128 || seq == 0 || len(text) > 31<<10 {
		return errors.New("invalid event or expired session")
	}
	fields := map[string]dbus.Variant{"text": dbus.MakeVariant(text), "local_only": dbus.MakeVariant(true)}
	body := []any{task, seq, "local_result", fields}
	msg := &dbus.Message{Type: dbus.TypeSignal, Body: body, Headers: map[dbus.HeaderField]dbus.Variant{
		dbus.FieldPath:        dbus.MakeVariant(path),
		dbus.FieldInterface:   dbus.MakeVariant(iface),
		dbus.FieldMember:      dbus.MakeVariant("TaskEvent"),
		dbus.FieldDestination: dbus.MakeVariant(string(s.peer)),
		dbus.FieldSignature:   dbus.MakeVariant(dbus.SignatureOf(body...)),
	}}
	if err := msg.IsValid(); err != nil {
		return err
	}
	return s.conn.Send(msg, nil).Err
}
