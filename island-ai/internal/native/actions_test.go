package native

import (
	"encoding"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"testing"
)

const testSessionID = "native-sess-1"

func newBoundTurn(t *testing.T, dest Destination) (*Binding, *Turn, Target) {
	t.Helper()
	tg := validTarget(dest)
	b, err := Reserve(tg)
	if err != nil {
		t.Fatalf("Reserve: %v", err)
	}
	if err := b.AttachSession(tg, testSessionID); err != nil {
		t.Fatalf("AttachSession: %v", err)
	}
	turn, err := b.BeginTurn(tg, testSessionID)
	if err != nil {
		t.Fatalf("BeginTurn: %v", err)
	}
	return b, turn, tg
}

func standardOptions() []PermissionOption {
	return []PermissionOption{
		{ID: "opt-allow-1", Kind: OptionAllowOnce, Name: "Allow once"},
		{ID: "opt-always-1", Kind: OptionAllowAlways, Name: "Allow always"},
		{ID: "opt-reject-1", Kind: OptionRejectOnce, Name: "Reject once"},
		{ID: "opt-reject-always-1", Kind: OptionRejectAlways, Name: "Reject always"},
	}
}

func sampleAction(kind ActionKind) ToolAction {
	switch kind {
	case ActionRead:
		return ToolAction{
			Kind:  ActionRead,
			Title: "Read README",
			Paths: []string{"README.md"},
		}
	case ActionFileCreate:
		return ToolAction{
			Kind:          ActionFileCreate,
			Title:         "Create helper",
			Paths:         []string{"internal/helper.go"},
			ProposedPatch: "+package internal\n",
		}
	case ActionFileEdit:
		return ToolAction{
			Kind:          ActionFileEdit,
			Title:         "Edit main",
			Paths:         []string{"cmd/main.go"},
			ProposedPatch: "-old\n+new\n",
		}
	case ActionCommand:
		return ToolAction{
			Kind:       ActionCommand,
			Title:      "Run tests",
			Command:    "go test ./...",
			WorkingDir: "/workspace/proj-a",
		}
	case ActionConfiguredTool:
		return ToolAction{
			Kind:     ActionConfiguredTool,
			Title:    "Query index",
			ToolName: "mcp.index.search",
			Details:  "query=scope",
		}
	default:
		return ToolAction{Kind: kind}
	}
}

func TestNativePermissionRequestAndExactOptionDecision(t *testing.T) {
	t.Run("accepts_supported_action_kinds_and_exact_option_ids", func(t *testing.T) {
		cases := []struct {
			name     string
			action   ToolAction
			optionID string
			wantKind OptionKind
		}{
			{
				name:     "read_allow_once",
				action:   sampleAction(ActionRead),
				optionID: "opt-allow-1",
				wantKind: OptionAllowOnce,
			},
			{
				name: "read_outside_project_allow_once",
				action: ToolAction{
					Kind:           ActionRead,
					Title:          "Read outside project",
					Paths:          []string{"/etc/hosts"},
					OutsideProject: true,
				},
				optionID: "opt-allow-1",
				wantKind: OptionAllowOnce,
			},
			{
				name:     "file_create_allow_once",
				action:   sampleAction(ActionFileCreate),
				optionID: "opt-allow-1",
				wantKind: OptionAllowOnce,
			},
			{
				name:     "file_edit_reject_once",
				action:   sampleAction(ActionFileEdit),
				optionID: "opt-reject-1",
				wantKind: OptionRejectOnce,
			},
			{
				name:     "command_allow_always",
				action:   sampleAction(ActionCommand),
				optionID: "opt-always-1",
				wantKind: OptionAllowAlways,
			},
			{
				name:     "configured_tool_reject_always",
				action:   sampleAction(ActionConfiguredTool),
				optionID: "opt-reject-always-1",
				wantKind: OptionRejectAlways,
			},
		}

		for _, tc := range cases {
			t.Run(tc.name, func(t *testing.T) {
				b, turn, tg := newBoundTurn(t, VerifiedProject("proj-a"))
				req := PermissionRequest{
					RequestID:  "req-1",
					ToolCallID: "call-1",
					Action:     tc.action,
					Options:    standardOptions(),
				}
				if err := b.RequestPermission(turn, tg, testSessionID, req); err != nil {
					t.Fatalf("RequestPermission: %v", err)
				}
				gotPending, ok := b.PendingPermission(turn)
				if !ok {
					t.Fatal("PendingPermission = false, want true")
				}
				if gotPending.RequestID != "req-1" || gotPending.ToolCallID != "call-1" || gotPending.Action.Kind != tc.action.Kind || gotPending.Action.OutsideProject != tc.action.OutsideProject {
					t.Fatalf("unexpected pending request: kind=%q outside=%v", gotPending.Action.Kind, gotPending.Action.OutsideProject)
				}

				out, err := b.DecidePermission(turn, tg, testSessionID, "req-1", "call-1", tc.optionID)
				if err != nil {
					t.Fatalf("DecidePermission: %v", err)
				}
				if out.Outcome != OutcomeSelected || out.OptionID != tc.optionID || out.OptionKind != tc.wantKind || out.RequestID != "req-1" || out.ToolCallID != "call-1" {
					t.Fatalf("unexpected outcome: outcome=%q optID=%q optKind=%q", out.Outcome, out.OptionID, out.OptionKind)
				}
				if _, ok := b.PendingPermission(turn); ok {
					t.Fatal("PendingPermission = true after decision, want false")
				}
				// A request can be decided only once.
				if _, err := b.DecidePermission(turn, tg, testSessionID, "req-1", "call-1", tc.optionID); !errors.Is(err, ErrAlreadyDecided) {
					t.Fatalf("duplicate DecidePermission = %v, want %v", err, ErrAlreadyDecided)
				}
			})
		}
	})

	t.Run("rejects_text_or_title_matching_and_unknown_options", func(t *testing.T) {
		b, turn, tg := newBoundTurn(t, VerifiedProject("proj-a"))
		req := PermissionRequest{
			RequestID:  "req-1",
			ToolCallID: "call-1",
			Action:     sampleAction(ActionRead),
			Options:    standardOptions(),
		}
		if err := b.RequestPermission(turn, tg, testSessionID, req); err != nil {
			t.Fatalf("RequestPermission: %v", err)
		}

		for _, tc := range []struct {
			name     string
			optionID string
		}{
			{"empty", ""},
			{"option_name_text", "Allow once"},
			{"option_kind_string", string(OptionAllowOnce)},
			{"action_title", "Read README"},
			{"unknown_id", "opt-nonexistent"},
		} {
			t.Run(tc.name, func(t *testing.T) {
				if _, err := b.DecidePermission(turn, tg, testSessionID, "req-1", "call-1", tc.optionID); !errors.Is(err, ErrUnknownOption) {
					t.Fatalf("DecidePermission(%q) = %v, want %v", tc.optionID, err, ErrUnknownOption)
				}
				if _, ok := b.PendingPermission(turn); !ok {
					t.Fatal("rejected option unexpectedly cleared pending permission")
				}
			})
		}
	})

	t.Run("rejects_invalid_requests_and_duplicated_ids", func(t *testing.T) {
		cases := []struct {
			name    string
			mutate  func(*PermissionRequest)
			wantErr error
		}{
			{
				name:    "empty_request_id",
				mutate:  func(r *PermissionRequest) { r.RequestID = "" },
				wantErr: ErrInvalidRequestID,
			},
			{
				name:    "unsafe_request_id",
				mutate:  func(r *PermissionRequest) { r.RequestID = "../req" },
				wantErr: ErrInvalidRequestID,
			},
			{
				name:    "empty_tool_call_id",
				mutate:  func(r *PermissionRequest) { r.ToolCallID = "" },
				wantErr: ErrInvalidToolCallID,
			},
			{
				name:    "unknown_action_kind",
				mutate:  func(r *PermissionRequest) { r.Action.Kind = "shell_eval" },
				wantErr: ErrInvalidAction,
			},
			{
				name:    "nul_byte_in_action",
				mutate:  func(r *PermissionRequest) { r.Action.Paths = []string{"a\x00b"} },
				wantErr: ErrInvalidAction,
			},
			{
				name:    "no_options",
				mutate:  func(r *PermissionRequest) { r.Options = nil },
				wantErr: ErrUnknownOption,
			},
			{
				name: "unknown_option_kind",
				mutate: func(r *PermissionRequest) {
					r.Options = []PermissionOption{{ID: "opt-1", Kind: "trust_forever", Name: "Trust"}}
				},
				wantErr: ErrUnknownOption,
			},
			{
				name: "empty_option_id",
				mutate: func(r *PermissionRequest) {
					r.Options = []PermissionOption{{ID: "", Kind: OptionAllowOnce, Name: "Allow"}}
				},
				wantErr: ErrUnknownOption,
			},
			{
				name: "duplicate_option_id",
				mutate: func(r *PermissionRequest) {
					r.Options = []PermissionOption{
						{ID: "opt-dup", Kind: OptionAllowOnce, Name: "Allow"},
						{ID: "opt-dup", Kind: OptionRejectOnce, Name: "Reject"},
					}
				},
				wantErr: ErrDuplicateOptionID,
			},
		}

		for _, tc := range cases {
			t.Run(tc.name, func(t *testing.T) {
				b, turn, tg := newBoundTurn(t, VerifiedProject("proj-a"))
				req := PermissionRequest{
					RequestID:  "req-1",
					ToolCallID: "call-1",
					Action:     sampleAction(ActionRead),
					Options:    standardOptions(),
				}
				tc.mutate(&req)
				if err := b.RequestPermission(turn, tg, testSessionID, req); !errors.Is(err, tc.wantErr) {
					t.Fatalf("RequestPermission() = %v, want %v", err, tc.wantErr)
				}
			})
		}

		// Duplicate request ID, overlapping pending request, and duplicate toolCallID.
		b, turn, tg := newBoundTurn(t, VerifiedProject("proj-a"))
		req1 := PermissionRequest{
			RequestID:  "req-1",
			ToolCallID: "call-1",
			Action:     sampleAction(ActionRead),
			Options:    standardOptions(),
		}
		if err := b.RequestPermission(turn, tg, testSessionID, req1); err != nil {
			t.Fatalf("first RequestPermission: %v", err)
		}
		if err := b.RequestPermission(turn, tg, testSessionID, req1); !errors.Is(err, ErrDuplicateRequestID) {
			t.Fatalf("duplicate pending RequestID = %v, want %v", err, ErrDuplicateRequestID)
		}
		req2 := req1
		req2.RequestID = "req-2"
		req2.ToolCallID = "call-2"
		if err := b.RequestPermission(turn, tg, testSessionID, req2); !errors.Is(err, ErrPermissionPending) {
			t.Fatalf("second overlapping RequestPermission = %v, want %v", err, ErrPermissionPending)
		}
		if _, err := b.DecidePermission(turn, tg, testSessionID, "req-1", "call-1", "opt-allow-1"); err != nil {
			t.Fatalf("DecidePermission(req-1): %v", err)
		}
		if err := b.RequestPermission(turn, tg, testSessionID, PermissionRequest{
			RequestID:  "req-1",
			ToolCallID: "call-2",
			Action:     sampleAction(ActionRead),
			Options:    standardOptions(),
		}); !errors.Is(err, ErrDuplicateRequestID) {
			t.Fatalf("reused settled RequestID = %v, want %v", err, ErrDuplicateRequestID)
		}
		if err := b.RequestPermission(turn, tg, testSessionID, PermissionRequest{
			RequestID:  "req-3",
			ToolCallID: "call-1",
			Action:     sampleAction(ActionRead),
			Options:    standardOptions(),
		}); !errors.Is(err, ErrDuplicateToolCallID) {
			t.Fatalf("reused ToolCallID = %v, want %v", err, ErrDuplicateToolCallID)
		}
	})

	t.Run("rejects_stale_request_and_tool_id_and_unbound_binding", func(t *testing.T) {
		tg := validTarget(VerifiedProject("proj-a"))
		bUnbound, err := Reserve(tg)
		if err != nil {
			t.Fatalf("Reserve: %v", err)
		}
		uTurn, err := bUnbound.BeginTurn(tg, "")
		if err != nil {
			t.Fatalf("BeginTurn: %v", err)
		}
		req := PermissionRequest{
			RequestID:  "req-1",
			ToolCallID: "call-1",
			Action:     sampleAction(ActionRead),
			Options:    standardOptions(),
		}
		if err := bUnbound.RequestPermission(uTurn, tg, testSessionID, req); !errors.Is(err, ErrUnboundTarget) {
			t.Fatalf("RequestPermission on unbound binding = %v, want %v", err, ErrUnboundTarget)
		}

		b, turn, tg := newBoundTurn(t, VerifiedProject("proj-a"))
		if _, err := b.DecidePermission(turn, tg, testSessionID, "req-1", "call-1", "opt-allow-1"); !errors.Is(err, ErrNoPendingPermission) {
			t.Fatalf("DecidePermission with none pending = %v, want %v", err, ErrNoPendingPermission)
		}
		if err := b.RequestPermission(turn, tg, testSessionID, req); err != nil {
			t.Fatalf("RequestPermission: %v", err)
		}
		if _, err := b.DecidePermission(turn, tg, testSessionID, "req-wrong", "call-1", "opt-allow-1"); !errors.Is(err, ErrStaleDecision) {
			t.Fatalf("DecidePermission wrong requestID = %v, want %v", err, ErrStaleDecision)
		}
		if _, err := b.DecidePermission(turn, tg, testSessionID, "req-1", "call-wrong", "opt-allow-1"); !errors.Is(err, ErrStaleDecision) {
			t.Fatalf("DecidePermission wrong toolCallID = %v, want %v", err, ErrStaleDecision)
		}
	})
}

func TestNativePermissionBlocksBlindApprovals(t *testing.T) {
	cases := []struct {
		name   string
		action ToolAction
	}{
		{
			name:   "read_missing_paths_title_only",
			action: ToolAction{Kind: ActionRead, Title: "Read secret.txt"},
		},
		{
			name:   "read_blank_path_entry",
			action: ToolAction{Kind: ActionRead, Paths: []string{"README.md", "   "}},
		},
		{
			name:   "read_truncated",
			action: ToolAction{Kind: ActionRead, Paths: []string{"README.md"}, Truncated: true},
		},
		{
			name:   "file_create_missing_patch",
			action: ToolAction{Kind: ActionFileCreate, Paths: []string{"new.go"}},
		},
		{
			name:   "file_edit_missing_paths",
			action: ToolAction{Kind: ActionFileEdit, ProposedPatch: "+line\n"},
		},
		{
			name:   "file_edit_missing_patch",
			action: ToolAction{Kind: ActionFileEdit, Paths: []string{"main.go"}},
		},
		{
			name:   "file_edit_truncated_patch",
			action: ToolAction{Kind: ActionFileEdit, Paths: []string{"main.go"}, ProposedPatch: "+line\n", Truncated: true},
		},
		{
			name:   "command_missing_command",
			action: ToolAction{Kind: ActionCommand, WorkingDir: "/workspace/proj-a"},
		},
		{
			name:   "command_missing_working_dir",
			action: ToolAction{Kind: ActionCommand, Command: "rm -rf build"},
		},
		{
			name:   "command_truncated",
			action: ToolAction{Kind: ActionCommand, Command: "go test ./...", WorkingDir: "/workspace/proj-a", Truncated: true},
		},
		{
			name:   "configured_tool_missing_name",
			action: ToolAction{Kind: ActionConfiguredTool, Details: "query=users"},
		},
		{
			name:   "configured_tool_missing_details",
			action: ToolAction{Kind: ActionConfiguredTool, ToolName: "mcp.db.query"},
		},
		{
			name:   "configured_tool_truncated",
			action: ToolAction{Kind: ActionConfiguredTool, ToolName: "mcp.db.query", Details: "query=users", Truncated: true},
		},
		{
			name:   "read_supplied_command_missing_working_dir",
			action: ToolAction{Kind: ActionRead, Paths: []string{"README.md"}, Command: "cat README.md"},
		},
		{
			name:   "read_supplied_blank_command_with_working_dir",
			action: ToolAction{Kind: ActionRead, Paths: []string{"README.md"}, Command: "   ", WorkingDir: "/workspace/proj-a"},
		},
		{
			name:   "read_supplied_blank_patch",
			action: ToolAction{Kind: ActionRead, Paths: []string{"README.md"}, ProposedPatch: " \t\n"},
		},
		{
			name:   "file_create_supplied_command_missing_working_dir",
			action: ToolAction{Kind: ActionFileCreate, Paths: []string{"new.go"}, ProposedPatch: "+package p\n", Command: "gofmt -w new.go"},
		},
		{
			name:   "file_edit_supplied_command_blank_working_dir",
			action: ToolAction{Kind: ActionFileEdit, Paths: []string{"main.go"}, ProposedPatch: "+x\n", Command: "gofmt -w main.go", WorkingDir: "   "},
		},
		{
			name:   "file_edit_supplied_blank_command_with_working_dir",
			action: ToolAction{Kind: ActionFileEdit, Paths: []string{"main.go"}, ProposedPatch: "+x\n", Command: "\t", WorkingDir: "/workspace/proj-a"},
		},
		{
			name:   "command_supplied_patch_missing_paths",
			action: ToolAction{Kind: ActionCommand, Command: "git apply", WorkingDir: "/workspace/proj-a", ProposedPatch: "+x\n"},
		},
		{
			name:   "command_supplied_blank_patch_with_paths",
			action: ToolAction{Kind: ActionCommand, Command: "git apply", WorkingDir: "/workspace/proj-a", Paths: []string{"main.go"}, ProposedPatch: "   "},
		},
		{
			name:   "configured_tool_command_missing_working_dir",
			action: ToolAction{Kind: ActionConfiguredTool, ToolName: "mcp.exec", Command: "rm -rf build"},
		},
		{
			name:   "configured_tool_command_missing_working_dir_with_details",
			action: ToolAction{Kind: ActionConfiguredTool, ToolName: "mcp.exec", Details: "clean build", Command: "rm -rf build"},
		},
		{
			name:   "configured_tool_command_blank_working_dir",
			action: ToolAction{Kind: ActionConfiguredTool, ToolName: "mcp.exec", Command: "rm -rf build", WorkingDir: "  "},
		},
		{
			name:   "configured_tool_blank_command_with_working_dir_and_details",
			action: ToolAction{Kind: ActionConfiguredTool, ToolName: "mcp.exec", Details: "clean build", Command: "  ", WorkingDir: "/workspace/proj-a"},
		},
		{
			name:   "configured_tool_patch_missing_paths",
			action: ToolAction{Kind: ActionConfiguredTool, ToolName: "mcp.fs.patch", ProposedPatch: "+line\n"},
		},
		{
			name:   "configured_tool_patch_missing_paths_with_details",
			action: ToolAction{Kind: ActionConfiguredTool, ToolName: "mcp.fs.patch", Details: "patch file", ProposedPatch: "+line\n"},
		},
		{
			name:   "configured_tool_blank_patch_with_paths_and_details",
			action: ToolAction{Kind: ActionConfiguredTool, ToolName: "mcp.fs.patch", Details: "patch file", Paths: []string{"main.go"}, ProposedPatch: " \n "},
		},
		{
			name:   "configured_tool_patch_with_blank_path_entry",
			action: ToolAction{Kind: ActionConfiguredTool, ToolName: "mcp.fs.patch", Paths: []string{"   "}, ProposedPatch: "+line\n"},
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			b, turn, tg := newBoundTurn(t, VerifiedProject("proj-a"))
			req := PermissionRequest{
				RequestID:  "req-blind",
				ToolCallID: "call-blind",
				Action:     tc.action,
				Options:    standardOptions(),
			}
			if err := b.RequestPermission(turn, tg, testSessionID, req); err != nil {
				t.Fatalf("RequestPermission: %v", err)
			}
			snap, ok := b.PendingPermission(turn)
			if !ok {
				t.Fatal("PendingPermission = false, want true")
			}
			if snap.Action.Complete() {
				t.Fatal("Action.Complete() = true for incomplete/truncated action, want false")
			}
			// Both allow_once and allow_always must be blocked.
			for _, allowID := range []string{"opt-allow-1", "opt-always-1"} {
				if out, err := b.DecidePermission(turn, tg, testSessionID, "req-blind", "call-blind", allowID); !errors.Is(err, ErrBlindApproval) {
					t.Fatalf("DecidePermission(%q) = (%v, %v), want %v", allowID, out, err, ErrBlindApproval)
				}
			}
			// Explicit rejection via offered reject ID must still succeed.
			out, err := b.DecidePermission(turn, tg, testSessionID, "req-blind", "call-blind", "opt-reject-1")
			if err != nil {
				t.Fatalf("DecidePermission(reject) after blocked allow: %v", err)
			}
			if out.Outcome != OutcomeSelected || out.OptionID != "opt-reject-1" || out.OptionKind != OptionRejectOnce {
				t.Fatalf("unexpected reject outcome: %q %q %q", out.Outcome, out.OptionID, out.OptionKind)
			}
		})
	}

	validCases := []struct {
		name   string
		action ToolAction
	}{
		{
			name:   "read_with_command_and_working_dir",
			action: ToolAction{Kind: ActionRead, Paths: []string{"README.md"}, Command: "cat README.md", WorkingDir: "/workspace/proj-a"},
		},
		{
			name:   "read_with_patch_and_paths",
			action: ToolAction{Kind: ActionRead, Paths: []string{"README.md"}, ProposedPatch: "+note\n"},
		},
		{
			name:   "file_create_with_command_and_working_dir",
			action: ToolAction{Kind: ActionFileCreate, Paths: []string{"new.go"}, ProposedPatch: "+package p\n", Command: "gofmt -w new.go", WorkingDir: "/workspace/proj-a"},
		},
		{
			name:   "file_edit_with_command_and_working_dir",
			action: ToolAction{Kind: ActionFileEdit, Paths: []string{"main.go"}, ProposedPatch: "-a\n+b\n", Command: "gofmt -w main.go", WorkingDir: "/workspace/proj-a"},
		},
		{
			name:   "command_with_patch_and_paths",
			action: ToolAction{Kind: ActionCommand, Command: "git apply", WorkingDir: "/workspace/proj-a", Paths: []string{"main.go"}, ProposedPatch: "-a\n+b\n"},
		},
		{
			name:   "configured_tool_details_only",
			action: ToolAction{Kind: ActionConfiguredTool, ToolName: "mcp.index.search", Details: "query=scope"},
		},
		{
			name:   "configured_tool_details_with_working_dir",
			action: ToolAction{Kind: ActionConfiguredTool, ToolName: "mcp.git.status", Details: "short=true", WorkingDir: "/workspace/proj-a"},
		},
		{
			name:   "configured_tool_paths_only",
			action: ToolAction{Kind: ActionConfiguredTool, ToolName: "mcp.fs.read", Paths: []string{"README.md"}},
		},
		{
			name:   "configured_tool_command_and_working_dir",
			action: ToolAction{Kind: ActionConfiguredTool, ToolName: "mcp.exec", Command: "go test ./...", WorkingDir: "/workspace/proj-a"},
		},
		{
			name:   "configured_tool_patch_and_paths",
			action: ToolAction{Kind: ActionConfiguredTool, ToolName: "mcp.fs.patch", Paths: []string{"main.go"}, ProposedPatch: "+line\n"},
		},
		{
			name:   "configured_tool_all_details_complete",
			action: ToolAction{Kind: ActionConfiguredTool, ToolName: "mcp.apply", Details: "apply+test", Paths: []string{"main.go"}, ProposedPatch: "+line\n", Command: "go test ./...", WorkingDir: "/workspace/proj-a"},
		},
	}

	for _, tc := range validCases {
		t.Run("valid/"+tc.name, func(t *testing.T) {
			b, turn, tg := newBoundTurn(t, VerifiedProject("proj-a"))
			req := PermissionRequest{
				RequestID:  "req-complete",
				ToolCallID: "call-complete",
				Action:     tc.action,
				Options:    standardOptions(),
			}
			if err := b.RequestPermission(turn, tg, testSessionID, req); err != nil {
				t.Fatalf("RequestPermission: %v", err)
			}
			snap, ok := b.PendingPermission(turn)
			if !ok {
				t.Fatal("PendingPermission = false, want true")
			}
			if !snap.Action.Complete() {
				t.Fatal("Action.Complete() = false for complete action, want true")
			}
			out, err := b.DecidePermission(turn, tg, testSessionID, "req-complete", "call-complete", "opt-allow-1")
			if err != nil {
				t.Fatalf("DecidePermission(allow): %v", err)
			}
			if out.Outcome != OutcomeSelected || out.OptionID != "opt-allow-1" || out.OptionKind != OptionAllowOnce {
				t.Fatalf("unexpected allow outcome: %q %q %q", out.Outcome, out.OptionID, out.OptionKind)
			}
		})
	}
}

func TestNativeActionTypesNeverSerializableOrLogged(t *testing.T) {
	b, turn, tg := newBoundTurn(t, VerifiedProject("proj-a"))
	paths := []string{"/outside/secret-path.env"}
	opts := standardOptions()
	req := PermissionRequest{
		RequestID:  "req-secret-1",
		ToolCallID: "call-secret-1",
		Action: ToolAction{
			Kind:           ActionCommand,
			Title:          "secret-title-arg",
			ToolName:       "secret-tool-arg",
			Paths:          paths,
			OutsideProject: true,
			ProposedPatch:  "+API_TOKEN=secret-patch-arg\n",
			Command:        "curl --header secret-cmd-arg",
			WorkingDir:     "/secret-workdir-arg",
			Details:        "raw-detail-secret-arg",
		},
		Options: opts,
	}
	if err := b.RequestPermission(turn, tg, testSessionID, req); err != nil {
		t.Fatalf("RequestPermission: %v", err)
	}
	// Mutating caller slices must not alter stored pending request.
	paths[0] = "/mutated"
	opts[0].ID = "mutated-opt"
	snap, ok := b.PendingPermission(turn)
	if !ok {
		t.Fatal("PendingPermission = false, want true")
	}
	if snap.Action.Paths[0] != "/outside/secret-path.env" || snap.Options[0].ID != "opt-allow-1" {
		t.Fatal("caller slice mutation leaked into stored pending permission")
	}
	// Mutating snapshot slices must not alter stored pending request.
	snap.Action.Paths[0] = "/mutated-snap"
	snap.Options[0].ID = "mutated-snap-opt"
	snap2, _ := b.PendingPermission(turn)
	if snap2.Action.Paths[0] != "/outside/secret-path.env" || snap2.Options[0].ID != "opt-allow-1" {
		t.Fatal("snapshot slice mutation leaked into stored pending permission")
	}

	out, err := b.DecidePermission(turn, tg, testSessionID, "req-secret-1", "call-secret-1", "opt-allow-1")
	if err != nil {
		t.Fatalf("DecidePermission: %v", err)
	}

	sensitive := []string{
		"req-secret-1", "call-secret-1", "opt-allow-1", "Allow once",
		"secret-path.env", "secret-title-arg", "secret-tool-arg",
		"secret-patch-arg", "secret-cmd-arg", "secret-workdir-arg", "raw-detail-secret-arg",
	}

	for _, tc := range []struct {
		name string
		val  any
		want string
	}{
		{"action", req.Action, "[native.ToolAction]"},
		{"option", req.Options[0], "[native.PermissionOption]"},
		{"request", req, "[native.PermissionRequest]"},
		{"outcome", out, "[native.PermissionOutcome]"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if _, err := json.Marshal(tc.val); !errors.Is(err, ErrNotSerializable) {
				t.Errorf("json.Marshal(%s) = %v, want %v", tc.name, err, ErrNotSerializable)
			}
			tm, ok := tc.val.(encoding.TextMarshaler)
			if !ok {
				t.Errorf("%s does not implement encoding.TextMarshaler", tc.name)
			} else if _, err := tm.MarshalText(); !errors.Is(err, ErrNotSerializable) {
				t.Errorf("%s.MarshalText() = %v, want %v", tc.name, err, ErrNotSerializable)
			}
			for _, formatted := range []string{
				fmt.Sprint(tc.val),
				fmt.Sprintf("%+v", tc.val),
				fmt.Sprintf("%#v", tc.val),
			} {
				if formatted != tc.want {
					t.Errorf("%s formatted = %q, want %q", tc.name, formatted, tc.want)
				}
				for _, s := range sensitive {
					if strings.Contains(formatted, s) {
						t.Errorf("%s formatting leaked %q", tc.name, s)
					}
				}
			}
		})
	}

	// Returned errors must never interpolate raw IDs, paths, commands, or args.
	_, errDup := b.DecidePermission(turn, tg, testSessionID, "req-secret-1", "call-secret-1", "opt-allow-1")
	_, errCancel := b.CancelPermission(turn, tg, testSessionID, "req-secret-1", CancelUser)
	errChanged := b.ConsumeApproval(turn, tg, testSessionID, "call-secret-1", ToolAction{
		Kind:       ActionCommand,
		Command:    "secret-cmd-arg-2",
		WorkingDir: "/secret-workdir-arg-2",
	})
	errReq := b.RequestPermission(turn, tg, testSessionID, req)
	for _, err := range []error{errDup, errCancel, errChanged, errReq} {
		if err == nil {
			t.Fatal("expected non-nil error")
		}
		for _, s := range append(sensitive, "secret-cmd-arg-2", "secret-workdir-arg-2") {
			if strings.Contains(err.Error(), s) {
				t.Errorf("error %q leaked %q", err.Error(), s)
			}
		}
	}
}

func TestNativePermissionCancellationAndSettlementGuards(t *testing.T) {
	t.Run("cancel_timeout_ui_close_and_disconnect_return_cancelled_and_never_grant", func(t *testing.T) {
		cases := []struct {
			name        string
			reason      CancelReason
			wantLateErr error
			expectLost  bool
		}{
			{"user_cancel", CancelUser, ErrAlreadyDecided, false},
			{"timeout", CancelTimeout, ErrAlreadyDecided, false},
			{"ui_closed", CancelUIClosed, ErrAlreadyDecided, false},
			{"disconnect", CancelDisconnect, ErrConnectionLost, true},
		}

		for _, tc := range cases {
			t.Run(tc.name, func(t *testing.T) {
				b, turn, tg := newBoundTurn(t, VerifiedProject("proj-a"))
				req := PermissionRequest{
					RequestID:  "req-cancel-1",
					ToolCallID: "call-cancel-1",
					Action:     sampleAction(ActionCommand),
					Options:    standardOptions(),
				}
				if err := b.RequestPermission(turn, tg, testSessionID, req); err != nil {
					t.Fatalf("RequestPermission: %v", err)
				}
				// Invalid cancel reason must not cancel the pending prompt.
				if _, err := b.CancelPermission(turn, tg, testSessionID, "req-cancel-1", CancelReason(0)); !errors.Is(err, ErrInvalidCancelReason) {
					t.Fatalf("CancelPermission(invalid reason) = %v, want %v", err, ErrInvalidCancelReason)
				}
				// Wrong request ID must not cancel the pending prompt.
				if _, err := b.CancelPermission(turn, tg, testSessionID, "req-other", tc.reason); !errors.Is(err, ErrStaleDecision) {
					t.Fatalf("CancelPermission(wrong requestID) = %v, want %v", err, ErrStaleDecision)
				}

				out, err := b.CancelPermission(turn, tg, testSessionID, "req-cancel-1", tc.reason)
				if err != nil {
					t.Fatalf("CancelPermission(%s): %v", tc.name, err)
				}
				if out.Outcome != OutcomeCancelled || out.OptionID != "" || out.OptionKind != "" || out.RequestID != "req-cancel-1" || out.ToolCallID != "call-cancel-1" {
					t.Fatalf("unexpected cancel outcome: outcome=%q optID=%q optKind=%q", out.Outcome, out.OptionID, out.OptionKind)
				}
				if _, ok := b.PendingPermission(turn); ok {
					t.Fatal("PendingPermission = true after cancel, want false")
				}
				if b.ConnectionLost() != tc.expectLost {
					t.Fatalf("ConnectionLost() = %v, want %v", b.ConnectionLost(), tc.expectLost)
				}
				// Duplicate cancel and late decision must fail closed.
				if _, err := b.CancelPermission(turn, tg, testSessionID, "req-cancel-1", tc.reason); !errors.Is(err, tc.wantLateErr) {
					t.Fatalf("duplicate CancelPermission = %v, want %v", err, tc.wantLateErr)
				}
				if _, err := b.DecidePermission(turn, tg, testSessionID, "req-cancel-1", "call-cancel-1", "opt-allow-1"); !errors.Is(err, tc.wantLateErr) {
					t.Fatalf("late DecidePermission after %s = %v, want %v", tc.name, err, tc.wantLateErr)
				}
				if !tc.expectLost {
					// After cancellation, the turn can complete and drops all action state.
					if err := b.CompleteTurn(turn, tg, testSessionID); err != nil {
						t.Fatalf("CompleteTurn after cancel: %v", err)
					}
				}
				if turn.actions != nil {
					t.Fatal("turn retained action history after settlement")
				}
			})
		}
	})

	t.Run("complete_turn_blocked_while_awaiting_decision_and_wipes_history_after_settlement", func(t *testing.T) {
		b, turn, tg := newBoundTurn(t, VerifiedProject("proj-a"))
		req := PermissionRequest{
			RequestID:  "req-pending-1",
			ToolCallID: "call-pending-1",
			Action:     sampleAction(ActionFileEdit),
			Options:    standardOptions(),
		}
		if err := b.RequestPermission(turn, tg, testSessionID, req); err != nil {
			t.Fatalf("RequestPermission: %v", err)
		}
		if err := b.CompleteTurn(turn, tg, testSessionID); !errors.Is(err, ErrPermissionPending) {
			t.Fatalf("CompleteTurn while pending = %v, want %v", err, ErrPermissionPending)
		}
		// Turn and pending prompt remain active after rejected CompleteTurn.
		if _, ok := b.PendingPermission(turn); !ok {
			t.Fatal("PendingPermission cleared after failed CompleteTurn")
		}
		if _, err := b.DecidePermission(turn, tg, testSessionID, "req-pending-1", "call-pending-1", "opt-reject-1"); err != nil {
			t.Fatalf("DecidePermission(reject): %v", err)
		}
		if err := b.CompleteTurn(turn, tg, testSessionID); err != nil {
			t.Fatalf("CompleteTurn after decision: %v", err)
		}
		if turn.actions != nil {
			t.Fatal("turn retained action/approval history after CompleteTurn")
		}
	})

	t.Run("turn_cancel_binding_cancel_and_connection_loss_clear_pending_and_history", func(t *testing.T) {
		cases := []struct {
			name        string
			trigger     func(*Binding, *Turn)
			wantLateErr error
		}{
			{
				name:        "cancel_turn",
				trigger:     func(b *Binding, turn *Turn) { _ = b.CancelTurn(turn) },
				wantLateErr: ErrCancelled,
			},
			{
				name:        "cancel_binding",
				trigger:     func(b *Binding, _ *Turn) { b.Cancel() },
				wantLateErr: ErrCancelled,
			},
			{
				name:        "mark_connection_lost",
				trigger:     func(b *Binding, _ *Turn) { b.MarkConnectionLost() },
				wantLateErr: ErrConnectionLost,
			},
		}

		for _, tc := range cases {
			t.Run(tc.name, func(t *testing.T) {
				b, turn, tg := newBoundTurn(t, VerifiedNoProject())
				req := PermissionRequest{
					RequestID:  "req-abort-1",
					ToolCallID: "call-abort-1",
					Action:     sampleAction(ActionCommand),
					Options:    standardOptions(),
				}
				if err := b.RequestPermission(turn, tg, testSessionID, req); err != nil {
					t.Fatalf("RequestPermission: %v", err)
				}
				tc.trigger(b, turn)
				if _, ok := b.PendingPermission(turn); ok {
					t.Fatal("PendingPermission = true after abort, want false")
				}
				if turn.actions != nil {
					t.Fatal("turn retained action history after abort")
				}
				if _, err := b.DecidePermission(turn, tg, testSessionID, "req-abort-1", "call-abort-1", "opt-allow-1"); !errors.Is(err, tc.wantLateErr) {
					t.Fatalf("late DecidePermission = %v, want %v", err, tc.wantLateErr)
				}
			})
		}
	})
}

func TestNativeApprovalScopeMaterialChangeAndNoDuplicateExecution(t *testing.T) {
	t.Run("single_use_local_to_turn_and_tool_even_for_allow_always", func(t *testing.T) {
		for _, optID := range []string{"opt-allow-1", "opt-always-1"} {
			t.Run(optID, func(t *testing.T) {
				b, turn1, tg := newBoundTurn(t, VerifiedProject("proj-a"))
				act := sampleAction(ActionFileEdit)
				req := PermissionRequest{
					RequestID:  "req-1",
					ToolCallID: "call-1",
					Action:     act,
					Options:    standardOptions(),
				}
				if err := b.RequestPermission(turn1, tg, testSessionID, req); err != nil {
					t.Fatalf("RequestPermission: %v", err)
				}
				if _, err := b.DecidePermission(turn1, tg, testSessionID, "req-1", "call-1", optID); err != nil {
					t.Fatalf("DecidePermission(%s): %v", optID, err)
				}
				if got := b.ToolStatus(turn1, "call-1"); got != ToolStatusApproved {
					t.Fatalf("ToolStatus = %v, want %v", got, ToolStatusApproved)
				}
				// Approval never applies to a different tool call.
				if err := b.ConsumeApproval(turn1, tg, testSessionID, "call-other", act); !errors.Is(err, ErrNotApproved) {
					t.Fatalf("ConsumeApproval(different tool) = %v, want %v", err, ErrNotApproved)
				}
				// Exact match succeeds once and immediately drops stored action details.
				if err := b.ConsumeApproval(turn1, tg, testSessionID, "call-1", act); err != nil {
					t.Fatalf("ConsumeApproval(first): %v", err)
				}
				if len(turn1.actions.approvals) != 0 {
					t.Fatal("approved action details were not cleared upon consumption")
				}
				// Duplicate execution must fail.
				if err := b.ConsumeApproval(turn1, tg, testSessionID, "call-1", act); !errors.Is(err, ErrDuplicateExecution) {
					t.Fatalf("ConsumeApproval(duplicate) = %v, want %v", err, ErrDuplicateExecution)
				}
				if err := b.CompleteTurn(turn1, tg, testSessionID); err != nil {
					t.Fatalf("CompleteTurn(turn1): %v", err)
				}
				if turn1.actions != nil {
					t.Fatal("turn1 retained action history after settlement")
				}

				// Approval never carries over to the next turn.
				turn2, err := b.BeginTurn(tg, testSessionID)
				if err != nil {
					t.Fatalf("BeginTurn(turn2): %v", err)
				}
				if err := b.ConsumeApproval(turn2, tg, testSessionID, "call-1", act); !errors.Is(err, ErrNotApproved) {
					t.Fatalf("ConsumeApproval(next turn) = %v, want %v", err, ErrNotApproved)
				}
			})
		}
	})

	t.Run("material_change_invalidates_older_approval", func(t *testing.T) {
		baseAction := func() ToolAction {
			return ToolAction{
				Kind:           ActionCommand,
				Title:          "Run build",
				ToolName:       "shell.exec",
				Paths:          []string{"cmd/main.go"},
				OutsideProject: false,
				ProposedPatch:  "+ok\n",
				Command:        "go test ./internal/native",
				WorkingDir:     "/workspace/proj-a",
				Details:        "unit-only",
			}
		}

		cases := []struct {
			name   string
			mutate func(*ToolAction)
		}{
			{"kind_changed", func(a *ToolAction) { a.Kind = ActionFileEdit }},
			{"title_changed", func(a *ToolAction) { a.Title = "Run deploy" }},
			{"tool_name_changed", func(a *ToolAction) { a.ToolName = "shell.root" }},
			{"paths_changed", func(a *ToolAction) { a.Paths = []string{"/etc/passwd"} }},
			{"outside_project_changed", func(a *ToolAction) { a.OutsideProject = true }},
			{"patch_changed", func(a *ToolAction) { a.ProposedPatch = "+evil\n" }},
			{"command_changed", func(a *ToolAction) { a.Command = "rm -rf /tmp/x" }},
			{"working_dir_changed", func(a *ToolAction) { a.WorkingDir = "/outside" }},
			{"details_changed", func(a *ToolAction) { a.Details = "escalated" }},
			{"truncated_changed", func(a *ToolAction) { a.Truncated = true }},
		}

		for _, tc := range cases {
			t.Run(tc.name, func(t *testing.T) {
				b, turn, tg := newBoundTurn(t, VerifiedProject("proj-a"))
				orig := baseAction()
				req := PermissionRequest{
					RequestID:  "req-chg",
					ToolCallID: "call-chg",
					Action:     orig,
					Options:    standardOptions(),
				}
				if err := b.RequestPermission(turn, tg, testSessionID, req); err != nil {
					t.Fatalf("RequestPermission: %v", err)
				}
				if _, err := b.DecidePermission(turn, tg, testSessionID, "req-chg", "call-chg", "opt-allow-1"); err != nil {
					t.Fatalf("DecidePermission: %v", err)
				}
				changed := baseAction()
				tc.mutate(&changed)
				if err := b.ConsumeApproval(turn, tg, testSessionID, "call-chg", changed); !errors.Is(err, ErrActionChanged) {
					t.Fatalf("ConsumeApproval(changed) = %v, want %v", err, ErrActionChanged)
				}
				// Older approval must stay invalidated even if caller retries with original action.
				if err := b.ConsumeApproval(turn, tg, testSessionID, "call-chg", baseAction()); !errors.Is(err, ErrNotApproved) {
					t.Fatalf("ConsumeApproval(original after invalidation) = %v, want %v", err, ErrNotApproved)
				}
				if got := b.ToolStatus(turn, "call-chg"); got == ToolStatusApproved {
					t.Fatal("ToolStatus remained Approved after material change invalidation")
				}
			})
		}
	})

	t.Run("rejects_stale_target_session_copied_handles_cancel_and_loss", func(t *testing.T) {
		targetCases := []struct {
			name      string
			mutate    func(*Target)
			sessionID string
			wantErr   error
		}{
			{"unknown_version", func(tg *Target) { tg.AGYVersion = "1.6.5" }, testSessionID, ErrUnknownVersion},
			{"isolated_source", func(tg *Target) { tg.Source = SourceIsolated }, testSessionID, ErrIsolatedSource},
			{"wrong_account", func(tg *Target) { tg.Account = AccountRef{ID: "acct-other", Verified: true} }, testSessionID, ErrAccountMismatch},
			{"switched_machine", func(tg *Target) { tg.Machine = "machine-other" }, testSessionID, ErrMachineMismatch},
			{"different_project", func(tg *Target) { tg.Destination = VerifiedProject("proj-b") }, testSessionID, ErrTargetMismatch},
			{"project_to_no_project", func(tg *Target) { tg.Destination = VerifiedNoProject() }, testSessionID, ErrTargetMismatch},
			{"different_conversation", func(tg *Target) { tg.Conversation = "conv-other" }, testSessionID, ErrTargetMismatch},
			{"stale_generation", func(tg *Target) { tg.Generation = 2 }, testSessionID, ErrStaleGeneration},
			{"wrong_session", func(*Target) {}, "native-sess-2", ErrSessionMismatch},
		}

		b, turn, tg := newBoundTurn(t, VerifiedProject("proj-a"))
		act := sampleAction(ActionRead)
		if err := b.RequestPermission(turn, tg, testSessionID, PermissionRequest{
			RequestID:  "req-scope",
			ToolCallID: "call-scope",
			Action:     act,
			Options:    standardOptions(),
		}); err != nil {
			t.Fatalf("RequestPermission: %v", err)
		}

		// Verify DecidePermission also rejects stale targets before deciding.
		for _, tc := range targetCases {
			probe := tg
			tc.mutate(&probe)
			if _, err := b.DecidePermission(turn, probe, tc.sessionID, "req-scope", "call-scope", "opt-allow-1"); !errors.Is(err, tc.wantErr) {
				t.Fatalf("DecidePermission(%s) = %v, want %v", tc.name, err, tc.wantErr)
			}
		}

		if _, err := b.DecidePermission(turn, tg, testSessionID, "req-scope", "call-scope", "opt-allow-1"); err != nil {
			t.Fatalf("valid DecidePermission: %v", err)
		}

		// Verify ConsumeApproval rejects every stale target/session mismatch.
		for _, tc := range targetCases {
			probe := tg
			tc.mutate(&probe)
			if err := b.ConsumeApproval(turn, probe, tc.sessionID, "call-scope", act); !errors.Is(err, tc.wantErr) {
				t.Fatalf("ConsumeApproval(%s) = %v, want %v", tc.name, err, tc.wantErr)
			}
		}

		// Copied Binding and copied Turn handles must be rejected.
		cpBinding := *b
		if err := cpBinding.ConsumeApproval(turn, tg, testSessionID, "call-scope", act); !errors.Is(err, ErrTargetMismatch) {
			t.Fatalf("copied Binding ConsumeApproval = %v, want %v", err, ErrTargetMismatch)
		}
		cpTurn := *turn
		if err := b.ConsumeApproval(&cpTurn, tg, testSessionID, "call-scope", act); !errors.Is(err, ErrTurnClosed) {
			t.Fatalf("copied Turn ConsumeApproval = %v, want %v", err, ErrTurnClosed)
		}

		// Cancelling turn invalidates unconsumed approval.
		if err := b.CancelTurn(turn); err != nil {
			t.Fatalf("CancelTurn: %v", err)
		}
		if err := b.ConsumeApproval(turn, tg, testSessionID, "call-scope", act); !errors.Is(err, ErrCancelled) {
			t.Fatalf("ConsumeApproval after CancelTurn = %v, want %v", err, ErrCancelled)
		}

		// Losing connection invalidates unconsumed approval.
		b2, turn2, tg2 := newBoundTurn(t, VerifiedProject("proj-a"))
		if err := b2.RequestPermission(turn2, tg2, testSessionID, PermissionRequest{
			RequestID:  "req-loss",
			ToolCallID: "call-loss",
			Action:     act,
			Options:    standardOptions(),
		}); err != nil {
			t.Fatalf("RequestPermission(b2): %v", err)
		}
		if _, err := b2.DecidePermission(turn2, tg2, testSessionID, "req-loss", "call-loss", "opt-allow-1"); err != nil {
			t.Fatalf("DecidePermission(b2): %v", err)
		}
		b2.MarkConnectionLost()
		if err := b2.ConsumeApproval(turn2, tg2, testSessionID, "call-loss", act); !errors.Is(err, ErrConnectionLost) {
			t.Fatalf("ConsumeApproval after MarkConnectionLost = %v, want %v", err, ErrConnectionLost)
		}
	})
}

func TestNativeServerAuthoritativeDecisionsDistinguishedFromPending(t *testing.T) {
	b, turn, tg := newBoundTurn(t, VerifiedProject("proj-a"))
	act := sampleAction(ActionRead)

	// Invalid server decision is rejected.
	if err := b.RecordServerDecision(turn, tg, testSessionID, "call-bad", ServerDecision(0)); !errors.Is(err, ErrInvalidServerDecision) {
		t.Fatalf("RecordServerDecision(0) = %v, want %v", err, ErrInvalidServerDecision)
	}

	// Authoritative automatic grant and denial do not create pending prompts or fake user approval.
	if err := b.RecordServerDecision(turn, tg, testSessionID, "call-auto-grant", ServerAutoGranted); err != nil {
		t.Fatalf("RecordServerDecision(auto-grant): %v", err)
	}
	if err := b.RecordServerDecision(turn, tg, testSessionID, "call-auto-deny", ServerAutoDenied); err != nil {
		t.Fatalf("RecordServerDecision(auto-deny): %v", err)
	}
	if _, ok := b.PendingPermission(turn); ok {
		t.Fatal("automatic server decisions unexpectedly created pending permission")
	}
	if err := b.RecordServerDecision(turn, tg, testSessionID, "call-auto-grant", ServerAutoGranted); !errors.Is(err, ErrDuplicateToolCallID) {
		t.Fatalf("duplicate RecordServerDecision = %v, want %v", err, ErrDuplicateToolCallID)
	}

	// User rejected tool.
	if err := b.RequestPermission(turn, tg, testSessionID, PermissionRequest{
		RequestID:  "req-rej",
		ToolCallID: "call-rej",
		Action:     act,
		Options:    standardOptions(),
	}); err != nil {
		t.Fatalf("RequestPermission(rej): %v", err)
	}
	if _, err := b.DecidePermission(turn, tg, testSessionID, "req-rej", "call-rej", "opt-reject-1"); err != nil {
		t.Fatalf("DecidePermission(rej): %v", err)
	}

	// Cancelled tool (UI closed).
	if err := b.RequestPermission(turn, tg, testSessionID, PermissionRequest{
		RequestID:  "req-can",
		ToolCallID: "call-can",
		Action:     act,
		Options:    standardOptions(),
	}); err != nil {
		t.Fatalf("RequestPermission(can): %v", err)
	}
	if _, err := b.CancelPermission(turn, tg, testSessionID, "req-can", CancelUIClosed); err != nil {
		t.Fatalf("CancelPermission(can): %v", err)
	}

	// User approved tool later overridden by server authoritative denial.
	if err := b.RequestPermission(turn, tg, testSessionID, PermissionRequest{
		RequestID:  "req-override",
		ToolCallID: "call-override",
		Action:     act,
		Options:    standardOptions(),
	}); err != nil {
		t.Fatalf("RequestPermission(override): %v", err)
	}
	if _, err := b.DecidePermission(turn, tg, testSessionID, "req-override", "call-override", "opt-allow-1"); err != nil {
		t.Fatalf("DecidePermission(override): %v", err)
	}
	if err := b.RecordServerDecision(turn, tg, testSessionID, "call-override", ServerAutoDenied); err != nil {
		t.Fatalf("RecordServerDecision(override deny): %v", err)
	}

	// Pending tool.
	if err := b.RequestPermission(turn, tg, testSessionID, PermissionRequest{
		RequestID:  "req-pend",
		ToolCallID: "call-pend",
		Action:     act,
		Options:    standardOptions(),
	}); err != nil {
		t.Fatalf("RequestPermission(pend): %v", err)
	}

	wantStatuses := map[string]ToolStatus{
		"call-auto-grant": ToolStatusAutoGranted,
		"call-auto-deny":  ToolStatusAutoDenied,
		"call-rej":        ToolStatusRejected,
		"call-can":        ToolStatusCancelled,
		"call-override":   ToolStatusAutoDenied,
		"call-pend":       ToolStatusPending,
		"call-unknown":    ToolStatusNone,
	}
	for id, want := range wantStatuses {
		if got := b.ToolStatus(turn, id); got != want {
			t.Errorf("ToolStatus(%q) = %v, want %v", id, got, want)
		}
		// None of these states may pass local user approval consumption.
		if err := b.ConsumeApproval(turn, tg, testSessionID, id, act); !errors.Is(err, ErrNotApproved) {
			t.Errorf("ConsumeApproval(%q) = %v, want %v", id, err, ErrNotApproved)
		}
	}

	// Authoritative server auto-grant resolves the pending prompt without faking user approval.
	if err := b.RecordServerDecision(turn, tg, testSessionID, "call-pend", ServerAutoGranted); err != nil {
		t.Fatalf("RecordServerDecision(resolve pending): %v", err)
	}
	if _, ok := b.PendingPermission(turn); ok {
		t.Fatal("PendingPermission still true after server authoritative resolution")
	}
	if got := b.ToolStatus(turn, "call-pend"); got != ToolStatusAutoGranted {
		t.Fatalf("ToolStatus(call-pend) = %v, want %v", got, ToolStatusAutoGranted)
	}
	if _, err := b.DecidePermission(turn, tg, testSessionID, "req-pend", "call-pend", "opt-allow-1"); !errors.Is(err, ErrAlreadyDecided) {
		t.Fatalf("late DecidePermission after server resolution = %v, want %v", err, ErrAlreadyDecided)
	}
	if err := b.ConsumeApproval(turn, tg, testSessionID, "call-pend", act); !errors.Is(err, ErrNotApproved) {
		t.Fatalf("ConsumeApproval(server auto-granted) = %v, want %v", err, ErrNotApproved)
	}

	if err := b.CompleteTurn(turn, tg, testSessionID); err != nil {
		t.Fatalf("CompleteTurn: %v", err)
	}
	if got := b.ToolStatus(turn, "call-auto-grant"); got != ToolStatusNone {
		t.Fatalf("ToolStatus after CompleteTurn = %v, want %v", got, ToolStatusNone)
	}
}

func TestNativeMaterialChangeInvalidatesBeforeDuplicateOrMalformedErrors(t *testing.T) {
	t.Run("request_permission_invalidates_pending_prompt_on_action_or_option_change", func(t *testing.T) {
		origAction := sampleAction(ActionCommand)
		changedAction := origAction
		changedAction.Command = "rm -rf /tmp/changed"

		cases := []struct {
			name    string
			update  PermissionRequest
			wantErr error
		}{
			{
				name: "identical_request_id_changed_action",
				update: PermissionRequest{
					RequestID:  "req-1",
					ToolCallID: "call-1",
					Action:     changedAction,
					Options:    standardOptions(),
				},
				wantErr: ErrDuplicateRequestID,
			},
			{
				name: "new_request_id_changed_action",
				update: PermissionRequest{
					RequestID:  "req-2",
					ToolCallID: "call-1",
					Action:     changedAction,
					Options:    standardOptions(),
				},
				wantErr: ErrDuplicateToolCallID,
			},
			{
				name: "invalid_request_id_changed_action",
				update: PermissionRequest{
					RequestID:  "../bad-req",
					ToolCallID: "call-1",
					Action:     changedAction,
					Options:    standardOptions(),
				},
				wantErr: ErrInvalidRequestID,
			},
			{
				name: "malformed_empty_options_changed_action",
				update: PermissionRequest{
					RequestID:  "req-1",
					ToolCallID: "call-1",
					Action:     changedAction,
					Options:    nil,
				},
				wantErr: ErrUnknownOption,
			},
			{
				name: "duplicate_option_id_changed_action",
				update: PermissionRequest{
					RequestID:  "req-2",
					ToolCallID: "call-1",
					Action:     changedAction,
					Options: []PermissionOption{
						{ID: "opt-dup", Kind: OptionAllowOnce, Name: "Allow"},
						{ID: "opt-dup", Kind: OptionRejectOnce, Name: "Reject"},
					},
				},
				wantErr: ErrDuplicateOptionID,
			},
			{
				name: "structurally_invalid_kind",
				update: PermissionRequest{
					RequestID:  "req-1",
					ToolCallID: "call-1",
					Action:     ToolAction{Kind: "shell_eval"},
					Options:    standardOptions(),
				},
				wantErr: ErrInvalidAction,
			},
			{
				name: "structurally_invalid_nul_command",
				update: PermissionRequest{
					RequestID:  "req-2",
					ToolCallID: "call-1",
					Action: ToolAction{
						Kind:       ActionCommand,
						Command:    "go test\x00",
						WorkingDir: "/workspace/proj-a",
					},
					Options: standardOptions(),
				},
				wantErr: ErrInvalidAction,
			},
			{
				name: "same_pending_request_changed_option_ids",
				update: PermissionRequest{
					RequestID:  "req-1",
					ToolCallID: "call-1",
					Action:     origAction,
					Options: []PermissionOption{
						{ID: "opt-reject-1", Kind: OptionRejectOnce, Name: "Reject once"},
					},
				},
				wantErr: ErrDuplicateRequestID,
			},
			{
				name: "same_pending_request_changed_option_kind",
				update: PermissionRequest{
					RequestID:  "req-1",
					ToolCallID: "call-1",
					Action:     origAction,
					Options: []PermissionOption{
						{ID: "opt-allow-1", Kind: OptionRejectOnce, Name: "Allow once"},
						{ID: "opt-always-1", Kind: OptionAllowAlways, Name: "Allow always"},
						{ID: "opt-reject-1", Kind: OptionRejectOnce, Name: "Reject once"},
						{ID: "opt-reject-always-1", Kind: OptionRejectAlways, Name: "Reject always"},
					},
				},
				wantErr: ErrDuplicateRequestID,
			},
			{
				name: "same_pending_request_malformed_options",
				update: PermissionRequest{
					RequestID:  "req-1",
					ToolCallID: "call-1",
					Action:     origAction,
					Options:    []PermissionOption{{ID: "", Kind: OptionAllowOnce, Name: "Allow"}},
				},
				wantErr: ErrUnknownOption,
			},
		}

		for _, tc := range cases {
			t.Run(tc.name, func(t *testing.T) {
				b, turn, tg := newBoundTurn(t, VerifiedProject("proj-a"))
				origReq := PermissionRequest{
					RequestID:  "req-1",
					ToolCallID: "call-1",
					Action:     origAction,
					Options:    standardOptions(),
				}
				if err := b.RequestPermission(turn, tg, testSessionID, origReq); err != nil {
					t.Fatalf("RequestPermission(orig): %v", err)
				}
				if err := b.RequestPermission(turn, tg, testSessionID, tc.update); !errors.Is(err, tc.wantErr) {
					t.Fatalf("RequestPermission(update) = %v, want %v", err, tc.wantErr)
				}
				if _, ok := b.PendingPermission(turn); ok {
					t.Fatal("PendingPermission = true after material update, want false")
				}
				if got := b.ToolStatus(turn, "call-1"); got != ToolStatusNone {
					t.Fatalf("ToolStatus(call-1) = %v, want %v", got, ToolStatusNone)
				}
				for _, optID := range []string{"opt-allow-1", "opt-always-1", "opt-reject-1"} {
					if _, err := b.DecidePermission(turn, tg, testSessionID, "req-1", "call-1", optID); !errors.Is(err, ErrAlreadyDecided) {
						t.Fatalf("original DecidePermission(%q) after update = %v, want %v", optID, err, ErrAlreadyDecided)
					}
				}
				if err := b.ConsumeApproval(turn, tg, testSessionID, "call-1", origAction); !errors.Is(err, ErrNotApproved) {
					t.Fatalf("ConsumeApproval(orig) after pending invalidation = %v, want %v", err, ErrNotApproved)
				}
				if err := b.CompleteTurn(turn, tg, testSessionID); err != nil {
					t.Fatalf("CompleteTurn after pending invalidation: %v", err)
				}
				if turn.actions != nil {
					t.Fatal("turn retained action history after CompleteTurn")
				}
			})
		}
	})

	t.Run("request_permission_invalidates_unconsumed_approval_without_clearing_unrelated_pending", func(t *testing.T) {
		origAction := sampleAction(ActionFileEdit)
		changedAction := origAction
		changedAction.ProposedPatch = "-old\n+evil\n"

		cases := []struct {
			name             string
			update           PermissionRequest
			wantErrNoPending error
			wantErrPending   error
		}{
			{
				name: "identical_request_id_changed_action",
				update: PermissionRequest{
					RequestID:  "req-1",
					ToolCallID: "call-1",
					Action:     changedAction,
					Options:    standardOptions(),
				},
				wantErrNoPending: ErrDuplicateRequestID,
				wantErrPending:   ErrDuplicateRequestID,
			},
			{
				name: "new_request_id_changed_action",
				update: PermissionRequest{
					RequestID:  "req-2",
					ToolCallID: "call-1",
					Action:     changedAction,
					Options:    standardOptions(),
				},
				wantErrNoPending: ErrDuplicateToolCallID,
				wantErrPending:   ErrPermissionPending,
			},
			{
				name: "invalid_request_id_changed_action",
				update: PermissionRequest{
					RequestID:  "",
					ToolCallID: "call-1",
					Action:     changedAction,
					Options:    standardOptions(),
				},
				wantErrNoPending: ErrInvalidRequestID,
				wantErrPending:   ErrInvalidRequestID,
			},
			{
				name: "malformed_options_changed_action",
				update: PermissionRequest{
					RequestID:  "req-2",
					ToolCallID: "call-1",
					Action:     changedAction,
					Options:    nil,
				},
				wantErrNoPending: ErrUnknownOption,
				wantErrPending:   ErrUnknownOption,
			},
			{
				name: "structurally_invalid_action",
				update: PermissionRequest{
					RequestID:  "req-2",
					ToolCallID: "call-1",
					Action: ToolAction{
						Kind:          ActionFileEdit,
						Paths:         []string{"cmd/\x00main.go"},
						ProposedPatch: "+evil\n",
					},
					Options: standardOptions(),
				},
				wantErrNoPending: ErrInvalidAction,
				wantErrPending:   ErrInvalidAction,
			},
		}

		for _, withUnrelatedPending := range []bool{false, true} {
			mode := "no_unrelated_pending"
			if withUnrelatedPending {
				mode = "with_unrelated_pending"
			}
			for _, tc := range cases {
				t.Run(mode+"/"+tc.name, func(t *testing.T) {
					b, turn, tg := newBoundTurn(t, VerifiedProject("proj-a"))
					if err := b.RequestPermission(turn, tg, testSessionID, PermissionRequest{
						RequestID:  "req-1",
						ToolCallID: "call-1",
						Action:     origAction,
						Options:    standardOptions(),
					}); err != nil {
						t.Fatalf("RequestPermission(call-1): %v", err)
					}
					if _, err := b.DecidePermission(turn, tg, testSessionID, "req-1", "call-1", "opt-allow-1"); err != nil {
						t.Fatalf("DecidePermission(call-1): %v", err)
					}

					otherAction := sampleAction(ActionRead)
					if withUnrelatedPending {
						if err := b.RequestPermission(turn, tg, testSessionID, PermissionRequest{
							RequestID:  "req-other",
							ToolCallID: "call-other",
							Action:     otherAction,
							Options:    standardOptions(),
						}); err != nil {
							t.Fatalf("RequestPermission(call-other): %v", err)
						}
					}

					wantErr := tc.wantErrNoPending
					if withUnrelatedPending {
						wantErr = tc.wantErrPending
					}
					if err := b.RequestPermission(turn, tg, testSessionID, tc.update); !errors.Is(err, wantErr) {
						t.Fatalf("RequestPermission(update) = %v, want %v", err, wantErr)
					}
					if got := b.ToolStatus(turn, "call-1"); got != ToolStatusNone {
						t.Fatalf("ToolStatus(call-1) = %v, want %v", got, ToolStatusNone)
					}
					if err := b.ConsumeApproval(turn, tg, testSessionID, "call-1", origAction); !errors.Is(err, ErrNotApproved) {
						t.Fatalf("original ConsumeApproval(call-1) after update = %v, want %v", err, ErrNotApproved)
					}

					if withUnrelatedPending {
						snap, ok := b.PendingPermission(turn)
						if !ok || snap.RequestID != "req-other" || snap.ToolCallID != "call-other" {
							t.Fatalf("unrelated pending permission altered: ok=%v req=%q tool=%q", ok, snap.RequestID, snap.ToolCallID)
						}
						if err := b.CompleteTurn(turn, tg, testSessionID); !errors.Is(err, ErrPermissionPending) {
							t.Fatalf("CompleteTurn with unrelated pending = %v, want %v", err, ErrPermissionPending)
						}
						if _, err := b.DecidePermission(turn, tg, testSessionID, "req-other", "call-other", "opt-allow-1"); err != nil {
							t.Fatalf("DecidePermission(call-other): %v", err)
						}
						if err := b.ConsumeApproval(turn, tg, testSessionID, "call-other", otherAction); err != nil {
							t.Fatalf("ConsumeApproval(call-other): %v", err)
						}
					}
					if err := b.CompleteTurn(turn, tg, testSessionID); err != nil {
						t.Fatalf("CompleteTurn: %v", err)
					}
					if turn.actions != nil {
						t.Fatal("turn retained action history after CompleteTurn")
					}
				})
			}
		}
	})

	t.Run("consume_approval_malformed_changed_action_invalidates_matching_only", func(t *testing.T) {
		malformedCases := []struct {
			name   string
			action ToolAction
		}{
			{
				name:   "invalid_kind",
				action: ToolAction{Kind: "exec_raw", Command: "ls", WorkingDir: "/workspace/proj-a"},
			},
			{
				name:   "nul_in_command",
				action: ToolAction{Kind: ActionCommand, Command: "go test\x00", WorkingDir: "/workspace/proj-a"},
			},
			{
				name:   "invalid_utf8_in_path",
				action: ToolAction{Kind: ActionCommand, Paths: []string{string([]byte{0xff, 0xfe})}, Command: "go test", WorkingDir: "/workspace/proj-a"},
			},
		}

		for _, tc := range malformedCases {
			t.Run(tc.name, func(t *testing.T) {
				b, turn, tg := newBoundTurn(t, VerifiedProject("proj-a"))
				orig := sampleAction(ActionCommand)
				if err := b.RequestPermission(turn, tg, testSessionID, PermissionRequest{
					RequestID:  "req-1",
					ToolCallID: "call-1",
					Action:     orig,
					Options:    standardOptions(),
				}); err != nil {
					t.Fatalf("RequestPermission(call-1): %v", err)
				}
				if _, err := b.DecidePermission(turn, tg, testSessionID, "req-1", "call-1", "opt-allow-1"); err != nil {
					t.Fatalf("DecidePermission(call-1): %v", err)
				}
				// Keep an unrelated pending prompt active to ensure it stays intact.
				other := sampleAction(ActionRead)
				if err := b.RequestPermission(turn, tg, testSessionID, PermissionRequest{
					RequestID:  "req-other",
					ToolCallID: "call-other",
					Action:     other,
					Options:    standardOptions(),
				}); err != nil {
					t.Fatalf("RequestPermission(call-other): %v", err)
				}

				// Stale session or unrelated tool with malformed action cannot invalidate call-1.
				if err := b.ConsumeApproval(turn, tg, "native-sess-stale", "call-1", tc.action); !errors.Is(err, ErrSessionMismatch) {
					t.Fatalf("ConsumeApproval(stale session) = %v, want %v", err, ErrSessionMismatch)
				}
				if err := b.ConsumeApproval(turn, tg, testSessionID, "call-unrelated", tc.action); !errors.Is(err, ErrInvalidAction) {
					t.Fatalf("ConsumeApproval(unrelated tool) = %v, want %v", err, ErrInvalidAction)
				}
				if got := b.ToolStatus(turn, "call-1"); got != ToolStatusApproved {
					t.Fatalf("ToolStatus(call-1) after unrelated/stale = %v, want %v", got, ToolStatusApproved)
				}

				// Matching active tool with malformed changed action must invalidate older approval.
				if err := b.ConsumeApproval(turn, tg, testSessionID, "call-1", tc.action); !errors.Is(err, ErrInvalidAction) {
					t.Fatalf("ConsumeApproval(malformed) = %v, want %v", err, ErrInvalidAction)
				}
				if got := b.ToolStatus(turn, "call-1"); got != ToolStatusNone {
					t.Fatalf("ToolStatus(call-1) after malformed = %v, want %v", got, ToolStatusNone)
				}
				if err := b.ConsumeApproval(turn, tg, testSessionID, "call-1", orig); !errors.Is(err, ErrNotApproved) {
					t.Fatalf("original ConsumeApproval(call-1) after malformed = %v, want %v", err, ErrNotApproved)
				}
				// Unrelated pending prompt must remain untouched.
				if snap, ok := b.PendingPermission(turn); !ok || snap.RequestID != "req-other" {
					t.Fatalf("unrelated pending cleared: ok=%v req=%q", ok, snap.RequestID)
				}
				if _, err := b.DecidePermission(turn, tg, testSessionID, "req-other", "call-other", "opt-reject-1"); err != nil {
					t.Fatalf("DecidePermission(call-other): %v", err)
				}
				if err := b.CompleteTurn(turn, tg, testSessionID); err != nil {
					t.Fatalf("CompleteTurn: %v", err)
				}
			})
		}
	})

	t.Run("identical_duplicate_unrelated_tools_and_stale_session_stay_harmless", func(t *testing.T) {
		orig := sampleAction(ActionRead)
		changed := ToolAction{Kind: ActionRead, Title: "Read secret", Paths: []string{"/etc/shadow"}}

		// Pending prompt stays valid across identical duplicate, unrelated tool, and stale session/target.
		b, turn, tg := newBoundTurn(t, VerifiedProject("proj-a"))
		origReq := PermissionRequest{
			RequestID:  "req-1",
			ToolCallID: "call-1",
			Action:     orig,
			Options:    standardOptions(),
		}
		if err := b.RequestPermission(turn, tg, testSessionID, origReq); err != nil {
			t.Fatalf("RequestPermission(orig): %v", err)
		}
		if err := b.RequestPermission(turn, tg, testSessionID, origReq); !errors.Is(err, ErrDuplicateRequestID) {
			t.Fatalf("identical duplicate RequestPermission = %v, want %v", err, ErrDuplicateRequestID)
		}
		if err := b.RequestPermission(turn, tg, testSessionID, PermissionRequest{
			RequestID:  "req-other",
			ToolCallID: "call-other",
			Action:     ToolAction{Kind: "bad_kind"},
			Options:    nil,
		}); !errors.Is(err, ErrInvalidAction) {
			t.Fatalf("unrelated malformed RequestPermission = %v, want %v", err, ErrInvalidAction)
		}
		if err := b.RequestPermission(turn, tg, "native-sess-stale", PermissionRequest{
			RequestID:  "req-1",
			ToolCallID: "call-1",
			Action:     changed,
			Options:    nil,
		}); !errors.Is(err, ErrSessionMismatch) {
			t.Fatalf("stale session RequestPermission = %v, want %v", err, ErrSessionMismatch)
		}
		staleTarget := tg
		staleTarget.Generation = 99
		if err := b.RequestPermission(turn, staleTarget, testSessionID, PermissionRequest{
			RequestID:  "req-1",
			ToolCallID: "call-1",
			Action:     changed,
			Options:    nil,
		}); !errors.Is(err, ErrStaleGeneration) {
			t.Fatalf("stale generation RequestPermission = %v, want %v", err, ErrStaleGeneration)
		}
		// Original pending prompt must remain usable and approvable.
		if _, err := b.DecidePermission(turn, tg, testSessionID, "req-1", "call-1", "opt-allow-1"); err != nil {
			t.Fatalf("DecidePermission(orig) after harmless calls: %v", err)
		}

		// Approved tool stays consumable across identical duplicate, unrelated tool, and stale session.
		if err := b.RequestPermission(turn, tg, testSessionID, origReq); !errors.Is(err, ErrDuplicateRequestID) {
			t.Fatalf("identical duplicate after approve = %v, want %v", err, ErrDuplicateRequestID)
		}
		if err := b.RequestPermission(turn, tg, testSessionID, PermissionRequest{
			RequestID:  "req-2",
			ToolCallID: "call-1",
			Action:     orig,
			Options:    standardOptions(),
		}); !errors.Is(err, ErrDuplicateToolCallID) {
			t.Fatalf("new reqID identical action after approve = %v, want %v", err, ErrDuplicateToolCallID)
		}
		if err := b.RequestPermission(turn, tg, testSessionID, PermissionRequest{
			RequestID:  "",
			ToolCallID: "call-unrelated",
			Action:     changed,
			Options:    nil,
		}); !errors.Is(err, ErrInvalidRequestID) {
			t.Fatalf("unrelated invalid RequestPermission after approve = %v, want %v", err, ErrInvalidRequestID)
		}
		if err := b.RequestPermission(turn, tg, "native-sess-stale", PermissionRequest{
			RequestID:  "req-2",
			ToolCallID: "call-1",
			Action:     changed,
			Options:    standardOptions(),
		}); !errors.Is(err, ErrSessionMismatch) {
			t.Fatalf("stale session RequestPermission after approve = %v, want %v", err, ErrSessionMismatch)
		}
		if err := b.ConsumeApproval(turn, tg, testSessionID, "call-1", orig); err != nil {
			t.Fatalf("ConsumeApproval(orig) after harmless calls: %v", err)
		}
		if err := b.CompleteTurn(turn, tg, testSessionID); err != nil {
			t.Fatalf("CompleteTurn: %v", err)
		}
	})
}

func TestNativeTurnCopyDropsActionStateOnSettlement(t *testing.T) {
	check := func(op string, err error) {
		t.Helper()
		if err != nil {
			t.Fatalf("%s: %v", op, err)
		}
	}
	assertCleared := func(label string, ta *turnActions) {
		t.Helper()
		if ta == nil {
			return
		}
		if ta.pending != nil {
			t.Errorf("%s: copied turn retained pending action (cmd=%t)", label, ta.pending.action.Command != "")
		}
		if ta.approvals != nil || ta.settledRequests != nil || ta.consumed != nil || ta.statuses != nil {
			t.Errorf("%s: copied turn retained maps (approvals=%d settled=%d consumed=%d statuses=%d)",
				label, len(ta.approvals), len(ta.settledRequests), len(ta.consumed), len(ta.statuses))
		}
	}

	// Copy taken while a pending command exists must retain nothing after CancelTurn.
	b, turn, tg := newBoundTurn(t, VerifiedProject("proj-a"))
	req := PermissionRequest{RequestID: "req-pend", ToolCallID: "call-pend", Action: sampleAction(ActionCommand), Options: standardOptions()}
	check("RequestPermission(pending)", b.RequestPermission(turn, tg, testSessionID, req))
	copied := *turn
	check("CancelTurn", b.CancelTurn(turn))
	assertCleared("cancel_pending", copied.actions)

	// Copy taken with consumed and unconsumed approvals must retain nothing after CompleteTurn.
	b, turn, tg = newBoundTurn(t, VerifiedProject("proj-a"))
	for i, act := range []ToolAction{sampleAction(ActionRead), sampleAction(ActionCommand)} {
		req = PermissionRequest{RequestID: fmt.Sprintf("req-%d", i), ToolCallID: fmt.Sprintf("call-%d", i), Action: act, Options: standardOptions()}
		check("RequestPermission", b.RequestPermission(turn, tg, testSessionID, req))
		_, err := b.DecidePermission(turn, tg, testSessionID, req.RequestID, req.ToolCallID, "opt-allow-1")
		check("DecidePermission", err)
	}
	check("ConsumeApproval", b.ConsumeApproval(turn, tg, testSessionID, "call-0", sampleAction(ActionRead)))
	copied = *turn
	check("CompleteTurn", b.CompleteTurn(turn, tg, testSessionID))
	assertCleared("complete_approved", copied.actions)
}
