package worker

import (
	"errors"
	"io/fs"
	"os"
	"path/filepath"
	"syscall"
)

// Only inspect metadata after the worker exits. In particular never open
// credential files or include their names in a trace.
var errProfile = errors.New("unsafe profile metadata")

// CheckProfile reports whether the CLI home below root is private to this user.
func CheckProfile(root string) error {
	entries := 0
	return filepath.WalkDir(root, func(path string, entry fs.DirEntry, err error) error {
		entries++
		if err != nil || entries > 1024 {
			return errProfile
		}
		info, err := entry.Info()
		if err != nil || info.Mode().Perm()&0077 != 0 || (!info.IsDir() && !info.Mode().IsRegular()) {
			return errProfile
		}
		stat, ok := info.Sys().(*syscall.Stat_t)
		if !ok || int(stat.Uid) != os.Getuid() || (!info.IsDir() && stat.Nlink != 1) || (path == root && !info.IsDir()) {
			return errProfile
		}
		return nil
	})
}
