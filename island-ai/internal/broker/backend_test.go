package broker

import (
	"encoding/json"
	"errors"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/godbus/dbus/v5"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/history"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/native"
)

func newDesktopBackendBroker(t *testing.T, allow dbus.Sender) *Broker {
	t.Helper()
	stateDir := t.TempDir()
	b := New(nil, Config{
		ReleaseAfter: ReleaseAfter,
		StateDir:     stateDir,
		RuntimeDir:   t.TempDir(),
		Desktop:      &Desktop{},
		Owner: func(sender dbus.Sender) bool {
			return sender == allow
		},
	})
	b.openHistory(filepath.Join(stateDir, "island-ai", "history"), time.Now)
	t.Cleanup(func() {
		b.closeHistory()
		b.cleanupStaging()
	})
	return b
}

func decodeJSONMap(t *testing.T, raw string) map[string]any {
	t.Helper()
	var m map[string]any
	if err := json.Unmarshal([]byte(raw), &m); err != nil {
		t.Fatalf("unmarshal reply: %v (raw=%q)", err, raw)
	}
	return m
}

func assertDesktopLocksMap(t *testing.T, raw string, m map[string]any) {
	t.Helper()
	if got, _ := m["Desktop"].(bool); !got {
		t.Fatalf("Desktop = %v, want true (raw=%s)", m["Desktop"], raw)
	}
	if got, _ := m["Source"].(string); got != "isolated" {
		t.Fatalf("Source = %v, want %q (raw=%s)", m["Source"], "isolated", raw)
	}
	locks, ok := m["Locks"].(map[string]any)
	if !ok {
		t.Fatalf("Locks = %T (%v), want object (raw=%s)", m["Locks"], m["Locks"], raw)
	}
	want := map[string]string{
		"Agent":       "unverified",
		"Project":     "project-id-unsupported",
		"CLIHistory":  "unverified",
		"ForkProject": "project-id-unsupported",
		"Remote":      "per-chat-unsupported",
	}
	if len(locks) != len(want) {
		t.Fatalf("Locks len = %d (%v), want %d (%v)", len(locks), locks, len(want), want)
	}
	for k, w := range want {
		if got, _ := locks[k].(string); got != w {
			t.Fatalf("Locks[%q] = %v, want %q", k, locks[k], w)
		}
	}
}

func TestBackendDesktopPollReportsSourceAndLocks(t *testing.T) {
	b := newDesktopBackendBroker(t, ":1.ui")

	raw, derr := b.Dispatch(":1.ui", "poll:0:0")
	if derr != nil {
		t.Fatalf("desktop poll failed: %v", derr)
	}
	if len(raw) > replyLimit {
		t.Fatalf("desktop poll reply = %d bytes, exceeds replyLimit %d", len(raw), replyLimit)
	}
	m := decodeJSONMap(t, raw)
	assertDesktopLocksMap(t, raw, m)

	// Non-desktop helper omits Source and Locks for backward compatibility.
	x := newHistHarness(t, 0, nil)
	nonDesktopRaw, derr := x.tr.Dispatch(":1.ui", "poll:0:0")
	if derr != nil {
		t.Fatalf("non-desktop poll failed: %v", derr)
	}
	nm := decodeJSONMap(t, nonDesktopRaw)
	if _, has := nm["Source"]; has {
		t.Fatalf("non-desktop poll unexpectedly emitted Source: %v", nm["Source"])
	}
	if _, has := nm["Locks"]; has {
		t.Fatalf("non-desktop poll unexpectedly emitted Locks: %v", nm["Locks"])
	}
}

func TestBackendLegacyHistoryRemainsIsolatedWithACPID(t *testing.T) {
	b := newDesktopBackendBroker(t, ":1.ui")

	const legacyACPID = "acp-legacy-session-42"
	chat, _, err := b.hist.BeginTurn("", "gemini-4-hydrogen", "medium", "legacy question", nil)
	if err != nil {
		t.Fatalf("BeginTurn: %v", err)
	}
	if err := b.hist.SetSession(chat, history.Session{Worker: b.worker, ACP: legacyACPID}); err != nil {
		t.Fatalf("SetSession: %v", err)
	}
	if _, err := b.hist.EndTurn(chat, history.Message{Role: "assistant", Text: "legacy answer", Status: "done", At: time.Now()}); err != nil {
		t.Fatalf("EndTurn: %v", err)
	}

	if _, derr := b.Dispatch(":1.ui", "chat-open:"+chat); derr != nil {
		t.Fatalf("chat-open failed: %v", derr)
	}
	raw, derr := b.Dispatch(":1.ui", "poll:0:0")
	if derr != nil {
		t.Fatalf("poll after chat-open failed: %v", derr)
	}
	m := decodeJSONMap(t, raw)
	if got, _ := m["Chat"].(string); got != chat {
		t.Fatalf("Chat = %q, want %q", got, chat)
	}
	assertDesktopLocksMap(t, raw, m)
	if strings.Contains(raw, legacyACPID) {
		t.Fatalf("wire poll leaked legacy ACP session ID %q", legacyACPID)
	}
}

func TestOwnerCheckDesktopMetadata(t *testing.T) {
	b := newDesktopBackendBroker(t, ":1.ui")

	for _, req := range []string{"poll:0:0", "chat-new"} {
		raw, derr := b.Dispatch(":1.untrusted", req)
		if derr == nil || derr.Name != "org.freedesktop.DBus.Error.AccessDenied" {
			t.Fatalf("untrusted Dispatch(%q) derr = %v, want AccessDenied", req, derr)
		}
		if raw != "" {
			t.Fatalf("untrusted Dispatch(%q) returned non-empty reply %q", req, raw)
		}
	}

	raw, derr := b.Dispatch(":1.ui", "poll:0:0")
	if derr != nil {
		t.Fatalf("trusted Dispatch(poll:0:0) failed: %v", derr)
	}
	assertDesktopLocksMap(t, raw, decodeJSONMap(t, raw))
}

func TestBackendOlderHelperAbsenceMeansIsolated(t *testing.T) {
	cases := []struct {
		name string
		view *ChatView
		want native.Source
	}{
		{"nil_view", nil, native.SourceIsolated},
		{"absent_source_older_helper", &ChatView{Desktop: true}, native.SourceIsolated},
		{"explicit_isolated", &ChatView{Desktop: true, Source: "isolated"}, native.SourceIsolated},
		{"explicit_native", &ChatView{Desktop: true, Source: "native"}, native.SourceNative},
		{"unknown_wire_value_defaults_isolated", &ChatView{Desktop: true, Source: "unexpected"}, native.SourceIsolated},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if got := effectiveSource(tc.view); got != tc.want {
				t.Fatalf("effectiveSource() = %q, want %q", got, tc.want)
			}
		})
	}
}

func syntheticNativeTarget(dest native.Destination) native.Target {
	return native.Target{
		AGYVersion:   native.VerifiedAGYVersion,
		Source:       native.SourceNative,
		Account:      native.AccountRef{ID: "acct-synth-1", Verified: true},
		Machine:      "machine-synth-1",
		Destination:  dest,
		Conversation: "conv-synth-1",
		Generation:   1,
	}
}

func TestBackendLegacyChatCannotBeSentAsAgent(t *testing.T) {
	b := newDesktopBackendBroker(t, ":1.ui")

	const legacyACPID = "acp-legacy-99"
	chat, _, err := b.hist.BeginTurn("", "gemini-4-hydrogen", "medium", "old isolated chat", nil)
	if err != nil {
		t.Fatalf("BeginTurn: %v", err)
	}
	if err := b.hist.SetSession(chat, history.Session{Worker: b.worker, ACP: legacyACPID}); err != nil {
		t.Fatalf("SetSession: %v", err)
	}
	if _, err := b.hist.EndTurn(chat, history.Message{Role: "assistant", Text: "old answer", Status: "done", At: time.Now()}); err != nil {
		t.Fatalf("EndTurn: %v", err)
	}
	if _, derr := b.Dispatch(":1.ui", "chat-open:"+chat); derr != nil {
		t.Fatalf("chat-open: %v", derr)
	}

	tg := syntheticNativeTarget(native.VerifiedNoProject())
	binding, err := native.Reserve(tg)
	if err != nil {
		t.Fatalf("Reserve: %v", err)
	}
	if err := binding.AttachSession(tg, "native-sess-1"); err != nil {
		t.Fatalf("AttachSession: %v", err)
	}
	verifiedEv := backendEvidence{
		agyVersion:      native.VerifiedAGYVersion,
		accountVerified: true,
		policyVerified:  true,
		creditsVerified: true,
		caps:            acp.Capabilities{List: true, Resume: true},
	}

	b.mu.Lock()
	src := b.chatSourceLocked()
	stored := b.session
	_, err1 := b.routeNativeTurnLocked(src, stored, verifiedEv, binding, tg, "native-sess-1")
	// Even if a caller mislabels the source, a stored isolated session cannot route as Agent.
	_, err2 := b.routeNativeTurnLocked(native.SourceNative, stored, verifiedEv, binding, tg, "native-sess-1")
	b.mu.Unlock()

	if src != native.SourceIsolated {
		t.Fatalf("chatSourceLocked() = %q, want %q", src, native.SourceIsolated)
	}
	if !errors.Is(err1, ErrLegacyChatAsAgent) {
		t.Fatalf("route isolated chat error = %v, want %v", err1, ErrLegacyChatAsAgent)
	}
	if !errors.Is(err2, ErrLegacyChatAsAgent) {
		t.Fatalf("route stored-session chat error = %v, want %v", err2, ErrLegacyChatAsAgent)
	}
}

func TestBackendSyntheticEvidenceLocksAndNoFallback(t *testing.T) {
	lockCases := []struct {
		name string
		ev   backendEvidence
		want FeatureLocks
	}{
		{
			name: "production_zero_evidence",
			ev:   backendEvidence{},
			want: FeatureLocks{
				Agent:       LockUnverified,
				Project:     LockProjectIDUnsupported,
				CLIHistory:  LockUnverified,
				ForkProject: LockProjectIDUnsupported,
				Remote:      LockPerChatUnsupported,
			},
		},
		{
			name: "unknown_version_locks_agent_and_cli_history",
			ev: backendEvidence{
				agyVersion:      "1.7.0",
				accountVerified: true,
				policyVerified:  true,
				creditsVerified: true,
				caps:            acp.Capabilities{List: true, Resume: true},
			},
			want: FeatureLocks{
				Agent:       LockVersionUnknown,
				Project:     LockProjectIDUnsupported,
				CLIHistory:  LockVersionUnknown,
				ForkProject: LockProjectIDUnsupported,
				Remote:      LockPerChatUnsupported,
			},
		},
		{
			name: "verified_1_6_4_missing_credits_stays_locked",
			ev: backendEvidence{
				agyVersion:      native.VerifiedAGYVersion,
				accountVerified: true,
				policyVerified:  true,
				creditsVerified: false,
				caps:            acp.Capabilities{List: true, Resume: true},
			},
			want: FeatureLocks{
				Agent:       LockUnverified,
				Project:     LockProjectIDUnsupported,
				CLIHistory:  LockUnverified,
				ForkProject: LockProjectIDUnsupported,
				Remote:      LockPerChatUnsupported,
			},
		},
		{
			name: "synthetic_1_6_4_verified_keeps_project_fork_remote_locked",
			ev: backendEvidence{
				agyVersion:      native.VerifiedAGYVersion,
				accountVerified: true,
				policyVerified:  true,
				creditsVerified: true,
				caps:            acp.Capabilities{List: true, Resume: true},
			},
			want: FeatureLocks{
				Agent:       "",
				Project:     LockProjectIDUnsupported,
				CLIHistory:  "",
				ForkProject: LockProjectIDUnsupported,
				Remote:      LockPerChatUnsupported,
			},
		},
		{
			name: "synthetic_1_6_4_without_list_cap_keeps_cli_history_locked",
			ev: backendEvidence{
				agyVersion:      native.VerifiedAGYVersion,
				accountVerified: true,
				policyVerified:  true,
				creditsVerified: true,
				caps:            acp.Capabilities{Resume: true},
			},
			want: FeatureLocks{
				Agent:       "",
				Project:     LockProjectIDUnsupported,
				CLIHistory:  LockUnverified,
				ForkProject: LockProjectIDUnsupported,
				Remote:      LockPerChatUnsupported,
			},
		},
	}

	for _, tc := range lockCases {
		t.Run(tc.name, func(t *testing.T) {
			if got := locksForEvidence(tc.ev); got != tc.want {
				t.Fatalf("locksForEvidence() = %+v, want %+v", got, tc.want)
			}
		})
	}

	b := newDesktopBackendBroker(t, ":1.ui")
	verifiedEv := backendEvidence{
		agyVersion:      native.VerifiedAGYVersion,
		accountVerified: true,
		policyVerified:  true,
		creditsVerified: true,
		caps:            acp.Capabilities{List: true, Resume: true},
	}

	// Production evidence blocks native turns with no fallback.
	noProjTarget := syntheticNativeTarget(native.VerifiedNoProject())
	noProjBinding, err := native.Reserve(noProjTarget)
	if err != nil {
		t.Fatalf("Reserve(noProj): %v", err)
	}
	if err := noProjBinding.AttachSession(noProjTarget, "native-np-1"); err != nil {
		t.Fatalf("AttachSession(noProj): %v", err)
	}
	b.mu.Lock()
	_, prodErr := b.routeNativeTurnLocked(native.SourceNative, history.Session{}, backendEvidence{}, noProjBinding, noProjTarget, "native-np-1")
	_, unknownVerErr := b.routeNativeTurnLocked(native.SourceNative, history.Session{}, backendEvidence{agyVersion: "1.7.0", accountVerified: true, policyVerified: true, creditsVerified: true}, noProjBinding, noProjTarget, "native-np-1")
	_, nilBindingErr := b.routeNativeTurnLocked(native.SourceNative, history.Session{}, verifiedEv, nil, noProjTarget, "native-np-1")
	b.mu.Unlock()
	if !errors.Is(prodErr, ErrNativeLocked) {
		t.Fatalf("production route error = %v, want %v", prodErr, ErrNativeLocked)
	}
	if !errors.Is(unknownVerErr, ErrNativeLocked) {
		t.Fatalf("unknown version route error = %v, want %v", unknownVerErr, ErrNativeLocked)
	}
	if !errors.Is(nilBindingErr, native.ErrUnboundTarget) {
		t.Fatalf("nil binding route error = %v, want %v", nilBindingErr, native.ErrUnboundTarget)
	}

	// Project destination remains blocked by Project lock even under verified 1.6.4 evidence (no fallback to No Project).
	projTarget := syntheticNativeTarget(native.VerifiedProject("proj-a"))
	projBinding, err := native.Reserve(projTarget)
	if err != nil {
		t.Fatalf("Reserve(proj): %v", err)
	}
	if err := projBinding.AttachSession(projTarget, "native-p-1"); err != nil {
		t.Fatalf("AttachSession(proj): %v", err)
	}
	b.mu.Lock()
	_, projErr := b.routeNativeTurnLocked(native.SourceNative, history.Session{}, verifiedEv, projBinding, projTarget, "native-p-1")
	turn, npErr := b.routeNativeTurnLocked(native.SourceNative, history.Session{}, verifiedEv, noProjBinding, noProjTarget, "native-np-1")
	b.mu.Unlock()
	if !errors.Is(projErr, ErrNativeLocked) {
		t.Fatalf("project route error = %v, want %v", projErr, ErrNativeLocked)
	}
	if npErr != nil || turn == nil {
		t.Fatalf("synthetic No Project route failed: turn=%v err=%v", turn, npErr)
	}
	// Stale generation on completion is rejected without fallback.
	stale := noProjTarget
	stale.Generation = 2
	if err := noProjBinding.CompleteTurn(turn, stale, "native-np-1"); !errors.Is(err, native.ErrStaleGeneration) {
		t.Fatalf("CompleteTurn stale generation = %v, want %v", err, native.ErrStaleGeneration)
	}
	if err := noProjBinding.CompleteTurn(turn, noProjTarget, "native-np-1"); err != nil {
		t.Fatalf("CompleteTurn valid: %v", err)
	}
}

func TestBackendDesktopWireBudgetCursorAndQueue(t *testing.T) {
	b := newDesktopBackendBroker(t, ":1.ui")
	longText := strings.Repeat("\x01", 32<<10) // 6 JSON bytes each to stress replyLimit
	chat, _, err := b.hist.BeginTurn("", "gemini-4-hydrogen", "medium", "long question", nil)
	if err != nil {
		t.Fatalf("BeginTurn: %v", err)
	}
	if _, err := b.hist.EndTurn(chat, history.Message{Role: "assistant", Text: longText, Status: "done", At: time.Now()}); err != nil {
		t.Fatalf("EndTurn: %v", err)
	}
	if _, derr := b.Dispatch(":1.ui", "chat-open:"+chat); derr != nil {
		t.Fatalf("chat-open: %v", derr)
	}
	b.mu.Lock()
	b.queue = messageQueue{
		chat:     chat,
		view:     b.viewNo,
		messages: []waitingMessage{{token: "q-1", text: "queued follow-up"}},
		dirty:    true,
	}
	viewNo := b.viewNo
	b.mu.Unlock()

	cursor := strconv.Itoa(viewNo) + ":0:0"
	pages := 0
	sawQueue := false
	for {
		raw, derr := b.Dispatch(":1.ui", "poll:edit:"+cursor)
		if derr != nil {
			t.Fatalf("poll:edit:%s failed: %v", cursor, derr)
		}
		if len(raw) > replyLimit {
			t.Fatalf("poll:edit:%s reply = %d bytes > replyLimit %d", cursor, len(raw), replyLimit)
		}
		m := decodeJSONMap(t, raw)
		assertDesktopLocksMap(t, raw, m)
		if q, ok := m["Queue"].([]any); ok && len(q) == 1 {
			sawQueue = true
		}
		next, _ := m["Next"].(string)
		more, _ := m["More"].(bool)
		pages++
		if !more {
			break
		}
		if next == "" || strconv.Itoa(viewNo)+":"+next == cursor || pages > 64 {
			t.Fatalf("poll cursor stalled at %q -> %q after %d pages", cursor, next, pages)
		}
		cursor = strconv.Itoa(viewNo) + ":" + next
	}
	if pages < 2 {
		t.Fatalf("expected multi-page desktop poll for oversized text, got %d page(s)", pages)
	}
	if !sawQueue {
		t.Fatal("desktop poll did not deliver queued row")
	}
}

func TestBackendLegacyChatWithoutSessionRejectedAfterChatNew(t *testing.T) {
	b := newDesktopBackendBroker(t, ":1.ui")

	// Create a real local history chat with no worker or ACP session recorded.
	chat, _, err := b.hist.BeginTurn("", "gemini-4-hydrogen", "medium", "legacy question without session", nil)
	if err != nil {
		t.Fatalf("BeginTurn: %v", err)
	}
	if _, err := b.hist.EndTurn(chat, history.Message{Role: "assistant", Text: "legacy answer", Status: "done", At: time.Now()}); err != nil {
		t.Fatalf("EndTurn: %v", err)
	}
	stored, err := b.hist.Session(chat)
	if err != nil {
		t.Fatalf("hist.Session: %v", err)
	}
	if stored != (history.Session{}) {
		t.Fatalf("expected empty stored session, got %+v", stored)
	}

	// Open the legacy chat and then switch to a fresh view via chat-new.
	if _, derr := b.Dispatch(":1.ui", "chat-open:"+chat); derr != nil {
		t.Fatalf("chat-open: %v", derr)
	}
	if _, derr := b.Dispatch(":1.ui", "chat-new"); derr != nil {
		t.Fatalf("chat-new: %v", derr)
	}

	// Attempting to route the legacy chat ID as a native target must be rejected.
	legacyTarget := syntheticNativeTarget(native.VerifiedNoProject())
	legacyTarget.Conversation = chat
	binding, err := native.Reserve(legacyTarget)
	if err != nil {
		t.Fatalf("Reserve(legacyTarget): %v", err)
	}
	if err := binding.AttachSession(legacyTarget, "native-sess-1"); err != nil {
		t.Fatalf("AttachSession(legacyTarget): %v", err)
	}
	unboundBinding, err := native.Reserve(legacyTarget)
	if err != nil {
		t.Fatalf("Reserve(unbound): %v", err)
	}
	verifiedEv := backendEvidence{
		agyVersion:      native.VerifiedAGYVersion,
		accountVerified: true,
		policyVerified:  true,
		creditsVerified: true,
		caps:            acp.Capabilities{List: true, Resume: true},
	}

	b.mu.Lock()
	viewChat := b.chat
	viewSess := b.session
	_, boundErr := b.routeNativeTurnLocked(native.SourceNative, viewSess, verifiedEv, binding, legacyTarget, "native-sess-1")
	_, unboundErr := b.routeNativeTurnLocked(native.SourceNative, history.Session{}, verifiedEv, unboundBinding, legacyTarget, "")
	b.mu.Unlock()

	if viewChat != "" || viewSess != (history.Session{}) {
		t.Fatalf("after chat-new expected empty view, got chat=%q sess=%+v", viewChat, viewSess)
	}
	if !errors.Is(boundErr, ErrLegacyChatAsAgent) {
		t.Errorf("route legacy chat after chat-new (bound) = %v, want %v", boundErr, ErrLegacyChatAsAgent)
	}
	if !errors.Is(unboundErr, ErrLegacyChatAsAgent) {
		t.Errorf("route legacy chat after chat-new (unbound) = %v, want %v", unboundErr, ErrLegacyChatAsAgent)
	}

	// Any local-format 32-lowercase-hex ID must also be treated as isolated.
	hexTarget := syntheticNativeTarget(native.VerifiedNoProject())
	hexTarget.Conversation = "0123456789abcdef0123456789abcdef"
	hexBinding, err := native.Reserve(hexTarget)
	if err != nil {
		t.Fatalf("Reserve(hexTarget): %v", err)
	}
	b.mu.Lock()
	_, hexErr := b.routeNativeTurnLocked(native.SourceNative, history.Session{}, verifiedEv, hexBinding, hexTarget, "")
	b.mu.Unlock()
	if !errors.Is(hexErr, ErrLegacyChatAsAgent) {
		t.Errorf("route synthetic local-hex ID = %v, want %v", hexErr, ErrLegacyChatAsAgent)
	}
	if got := effectiveSource(&ChatView{Desktop: true, Chat: chat, Source: "native"}); got != native.SourceIsolated {
		t.Errorf("effectiveSource(local-format chat) = %q, want %q", got, native.SourceIsolated)
	}

	// Fresh non-local synthetic No Project conversation still routes cleanly.
	freshTarget := syntheticNativeTarget(native.VerifiedNoProject())
	freshBinding, err := native.Reserve(freshTarget)
	if err != nil {
		t.Fatalf("Reserve(freshTarget): %v", err)
	}
	b.mu.Lock()
	turn, freshErr := b.routeNativeTurnLocked(native.SourceNative, history.Session{}, verifiedEv, freshBinding, freshTarget, "")
	b.mu.Unlock()
	if freshErr != nil || turn == nil {
		t.Fatalf("fresh synthetic No Project route failed: turn=%v err=%v", turn, freshErr)
	}
}
