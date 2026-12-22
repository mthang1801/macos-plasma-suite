package pref

import (
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"reflect"
	"syscall"
	"testing"
)

func TestPrefSurvivesRestart(t *testing.T) {
	dir := t.TempDir()

	// Missing file returns zero defaults with nil error.
	got, err := Load(dir)
	if err != nil {
		t.Fatalf("Load missing: got err %v, want nil", err)
	}
	if !reflect.DeepEqual(got, Pref{}) || got.ShareAccepted {
		t.Fatalf("Load missing: got %+v, want zero Pref", got)
	}

	want := Pref{
		Model:         "gemini-4-hydrogen-medium",
		Effort:        "medium",
		ShareAccepted: true,
		Folders:       []string{"/tmp/docs", "/tmp/thư mục Việt"},
	}
	if err := want.Save(dir); err != nil {
		t.Fatalf("Save: %v", err)
	}

	sub := filepath.Join(dir, "island-ai")
	filePath := filepath.Join(sub, "trial.json")
	fi, err := os.Stat(filePath)
	if err != nil {
		t.Fatalf("Stat %s: %v", filePath, err)
	}
	if mode := fi.Mode().Perm(); mode != 0o600 {
		t.Fatalf("trial.json mode = %#o, want 0600", mode)
	}
	dfi, err := os.Stat(sub)
	if err != nil {
		t.Fatalf("Stat %s: %v", sub, err)
	}
	if mode := dfi.Mode().Perm(); mode != 0o700 {
		t.Fatalf("island-ai dir mode = %#o, want 0700", mode)
	}

	// Ensure no leftover temp files remain.
	entries, err := os.ReadDir(sub)
	if err != nil {
		t.Fatalf("ReadDir: %v", err)
	}
	if len(entries) != 1 || entries[0].Name() != "trial.json" {
		t.Fatalf("unexpected entries in island-ai dir: %v", entries)
	}

	reloaded, err := Load(dir)
	if err != nil {
		t.Fatalf("Load saved: %v", err)
	}
	if !reflect.DeepEqual(reloaded, want) {
		t.Fatalf("Load saved = %+v, want %+v", reloaded, want)
	}

	// Overwrite atomically with updated values.
	want2 := Pref{Model: "gemini-4-neon-high", Effort: "high", ShareAccepted: false, Folders: []string{"/tmp/only"}}
	if err := want2.Save(dir); err != nil {
		t.Fatalf("Save second: %v", err)
	}
	reloaded2, err := Load(dir)
	if err != nil || !reflect.DeepEqual(reloaded2, want2) {
		t.Fatalf("Load second = (%+v, %v), want (%+v, nil)", reloaded2, err, want2)
	}

	// Unknown fields are ignored.
	raw := `{"Model":"gemini-4-hydrogen","Effort":"low","ShareAccepted":true,"Folders":["/a"],"FutureField":{"nested":123}}`
	if err := os.WriteFile(filePath, []byte(raw), 0o600); err != nil {
		t.Fatal(err)
	}
	reloaded3, err := Load(dir)
	if err != nil {
		t.Fatalf("Load with unknown fields: %v", err)
	}
	if reloaded3.Model != "gemini-4-hydrogen" || reloaded3.Effort != "low" || !reloaded3.ShareAccepted || !reflect.DeepEqual(reloaded3.Folders, []string{"/a"}) {
		t.Fatalf("Load unknown fields = %+v", reloaded3)
	}

	// Broken, non-object, and oversized files always return defaults with ShareAccepted false.
	oversized, err := json.Marshal(Pref{
		Model:         "gemini-4-hydrogen",
		ShareAccepted: true,
		Folders:       []string{string(bytes.Repeat([]byte("a"), (64<<10)+1))},
	})
	if err != nil {
		t.Fatal(err)
	}
	badCases := []struct {
		name string
		data []byte
	}{
		{"invalid json", []byte(`{"ShareAccepted":true,`)},
		{"trailing garbage", []byte(`{"ShareAccepted":true} junk`)},
		{"null", []byte(`null`)},
		{"array", []byte(`[true]`)},
		{"string", []byte(`"ShareAccepted"`)},
		{"oversized", oversized},
	}
	for _, tc := range badCases {
		t.Run(tc.name, func(t *testing.T) {
			bdir := t.TempDir()
			bsub := filepath.Join(bdir, "island-ai")
			if err := os.MkdirAll(bsub, 0o700); err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(filepath.Join(bsub, "trial.json"), tc.data, 0o600); err != nil {
				t.Fatal(err)
			}
			p, err := Load(bdir)
			if err == nil {
				t.Fatalf("%s: expected error, got nil", tc.name)
			}
			if p.ShareAccepted || p.Model != "" || p.Effort != "" || len(p.Folders) != 0 {
				t.Fatalf("%s: expected zero defaults, got %+v", tc.name, p)
			}
		})
	}

	// Non-regular file (FIFO) returns defaults without blocking.
	t.Run("fifo", func(t *testing.T) {
		fdir := t.TempDir()
		fsub := filepath.Join(fdir, "island-ai")
		if err := os.MkdirAll(fsub, 0o700); err != nil {
			t.Fatal(err)
		}
		if err := syscall.Mkfifo(filepath.Join(fsub, "trial.json"), 0o600); err != nil {
			t.Fatal(err)
		}
		p, err := Load(fdir)
		if err == nil || p.ShareAccepted {
			t.Fatalf("fifo: got (%+v, %v), want error and ShareAccepted false", p, err)
		}
	})

	// Symlink at trial.json is rejected without following.
	t.Run("symlink", func(t *testing.T) {
		sdir := t.TempDir()
		ssub := filepath.Join(sdir, "island-ai")
		if err := os.MkdirAll(ssub, 0o700); err != nil {
			t.Fatal(err)
		}
		target := filepath.Join(t.TempDir(), "real.json")
		if err := os.WriteFile(target, []byte(`{"ShareAccepted":true}`), 0o600); err != nil {
			t.Fatal(err)
		}
		if err := os.Symlink(target, filepath.Join(ssub, "trial.json")); err != nil {
			t.Fatal(err)
		}
		p, err := Load(sdir)
		if err == nil || p.ShareAccepted {
			t.Fatalf("symlink: got (%+v, %v), want error and ShareAccepted false", p, err)
		}
	})

	// Oversized Save is refused without leaving temp files.
	t.Run("save oversized", func(t *testing.T) {
		odir := t.TempDir()
		big := Pref{Folders: []string{string(bytes.Repeat([]byte("z"), 64<<10))}}
		if err := big.Save(odir); err == nil {
			t.Fatal("expected error saving oversized pref")
		}
	})
}
