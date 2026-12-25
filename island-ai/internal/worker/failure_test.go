package worker

import (
	"errors"
	"fmt"
	"testing"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
)

// The words after "session_failure=" are what the broker takes.
func TestFailureWords(t *testing.T) {
	for _, c := range []struct {
		err  error
		want string
	}{
		{acp.ErrSignIn, "sign-in"},
		{acp.ErrDenied, "access"},
		{acp.ErrEntitlement, "access"},
		{acp.ErrSuspended, "access"},
		{acp.ErrQuota, "quota"},
		{acp.ErrChooseModel, "model"},
		{acp.ErrProtocol, "protocol"},
		{acp.ErrSessionGone, "transport"},
		{errors.New("a broken pipe"), "transport"},
		{nil, "transport"},
		{fmt.Errorf("wrapped: %w", acp.ErrQuota), "quota"},
	} {
		if got := Failure(c.err); got != c.want {
			t.Errorf("Failure(%v) = %q, want %q", c.err, got, c.want)
		}
	}
}
