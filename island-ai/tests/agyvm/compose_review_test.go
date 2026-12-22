package main

import (
	"bytes"
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// Each limit has its own sentence in the panel.
func TestRejectionNamesTheLimit(t *testing.T) {
	h := newComposeHarness(t, "ready", 0)
	dir := t.TempDir()
	rep := mustAttach(t, h,
		mustWriteFile(t, dir, "a.txt", bytes.Repeat([]byte("a"), 256<<10+1)),
		mustWriteFile(t, dir, "b.pdf", append([]byte("%PDF-"), make([]byte, 10<<20)...)),
	)
	for range 2 {
		mustAttach(t, h, mustWriteFile(t, dir, "c.pdf", append([]byte("%PDF-"), make([]byte, 9<<20)...)))
	}
	rep2 := mustAttach(t, h, mustWriteFile(t, dir, "d.pdf", append([]byte("%PDF-"), make([]byte, 9<<20)...)))
	var got []string
	for _, r := range append(rep.Rejected, rep2.Rejected...) {
		got = append(got, r.Name+"="+r.Reason)
	}
	if want := "a.txt=text-size b.pdf=pdf-size d.pdf=total"; strings.Join(got, " ") != want {
		t.Errorf("got %v", got)
	}
	h.tr.pasteCmd = func(context.Context) ([]byte, error) { return make([]byte, maxPasteBytes+1), nil }
	var pasted attachReply
	_ = json.Unmarshal([]byte(h.mustCall(t, "paste")), &pasted)
	if len(pasted.Rejected) != 1 || pasted.Rejected[0].Reason != "image-size" {
		t.Errorf("paste: %+v", pasted.Rejected)
	}
}

func TestFolderVerbs(t *testing.T) {
	h := newComposeHarness(t, "ready", 0)
	t.Setenv("HOME", t.TempDir())
	dir := filepath.Join(t.TempDir(), "docs")
	mustWriteFile(t, dir, "a.txt", []byte("a"))
	folders := func(request string) []folderItem {
		var rep struct{ Folders []folderItem }
		if err := json.Unmarshal([]byte(h.mustCall(t, request)), &rep); err != nil || rep.Folders == nil {
			t.Fatalf("%s: %v %v", request, rep.Folders, err)
		}
		return rep.Folders
	}
	// The popup must know that no folder was added yet.
	if len(folders("folders")) != 0 || len(folders("find:a")) != 0 {
		t.Fatal("folders before the first one was added")
	}
	// A second add of the same folder is not an error.
	folders("folder-add:" + fileURL(dir))
	if f := folders("folder-add:" + fileURL(dir)); len(f) != 1 || f[0].Name != "docs" {
		t.Fatalf("%+v", f)
	}
	if len(folders("folders")) != 1 || len(folders("find:a")) != 1 {
		t.Fatal("folder missing")
	}
	for _, p := range []string{"/", os.Getenv("HOME")} {
		if _, err := h.call(t, "folder-add:"+fileURL(p)); err == nil || err.Name != "org.example.FolderRejected" {
			t.Errorf("%v", err)
		}
	}
}

// A reset while a file is being read keeps the file, as it keeps the others.
func TestAttachSurvivesReset(t *testing.T) {
	h := newComposeHarness(t, "interrupted", 1)
	h.tr.pasteCmd = func(context.Context) ([]byte, error) {
		h.mustCall(t, "reset")
		return testPNG(t, 4, 4), nil
	}
	var rep attachReply
	_ = json.Unmarshal([]byte(h.mustCall(t, "paste")), &rep)
	if rep.State != "connecting" || len(rep.Items) != 1 {
		t.Fatalf("%+v", rep)
	}
}

func TestLogoutDuringSendStaysClosed(t *testing.T) {
	h := newComposeHarness(t, "ready", 0)
	h.mustCall(t, "share-accept")
	rep := mustAttach(t, h, mustWriteFile(t, t.TempDir(), "a.txt", bytes.Repeat([]byte("a"), 200<<10)))
	done := make(chan string, 1)
	go func() {
		raw, _ := h.call(t, mustTurnJSON("a", []string{rep.Items[0].ID}, false))
		done <- raw
	}()
	for deadline := time.Now().Add(5 * time.Second); h.tr.snapshotView().State != "streaming"; time.Sleep(time.Millisecond) {
		if time.Now().After(deadline) {
			t.Fatal("turn not accepted")
		}
	}
	h.mustCall(t, "logout")
	h.pr.Close()
	<-done
	if v := h.tr.snapshotView(); v.State != "closed" {
		t.Fatalf("state %s", v.State)
	}
}

// Other formats may be offered first, so the type is asked for by name.
func TestPasteAsksForSupportedTypes(t *testing.T) {
	dir := t.TempDir()
	script := "#!/bin/sh\necho \"$*\" >> " + filepath.Join(dir, "log") + "\ncase \"$*\" in *image/jpeg*) printf jpeg;; *) exit 1;; esac\n"
	if err := os.WriteFile(filepath.Join(dir, "wl-paste"), []byte(script), 0o700); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", dir+":"+os.Getenv("PATH"))
	data, err := runPaste(t.Context())
	log, _ := os.ReadFile(filepath.Join(dir, "log"))
	if string(data) != "jpeg" || err != nil || strings.Count(string(log), "\n") != 2 || !strings.Contains(string(log), "image/png") {
		t.Fatalf("%q %v\n%s", data, err, log)
	}
}
