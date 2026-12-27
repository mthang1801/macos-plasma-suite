package native

import (
	"errors"
	"slices"
	"strings"
	"unicode/utf8"
)

// ActionKind identifies the kind of tool action proposed in a permission review.
type ActionKind string

const (
	ActionRead           ActionKind = "read"
	ActionFileCreate     ActionKind = "file_create"
	ActionFileEdit       ActionKind = "file_edit"
	ActionCommand        ActionKind = "command"
	ActionConfiguredTool ActionKind = "configured_tool"
)

// Valid reports whether k is a supported ActionKind.
func (k ActionKind) Valid() bool {
	switch k {
	case ActionRead, ActionFileCreate, ActionFileEdit, ActionCommand, ActionConfiguredTool:
		return true
	default:
		return false
	}
}

// ToolAction holds already-decoded, display-only details for a proposed tool call.
type ToolAction struct {
	Kind           ActionKind
	Title          string
	ToolName       string
	Paths          []string
	OutsideProject bool
	ProposedPatch  string
	Command        string
	WorkingDir     string
	Details        string
	Truncated      bool
}

func hasNonEmptyText(s string) bool {
	return strings.TrimSpace(s) != ""
}

// Complete reports whether a has non-truncated required details for informed approval.
func (a ToolAction) Complete() bool {
	if !a.Kind.Valid() || a.Truncated {
		return false
	}
	for _, p := range a.Paths {
		if !hasNonEmptyText(p) {
			return false
		}
	}
	// Any supplied command or patch must carry complete, nonblank context across kinds.
	if a.Command != "" && (!hasNonEmptyText(a.Command) || !hasNonEmptyText(a.WorkingDir)) {
		return false
	}
	if a.ProposedPatch != "" && (!hasNonEmptyText(a.ProposedPatch) || len(a.Paths) == 0) {
		return false
	}
	switch a.Kind {
	case ActionRead:
		return len(a.Paths) > 0
	case ActionFileCreate, ActionFileEdit:
		return len(a.Paths) > 0 && hasNonEmptyText(a.ProposedPatch)
	case ActionCommand:
		return hasNonEmptyText(a.Command) && hasNonEmptyText(a.WorkingDir)
	case ActionConfiguredTool:
		return hasNonEmptyText(a.ToolName) &&
			(hasNonEmptyText(a.Details) || len(a.Paths) > 0 || hasNonEmptyText(a.ProposedPatch) || hasNonEmptyText(a.Command))
	default:
		return false
	}
}

func (ToolAction) MarshalJSON() ([]byte, error) { return nil, ErrNotSerializable }
func (ToolAction) MarshalText() ([]byte, error) { return nil, ErrNotSerializable }
func (ToolAction) String() string               { return "[native.ToolAction]" }
func (ToolAction) GoString() string             { return "[native.ToolAction]" }

// OptionKind matches ACP v1 session/request_permission option kinds.
type OptionKind string

const (
	OptionAllowOnce    OptionKind = "allow_once"
	OptionAllowAlways  OptionKind = "allow_always"
	OptionRejectOnce   OptionKind = "reject_once"
	OptionRejectAlways OptionKind = "reject_always"
)

// Valid reports whether k is a supported ACP permission option kind.
func (k OptionKind) Valid() bool {
	switch k {
	case OptionAllowOnce, OptionAllowAlways, OptionRejectOnce, OptionRejectAlways:
		return true
	default:
		return false
	}
}

// Allows reports whether k represents an allow option.
func (k OptionKind) Allows() bool {
	return k == OptionAllowOnce || k == OptionAllowAlways
}

// PermissionOption is one server-offered option in session/request_permission.
type PermissionOption struct {
	ID   string
	Kind OptionKind
	Name string
}

func (PermissionOption) MarshalJSON() ([]byte, error) { return nil, ErrNotSerializable }
func (PermissionOption) MarshalText() ([]byte, error) { return nil, ErrNotSerializable }
func (PermissionOption) String() string               { return "[native.PermissionOption]" }
func (PermissionOption) GoString() string             { return "[native.PermissionOption]" }

// PermissionRequest describes a single pending session/request_permission prompt.
type PermissionRequest struct {
	RequestID  string
	ToolCallID string
	Action     ToolAction
	Options    []PermissionOption
}

func (PermissionRequest) MarshalJSON() ([]byte, error) { return nil, ErrNotSerializable }
func (PermissionRequest) MarshalText() ([]byte, error) { return nil, ErrNotSerializable }
func (PermissionRequest) String() string               { return "[native.PermissionRequest]" }
func (PermissionRequest) GoString() string             { return "[native.PermissionRequest]" }

// OutcomeKind matches ACP v1 RequestPermissionOutcome kinds.
type OutcomeKind string

const (
	OutcomeSelected  OutcomeKind = "selected"
	OutcomeCancelled OutcomeKind = "cancelled"
)

// PermissionOutcome is the single settlement returned for a permission request.
type PermissionOutcome struct {
	RequestID  string
	ToolCallID string
	Outcome    OutcomeKind
	OptionID   string
	OptionKind OptionKind
}

func (PermissionOutcome) MarshalJSON() ([]byte, error) { return nil, ErrNotSerializable }
func (PermissionOutcome) MarshalText() ([]byte, error) { return nil, ErrNotSerializable }
func (PermissionOutcome) String() string               { return "[native.PermissionOutcome]" }
func (PermissionOutcome) GoString() string             { return "[native.PermissionOutcome]" }

// CancelReason identifies why a pending permission request is cancelled.
type CancelReason uint8

const (
	CancelUser CancelReason = iota + 1
	CancelTimeout
	CancelUIClosed
	CancelDisconnect
)

// Valid reports whether r is a known CancelReason.
func (r CancelReason) Valid() bool {
	return r == CancelUser || r == CancelTimeout || r == CancelUIClosed || r == CancelDisconnect
}

// ServerDecision represents an authoritative server-side automatic tool outcome.
type ServerDecision uint8

const (
	ServerAutoGranted ServerDecision = iota + 1
	ServerAutoDenied
)

// ToolStatus distinguishes pending, user-decided, cancelled, and automatic tool states.
type ToolStatus uint8

const (
	ToolStatusNone ToolStatus = iota
	ToolStatusPending
	ToolStatusApproved
	ToolStatusRejected
	ToolStatusCancelled
	ToolStatusAutoGranted
	ToolStatusAutoDenied
)

var (
	ErrInvalidRequestID      = errors.New("invalid permission request ID")
	ErrDuplicateRequestID    = errors.New("duplicate permission request ID")
	ErrInvalidToolCallID     = errors.New("invalid tool call ID")
	ErrDuplicateToolCallID   = errors.New("duplicate tool call ID")
	ErrInvalidAction         = errors.New("invalid tool action")
	ErrUnknownOption         = errors.New("unknown permission option")
	ErrDuplicateOptionID     = errors.New("duplicate permission option ID")
	ErrPermissionPending     = errors.New("permission decision pending")
	ErrNoPendingPermission   = errors.New("no pending permission request")
	ErrStaleDecision         = errors.New("stale permission decision")
	ErrAlreadyDecided        = errors.New("permission request already decided")
	ErrBlindApproval         = errors.New("cannot approve incomplete or truncated action")
	ErrInvalidCancelReason   = errors.New("invalid permission cancel reason")
	ErrNotApproved           = errors.New("tool action not approved")
	ErrActionChanged         = errors.New("tool action changed after approval")
	ErrDuplicateExecution    = errors.New("tool action already executed")
	ErrInvalidServerDecision = errors.New("invalid server tool decision")
)

type pendingPermission struct {
	requestID  string
	toolCallID string
	action     ToolAction
	options    []PermissionOption
}

type turnActions struct {
	pending         *pendingPermission
	settledRequests map[string]struct{}
	approvals       map[string]ToolAction
	consumed        map[string]struct{}
	statuses        map[string]ToolStatus
}

func (t *Turn) hasPendingPermission() bool {
	return t != nil && t.actions != nil && t.actions.pending != nil
}

// clearActions clears shared turnActions in place so Turn value copies drop references on settlement.
func (t *Turn) clearActions() {
	if t == nil {
		return
	}
	if t.actions != nil {
		*t.actions = turnActions{}
	}
	t.actions = nil
}

func (t *Turn) ensureActions() *turnActions {
	if t.actions == nil {
		t.actions = &turnActions{
			settledRequests: make(map[string]struct{}),
			approvals:       make(map[string]ToolAction),
			consumed:        make(map[string]struct{}),
			statuses:        make(map[string]ToolStatus),
		}
	}
	return t.actions
}

func (b *Binding) activeTurnActions(turn *Turn) *turnActions {
	if b == nil || b.state == nil || b.self != b || turn == nil || turn.owner != b {
		return nil
	}
	s := b.state
	if turn.lost || s.connLost || turn.cancelled || turn.closed || s.inFlight != turn {
		return nil
	}
	return turn.actions
}

func actionsEqual(a, b ToolAction) bool {
	return a.Kind == b.Kind &&
		a.Title == b.Title &&
		a.ToolName == b.ToolName &&
		a.OutsideProject == b.OutsideProject &&
		a.ProposedPatch == b.ProposedPatch &&
		a.Command == b.Command &&
		a.WorkingDir == b.WorkingDir &&
		a.Details == b.Details &&
		a.Truncated == b.Truncated &&
		slices.Equal(a.Paths, b.Paths)
}

func validDisplayString(s string) bool {
	return utf8.ValidString(s) && !strings.ContainsRune(s, '\x00')
}

func validateActionStructure(a ToolAction) error {
	if !a.Kind.Valid() {
		return ErrInvalidAction
	}
	for _, s := range []string{a.Title, a.ToolName, a.ProposedPatch, a.Command, a.WorkingDir, a.Details} {
		if !validDisplayString(s) {
			return ErrInvalidAction
		}
	}
	for _, p := range a.Paths {
		if !validDisplayString(p) {
			return ErrInvalidAction
		}
	}
	return nil
}

func cloneAction(a ToolAction) ToolAction {
	if len(a.Paths) > 0 {
		paths := make([]string, len(a.Paths))
		copy(paths, a.Paths)
		a.Paths = paths
	} else {
		a.Paths = nil
	}
	return a
}

func validateAndCloneOptions(opts []PermissionOption) ([]PermissionOption, error) {
	if len(opts) == 0 {
		return nil, ErrUnknownOption
	}
	seen := make(map[string]struct{}, len(opts))
	cloned := make([]PermissionOption, len(opts))
	for i, opt := range opts {
		if !validID(opt.ID, maxIDBytes) || !opt.Kind.Valid() || !validDisplayString(opt.Name) {
			return nil, ErrUnknownOption
		}
		if _, dup := seen[opt.ID]; dup {
			return nil, ErrDuplicateOptionID
		}
		seen[opt.ID] = struct{}{}
		cloned[i] = opt
	}
	return cloned, nil
}

func pendingForRequest(ta *turnActions, requestID string) (*pendingPermission, error) {
	if ta != nil {
		if _, settled := ta.settledRequests[requestID]; settled {
			return nil, ErrAlreadyDecided
		}
	}
	if ta == nil || ta.pending == nil {
		return nil, ErrNoPendingPermission
	}
	if ta.pending.requestID != requestID {
		return nil, ErrStaleDecision
	}
	return ta.pending, nil
}

func (ta *turnActions) invalidateApprovalOnChange(toolCallID string, action ToolAction) {
	if ta == nil {
		return
	}
	if approved, ok := ta.approvals[toolCallID]; ok && !actionsEqual(approved, action) {
		delete(ta.approvals, toolCallID)
		ta.statuses[toolCallID] = ToolStatusNone
	}
}

func (ta *turnActions) observeRequestChange(req PermissionRequest) {
	if ta == nil {
		return
	}
	if ta.pending != nil && ta.pending.toolCallID == req.ToolCallID {
		if !actionsEqual(ta.pending.action, req.Action) || !slices.Equal(ta.pending.options, req.Options) {
			ta.settledRequests[ta.pending.requestID] = struct{}{}
			ta.pending = nil
			ta.statuses[req.ToolCallID] = ToolStatusNone
		}
	}
	ta.invalidateApprovalOnChange(req.ToolCallID, req.Action)
}

// RequestPermission registers one pending permission prompt on the active turn.
func (b *Binding) RequestPermission(turn *Turn, target Target, sessionID string, req PermissionRequest) error {
	if err := b.checkActiveTurnSession(turn, target, sessionID); err != nil {
		return err
	}
	// Observe changes on the matching active tool before duplicate or malformed errors.
	turn.actions.observeRequestChange(req)
	if !validID(req.RequestID, maxIDBytes) {
		return ErrInvalidRequestID
	}
	if !validID(req.ToolCallID, maxIDBytes) {
		return ErrInvalidToolCallID
	}
	if err := validateActionStructure(req.Action); err != nil {
		return err
	}
	opts, err := validateAndCloneOptions(req.Options)
	if err != nil {
		return err
	}
	ta := turn.ensureActions()
	if _, dup := ta.settledRequests[req.RequestID]; dup {
		return ErrDuplicateRequestID
	}
	if ta.pending != nil {
		if ta.pending.requestID == req.RequestID {
			return ErrDuplicateRequestID
		}
		return ErrPermissionPending
	}
	if _, dup := ta.statuses[req.ToolCallID]; dup {
		return ErrDuplicateToolCallID
	}
	ta.pending = &pendingPermission{
		requestID:  req.RequestID,
		toolCallID: req.ToolCallID,
		action:     cloneAction(req.Action),
		options:    opts,
	}
	ta.statuses[req.ToolCallID] = ToolStatusPending
	return nil
}

// PendingPermission returns an immutable copy of the active pending request.
func (b *Binding) PendingPermission(turn *Turn) (PermissionRequest, bool) {
	ta := b.activeTurnActions(turn)
	if ta == nil || ta.pending == nil {
		return PermissionRequest{}, false
	}
	p := ta.pending
	opts := make([]PermissionOption, len(p.options))
	copy(opts, p.options)
	return PermissionRequest{
		RequestID:  p.requestID,
		ToolCallID: p.toolCallID,
		Action:     cloneAction(p.action),
		Options:    opts,
	}, true
}

// DecidePermission resolves the pending permission using an exact offered option ID.
func (b *Binding) DecidePermission(turn *Turn, target Target, sessionID, requestID, toolCallID, optionID string) (PermissionOutcome, error) {
	if err := b.checkActiveTurnSession(turn, target, sessionID); err != nil {
		return PermissionOutcome{}, err
	}
	if !validID(requestID, maxIDBytes) {
		return PermissionOutcome{}, ErrInvalidRequestID
	}
	if !validID(toolCallID, maxIDBytes) {
		return PermissionOutcome{}, ErrInvalidToolCallID
	}
	ta := turn.actions
	p, err := pendingForRequest(ta, requestID)
	if err != nil {
		return PermissionOutcome{}, err
	}
	if p.toolCallID != toolCallID {
		return PermissionOutcome{}, ErrStaleDecision
	}
	var chosen PermissionOption
	found := false
	for _, opt := range p.options {
		// Exact offered option ID match only; never match labels or titles.
		if opt.ID == optionID {
			chosen = opt
			found = true
			break
		}
	}
	if !found {
		return PermissionOutcome{}, ErrUnknownOption
	}
	if chosen.Kind.Allows() && !p.action.Complete() {
		return PermissionOutcome{}, ErrBlindApproval
	}
	ta.settledRequests[p.requestID] = struct{}{}
	ta.pending = nil
	if chosen.Kind.Allows() {
		ta.approvals[p.toolCallID] = p.action
		ta.statuses[p.toolCallID] = ToolStatusApproved
	} else {
		ta.statuses[p.toolCallID] = ToolStatusRejected
	}
	return PermissionOutcome{
		RequestID:  p.requestID,
		ToolCallID: p.toolCallID,
		Outcome:    OutcomeSelected,
		OptionID:   chosen.ID,
		OptionKind: chosen.Kind,
	}, nil
}

// CancelPermission settles the pending permission as cancelled on cancellation,
// timeout, UI close, or disconnect.
func (b *Binding) CancelPermission(turn *Turn, target Target, sessionID, requestID string, reason CancelReason) (PermissionOutcome, error) {
	if err := b.checkActiveTurnSession(turn, target, sessionID); err != nil {
		return PermissionOutcome{}, err
	}
	if !reason.Valid() {
		return PermissionOutcome{}, ErrInvalidCancelReason
	}
	if !validID(requestID, maxIDBytes) {
		return PermissionOutcome{}, ErrInvalidRequestID
	}
	ta := turn.actions
	p, err := pendingForRequest(ta, requestID)
	if err != nil {
		return PermissionOutcome{}, err
	}
	outcome := PermissionOutcome{
		RequestID:  p.requestID,
		ToolCallID: p.toolCallID,
		Outcome:    OutcomeCancelled,
	}
	if reason == CancelDisconnect {
		b.MarkConnectionLost()
		return outcome, nil
	}
	ta.settledRequests[p.requestID] = struct{}{}
	ta.pending = nil
	ta.statuses[p.toolCallID] = ToolStatusCancelled
	return outcome, nil
}

// ConsumeApproval verifies local user approval for the exact active turn,
// target, session, tool call ID, and immutable action details, then consumes it.
func (b *Binding) ConsumeApproval(turn *Turn, target Target, sessionID, toolCallID string, action ToolAction) error {
	if err := b.checkActiveTurnSession(turn, target, sessionID); err != nil {
		return err
	}
	if !validID(toolCallID, maxIDBytes) {
		return ErrInvalidToolCallID
	}
	ta := turn.actions
	if err := validateActionStructure(action); err != nil {
		// Malformed changed action still invalidates an older approval for this tool.
		ta.invalidateApprovalOnChange(toolCallID, action)
		return err
	}
	if ta == nil {
		return ErrNotApproved
	}
	if _, done := ta.consumed[toolCallID]; done {
		return ErrDuplicateExecution
	}
	approved, ok := ta.approvals[toolCallID]
	if !ok {
		return ErrNotApproved
	}
	if !actionsEqual(approved, action) {
		// Material change invalidates the older approval immediately.
		delete(ta.approvals, toolCallID)
		ta.statuses[toolCallID] = ToolStatusNone
		return ErrActionChanged
	}
	delete(ta.approvals, toolCallID)
	ta.consumed[toolCallID] = struct{}{}
	return nil
}

// RecordServerDecision records an authoritative server automatic grant or denial
// without faking user approval.
func (b *Binding) RecordServerDecision(turn *Turn, target Target, sessionID, toolCallID string, decision ServerDecision) error {
	if err := b.checkActiveTurnSession(turn, target, sessionID); err != nil {
		return err
	}
	if !validID(toolCallID, maxIDBytes) {
		return ErrInvalidToolCallID
	}
	var status ToolStatus
	switch decision {
	case ServerAutoGranted:
		status = ToolStatusAutoGranted
	case ServerAutoDenied:
		status = ToolStatusAutoDenied
	default:
		return ErrInvalidServerDecision
	}
	ta := turn.ensureActions()
	if _, done := ta.consumed[toolCallID]; done {
		return ErrDuplicateToolCallID
	}
	if st := ta.statuses[toolCallID]; st == ToolStatusAutoGranted || st == ToolStatusAutoDenied {
		return ErrDuplicateToolCallID
	}
	if ta.pending != nil && ta.pending.toolCallID == toolCallID {
		ta.settledRequests[ta.pending.requestID] = struct{}{}
		ta.pending = nil
	}
	delete(ta.approvals, toolCallID)
	ta.statuses[toolCallID] = status
	return nil
}

// ToolStatus reports the ephemeral in-turn status of toolCallID.
func (b *Binding) ToolStatus(turn *Turn, toolCallID string) ToolStatus {
	ta := b.activeTurnActions(turn)
	if ta == nil {
		return ToolStatusNone
	}
	return ta.statuses[toolCallID]
}
