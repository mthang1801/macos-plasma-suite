// Package native holds ephemeral, Go-only scope bindings for synthetic native
// ACP targets. Values in this package are never serializable to the UI.
//
// A Binding is owned by a single caller and all calls must be serialized
// (for example under Broker.mu). This package starts no goroutines, performs
// no I/O, and keeps no global registry, persistence, or chat text maps.
package native

import (
	"errors"
	"strings"
	"unicode/utf8"
)

// VerifiedAGYVersion is the only agy CLI version currently verified offline
// for native binding initialization checks (ACP itself is protocol version 1).
// Matching this version does not grant authority to enable native features.
const VerifiedAGYVersion = "1.6.4"

const (
	maxIDBytes        = 128
	maxSessionIDBytes = 256
)

// Source distinguishes legacy isolated chats from native targets.
type Source string

const (
	SourceIsolated Source = "isolated"
	SourceNative   Source = "native"
)

// Valid reports whether s is a known Source enum value.
func (s Source) Valid() bool {
	return s == SourceIsolated || s == SourceNative
}

// DestinationKind distinguishes a verified Project ID from explicitly verified
// No Project. The zero value is unverified and always rejected.
type DestinationKind uint8

const (
	DestinationUnverified DestinationKind = iota
	DestinationProject
	DestinationNoProject
)

var (
	ErrNotSerializable       = errors.New("native binding is not serializable")
	ErrUnknownVersion        = errors.New("unknown agy CLI version")
	ErrIsolatedSource        = errors.New("isolated chat cannot bind as native")
	ErrInvalidSource         = errors.New("invalid source")
	ErrAbsentIdentity        = errors.New("verified account identity required")
	ErrInvalidAccount        = errors.New("invalid non-secret account reference")
	ErrAccountMismatch       = errors.New("account mismatch")
	ErrInvalidMachine        = errors.New("invalid machine reference")
	ErrMachineMismatch       = errors.New("machine mismatch")
	ErrUnverifiedDestination = errors.New("unverified native destination")
	ErrInvalidConversation   = errors.New("invalid Island conversation ID")
	ErrStaleGeneration       = errors.New("stale connection generation")
	ErrInvalidSessionID      = errors.New("invalid native session ID")
	ErrSessionMismatch       = errors.New("native session ID mismatch")
	ErrTargetMismatch        = errors.New("native target mismatch")
	ErrDuplicateBind         = errors.New("native session already bound")
	ErrUnboundTarget         = errors.New("native target is not bound")
	ErrTurnInFlight          = errors.New("native turn already in flight")
	ErrTurnClosed            = errors.New("native turn already closed")
	ErrCancelled             = errors.New("native operation cancelled")
	ErrConnectionLost        = errors.New("native connection lost")
)

// AccountRef identifies an account without carrying secrets or credentials.
type AccountRef struct {
	ID       string
	Verified bool
}

func (AccountRef) MarshalJSON() ([]byte, error) { return nil, ErrNotSerializable }
func (AccountRef) MarshalText() ([]byte, error) { return nil, ErrNotSerializable }
func (AccountRef) String() string               { return "[native.AccountRef]" }
func (AccountRef) GoString() string             { return "[native.AccountRef]" }

// Destination pins either a verified Project ID or explicitly verified No
// Project. An implicit zero Destination is always rejected.
type Destination struct {
	Kind      DestinationKind
	ProjectID string
	Verified  bool
}

// VerifiedProject constructs a verified Project destination.
func VerifiedProject(id string) Destination {
	return Destination{Kind: DestinationProject, ProjectID: id, Verified: true}
}

// VerifiedNoProject constructs an explicitly verified No Project destination.
func VerifiedNoProject() Destination {
	return Destination{Kind: DestinationNoProject, Verified: true}
}

// Valid reports whether d is a verified Project ID or explicitly verified No Project.
func (d Destination) Valid() bool {
	if !d.Verified {
		return false
	}
	switch d.Kind {
	case DestinationProject:
		return validID(d.ProjectID, maxIDBytes)
	case DestinationNoProject:
		return d.ProjectID == ""
	default:
		return false
	}
}

func (Destination) MarshalJSON() ([]byte, error) { return nil, ErrNotSerializable }
func (Destination) MarshalText() ([]byte, error) { return nil, ErrNotSerializable }
func (Destination) String() string               { return "[native.Destination]" }
func (Destination) GoString() string             { return "[native.Destination]" }

// Target defines the pinned destination for a native conversation before the
// first send and before any native session ID is returned by the server.
type Target struct {
	AGYVersion   string
	Source       Source
	Account      AccountRef
	Machine      string
	Destination  Destination
	Conversation string
	Generation   uint64
}

func (Target) MarshalJSON() ([]byte, error) { return nil, ErrNotSerializable }
func (Target) MarshalText() ([]byte, error) { return nil, ErrNotSerializable }
func (Target) String() string               { return "[native.Target]" }
func (Target) GoString() string             { return "[native.Target]" }

type bindingState struct {
	source       Source
	account      AccountRef
	machine      string
	destination  Destination
	conversation string
	generation   uint64
	sessionID    string
	sessionBound bool
	openCanceled bool
	connLost     bool
	inFlight     *Turn
}

// Binding holds an immutable native target reservation and binds its native
// session ID at most once. All methods must be serialized by a single owner.
// Copied and zero handles are rejected and cannot bind or start turns.
type Binding struct {
	self  *Binding
	state *bindingState
}

func (Binding) MarshalJSON() ([]byte, error) { return nil, ErrNotSerializable }
func (Binding) MarshalText() ([]byte, error) { return nil, ErrNotSerializable }
func (Binding) String() string               { return "[native.Binding]" }
func (Binding) GoString() string             { return "[native.Binding]" }

// Turn represents one reserved turn against a pinned Binding.
type Turn struct {
	owner     *Binding
	cancelled bool
	lost      bool
	closed    bool
	actions   *turnActions
}

func (Turn) MarshalJSON() ([]byte, error) { return nil, ErrNotSerializable }
func (Turn) MarshalText() ([]byte, error) { return nil, ErrNotSerializable }
func (Turn) String() string               { return "[native.Turn]" }
func (Turn) GoString() string             { return "[native.Turn]" }

func validID(s string, maxBytes int) bool {
	if len(s) == 0 || len(s) > maxBytes || !utf8.ValidString(s) || strings.Contains(s, "..") {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		alnum := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')
		if i == 0 && !alnum {
			return false
		}
		if !alnum && c != '.' && c != '_' && c != '-' && c != ':' {
			return false
		}
	}
	return true
}

func validAccountRef(id string) bool {
	if !validID(id, maxIDBytes) {
		return false
	}
	low := strings.ToLower(id)
	for _, prefix := range []string{"bearer", "ya29.", "aiza", "oauth", "cookie", "eyj"} {
		if strings.HasPrefix(low, prefix) {
			return false
		}
	}
	return true
}

func validateTarget(target Target) error {
	if target.AGYVersion != VerifiedAGYVersion {
		return ErrUnknownVersion
	}
	if target.Source == SourceIsolated {
		return ErrIsolatedSource
	}
	if target.Source != SourceNative {
		return ErrInvalidSource
	}
	if !target.Account.Verified || target.Account.ID == "" {
		return ErrAbsentIdentity
	}
	if !validAccountRef(target.Account.ID) {
		return ErrInvalidAccount
	}
	if !validID(target.Machine, maxIDBytes) {
		return ErrInvalidMachine
	}
	if !target.Destination.Valid() {
		return ErrUnverifiedDestination
	}
	if !validID(target.Conversation, maxIDBytes) {
		return ErrInvalidConversation
	}
	if target.Generation == 0 {
		return ErrStaleGeneration
	}
	return nil
}

// Reserve creates an unbound Binding for target.
func Reserve(target Target) (*Binding, error) {
	if err := validateTarget(target); err != nil {
		return nil, err
	}
	b := &Binding{
		state: &bindingState{
			source:       target.Source,
			account:      target.Account,
			machine:      target.Machine,
			destination:  target.Destination,
			conversation: target.Conversation,
			generation:   target.Generation,
		},
	}
	b.self = b
	return b, nil
}

func (b *Binding) Source() Source {
	if b == nil || b.state == nil {
		return ""
	}
	return b.state.source
}

func (b *Binding) SessionBound() bool {
	return b != nil && b.state != nil && b.state.sessionBound
}

func (b *Binding) Generation() uint64 {
	if b == nil || b.state == nil {
		return 0
	}
	return b.state.generation
}

func (b *Binding) ConnectionLost() bool {
	return b != nil && b.state != nil && b.state.connLost
}

func (s *bindingState) checkTarget(target Target) error {
	if err := validateTarget(target); err != nil {
		return err
	}
	if target.Account != s.account {
		return ErrAccountMismatch
	}
	if target.Machine != s.machine {
		return ErrMachineMismatch
	}
	if target.Destination != s.destination || target.Conversation != s.conversation {
		return ErrTargetMismatch
	}
	if target.Generation != s.generation {
		return ErrStaleGeneration
	}
	return nil
}

// AttachSession binds the server-returned native session ID at most once.
func (b *Binding) AttachSession(target Target, sessionID string) error {
	if b == nil || b.state == nil {
		return ErrUnboundTarget
	}
	s := b.state
	if s.connLost {
		return ErrConnectionLost
	}
	if b.self != b {
		return ErrTargetMismatch
	}
	if s.openCanceled {
		return ErrCancelled
	}
	if s.sessionBound {
		return ErrDuplicateBind
	}
	if err := s.checkTarget(target); err != nil {
		return err
	}
	if !validID(sessionID, maxSessionIDBytes) {
		return ErrInvalidSessionID
	}
	s.sessionID = sessionID
	s.sessionBound = true
	return nil
}

// BeginTurn reserves one turn on the pinned target. Before the first session ID
// is attached, sessionID must be empty; afterward it must match the bound ID.
func (b *Binding) BeginTurn(target Target, sessionID string) (*Turn, error) {
	if b == nil || b.state == nil {
		return nil, ErrUnboundTarget
	}
	s := b.state
	if s.connLost {
		return nil, ErrConnectionLost
	}
	if b.self != b {
		return nil, ErrTargetMismatch
	}
	if s.openCanceled {
		return nil, ErrCancelled
	}
	if err := s.checkTarget(target); err != nil {
		return nil, err
	}
	if s.inFlight != nil {
		return nil, ErrTurnInFlight
	}
	if !s.sessionBound {
		if sessionID != "" {
			return nil, ErrSessionMismatch
		}
	} else {
		if !validID(sessionID, maxSessionIDBytes) {
			return nil, ErrInvalidSessionID
		}
		if sessionID != s.sessionID {
			return nil, ErrSessionMismatch
		}
	}
	turn := &Turn{
		owner: b,
	}
	s.inFlight = turn
	return turn, nil
}

func (b *Binding) checkActiveTurnSession(turn *Turn, target Target, sessionID string) error {
	if b == nil || b.state == nil || b.self != b || turn == nil || turn.owner != b {
		return ErrTargetMismatch
	}
	s := b.state
	if turn.lost || s.connLost {
		return ErrConnectionLost
	}
	if turn.cancelled {
		return ErrCancelled
	}
	if turn.closed || s.inFlight != turn {
		return ErrTurnClosed
	}
	if err := s.checkTarget(target); err != nil {
		return err
	}
	if !s.sessionBound {
		return ErrUnboundTarget
	}
	if !validID(sessionID, maxSessionIDBytes) {
		return ErrInvalidSessionID
	}
	if sessionID != s.sessionID {
		return ErrSessionMismatch
	}
	return nil
}

// CompleteTurn verifies and settles an in-flight turn against the pinned target
// and bound native session ID.
func (b *Binding) CompleteTurn(turn *Turn, target Target, sessionID string) error {
	if err := b.checkActiveTurnSession(turn, target, sessionID); err != nil {
		return err
	}
	if turn.hasPendingPermission() {
		return ErrPermissionPending
	}
	turn.clearActions()
	turn.closed = true
	b.state.inFlight = nil
	return nil
}

// CancelTurn cancels the exact active turn so any late reply is rejected.
// Cancelling before the native session ID is attached also aborts the unbound
// reservation.
func (b *Binding) CancelTurn(turn *Turn) error {
	if b == nil || b.state == nil || b.self != b || turn == nil || turn.owner != b {
		return ErrTargetMismatch
	}
	s := b.state
	if turn.closed || s.inFlight != turn {
		return ErrTurnClosed
	}
	turn.clearActions()
	turn.cancelled = true
	turn.closed = true
	s.inFlight = nil
	if !s.sessionBound {
		s.openCanceled = true
	}
	return nil
}

// Cancel cancels any in-flight turn and aborts any unbound session reservation.
func (b *Binding) Cancel() {
	if b == nil || b.state == nil {
		return
	}
	s := b.state
	if s.inFlight != nil {
		s.inFlight.clearActions()
		s.inFlight.cancelled = true
		s.inFlight.closed = true
		s.inFlight = nil
	}
	if !s.sessionBound {
		s.openCanceled = true
	}
}

// MarkConnectionLost terminates the binding for its connection generation so
// late replies and new sends fail without automatic replay.
func (b *Binding) MarkConnectionLost() {
	if b == nil || b.state == nil {
		return
	}
	s := b.state
	s.connLost = true
	if s.inFlight != nil {
		s.inFlight.clearActions()
		s.inFlight.lost = true
		s.inFlight.closed = true
		s.inFlight = nil
	}
}
