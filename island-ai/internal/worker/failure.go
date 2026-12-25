package worker

import (
	"errors"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
)

// Failure is the word a worker gives for why its session ended: what follows
// "session_failure=" on the line to the broker. The caller knows of a timeout.
func Failure(err error) string {
	for _, c := range []struct {
		err  error
		word string
	}{
		{acp.ErrSignIn, "sign-in"},
		{acp.ErrDenied, "access"},
		{acp.ErrEntitlement, "access"},
		{acp.ErrSuspended, "access"},
		{acp.ErrQuota, "quota"},
		{acp.ErrChooseModel, "model"},
		{acp.ErrProtocol, "protocol"},
	} {
		if errors.Is(err, c.err) {
			return c.word
		}
	}
	return "transport"
}
