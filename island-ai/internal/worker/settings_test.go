package worker

import (
	"encoding/json"
	"slices"
	"testing"
)

func TestWorkerSettingsDenyDirectToolAccess(t *testing.T) {
	var cfg struct {
		AgentMode, ToolPermission string
		UseG1Credits              bool
		Permissions               struct{ Deny, Allow []string }
	}
	if json.Unmarshal([]byte(Settings), &cfg) != nil || cfg.ToolPermission != "strict" || cfg.AgentMode != "" || cfg.UseG1Credits || len(cfg.Permissions.Allow) != 0 {
		t.Fatal("unsafe worker settings")
	}
	for _, tool := range []string{"read_file", "write_file", "read_url", "execute_url", "command", "unsandboxed"} {
		if !slices.Contains(cfg.Permissions.Deny, tool+"(*)") {
			t.Errorf("no deny for %s", tool)
		}
	}
}
