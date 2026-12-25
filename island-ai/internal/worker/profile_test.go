package worker

import (
	"os"
	"path/filepath"
	"testing"
)

func TestIsolatedProfileMetadata(t *testing.T) {
	root := t.TempDir()
	if err := os.Chmod(root, 0700); err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(root, "private")
	if err := os.WriteFile(path, []byte("synthetic"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := CheckProfile(root); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(path, 0644); err != nil {
		t.Fatal(err)
	}
	if CheckProfile(root) == nil {
		t.Fatal("readable outside profile")
	}
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink("/invalid", path); err != nil {
		t.Fatal(err)
	}
	if CheckProfile(root) == nil {
		t.Fatal("followed symlink")
	}
}
