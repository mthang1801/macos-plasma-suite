package broker

import (
	"errors"
	"fmt"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/history"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/native"
)

// Fixed per-feature lock reason codes emitted in desktop ChatView.Locks.
// Wire values are closed-set enum tokens only; never user-facing prose,
// account references, native session IDs, or filesystem paths.
const (
	LockUnverified           = "unverified"
	LockProjectIDUnsupported = "project-id-unsupported"
	LockPerChatUnsupported   = "per-chat-unsupported"
	LockVersionUnknown       = "version-unknown"
)

var (
	// ErrLegacyChatAsAgent reports an attempt to send an isolated or legacy local
	// history conversation through the native Agent path.
	ErrLegacyChatAsAgent = errors.New("isolated chat cannot be sent as native agent")
	// ErrNativeLocked reports that the requested native feature is locked by G0
	// or unverified agy CLI / capability evidence.
	ErrNativeLocked = errors.New("native feature is locked")
)

// FeatureLocks reports per-feature lock reason codes for the desktop helper.
type FeatureLocks struct {
	Agent       string `json:",omitempty"`
	Project     string `json:",omitempty"`
	CLIHistory  string `json:",omitempty"`
	ForkProject string `json:",omitempty"`
	Remote      string `json:",omitempty"`
}

func defaultDesktopLocks() FeatureLocks {
	return FeatureLocks{
		Agent:       LockUnverified,
		Project:     LockProjectIDUnsupported,
		CLIHistory:  LockUnverified,
		ForkProject: LockProjectIDUnsupported,
		Remote:      LockPerChatUnsupported,
	}
}

// backendViewLocked returns the desktop wire metadata under t.mu.
// Production always stays isolated with conservative lock codes until verified.
func (t *Broker) backendViewLocked() (string, *FeatureLocks) {
	locks := locksForEvidence(backendEvidence{})
	return string(t.chatSourceLocked()), &locks
}

// chatSourceLocked returns the backend source of the viewed conversation.
// Production chats, including existing local histories with ACP session IDs,
// always remain isolated.
func (t *Broker) chatSourceLocked() native.Source {
	return native.SourceIsolated
}

// isLocalHistoryID mirrors internal/history/store.go validID: local history
// conversation IDs are always exactly 32 lowercase hex digits.
func isLocalHistoryID(id string) bool {
	if len(id) != 32 {
		return false
	}
	for i := 0; i < len(id); i++ {
		c := id[i]
		if (c < '0' || c > '9') && (c < 'a' || c > 'f') {
			return false
		}
	}
	return true
}

// effectiveSource resolves a ChatView's wire Source field. Absence from an
// older or non-desktop helper, or any local-history conversation ID, always
// means isolated.
func effectiveSource(v *ChatView) native.Source {
	if v == nil || v.Source == "" || isLocalHistoryID(v.Chat) {
		return native.SourceIsolated
	}
	if v.Source == string(native.SourceNative) {
		return native.SourceNative
	}
	return native.SourceIsolated
}

// backendEvidence carries in-memory synthetic evidence for offline unit tests.
// Production never populates native execution evidence.
type backendEvidence struct {
	agyVersion      string
	accountVerified bool
	policyVerified  bool
	creditsVerified bool
	caps            acp.Capabilities
}

// locksForEvidence computes conservative per-feature lock codes in memory from
// synthetic evidence. Matching the offline-verified agy CLI version does not
// grant authority on its own; account, policy, and credits checks are required.
// Project ID, Fork-to-Project, and per-chat Remote stay locked because ACP v1
// on agy 1.6.4 exposes no supported public interface for them.
func locksForEvidence(ev backendEvidence) FeatureLocks {
	locks := defaultDesktopLocks()
	if ev.agyVersion == "" {
		return locks
	}
	if ev.agyVersion != native.VerifiedAGYVersion {
		locks.Agent = LockVersionUnknown
		locks.CLIHistory = LockVersionUnknown
		return locks
	}
	if ev.accountVerified && ev.policyVerified && ev.creditsVerified {
		locks.Agent = ""
		if ev.caps.List && (ev.caps.Resume || ev.caps.LoadSession) {
			locks.CLIHistory = ""
		}
	}
	return locks
}

// routeNativeTurnLocked enforces legacy-chat isolation, G0/agy feature locks,
// local-history namespace separation, and pinned native binding verification
// under t.mu without performing history I/O. Rejected turns never fall back to
// isolated chat or to a different target.
func (t *Broker) routeNativeTurnLocked(chatSource native.Source, stored history.Session, ev backendEvidence, binding *native.Binding, target native.Target, sessionID string) (*native.Turn, error) {
	if chatSource == native.SourceIsolated || stored.Worker != "" || stored.ACP != "" || (t != nil && t.chat != "") || isLocalHistoryID(target.Conversation) {
		return nil, ErrLegacyChatAsAgent
	}
	if chatSource != native.SourceNative {
		return nil, native.ErrInvalidSource
	}
	locks := locksForEvidence(ev)
	if locks.Agent != "" {
		return nil, fmt.Errorf("%w: %s", ErrNativeLocked, locks.Agent)
	}
	if target.Destination.Kind == native.DestinationProject && locks.Project != "" {
		return nil, fmt.Errorf("%w: %s", ErrNativeLocked, locks.Project)
	}
	if binding == nil {
		return nil, native.ErrUnboundTarget
	}
	return binding.BeginTurn(target, sessionID)
}
