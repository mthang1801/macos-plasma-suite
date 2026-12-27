package native

import (
	"encoding"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"testing"
)

func validTarget(dest Destination) Target {
	return Target{
		AGYVersion:   VerifiedAGYVersion,
		Source:       SourceNative,
		Account:      AccountRef{ID: "acct-hash-1", Verified: true},
		Machine:      "machine-fedora-1",
		Destination:  dest,
		Conversation: "conv-0001",
		Generation:   1,
	}
}

func TestNativeReserveValidation(t *testing.T) {
	cases := []struct {
		name    string
		mutate  func(*Target)
		wantErr error
	}{
		{
			name:   "valid_verified_project",
			mutate: func(*Target) {},
		},
		{
			name: "valid_explicit_no_project",
			mutate: func(tg *Target) {
				tg.Destination = VerifiedNoProject()
			},
		},
		{
			name:    "unknown_version_empty",
			mutate:  func(tg *Target) { tg.AGYVersion = "" },
			wantErr: ErrUnknownVersion,
		},
		{
			name:    "unknown_version_older",
			mutate:  func(tg *Target) { tg.AGYVersion = "1.6.3" },
			wantErr: ErrUnknownVersion,
		},
		{
			name:    "unknown_version_newer",
			mutate:  func(tg *Target) { tg.AGYVersion = "1.6.5" },
			wantErr: ErrUnknownVersion,
		},
		{
			name:    "unknown_version_suffix",
			mutate:  func(tg *Target) { tg.AGYVersion = "1.6.4-rc1" },
			wantErr: ErrUnknownVersion,
		},
		{
			name:    "isolated_source_rejected",
			mutate:  func(tg *Target) { tg.Source = SourceIsolated },
			wantErr: ErrIsolatedSource,
		},
		{
			name:    "empty_source_rejected",
			mutate:  func(tg *Target) { tg.Source = "" },
			wantErr: ErrInvalidSource,
		},
		{
			name:    "absent_account_identity",
			mutate:  func(tg *Target) { tg.Account = AccountRef{} },
			wantErr: ErrAbsentIdentity,
		},
		{
			name:    "unverified_account_identity",
			mutate:  func(tg *Target) { tg.Account = AccountRef{ID: "acct-hash-1", Verified: false} },
			wantErr: ErrAbsentIdentity,
		},
		{
			name:    "secret_token_account_rejected",
			mutate:  func(tg *Target) { tg.Account = AccountRef{ID: "ya29.secret-token", Verified: true} },
			wantErr: ErrInvalidAccount,
		},
		{
			name:    "path_account_rejected",
			mutate:  func(tg *Target) { tg.Account = AccountRef{ID: "/home/user/.gemini", Verified: true} },
			wantErr: ErrInvalidAccount,
		},
		{
			name:    "missing_machine_rejected",
			mutate:  func(tg *Target) { tg.Machine = "" },
			wantErr: ErrInvalidMachine,
		},
		{
			name:    "unsafe_machine_rejected",
			mutate:  func(tg *Target) { tg.Machine = "../host" },
			wantErr: ErrInvalidMachine,
		},
		{
			name:    "implicit_empty_destination_rejected",
			mutate:  func(tg *Target) { tg.Destination = Destination{} },
			wantErr: ErrUnverifiedDestination,
		},
		{
			name:    "unverified_no_project_rejected",
			mutate:  func(tg *Target) { tg.Destination = Destination{Kind: DestinationNoProject, Verified: false} },
			wantErr: ErrUnverifiedDestination,
		},
		{
			name: "no_project_with_project_id_rejected",
			mutate: func(tg *Target) {
				tg.Destination = Destination{Kind: DestinationNoProject, ProjectID: "proj-a", Verified: true}
			},
			wantErr: ErrUnverifiedDestination,
		},
		{
			name: "project_missing_id_rejected",
			mutate: func(tg *Target) {
				tg.Destination = Destination{Kind: DestinationProject, ProjectID: "", Verified: true}
			},
			wantErr: ErrUnverifiedDestination,
		},
		{
			name: "unverified_project_rejected",
			mutate: func(tg *Target) {
				tg.Destination = Destination{Kind: DestinationProject, ProjectID: "proj-a", Verified: false}
			},
			wantErr: ErrUnverifiedDestination,
		},
		{
			name:    "unsafe_project_id_rejected",
			mutate:  func(tg *Target) { tg.Destination = VerifiedProject("../proj-a") },
			wantErr: ErrUnverifiedDestination,
		},
		{
			name:    "missing_conversation_rejected",
			mutate:  func(tg *Target) { tg.Conversation = "" },
			wantErr: ErrInvalidConversation,
		},
		{
			name:    "unsafe_conversation_rejected",
			mutate:  func(tg *Target) { tg.Conversation = "conv/1" },
			wantErr: ErrInvalidConversation,
		},
		{
			name:    "zero_generation_rejected",
			mutate:  func(tg *Target) { tg.Generation = 0 },
			wantErr: ErrStaleGeneration,
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			tg := validTarget(VerifiedProject("proj-a"))
			tc.mutate(&tg)
			b, err := Reserve(tg)
			if !errors.Is(err, tc.wantErr) {
				t.Fatalf("Reserve() error = %v, want %v", err, tc.wantErr)
			}
			if tc.wantErr != nil {
				if b != nil {
					t.Fatalf("Reserve() returned non-nil binding on error %v", err)
				}
				return
			}
			if b == nil {
				t.Fatal("Reserve() returned nil binding")
			}
			if b.Source() != SourceNative || b.SessionBound() || b.Generation() != tg.Generation || b.ConnectionLost() {
				t.Fatalf("unexpected initial binding state: source=%q bound=%v gen=%d lost=%v",
					b.Source(), b.SessionBound(), b.Generation(), b.ConnectionLost())
			}
		})
	}
}

func TestNativeBindingNeverSerializable(t *testing.T) {
	tg := validTarget(VerifiedProject("proj-secret-42"))
	b, err := Reserve(tg)
	if err != nil {
		t.Fatalf("Reserve: %v", err)
	}
	turn, err := b.BeginTurn(tg, "")
	if err != nil {
		t.Fatalf("BeginTurn: %v", err)
	}
	if err := b.AttachSession(tg, "native-sess-99"); err != nil {
		t.Fatalf("AttachSession: %v", err)
	}

	for _, tc := range []struct {
		name string
		val  any
	}{
		{"binding", b},
		{"binding_value", *b},
		{"zero_binding", Binding{}},
		{"turn", turn},
		{"turn_value", *turn},
		{"zero_turn", Turn{}},
		{"target", tg},
		{"account", tg.Account},
		{"destination", tg.Destination},
	} {
		t.Run("marshal_"+tc.name, func(t *testing.T) {
			if _, err := json.Marshal(tc.val); !errors.Is(err, ErrNotSerializable) {
				t.Errorf("json.Marshal(%s) error = %v, want %v", tc.name, err, ErrNotSerializable)
			} else {
				for _, s := range []string{"acct-hash-1", "machine-fedora-1", "proj-secret-42", "conv-0001", "native-sess-99"} {
					if strings.Contains(err.Error(), s) {
						t.Errorf("json.Marshal(%s) error leaked %q in %q", tc.name, s, err.Error())
					}
				}
			}
			tm, ok := tc.val.(encoding.TextMarshaler)
			if !ok {
				t.Errorf("%s does not implement encoding.TextMarshaler", tc.name)
				return
			}
			if _, err := tm.MarshalText(); !errors.Is(err, ErrNotSerializable) {
				t.Errorf("%s.MarshalText() error = %v, want %v", tc.name, err, ErrNotSerializable)
			}
		})
	}

	sensitive := []string{"acct-hash-1", "machine-fedora-1", "proj-secret-42", "conv-0001", "native-sess-99"}
	t.Run("redacted_formatting", func(t *testing.T) {
		formatCases := []struct {
			name string
			got  string
			want string
		}{
			{"binding_ptr_sprint", fmt.Sprint(b), "[native.Binding]"},
			{"binding_ptr_gostring", fmt.Sprintf("%#v", b), "[native.Binding]"},
			{"binding_val_sprint", fmt.Sprint(*b), "[native.Binding]"},
			{"binding_val_plusv", fmt.Sprintf("%+v", *b), "[native.Binding]"},
			{"binding_val_gostring", fmt.Sprintf("%#v", *b), "[native.Binding]"},
			{"turn_ptr_sprint", fmt.Sprint(turn), "[native.Turn]"},
			{"turn_ptr_gostring", fmt.Sprintf("%#v", turn), "[native.Turn]"},
			{"turn_val_sprint", fmt.Sprint(*turn), "[native.Turn]"},
			{"turn_val_plusv", fmt.Sprintf("%+v", *turn), "[native.Turn]"},
			{"turn_val_gostring", fmt.Sprintf("%#v", *turn), "[native.Turn]"},
			{"target_sprint", fmt.Sprint(tg), "[native.Target]"},
			{"target_gostring", fmt.Sprintf("%#v", tg), "[native.Target]"},
		}
		for _, fc := range formatCases {
			if fc.got != fc.want {
				t.Errorf("%s = %q, want %q", fc.name, fc.got, fc.want)
			}
			for _, s := range sensitive {
				if strings.Contains(fc.got, s) {
					t.Errorf("%s leaked %q in %q", fc.name, s, fc.got)
				}
			}
		}

		// Formatted errors from binding operations must never leak raw IDs.
		wrongTarget := tg
		wrongTarget.Conversation = "conv-secret-other"
		for _, err := range []error{
			b.AttachSession(tg, "native-sess-99"),
			b.CompleteTurn(turn, wrongTarget, "native-sess-99"),
			b.CompleteTurn(turn, tg, "native-sess-wrong"),
		} {
			if err == nil {
				t.Fatalf("expected non-nil error")
			}
			for _, s := range append(sensitive, "conv-secret-other", "native-sess-wrong") {
				if strings.Contains(err.Error(), s) {
					t.Errorf("error %q leaked %q", err.Error(), s)
				}
			}
		}
	})
}

func TestNativeFirstSendReservesBeforeAttachAndBindsOnce(t *testing.T) {
	tg := validTarget(VerifiedProject("proj-a"))
	b, err := Reserve(tg)
	if err != nil {
		t.Fatalf("Reserve: %v", err)
	}

	// Before server returns a session ID, a non-empty ID must be rejected.
	if _, err := b.BeginTurn(tg, "premature-id"); !errors.Is(err, ErrSessionMismatch) {
		t.Fatalf("BeginTurn before bind with non-empty ID = %v, want %v", err, ErrSessionMismatch)
	}

	// First send reserves the exact target before the native session ID exists.
	turn1, err := b.BeginTurn(tg, "")
	if err != nil {
		t.Fatalf("first BeginTurn: %v", err)
	}
	if b.SessionBound() {
		t.Fatal("binding marked SessionBound before AttachSession")
	}

	// Only one turn may be in flight on a binding at a time.
	if _, err := b.BeginTurn(tg, ""); !errors.Is(err, ErrTurnInFlight) {
		t.Fatalf("overlapping BeginTurn = %v, want %v", err, ErrTurnInFlight)
	}

	// Completing a turn before the server session ID is attached fails.
	if err := b.CompleteTurn(turn1, tg, "native-sess-1"); !errors.Is(err, ErrUnboundTarget) {
		t.Fatalf("CompleteTurn before AttachSession = %v, want %v", err, ErrUnboundTarget)
	}

	// Attach native session ID once.
	if err := b.AttachSession(tg, "native-sess-1"); err != nil {
		t.Fatalf("AttachSession: %v", err)
	}
	if !b.SessionBound() {
		t.Fatal("SessionBound = false after AttachSession")
	}

	// Duplicate bind is rejected for both same and different IDs.
	for _, dupID := range []string{"native-sess-1", "native-sess-2"} {
		if err := b.AttachSession(tg, dupID); !errors.Is(err, ErrDuplicateBind) {
			t.Fatalf("duplicate AttachSession(%q) = %v, want %v", dupID, err, ErrDuplicateBind)
		}
	}

	// Complete first turn with the bound session ID; replay completion rejected.
	if err := b.CompleteTurn(turn1, tg, "native-sess-1"); err != nil {
		t.Fatalf("CompleteTurn(turn1): %v", err)
	}
	if err := b.CompleteTurn(turn1, tg, "native-sess-1"); !errors.Is(err, ErrTurnClosed) {
		t.Fatalf("replay CompleteTurn(turn1) = %v, want %v", err, ErrTurnClosed)
	}

	// Subsequent send requires exact bound session ID.
	if _, err := b.BeginTurn(tg, ""); !errors.Is(err, ErrInvalidSessionID) {
		t.Fatalf("BeginTurn with missing session ID = %v, want %v", err, ErrInvalidSessionID)
	}
	if _, err := b.BeginTurn(tg, "native-sess-other"); !errors.Is(err, ErrSessionMismatch) {
		t.Fatalf("BeginTurn with wrong session ID = %v, want %v", err, ErrSessionMismatch)
	}
	turn2, err := b.BeginTurn(tg, "native-sess-1")
	if err != nil {
		t.Fatalf("BeginTurn(turn2): %v", err)
	}
	if err := b.CompleteTurn(turn2, tg, "native-sess-1"); err != nil {
		t.Fatalf("CompleteTurn(turn2): %v", err)
	}
}

func TestNativeAttachRejections(t *testing.T) {
	cases := []struct {
		name      string
		initDest  Destination
		mutate    func(*Target)
		sessionID string
		wantErr   error
	}{
		{
			name:      "missing_session_id",
			initDest:  VerifiedProject("proj-a"),
			mutate:    func(*Target) {},
			sessionID: "",
			wantErr:   ErrInvalidSessionID,
		},
		{
			name:      "unsafe_session_id",
			initDest:  VerifiedProject("proj-a"),
			mutate:    func(*Target) {},
			sessionID: "../sess/1",
			wantErr:   ErrInvalidSessionID,
		},
		{
			name:      "unknown_version",
			initDest:  VerifiedProject("proj-a"),
			mutate:    func(tg *Target) { tg.AGYVersion = "1.7.0" },
			sessionID: "native-sess-1",
			wantErr:   ErrUnknownVersion,
		},
		{
			name:      "isolated_source",
			initDest:  VerifiedProject("proj-a"),
			mutate:    func(tg *Target) { tg.Source = SourceIsolated },
			sessionID: "native-sess-1",
			wantErr:   ErrIsolatedSource,
		},
		{
			name:      "wrong_account",
			initDest:  VerifiedProject("proj-a"),
			mutate:    func(tg *Target) { tg.Account = AccountRef{ID: "acct-hash-2", Verified: true} },
			sessionID: "native-sess-1",
			wantErr:   ErrAccountMismatch,
		},
		{
			name:      "unverified_account",
			initDest:  VerifiedProject("proj-a"),
			mutate:    func(tg *Target) { tg.Account.Verified = false },
			sessionID: "native-sess-1",
			wantErr:   ErrAbsentIdentity,
		},
		{
			name:      "switched_machine",
			initDest:  VerifiedProject("proj-a"),
			mutate:    func(tg *Target) { tg.Machine = "machine-other-2" },
			sessionID: "native-sess-1",
			wantErr:   ErrMachineMismatch,
		},
		{
			name:      "different_project",
			initDest:  VerifiedProject("proj-a"),
			mutate:    func(tg *Target) { tg.Destination = VerifiedProject("proj-b") },
			sessionID: "native-sess-1",
			wantErr:   ErrTargetMismatch,
		},
		{
			name:      "project_to_no_project",
			initDest:  VerifiedProject("proj-a"),
			mutate:    func(tg *Target) { tg.Destination = VerifiedNoProject() },
			sessionID: "native-sess-1",
			wantErr:   ErrTargetMismatch,
		},
		{
			name:      "no_project_to_project",
			initDest:  VerifiedNoProject(),
			mutate:    func(tg *Target) { tg.Destination = VerifiedProject("proj-a") },
			sessionID: "native-sess-1",
			wantErr:   ErrTargetMismatch,
		},
		{
			name:      "different_conversation",
			initDest:  VerifiedProject("proj-a"),
			mutate:    func(tg *Target) { tg.Conversation = "conv-0002" },
			sessionID: "native-sess-1",
			wantErr:   ErrTargetMismatch,
		},
		{
			name:      "stale_generation",
			initDest:  VerifiedProject("proj-a"),
			mutate:    func(tg *Target) { tg.Generation = 2 },
			sessionID: "native-sess-1",
			wantErr:   ErrStaleGeneration,
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			initTarget := validTarget(tc.initDest)
			b, err := Reserve(initTarget)
			if err != nil {
				t.Fatalf("Reserve: %v", err)
			}
			probe := initTarget
			tc.mutate(&probe)
			if err := b.AttachSession(probe, tc.sessionID); !errors.Is(err, tc.wantErr) {
				t.Fatalf("AttachSession() = %v, want %v", err, tc.wantErr)
			}
			if b.SessionBound() {
				t.Fatal("rejected AttachSession unexpectedly bound session")
			}
		})
	}
}

func TestNativeLateReplyAfterCancellation(t *testing.T) {
	t.Run("cancel_first_send_before_attach_blocks_late_session_bind", func(t *testing.T) {
		tg := validTarget(VerifiedProject("proj-a"))
		b, err := Reserve(tg)
		if err != nil {
			t.Fatalf("Reserve: %v", err)
		}
		turn, err := b.BeginTurn(tg, "")
		if err != nil {
			t.Fatalf("BeginTurn: %v", err)
		}
		if err := b.CancelTurn(turn); err != nil {
			t.Fatalf("CancelTurn: %v", err)
		}
		if err := b.CancelTurn(turn); !errors.Is(err, ErrTurnClosed) {
			t.Fatalf("second CancelTurn = %v, want %v", err, ErrTurnClosed)
		}
		if err := b.AttachSession(tg, "native-sess-late"); !errors.Is(err, ErrCancelled) {
			t.Fatalf("late AttachSession after cancel = %v, want %v", err, ErrCancelled)
		}
		if b.SessionBound() {
			t.Fatal("late AttachSession bound session after cancel")
		}
		if err := b.CompleteTurn(turn, tg, "native-sess-late"); !errors.Is(err, ErrCancelled) {
			t.Fatalf("late CompleteTurn after cancel = %v, want %v", err, ErrCancelled)
		}
		if _, err := b.BeginTurn(tg, ""); !errors.Is(err, ErrCancelled) {
			t.Fatalf("BeginTurn on cancelled unbound binding = %v, want %v", err, ErrCancelled)
		}
	})

	t.Run("cancel_in_flight_turn_rejects_late_reply", func(t *testing.T) {
		tg := validTarget(VerifiedNoProject())
		b, err := Reserve(tg)
		if err != nil {
			t.Fatalf("Reserve: %v", err)
		}
		if err := b.AttachSession(tg, "native-sess-1"); err != nil {
			t.Fatalf("AttachSession: %v", err)
		}
		turn, err := b.BeginTurn(tg, "native-sess-1")
		if err != nil {
			t.Fatalf("BeginTurn: %v", err)
		}
		if err := b.CancelTurn(turn); err != nil {
			t.Fatalf("CancelTurn: %v", err)
		}
		if err := b.CompleteTurn(turn, tg, "native-sess-1"); !errors.Is(err, ErrCancelled) {
			t.Fatalf("late CompleteTurn = %v, want %v", err, ErrCancelled)
		}
	})

	t.Run("binding_cancel_rejects_late_attach_and_turn_reply", func(t *testing.T) {
		tg := validTarget(VerifiedProject("proj-a"))
		b, err := Reserve(tg)
		if err != nil {
			t.Fatalf("Reserve: %v", err)
		}
		b.Cancel()
		if err := b.AttachSession(tg, "native-sess-late"); !errors.Is(err, ErrCancelled) {
			t.Fatalf("AttachSession after Cancel = %v, want %v", err, ErrCancelled)
		}

		b2, err := Reserve(tg)
		if err != nil {
			t.Fatalf("Reserve(b2): %v", err)
		}
		if err := b2.AttachSession(tg, "native-sess-2"); err != nil {
			t.Fatalf("AttachSession(b2): %v", err)
		}
		turn, err := b2.BeginTurn(tg, "native-sess-2")
		if err != nil {
			t.Fatalf("BeginTurn(b2): %v", err)
		}
		b2.Cancel()
		if err := b2.CompleteTurn(turn, tg, "native-sess-2"); !errors.Is(err, ErrCancelled) {
			t.Fatalf("CompleteTurn after Cancel = %v, want %v", err, ErrCancelled)
		}
		// Turn from another binding must never settle on b.
		if err := b.CompleteTurn(turn, tg, "native-sess-2"); !errors.Is(err, ErrTargetMismatch) {
			t.Fatalf("cross-binding CompleteTurn = %v, want %v", err, ErrTargetMismatch)
		}
	})
}

func TestNativeStaleTargetRejectedOnSendAndReply(t *testing.T) {
	cases := []struct {
		name      string
		mutate    func(*Target)
		sessionID string
		wantErr   error
	}{
		{
			name:      "unknown_version",
			mutate:    func(tg *Target) { tg.AGYVersion = "1.6.5" },
			sessionID: "native-sess-1",
			wantErr:   ErrUnknownVersion,
		},
		{
			name:      "isolated_source",
			mutate:    func(tg *Target) { tg.Source = SourceIsolated },
			sessionID: "native-sess-1",
			wantErr:   ErrIsolatedSource,
		},
		{
			name:      "wrong_account",
			mutate:    func(tg *Target) { tg.Account = AccountRef{ID: "acct-other", Verified: true} },
			sessionID: "native-sess-1",
			wantErr:   ErrAccountMismatch,
		},
		{
			name:      "switched_machine",
			mutate:    func(tg *Target) { tg.Machine = "machine-other" },
			sessionID: "native-sess-1",
			wantErr:   ErrMachineMismatch,
		},
		{
			name:      "different_project",
			mutate:    func(tg *Target) { tg.Destination = VerifiedProject("proj-b") },
			sessionID: "native-sess-1",
			wantErr:   ErrTargetMismatch,
		},
		{
			name:      "project_switched_to_no_project",
			mutate:    func(tg *Target) { tg.Destination = VerifiedNoProject() },
			sessionID: "native-sess-1",
			wantErr:   ErrTargetMismatch,
		},
		{
			name:      "different_conversation",
			mutate:    func(tg *Target) { tg.Conversation = "conv-other" },
			sessionID: "native-sess-1",
			wantErr:   ErrTargetMismatch,
		},
		{
			name:      "stale_generation",
			mutate:    func(tg *Target) { tg.Generation = 9 },
			sessionID: "native-sess-1",
			wantErr:   ErrStaleGeneration,
		},
		{
			name:      "missing_session_id",
			mutate:    func(*Target) {},
			sessionID: "",
			wantErr:   ErrInvalidSessionID,
		},
		{
			name:      "wrong_session_id",
			mutate:    func(*Target) {},
			sessionID: "native-sess-2",
			wantErr:   ErrSessionMismatch,
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			tg := validTarget(VerifiedProject("proj-a"))
			b, err := Reserve(tg)
			if err != nil {
				t.Fatalf("Reserve: %v", err)
			}
			if err := b.AttachSession(tg, "native-sess-1"); err != nil {
				t.Fatalf("AttachSession: %v", err)
			}

			probe := tg
			tc.mutate(&probe)
			if _, err := b.BeginTurn(probe, tc.sessionID); !errors.Is(err, tc.wantErr) {
				t.Fatalf("BeginTurn() = %v, want %v", err, tc.wantErr)
			}

			turn, err := b.BeginTurn(tg, "native-sess-1")
			if err != nil {
				t.Fatalf("valid BeginTurn: %v", err)
			}
			if err := b.CompleteTurn(turn, probe, tc.sessionID); !errors.Is(err, tc.wantErr) {
				t.Fatalf("CompleteTurn() = %v, want %v", err, tc.wantErr)
			}
		})
	}
}

func TestNativeLostConnectionBlocksSendsAndNoReplay(t *testing.T) {
	t.Run("lost_before_attach_blocks_attach_and_send", func(t *testing.T) {
		tg := validTarget(VerifiedNoProject())
		b, err := Reserve(tg)
		if err != nil {
			t.Fatalf("Reserve: %v", err)
		}
		b.MarkConnectionLost()
		if !b.ConnectionLost() {
			t.Fatal("ConnectionLost = false after MarkConnectionLost")
		}
		if err := b.AttachSession(tg, "native-sess-1"); !errors.Is(err, ErrConnectionLost) {
			t.Fatalf("AttachSession after lost connection = %v, want %v", err, ErrConnectionLost)
		}
		if b.SessionBound() {
			t.Fatal("SessionBound = true after lost connection")
		}
		if _, err := b.BeginTurn(tg, ""); !errors.Is(err, ErrConnectionLost) {
			t.Fatalf("BeginTurn after lost connection = %v, want %v", err, ErrConnectionLost)
		}
	})

	t.Run("lost_mid_turn_blocks_late_reply_and_new_sends", func(t *testing.T) {
		tg := validTarget(VerifiedProject("proj-a"))
		b, err := Reserve(tg)
		if err != nil {
			t.Fatalf("Reserve: %v", err)
		}
		if err := b.AttachSession(tg, "native-sess-1"); err != nil {
			t.Fatalf("AttachSession: %v", err)
		}
		turn, err := b.BeginTurn(tg, "native-sess-1")
		if err != nil {
			t.Fatalf("BeginTurn: %v", err)
		}
		b.MarkConnectionLost()

		if err := b.CompleteTurn(turn, tg, "native-sess-1"); !errors.Is(err, ErrConnectionLost) {
			t.Fatalf("late CompleteTurn after connection lost = %v, want %v", err, ErrConnectionLost)
		}
		if _, err := b.BeginTurn(tg, "native-sess-1"); !errors.Is(err, ErrConnectionLost) {
			t.Fatalf("new BeginTurn on lost connection = %v, want %v", err, ErrConnectionLost)
		}
		nextGen := tg
		nextGen.Generation++
		if _, err := b.BeginTurn(nextGen, "native-sess-1"); !errors.Is(err, ErrConnectionLost) {
			t.Fatalf("BeginTurn with bumped generation on lost binding = %v, want %v", err, ErrConnectionLost)
		}
	})
}

func TestNativeCancelTurnRequiresExactActiveHandle(t *testing.T) {
	t.Run("copied_bound_turn_rejected_and_real_turn_completes", func(t *testing.T) {
		tg := validTarget(VerifiedProject("proj-a"))
		b, err := Reserve(tg)
		if err != nil {
			t.Fatalf("Reserve: %v", err)
		}
		if err := b.AttachSession(tg, "native-sess-1"); err != nil {
			t.Fatalf("AttachSession: %v", err)
		}
		turn, err := b.BeginTurn(tg, "native-sess-1")
		if err != nil {
			t.Fatalf("BeginTurn: %v", err)
		}
		copied := *turn
		if err := b.CancelTurn(&copied); !errors.Is(err, ErrTurnClosed) {
			t.Fatalf("CancelTurn(&copied) = %v, want %v", err, ErrTurnClosed)
		}
		if err := b.CompleteTurn(turn, tg, "native-sess-1"); err != nil {
			t.Fatalf("CompleteTurn(real turn) after copied cancel failed: %v", err)
		}
	})

	t.Run("copied_unbound_turn_rejected_without_poisoning_reservation", func(t *testing.T) {
		tg := validTarget(VerifiedNoProject())
		b, err := Reserve(tg)
		if err != nil {
			t.Fatalf("Reserve: %v", err)
		}
		turn, err := b.BeginTurn(tg, "")
		if err != nil {
			t.Fatalf("BeginTurn: %v", err)
		}
		copied := *turn
		if err := b.CancelTurn(&copied); !errors.Is(err, ErrTurnClosed) {
			t.Fatalf("CancelTurn(&copied unbound) = %v, want %v", err, ErrTurnClosed)
		}
		if err := b.AttachSession(tg, "native-sess-1"); err != nil {
			t.Fatalf("AttachSession after copied cancel failed: %v", err)
		}
		if err := b.CompleteTurn(turn, tg, "native-sess-1"); err != nil {
			t.Fatalf("CompleteTurn after copied cancel failed: %v", err)
		}
	})

	t.Run("stale_copied_handle_rejected_after_subsequent_turn_starts", func(t *testing.T) {
		tg := validTarget(VerifiedProject("proj-a"))
		b, err := Reserve(tg)
		if err != nil {
			t.Fatalf("Reserve: %v", err)
		}
		if err := b.AttachSession(tg, "native-sess-1"); err != nil {
			t.Fatalf("AttachSession: %v", err)
		}
		turn1, err := b.BeginTurn(tg, "native-sess-1")
		if err != nil {
			t.Fatalf("BeginTurn(turn1): %v", err)
		}
		staleCopy := *turn1
		if err := b.CompleteTurn(turn1, tg, "native-sess-1"); err != nil {
			t.Fatalf("CompleteTurn(turn1): %v", err)
		}

		turn2, err := b.BeginTurn(tg, "native-sess-1")
		if err != nil {
			t.Fatalf("BeginTurn(turn2): %v", err)
		}
		if err := b.CancelTurn(&staleCopy); !errors.Is(err, ErrTurnClosed) {
			t.Fatalf("CancelTurn(&staleCopy) = %v, want %v", err, ErrTurnClosed)
		}
		if err := b.CompleteTurn(turn2, tg, "native-sess-1"); err != nil {
			t.Fatalf("CompleteTurn(turn2) after stale copy cancel failed: %v", err)
		}

		turn3, err := b.BeginTurn(tg, "native-sess-1")
		if err != nil {
			t.Fatalf("BeginTurn(turn3): %v", err)
		}
		if err := b.CancelTurn(turn3); err != nil {
			t.Fatalf("CancelTurn(actual turn3) failed: %v", err)
		}
		if err := b.CancelTurn(turn3); !errors.Is(err, ErrTurnClosed) {
			t.Fatalf("second CancelTurn(turn3) = %v, want %v", err, ErrTurnClosed)
		}
		if err := b.CompleteTurn(turn3, tg, "native-sess-1"); !errors.Is(err, ErrCancelled) {
			t.Fatalf("CompleteTurn(cancelled turn3) = %v, want %v", err, ErrCancelled)
		}
	})

	t.Run("zero_nil_and_unrelated_turn_handles_rejected", func(t *testing.T) {
		tg := validTarget(VerifiedProject("proj-a"))
		b1, err := Reserve(tg)
		if err != nil {
			t.Fatalf("Reserve(b1): %v", err)
		}
		if err := b1.AttachSession(tg, "native-sess-1"); err != nil {
			t.Fatalf("AttachSession(b1): %v", err)
		}
		turn1, err := b1.BeginTurn(tg, "native-sess-1")
		if err != nil {
			t.Fatalf("BeginTurn(b1): %v", err)
		}

		b2, err := Reserve(tg)
		if err != nil {
			t.Fatalf("Reserve(b2): %v", err)
		}
		if err := b2.AttachSession(tg, "native-sess-2"); err != nil {
			t.Fatalf("AttachSession(b2): %v", err)
		}
		turn2, err := b2.BeginTurn(tg, "native-sess-2")
		if err != nil {
			t.Fatalf("BeginTurn(b2): %v", err)
		}

		var zeroTurn Turn
		for _, tc := range []struct {
			name string
			turn *Turn
		}{
			{"nil", nil},
			{"zero", &zeroTurn},
			{"other_binding", turn2},
		} {
			if err := b1.CancelTurn(tc.turn); !errors.Is(err, ErrTargetMismatch) {
				t.Fatalf("CancelTurn(%s) = %v, want %v", tc.name, err, ErrTargetMismatch)
			}
		}
		if err := b1.CancelTurn(turn1); err != nil {
			t.Fatalf("CancelTurn(actual turn1) after rejected handles failed: %v", err)
		}
	})
}

func TestNativeBindingCopyAndZeroHandleRejected(t *testing.T) {
	t.Run("copied_unbound_binding_cannot_bind_different_id", func(t *testing.T) {
		tg := validTarget(VerifiedProject("proj-a"))
		b, err := Reserve(tg)
		if err != nil {
			t.Fatalf("Reserve: %v", err)
		}
		cp := *b
		if err := b.AttachSession(tg, "native-sess-1"); err != nil {
			t.Fatalf("original AttachSession: %v", err)
		}
		if err := cp.AttachSession(tg, "native-sess-2"); err == nil {
			t.Fatal("copied Binding AttachSession(native-sess-2) succeeded, want error")
		}

		b2, err := Reserve(tg)
		if err != nil {
			t.Fatalf("Reserve(b2): %v", err)
		}
		cp2 := *b2
		if err := cp2.AttachSession(tg, "native-sess-2"); !errors.Is(err, ErrTargetMismatch) {
			t.Fatalf("copied unbound AttachSession = %v, want %v", err, ErrTargetMismatch)
		}
		if b2.SessionBound() {
			t.Fatal("copied AttachSession unexpectedly bound original binding")
		}
		if err := b2.AttachSession(tg, "native-sess-1"); err != nil {
			t.Fatalf("original AttachSession after rejected copy attach: %v", err)
		}
	})

	t.Run("mark_connection_lost_disables_unbound_and_bound_copies", func(t *testing.T) {
		tg := validTarget(VerifiedNoProject())
		bUnbound, err := Reserve(tg)
		if err != nil {
			t.Fatalf("Reserve(unbound): %v", err)
		}
		cpUnbound := *bUnbound
		bUnbound.MarkConnectionLost()
		if !cpUnbound.ConnectionLost() {
			t.Error("unbound copy ConnectionLost() = false after original MarkConnectionLost")
		}
		if err := cpUnbound.AttachSession(tg, "native-sess-1"); !errors.Is(err, ErrConnectionLost) {
			t.Errorf("unbound copy AttachSession after lost = %v, want %v", err, ErrConnectionLost)
		}
		if _, err := cpUnbound.BeginTurn(tg, ""); !errors.Is(err, ErrConnectionLost) {
			t.Errorf("unbound copy BeginTurn after lost = %v, want %v", err, ErrConnectionLost)
		}

		bBound, err := Reserve(tg)
		if err != nil {
			t.Fatalf("Reserve(bound): %v", err)
		}
		if err := bBound.AttachSession(tg, "native-sess-1"); err != nil {
			t.Fatalf("AttachSession(bound): %v", err)
		}
		cpBound := *bBound
		bBound.MarkConnectionLost()
		if !cpBound.ConnectionLost() {
			t.Error("bound copy ConnectionLost() = false after original MarkConnectionLost")
		}
		if _, err := cpBound.BeginTurn(tg, "native-sess-1"); !errors.Is(err, ErrConnectionLost) {
			t.Errorf("bound copy BeginTurn after lost = %v, want %v", err, ErrConnectionLost)
		}

		// Calling MarkConnectionLost on the copy must also fail closed on the original.
		bRev, err := Reserve(tg)
		if err != nil {
			t.Fatalf("Reserve(rev): %v", err)
		}
		if err := bRev.AttachSession(tg, "native-sess-1"); err != nil {
			t.Fatalf("AttachSession(rev): %v", err)
		}
		cpRev := *bRev
		cpRev.MarkConnectionLost()
		if !bRev.ConnectionLost() {
			t.Error("original ConnectionLost() = false after copy MarkConnectionLost")
		}
		if _, err := bRev.BeginTurn(tg, "native-sess-1"); !errors.Is(err, ErrConnectionLost) {
			t.Errorf("original BeginTurn after copy MarkConnectionLost = %v, want %v", err, ErrConnectionLost)
		}
	})

	t.Run("copied_and_zero_bindings_cannot_start_or_settle_turns", func(t *testing.T) {
		tg := validTarget(VerifiedProject("proj-a"))
		bUnbound, err := Reserve(tg)
		if err != nil {
			t.Fatalf("Reserve(unbound): %v", err)
		}
		cpUnbound := *bUnbound
		if _, err := cpUnbound.BeginTurn(tg, ""); !errors.Is(err, ErrTargetMismatch) {
			t.Errorf("copied unbound BeginTurn = %v, want %v", err, ErrTargetMismatch)
		}
		// Original binding remains usable.
		uTurn, err := bUnbound.BeginTurn(tg, "")
		if err != nil {
			t.Fatalf("original unbound BeginTurn: %v", err)
		}
		if err := bUnbound.AttachSession(tg, "native-sess-1"); err != nil {
			t.Fatalf("original AttachSession: %v", err)
		}
		if err := bUnbound.CompleteTurn(uTurn, tg, "native-sess-1"); err != nil {
			t.Fatalf("original CompleteTurn: %v", err)
		}

		cpBound := *bUnbound
		if _, err := cpBound.BeginTurn(tg, "native-sess-1"); !errors.Is(err, ErrTargetMismatch) {
			t.Errorf("copied bound BeginTurn = %v, want %v", err, ErrTargetMismatch)
		}
		bTurn, err := bUnbound.BeginTurn(tg, "native-sess-1")
		if err != nil {
			t.Fatalf("original bound BeginTurn: %v", err)
		}
		if err := cpBound.CompleteTurn(bTurn, tg, "native-sess-1"); !errors.Is(err, ErrTargetMismatch) {
			t.Errorf("copied bound CompleteTurn = %v, want %v", err, ErrTargetMismatch)
		}
		if err := cpBound.CancelTurn(bTurn); !errors.Is(err, ErrTargetMismatch) {
			t.Errorf("copied bound CancelTurn = %v, want %v", err, ErrTargetMismatch)
		}
		if err := bUnbound.CompleteTurn(bTurn, tg, "native-sess-1"); err != nil {
			t.Fatalf("original bound CompleteTurn: %v", err)
		}

		var zero Binding
		if zero.Source() != "" || zero.SessionBound() || zero.Generation() != 0 || zero.ConnectionLost() {
			t.Errorf("unexpected zero binding state: source=%q bound=%v gen=%d lost=%v",
				zero.Source(), zero.SessionBound(), zero.Generation(), zero.ConnectionLost())
		}
		if err := zero.AttachSession(tg, "native-sess-1"); !errors.Is(err, ErrUnboundTarget) {
			t.Errorf("zero AttachSession = %v, want %v", err, ErrUnboundTarget)
		}
		if _, err := zero.BeginTurn(tg, ""); !errors.Is(err, ErrUnboundTarget) {
			t.Errorf("zero BeginTurn = %v, want %v", err, ErrUnboundTarget)
		}
		if err := zero.CompleteTurn(&Turn{}, tg, "native-sess-1"); !errors.Is(err, ErrTargetMismatch) {
			t.Errorf("zero CompleteTurn = %v, want %v", err, ErrTargetMismatch)
		}
		if err := zero.CancelTurn(&Turn{}); !errors.Is(err, ErrTargetMismatch) {
			t.Errorf("zero CancelTurn = %v, want %v", err, ErrTargetMismatch)
		}
	})
}
