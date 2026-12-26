package acp

import (
	"errors"
	"fmt"
	"io"
	"path"
	"strings"
	"unicode"
	"unicode/utf8"
)

const defaultWorkspaceCWD = "/workspace"

var (
	// ErrInvalidWorkspace reports a rejected workspace cwd or additional directory.
	ErrInvalidWorkspace = errors.New("invalid workspace directory")
	// ErrAdditionalDirectoriesUnsupported reports that additional directories
	// were bound for this connection, but the agent did not advertise support
	// during initialize.
	ErrAdditionalDirectoriesUnsupported = fmt.Errorf("additional directories not supported: %w", errors.ErrUnsupported)
)

// Workspace binds one ACP connection to a primary Linux working directory and
// optional ordered additional roots for multi-root workspaces. Binding a
// workspace only configures ACP session setup; it is not a project ID and
// grants no account, sandbox, or tool permission.
type Workspace struct {
	CWD                   string
	AdditionalDirectories []string
}

// NewWithWorkspace binds a new ACP client to an explicit Linux workspace
// before initialize. The bound workspace is immutable for the client's life.
func NewWithWorkspace(in io.ReadCloser, out io.WriteCloser, ws Workspace) (*Client, error) {
	cwd, extra, err := validateWorkspace(ws)
	if err != nil {
		return nil, err
	}
	return newClient(in, out, cwd, extra), nil
}

func validateWorkspace(ws Workspace) (string, []string, error) {
	if err := validateWorkspaceDir(ws.CWD); err != nil {
		return "", nil, err
	}
	if len(ws.AdditionalDirectories) == 0 {
		return ws.CWD, nil, nil
	}
	seen := make(map[string]struct{}, len(ws.AdditionalDirectories)+1)
	seen[ws.CWD] = struct{}{}
	extra := make([]string, 0, len(ws.AdditionalDirectories))
	for _, dir := range ws.AdditionalDirectories {
		if err := validateWorkspaceDir(dir); err != nil {
			return "", nil, err
		}
		if _, dup := seen[dir]; dup {
			return "", nil, ErrInvalidWorkspace
		}
		seen[dir] = struct{}{}
		extra = append(extra, dir)
	}
	return ws.CWD, extra, nil
}

// validateWorkspaceDir accepts only exact, clean, absolute Linux paths without
// guessing, normalizing, or touching the filesystem.
func validateWorkspaceDir(dir string) error {
	if dir == "" || !utf8.ValidString(dir) {
		return ErrInvalidWorkspace
	}
	for _, r := range dir {
		if unicode.IsControl(r) {
			return ErrInvalidWorkspace
		}
	}
	if !strings.HasPrefix(dir, "/") {
		return ErrInvalidWorkspace
	}
	for _, seg := range strings.Split(dir[1:], "/") {
		if seg == "." || seg == ".." {
			return ErrInvalidWorkspace
		}
	}
	if path.Clean(dir) != dir {
		return ErrInvalidWorkspace
	}
	return nil
}
