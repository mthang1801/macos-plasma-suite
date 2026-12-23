package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"image"
	"image/png"
	"io"
	"net/url"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"testing"
	"time"

	"github.com/godbus/dbus/v5"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/pref"
)

type composeHarness struct {
	tr        *trial
	pr, pw    *os.File
	stageRoot string
	prefDir   string
	cancel    context.CancelFunc
	ctx       context.Context
	allow     atomic.Bool
}

func newComposeHarness(t *testing.T, state string, used int) *composeHarness {
	t.Helper()
	pr, pw, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(t.Context())
	stageRoot := filepath.Join(t.TempDir(), "island-ai")
	prefDir := t.TempDir()
	h := &composeHarness{
		pr:        pr,
		pw:        pw,
		stageRoot: stageRoot,
		prefDir:   prefDir,
		ctx:       ctx,
		cancel:    cancel,
	}
	h.allow.Store(true)
	tr := newTrial(trialView{State: state, Model: "gemini-4-hydrogen-medium", Used: used}, nil, pw, cancel, prefDir, stageRoot)
	tr.ownerCheck = func(sender dbus.Sender) bool {
		return h.allow.Load() && sender == ":1.ui"
	}
	h.tr = tr
	t.Cleanup(func() {
		cancel()
		tr.cleanupStaging()
		_ = pw.Close()
		_ = pr.Close()
	})
	return h
}

func (h *composeHarness) call(t *testing.T, req string) (string, *dbus.Error) {
	t.Helper()
	return h.tr.Dispatch(":1.ui", req)
}

func (h *composeHarness) mustCall(t *testing.T, req string) string {
	t.Helper()
	raw, derr := h.call(t, req)
	if derr != nil {
		t.Fatalf("Dispatch(%q) failed: %s", req, derr.Name)
	}
	return raw
}

func testPNG(t *testing.T, w, h int) []byte {
	t.Helper()
	var buf bytes.Buffer
	if err := png.Encode(&buf, image.NewNRGBA(image.Rect(0, 0, w, h))); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func fileURL(p string) string {
	return (&url.URL{Scheme: "file", Path: p}).String()
}

func mustWriteFile(t *testing.T, dir, name string, data []byte) string {
	t.Helper()
	p := filepath.Join(dir, name)
	if err := os.MkdirAll(filepath.Dir(p), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(p, data, 0o600); err != nil {
		t.Fatal(err)
	}
	return p
}

func readWorkerMsg(t *testing.T, r io.Reader) workerMsg {
	t.Helper()
	var msg workerMsg
	dec := json.NewDecoder(r)
	if err := dec.Decode(&msg); err != nil {
		t.Fatalf("decode workerMsg: %v", err)
	}
	return msg
}

func mustAttach(t *testing.T, h *composeHarness, paths ...string) attachReply {
	t.Helper()
	urls := make([]string, len(paths))
	for i, p := range paths {
		urls[i] = fileURL(p)
	}
	b, _ := json.Marshal(urls)
	var rep attachReply
	raw := h.mustCall(t, "attach:"+string(b))
	if err := json.Unmarshal([]byte(raw), &rep); err != nil {
		t.Fatalf("decode attachReply: %v", err)
	}
	return rep
}

func mustTurnJSON(text string, ids []string, confirm bool) string {
	b, _ := json.Marshal(struct {
		Text    string
		Items   []string
		Confirm bool
	}{Text: text, Items: ids, Confirm: confirm})
	return "turn:" + string(b)
}

func TestTurnSendsStagedBytes(t *testing.T) {
	h := newComposeHarness(t, "ready", 0)
	srcDir := t.TempDir()
	orig := []byte("original staged content")
	src := mustWriteFile(t, srcDir, "note.txt", orig)

	rep := mustAttach(t, h, src)
	if len(rep.Rejected) != 0 || len(rep.Items) != 1 {
		t.Fatalf("attach got %+v", rep)
	}
	item := rep.Items[0]
	if item.Kind != "text" || item.Name != "note.txt" || item.Bytes != len(orig) || item.Thumb != "" || item.Warn != "" {
		t.Fatalf("unexpected staged item: %+v", item)
	}

	// Overwrite then delete source file after attaching.
	if err := os.WriteFile(src, []byte("mutated after attach"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(src); err != nil {
		t.Fatal(err)
	}

	// Accept share consent first.
	h.mustCall(t, "share-accept")

	// Items-only turn (empty text) is valid.
	turnRaw := h.mustCall(t, mustTurnJSON("", []string{item.ID}, false))
	var tv trialView
	if err := json.Unmarshal([]byte(turnRaw), &tv); err != nil {
		t.Fatal(err)
	}
	if tv.State != "streaming" || tv.Used != 1 || len(tv.Items) != 0 {
		t.Fatalf("turn view = %+v", tv)
	}

	msg := readWorkerMsg(t, h.pr)
	if msg.Kind != "send" || msg.Text != "" || len(msg.Items) != 1 {
		t.Fatalf("workerMsg = %+v", msg)
	}
	if !bytes.Equal(msg.Items[0].Data, orig) || msg.Items[0].Name != "note.txt" || msg.Items[0].Kind != "text" {
		t.Fatalf("worker received wrong bytes/meta: got %q (%+v), want %q", msg.Items[0].Data, msg.Items[0].Name, orig)
	}

	// User block shows "📎 <name>".
	var page testResp
	if err := json.Unmarshal([]byte(h.mustCall(t, "poll:0:0")), &page); err != nil {
		t.Fatal(err)
	}
	if len(page.Blocks) != 1 || page.Blocks[0].Role != "user" || page.Blocks[0].Text != "📎 note.txt" {
		t.Fatalf("user blocks = %+v", page.Blocks)
	}
}

func TestTurnNeedsConsentOnce(t *testing.T) {
	h := newComposeHarness(t, "ready", 0)
	src := mustWriteFile(t, t.TempDir(), "a.txt", []byte("hello"))
	rep := mustAttach(t, h, src)
	id := rep.Items[0].ID

	if _, derr := h.call(t, mustTurnJSON("check", []string{id}, false)); derr == nil || derr.Name != "org.example.ConsentRequired" {
		t.Fatalf("got %v, want org.example.ConsentRequired", derr)
	}
	if h.tr.view.Used != 0 || len(h.tr.view.Items) != 1 {
		t.Fatalf("refusal modified state: %+v", h.tr.view)
	}

	accRaw := h.mustCall(t, "share-accept")
	var acc trialView
	if err := json.Unmarshal([]byte(accRaw), &acc); err != nil || !acc.ShareAccepted {
		t.Fatalf("share-accept = %s (%v)", accRaw, err)
	}
	loaded, err := pref.Load(h.prefDir)
	if err != nil || !loaded.ShareAccepted {
		t.Fatalf("pref not persisted: (%+v, %v)", loaded, err)
	}

	h.mustCall(t, mustTurnJSON("check", []string{id}, false))
	msg := readWorkerMsg(t, h.pr)
	if msg.Kind != "send" || len(msg.Items) != 1 {
		t.Fatalf("unexpected workerMsg: %+v", msg)
	}
	// User block shows text plus line per item.
	var page testResp
	_ = json.Unmarshal([]byte(h.mustCall(t, "poll:0:0")), &page)
	if len(page.Blocks) != 1 || page.Blocks[0].Role != "user" || page.Blocks[0].Text != "check\n📎 a.txt" {
		t.Fatalf("user block = %+v", page.Blocks)
	}

	// Complete turn 1 and attach another file; no second consent needed.
	if !h.tr.event(trialEvent{Kind: "done"}) {
		t.Fatal("done rejected")
	}
	src2 := mustWriteFile(t, t.TempDir(), "b.txt", []byte("second"))
	rep2 := mustAttach(t, h, src2)
	h.mustCall(t, mustTurnJSON("again", []string{rep2.Items[0].ID}, false))
	msg2 := readWorkerMsg(t, h.pr)
	if msg2.Kind != "send" || msg2.Text != "again" || len(msg2.Items) != 1 {
		t.Fatalf("unexpected second workerMsg: %+v", msg2)
	}
}

func TestSecretNeedsConfirmEachTime(t *testing.T) {
	h := newComposeHarness(t, "ready", 0)
	h.mustCall(t, "share-accept")
	secretSrc := mustWriteFile(t, t.TempDir(), "cfg.txt", []byte(`password = "super-secret-value"`))

	rep := mustAttach(t, h, secretSrc)
	if len(rep.Items) != 1 || rep.Items[0].Warn != "secret" {
		t.Fatalf("expected secret warning, got %+v", rep)
	}
	id1 := rep.Items[0].ID
	if _, derr := h.call(t, mustTurnJSON("check", []string{id1}, false)); derr == nil || derr.Name != "org.example.SecretWarning" {
		t.Fatalf("first secret without confirm: got %v, want org.example.SecretWarning", derr)
	}
	h.mustCall(t, mustTurnJSON("check", []string{id1}, true))
	_ = readWorkerMsg(t, h.pr)
	if !h.tr.event(trialEvent{Kind: "done"}) {
		t.Fatal("done rejected")
	}

	// Confirm is NOT remembered for the next secret turn.
	rep2 := mustAttach(t, h, secretSrc)
	id2 := rep2.Items[0].ID
	if _, derr := h.call(t, mustTurnJSON("check2", []string{id2}, false)); derr == nil || derr.Name != "org.example.SecretWarning" {
		t.Fatalf("second secret without confirm: got %v, want org.example.SecretWarning", derr)
	}
	h.mustCall(t, mustTurnJSON("check2", []string{id2}, true))
	msg := readWorkerMsg(t, h.pr)
	if msg.Kind != "send" || len(msg.Items) != 1 {
		t.Fatalf("unexpected workerMsg: %+v", msg)
	}
}

func TestTurnRejectsChangedItems(t *testing.T) {
	h := newComposeHarness(t, "ready", 0)
	dir := t.TempDir()
	f1 := mustWriteFile(t, dir, "one.txt", []byte(`password = "secret12345"`))
	f2 := mustWriteFile(t, dir, "two.txt", []byte("two"))
	rep := mustAttach(t, h, f1, f2)
	id1, id2 := rep.Items[0].ID, rep.Items[1].ID

	// Exact order of checks: state/budget > text > items > consent > secret.
	// Wrong items with empty text and empty Items fails text check first (InvalidTurn).
	if _, derr := h.call(t, mustTurnJSON("", []string{}, false)); derr == nil || derr.Name != "org.example.InvalidTurn" {
		t.Fatalf("empty text+items: got %v, want InvalidTurn", derr)
	}
	// Oversized text fails text check before items/consent/secret.
	if _, derr := h.call(t, mustTurnJSON(strings.Repeat("x", 4097), []string{"wrong"}, false)); derr == nil || derr.Name != "org.example.InvalidTurn" {
		t.Fatalf("oversized text: got %v, want InvalidTurn", derr)
	}
	// Wrong item order/set fails ItemsChanged before ConsentRequired and SecretWarning.
	for _, tc := range []struct {
		name string
		ids  []string
	}{
		{"reversed order", []string{id2, id1}},
		{"missing one", []string{id1}},
		{"extra id", []string{id1, id2, "extra"}},
		{"unknown id", []string{"unknown", id2}},
		{"empty ids", []string{}},
	} {
		if _, derr := h.call(t, mustTurnJSON("ok", tc.ids, false)); derr == nil || derr.Name != "org.example.ItemsChanged" {
			t.Errorf("%s: got %v, want org.example.ItemsChanged", tc.name, derr)
		}
	}
	// Matching items fail ConsentRequired before SecretWarning.
	if _, derr := h.call(t, mustTurnJSON("ok", []string{id1, id2}, false)); derr == nil || derr.Name != "org.example.ConsentRequired" {
		t.Fatalf("before consent: got %v, want org.example.ConsentRequired", derr)
	}
	// After consent, fails SecretWarning.
	h.mustCall(t, "share-accept")
	if _, derr := h.call(t, mustTurnJSON("ok", []string{id1, id2}, false)); derr == nil || derr.Name != "org.example.SecretWarning" {
		t.Fatalf("after consent: got %v, want org.example.SecretWarning", derr)
	}
	// Wrong state fails state/budget before text/items.
	h.tr.mu.Lock()
	h.tr.view.State = "streaming"
	h.tr.mu.Unlock()
	if _, derr := h.call(t, mustTurnJSON(strings.Repeat("x", 4097), []string{"wrong"}, false)); derr == nil || derr.Name != "org.example.InvalidTurn" {
		t.Fatalf("wrong state: got %v, want InvalidTurn", derr)
	}
}

func TestTextOnlyTurnNeedsNoConsent(t *testing.T) {
	h := newComposeHarness(t, "ready", 0)
	h.mustCall(t, mustTurnJSON("Xin chào", nil, false))
	msg := readWorkerMsg(t, h.pr)
	if msg.Kind != "send" || msg.Text != "Xin chào" || len(msg.Items) != 0 {
		t.Fatalf("turn text-only workerMsg = %+v", msg)
	}
	if !h.tr.event(trialEvent{Kind: "done"}) {
		t.Fatal("done rejected")
	}

	// send:<text> still works when nothing is staged.
	h.mustCall(t, "send:Tiếp theo")
	msg2 := readWorkerMsg(t, h.pr)
	if msg2.Kind != "send" || msg2.Text != "Tiếp theo" || len(msg2.Items) != 0 {
		t.Fatalf("send: workerMsg = %+v", msg2)
	}
	if !h.tr.event(trialEvent{Kind: "done"}) {
		t.Fatal("done rejected")
	}

	// send:<text> refuses with ItemsChanged when something is staged.
	src := mustWriteFile(t, t.TempDir(), "x.txt", []byte("hi"))
	mustAttach(t, h, src)
	if _, derr := h.call(t, "send:hello"); derr == nil || derr.Name != "org.example.ItemsChanged" {
		t.Fatalf("send: with staged item got %v, want org.example.ItemsChanged", derr)
	}
}

func TestItemsClearOnlyAfterAccepted(t *testing.T) {
	h := newComposeHarness(t, "ready", 0)
	imgPath := mustWriteFile(t, t.TempDir(), "pic.png", testPNG(t, 8, 8))
	secPath := mustWriteFile(t, t.TempDir(), "sec.txt", []byte(`api_key = "abcd1234efgh5678"`))
	rep := mustAttach(t, h, imgPath, secPath)
	ids := []string{rep.Items[0].ID, rep.Items[1].ID}
	thumbPath, ok := parseFileURL(rep.Items[0].Thumb)
	if !ok {
		t.Fatalf("invalid thumb URL: %q", rep.Items[0].Thumb)
	}

	// 1. Text error
	_, _ = h.call(t, mustTurnJSON(strings.Repeat("x", 4097), ids, false))
	// 2. ItemsChanged
	_, _ = h.call(t, mustTurnJSON("ok", []string{ids[1], ids[0]}, false))
	// 3. ConsentRequired
	_, _ = h.call(t, mustTurnJSON("ok", ids, false))
	h.mustCall(t, "share-accept")
	// 4. SecretWarning
	_, _ = h.call(t, mustTurnJSON("ok", ids, false))

	var page testResp
	_ = json.Unmarshal([]byte(h.mustCall(t, "poll:0:0")), &page)
	if page.Used != 0 || page.State != "ready" {
		t.Fatalf("refusals altered state/used: %+v", page)
	}
	if _, err := os.Stat(thumbPath); err != nil {
		t.Fatalf("thumb removed after refusal: %v", err)
	}
	h.tr.mu.Lock()
	count := len(h.tr.view.Items)
	h.tr.mu.Unlock()
	if count != 2 {
		t.Fatalf("staged items lost after refusals: got %d, want 2", count)
	}

	// Accepting clears items and removes thumb.
	h.mustCall(t, mustTurnJSON("ok", ids, true))
	_ = readWorkerMsg(t, h.pr)
	h.tr.mu.Lock()
	count = len(h.tr.view.Items)
	h.tr.mu.Unlock()
	if count != 0 {
		t.Fatalf("staged items not cleared after accept: %d", count)
	}
	if _, err := os.Stat(thumbPath); !os.IsNotExist(err) {
		t.Fatalf("thumb still exists after accept: %v", err)
	}
}

type capturePrompter struct {
	mu       sync.Mutex
	turns    []acp.Turn
	started  chan struct{}
	release  chan struct{}
	canceled atomic.Bool
}

func (p *capturePrompter) Prompt(_ context.Context, turn acp.Turn) error {
	p.mu.Lock()
	p.turns = append(p.turns, turn)
	p.mu.Unlock()
	if p.started != nil {
		select {
		case p.started <- struct{}{}:
		default:
		}
	}
	if turn.Cancel != nil && p.release != nil {
		select {
		case <-turn.Cancel:
			p.canceled.Store(true)
			return acp.ErrCancelled
		case <-p.release:
		}
	}
	if turn.Delta != nil {
		return turn.Delta("ok")
	}
	return nil
}

func TestWorkerReadsLargeTurn(t *testing.T) {
	// 20 MiB raw across two 10 MiB PDFs base64-encodes to ~26.7 MiB JSON line.
	pdf1 := make([]byte, 10<<20)
	pdf2 := make([]byte, 10<<20)
	copy(pdf1, "%PDF-1.4\n")
	copy(pdf2, "%PDF-1.4\n")
	pdf1[len(pdf1)-1] = 0x5A
	pdf2[len(pdf2)-1] = 0xA5

	pr, pw, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	defer pr.Close()

	capClient := &capturePrompter{}
	var out bytes.Buffer
	done := make(chan error, 1)
	go func() {
		done <- dialog(t.Context(), pr, &out, 0, func(ctx context.Context, send func(prompter) error) error {
			return send(capClient)
		})
	}()

	msg := workerMsg{
		Kind: "send",
		Text: "large",
		Items: []acp.Attachment{
			{Kind: "pdf", Name: "a.pdf", MIME: "application/pdf", Data: pdf1},
			{Kind: "pdf", Name: "b.pdf", MIME: "application/pdf", Data: pdf2},
		},
	}
	if err := json.NewEncoder(pw).Encode(msg); err != nil {
		t.Fatalf("encode large workerMsg: %v", err)
	}
	_ = pw.Close()

	if err := <-done; err != nil {
		t.Fatalf("dialog failed on 20 MiB turn: %v", err)
	}
	capClient.mu.Lock()
	defer capClient.mu.Unlock()
	if len(capClient.turns) != 1 || !capClient.turns[0].Share || len(capClient.turns[0].Attachments) != 2 {
		t.Fatalf("unexpected turns: %d", len(capClient.turns))
	}
	if !bytes.Equal(capClient.turns[0].Attachments[0].Data, pdf1) || !bytes.Equal(capClient.turns[0].Attachments[1].Data, pdf2) {
		t.Fatal("20 MiB attachment bytes corrupted across pipe")
	}

	// Verify control reader sees cancel while Prompt runs and rejects >1 queued message.
	t.Run("cancel while running and queue bound", func(t *testing.T) {
		r, w, err := os.Pipe()
		if err != nil {
			t.Fatal(err)
		}
		defer r.Close()
		defer w.Close()
		p := &capturePrompter{started: make(chan struct{}, 1), release: make(chan struct{})}
		var ev bytes.Buffer
		ch := make(chan error, 1)
		go func() {
			ch <- dialog(t.Context(), r, &ev, 0, func(ctx context.Context, send func(prompter) error) error {
				return send(p)
			})
		}()
		if err := json.NewEncoder(w).Encode(workerMsg{Kind: "send", Text: "slow"}); err != nil {
			t.Fatal(err)
		}
		<-p.started
		if err := json.NewEncoder(w).Encode(workerMsg{Kind: "cancel"}); err != nil {
			t.Fatal(err)
		}
		// Queue overflow: two non-cancel messages while Prompt runs.
		p2 := &capturePrompter{started: make(chan struct{}, 1), release: make(chan struct{})}
		r2, w2, err := os.Pipe()
		if err != nil {
			t.Fatal(err)
		}
		defer r2.Close()
		ch2 := make(chan error, 1)
		go func() {
			ch2 <- dialog(t.Context(), r2, io.Discard, 0, func(ctx context.Context, send func(prompter) error) error {
				return send(p2)
			})
		}()
		_ = json.NewEncoder(w2).Encode(workerMsg{Kind: "send", Text: "one"})
		<-p2.started
		_ = json.NewEncoder(w2).Encode(workerMsg{Kind: "send", Text: "two"})
		_ = json.NewEncoder(w2).Encode(workerMsg{Kind: "send", Text: "three"})
		_ = w2.Close()
		if err := <-ch2; err != acp.ErrDenied {
			t.Fatalf("queue overflow: got %v, want ErrDenied", err)
		}
		_ = w.Close()
		if err := <-ch; err != nil {
			t.Fatalf("cancel dialog: %v", err)
		}
		if !p.canceled.Load() || !strings.Contains(ev.String(), `"cancelled"`) {
			t.Fatalf("cancel event missing: canceled=%t out=%q", p.canceled.Load(), ev.String())
		}
	})
}

func TestStagingIsPrivateAndRemoved(t *testing.T) {
	stageRoot := filepath.Join(t.TempDir(), "island-ai")
	if err := os.MkdirAll(stageRoot, 0o700); err != nil {
		t.Fatal(err)
	}
	// Leftover containing only *.png belongs to this uid => removed.
	staleOnlyPNG := filepath.Join(stageRoot, "STALEONLYPNG")
	if err := os.Mkdir(staleOnlyPNG, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(staleOnlyPNG, "old.png"), []byte("x"), 0o600); err != nil {
		t.Fatal(err)
	}
	// Leftover containing a non-png file => NOT removed.
	staleOther := filepath.Join(stageRoot, "STALEOTHER")
	if err := os.Mkdir(staleOther, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(staleOther, "keep.txt"), []byte("x"), 0o600); err != nil {
		t.Fatal(err)
	}
	// Leftover containing a subdirectory => NOT removed.
	staleSubdir := filepath.Join(stageRoot, "STALESUBDIR")
	if err := os.MkdirAll(filepath.Join(staleSubdir, "sub"), 0o700); err != nil {
		t.Fatal(err)
	}

	pr, pw, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	defer pr.Close()
	defer pw.Close()
	_, cancel := context.WithCancel(t.Context())
	defer cancel()
	tr := newTrial(trialView{State: "ready", Model: "gemini-4-hydrogen-medium"}, nil, pw, cancel, t.TempDir(), stageRoot)
	tr.ownerCheck = func(sender dbus.Sender) bool { return sender == ":1.ui" }

	// Those pictures may belong to a running broker until this one owns the name.
	if _, err := os.Stat(staleOnlyPNG); err != nil {
		t.Fatalf("removed before the bus name was ours: %v", err)
	}
	cleanStaleStaging(stageRoot)
	if _, err := os.Stat(staleOnlyPNG); !os.IsNotExist(err) {
		t.Fatalf("stale png-only dir was not removed: %v", err)
	}
	if _, err := os.Stat(staleOther); err != nil {
		t.Fatalf("stale dir with non-png was wrongly removed: %v", err)
	}
	if _, err := os.Stat(staleSubdir); err != nil {
		t.Fatalf("stale dir with subdir was wrongly removed: %v", err)
	}

	// Attach an image and check ID randomness, directory mode 0700, file mode 0600, and only thumbs on disk.
	imgPath := mustWriteFile(t, t.TempDir(), "secret-name.png", testPNG(t, 12, 12))
	b, _ := json.Marshal([]string{fileURL(imgPath)})
	raw, derr := tr.Dispatch(":1.ui", "attach:"+string(b))
	if derr != nil {
		t.Fatal(derr.Name)
	}
	var rep attachReply
	if err := json.Unmarshal([]byte(raw), &rep); err != nil || len(rep.Items) != 1 {
		t.Fatalf("attach: %s (%v)", raw, err)
	}
	it := rep.Items[0]
	if strings.Contains(strings.ToLower(it.ID), "secret") || len(it.ID) < 20 {
		t.Fatalf("ID not random: %q", it.ID)
	}
	thumbPath, ok := parseFileURL(it.Thumb)
	if !ok || filepath.Base(thumbPath) != it.ID+".png" {
		t.Fatalf("bad thumb URL: %q", it.Thumb)
	}
	stageDir := filepath.Dir(thumbPath)
	if filepath.Dir(stageDir) != stageRoot {
		t.Fatalf("stageDir %q not inside %q", stageDir, stageRoot)
	}
	dfi, err := os.Stat(stageDir)
	if err != nil || dfi.Mode().Perm() != 0o700 {
		t.Fatalf("stageDir mode: %v %#o", err, dfi.Mode().Perm())
	}
	ffi, err := os.Stat(thumbPath)
	if err != nil || ffi.Mode().Perm() != 0o600 {
		t.Fatalf("thumb mode: %v %#o", err, ffi.Mode().Perm())
	}
	entries, err := os.ReadDir(stageDir)
	if err != nil || len(entries) != 1 || entries[0].Name() != it.ID+".png" {
		t.Fatalf("unexpected files in stageDir: %v (%v)", entries, err)
	}

	// Gone after logout.
	if _, derr := tr.Dispatch(":1.ui", "logout"); derr != nil {
		t.Fatal(derr.Name)
	}
	if _, err := os.Stat(stageDir); !os.IsNotExist(err) {
		t.Fatalf("stageDir still present after logout: %v", err)
	}

	// Gone after worker failure.
	tr2 := newTrial(trialView{State: "ready", Model: "gemini-4-hydrogen-medium"}, nil, pw, cancel, t.TempDir(), stageRoot)
	tr2.ownerCheck = func(sender dbus.Sender) bool { return sender == ":1.ui" }
	raw2, derr := tr2.Dispatch(":1.ui", "attach:"+string(b))
	if derr != nil {
		t.Fatal(derr.Name)
	}
	var rep2 attachReply
	_ = json.Unmarshal([]byte(raw2), &rep2)
	tp2, _ := parseFileURL(rep2.Items[0].Thumb)
	tr2.failSession("transport")
	if _, err := os.Stat(filepath.Dir(tp2)); !os.IsNotExist(err) {
		t.Fatalf("stageDir still present after worker failure: %v", err)
	}

	// Gone after stop (session cancel).
	tr3 := newTrial(trialView{State: "ready", Model: "gemini-4-hydrogen-medium"}, nil, pw, cancel, t.TempDir(), stageRoot)
	tr3.ownerCheck = func(sender dbus.Sender) bool { return sender == ":1.ui" }
	raw3, derr := tr3.Dispatch(":1.ui", "attach:"+string(b))
	if derr != nil {
		t.Fatal(derr.Name)
	}
	var rep3 attachReply
	_ = json.Unmarshal([]byte(raw3), &rep3)
	tp3, _ := parseFileURL(rep3.Items[0].Thumb)
	if _, derr := tr3.Dispatch(":1.ui", "stop"); derr != nil {
		t.Fatal(derr.Name)
	}
	if _, err := os.Stat(filepath.Dir(tp3)); !os.IsNotExist(err) {
		t.Fatalf("stageDir still present after stop: %v", err)
	}
}

func TestPageBudgetWithItems(t *testing.T) {
	h := newComposeHarness(t, "ready", 0)
	dir := t.TempDir()
	var paths []string
	// Use 255-byte names including characters JSON escapes as \u003c (<) to stress worst case.
	for i := range 5 {
		prefix := strings.Repeat("<", 250)
		name := prefix + string(rune('a'+i)) + ".txt"
		paths = append(paths, mustWriteFile(t, dir, name, []byte("ok")))
	}
	rep := mustAttach(t, h, paths...)
	if len(rep.Items) != 5 {
		t.Fatalf("expected 5 staged items, got %+v", rep)
	}

	// Populate blocks and preview delta to worst-case escaping too.
	h.tr.mu.Lock()
	h.tr.view.State = "streaming"
	for range 20 {
		h.tr.panel.appendMessage("assistant", "text", strings.Repeat("<", 4096), "")
	}
	h.tr.panel.appendPreview(strings.Repeat("<", 4096))
	h.tr.mu.Unlock()

	cur := "0:0"
	for pages := 0; pages < 256; pages++ {
		raw := h.mustCall(t, "poll:"+cur)
		if len(raw) > 32<<10 {
			t.Fatalf("page %d exceeds 32 KiB: %d bytes", pages, len(raw))
		}
		var p struct {
			Next string
			More bool
		}
		if err := json.Unmarshal([]byte(raw), &p); err != nil {
			t.Fatal(err)
		}
		if !p.More {
			return
		}
		if p.Next == cur {
			t.Fatalf("cursor stalled at %q", cur)
		}
		cur = p.Next
	}
	t.Fatal("pagination did not terminate")
}

func TestAttachValidationAndStates(t *testing.T) {
	h := newComposeHarness(t, "ready", 0)
	dir := t.TempDir()
	txt := mustWriteFile(t, dir, "ok.txt", []byte("hello"))
	fifo := filepath.Join(dir, "pipe.txt")
	if err := syscall.Mkfifo(fifo, 0o600); err != nil {
		t.Fatal(err)
	}
	elf := mustWriteFile(t, dir, "bad.md", []byte("\x7fELF\x02\x01\x01\x00"))
	big := mustWriteFile(t, dir, "big.txt", bytes.Repeat([]byte("a"), 262145))

	// Invalid URL list (>20 or bad format).
	many := make([]string, 21)
	for i := range many {
		many[i] = fileURL(txt)
	}
	manyJSON, _ := json.Marshal(many)
	if _, derr := h.call(t, "attach:"+string(manyJSON)); derr == nil || derr.Name != "org.example.InvalidAction" {
		t.Fatalf("21 URLs: got %v, want InvalidAction", derr)
	}

	// Host localhost is accepted; foreign host, non-file scheme, relative path, bad percent-escape rejected.
	localURL := "file://localhost" + (&url.URL{Path: txt}).EscapedPath()
	urls := []string{
		localURL,
		"file://evil.example/etc/passwd",
		"http://localhost/a.txt",
		"/tmp/not-a-url.txt",
		"file:///tmp/%ZZ.txt",
		fileURL(fifo),
		fileURL(elf),
		fileURL(big),
	}
	rawList, _ := json.Marshal(urls)
	var rep attachReply
	if err := json.Unmarshal([]byte(h.mustCall(t, "attach:"+string(rawList))), &rep); err != nil {
		t.Fatal(err)
	}
	if len(rep.Items) != 1 || rep.Items[0].Name != "ok.txt" {
		t.Fatalf("expected only localhost ok.txt staged, got %+v", rep.Items)
	}
	reasons := map[string]string{}
	for _, r := range rep.Rejected {
		reasons[r.Name] = r.Reason
	}
	if reasons["pipe.txt"] != "unreadable" || reasons["bad.md"] != "type" || reasons["big.txt"] != "text-size" {
		t.Fatalf("unexpected rejected reasons: %+v", rep.Rejected)
	}

	// Count limit at 5 items.
	five := []string{txt, txt, txt, txt, txt}
	repCount := mustAttach(t, h, five...)
	if len(repCount.Items) != 5 || len(repCount.Rejected) != 1 || repCount.Rejected[0].Reason != "count" {
		t.Fatalf("count limit: %+v", repCount)
	}

	// Allowed in ready, streaming, interrupted; rejected in login, connecting, failed, limit, closed.
	for _, st := range []string{"ready", "streaming", "interrupted"} {
		hs := newComposeHarness(t, st, 0)
		r := mustAttach(t, hs, txt)
		if len(r.Items) != 1 {
			t.Fatalf("state %s should allow attach, got %+v", st, r)
		}
	}
	for _, st := range []string{"login", "connecting", "failed", "limit", "closed"} {
		hs := newComposeHarness(t, st, 0)
		b, _ := json.Marshal([]string{fileURL(txt)})
		if _, derr := hs.call(t, "attach:"+string(b)); derr == nil || derr.Name != "org.example.InvalidAction" {
			t.Fatalf("state %s should reject attach, got %v", st, derr)
		}
	}
}

func TestPasteAndMentionAndFolders(t *testing.T) {
	h := newComposeHarness(t, "ready", 0)
	// Inject paste command returning valid PNG.
	pngBytes := testPNG(t, 6, 6)
	h.tr.pasteCmd = func(ctx context.Context) ([]byte, error) {
		return pngBytes, nil
	}
	var pr attachReply
	if err := json.Unmarshal([]byte(h.mustCall(t, "paste")), &pr); err != nil {
		t.Fatal(err)
	}
	if len(pr.Items) != 1 || pr.Items[0].Kind != "image" || pr.Items[0].Thumb == "" {
		t.Fatalf("paste got %+v", pr)
	}

	// Folders with duplicate names fill Parent; unique name leaves Parent empty.
	root := t.TempDir()
	d1 := filepath.Join(root, "work", "docs")
	d2 := filepath.Join(root, "personal", "docs")
	d3 := filepath.Join(root, "notes")
	mustWriteFile(t, d1, "alpha.txt", []byte("from work"))
	mustWriteFile(t, d2, "beta.txt", []byte("from personal"))
	mustWriteFile(t, d3, "gamma.txt", []byte("from notes"))

	var fr folderReply
	_ = json.Unmarshal([]byte(h.mustCall(t, "folder-add:"+fileURL(d1))), &fr)
	if len(fr.Folders) != 1 || fr.Folders[0].Name != "docs" || fr.Folders[0].Parent != "" {
		t.Fatalf("single folder: %+v", fr.Folders)
	}
	raw2 := h.mustCall(t, "folder-add:"+fileURL(d2))
	if strings.Contains(raw2, root) {
		t.Fatalf("folder path leaked in reply: %s", raw2)
	}
	fr = folderReply{}
	_ = json.Unmarshal([]byte(raw2), &fr)
	if len(fr.Folders) != 2 || fr.Folders[0].Parent != "work" || fr.Folders[1].Parent != "personal" {
		t.Fatalf("duplicate folder names should fill Parent: %+v", fr.Folders)
	}
	fr = folderReply{}
	_ = json.Unmarshal([]byte(h.mustCall(t, "folder-add:"+fileURL(d3))), &fr)
	if len(fr.Folders) != 3 || fr.Folders[2].Parent != "" {
		t.Fatalf("unique folder should have empty Parent: %+v", fr.Folders)
	}

	// find: and mention:
	var findRep findReply
	_ = json.Unmarshal([]byte(h.mustCall(t, "find:alpha")), &findRep)
	if len(findRep.Matches) != 1 || findRep.Matches[0].Name != "alpha.txt" {
		t.Fatalf("find alpha: %+v", findRep)
	}
	mb, _ := json.Marshal(findRep.Matches[0])
	var mr attachReply
	_ = json.Unmarshal([]byte(h.mustCall(t, "mention:"+string(mb))), &mr)
	if len(mr.Rejected) != 0 || len(mr.Items) != 2 {
		t.Fatalf("mention got %+v", mr)
	}

	// Missing folder in pref is dropped from live set but kept in file.
	missingDir := filepath.Join(root, "gone")
	pdir := t.TempDir()
	initialPref := pref.Pref{Folders: []string{d1, missingDir}}
	if err := initialPref.Save(pdir); err != nil {
		t.Fatal(err)
	}
	pr2, pw2, _ := os.Pipe()
	defer pr2.Close()
	defer pw2.Close()
	_, cancel := context.WithCancel(t.Context())
	defer cancel()
	tr2 := newTrial(trialView{State: "ready", Model: "gemini-4-hydrogen-medium"}, nil, pw2, cancel, pdir, filepath.Join(t.TempDir(), "island-ai"))
	tr2.ownerCheck = func(sender dbus.Sender) bool { return sender == ":1.ui" }
	defer tr2.cleanupStaging()
	if got := tr2.folders.List(); len(got) != 1 || got[0].Name != "docs" {
		t.Fatalf("expected only existing folder live, got %+v", got)
	}
	if _, derr := tr2.Dispatch(":1.ui", "share-accept"); derr != nil {
		t.Fatal(derr.Name)
	}
	saved, err := pref.Load(pdir)
	if err != nil {
		t.Fatal(err)
	}
	if !reflect.DeepEqual(saved.Folders, []string{d1, missingDir}) {
		t.Fatalf("missing folder dropped from pref file: %+v", saved.Folders)
	}
}

func TestCancelVerbAndEvent(t *testing.T) {
	h := newComposeHarness(t, "ready", 0)
	// Outside streaming, cancel is a no-op reply.
	for _, st := range []string{"login", "connecting", "ready", "interrupted", "limit", "failed", "closed"} {
		hs := newComposeHarness(t, st, 0)
		raw := hs.mustCall(t, "cancel")
		var tv trialView
		if err := json.Unmarshal([]byte(raw), &tv); err != nil || tv.State != st {
			t.Fatalf("cancel in %s changed state: %s (%v)", st, raw, err)
		}
	}

	h.mustCall(t, "send:hello")
	_ = readWorkerMsg(t, h.pr)
	if !h.tr.event(trialEvent{Kind: "delta", Value: "một phần"}) {
		t.Fatal("delta rejected")
	}
	h.mustCall(t, "cancel")
	msg := readWorkerMsg(t, h.pr)
	if msg.Kind != "cancel" {
		t.Fatalf("expected cancel workerMsg, got %+v", msg)
	}
	if !h.tr.event(trialEvent{Kind: "cancelled"}) {
		t.Fatal("cancelled event rejected")
	}
	var page chatReply
	_ = json.Unmarshal([]byte(h.mustCall(t, "poll:0:0")), &page)
	if page.State != "ready" || page.Used != 1 {
		t.Fatalf("after cancel: %+v", page)
	}
	foundPartial, foundNotice := false, false
	for _, b := range page.Blocks {
		if b.Role == "assistant" && strings.Contains(b.Text, "một phần") {
			foundPartial = true
			if b.Status != "stopped" || b.Message != 0 {
				t.Fatalf("stopped unsaved block status=%q message=%d, want stopped/0: %+v", b.Status, b.Message, page.Blocks)
			}
		}
		if b.Role == "notice" && b.Text == "[Đã dừng.]" {
			foundNotice = true
		}
	}
	if !foundPartial || foundNotice {
		t.Fatalf("expected partial with Status=stopped and no [Đã dừng.] notice, got %+v", page.Blocks)
	}

	// Cancel on turn 5 ends in state limit.
	h5 := newComposeHarness(t, "ready", 4)
	h5.mustCall(t, "send:last")
	_ = readWorkerMsg(t, h5.pr)
	if !h5.tr.event(trialEvent{Kind: "cancelled"}) {
		t.Fatal("cancelled on turn 5 rejected")
	}
	if h5.tr.view.State != "limit" || h5.tr.view.Used != 5 {
		t.Fatalf("turn 5 cancel view = %+v", h5.tr.view)
	}
}

func TestOwnerCheckAndConcurrentAttachRace(t *testing.T) {
	h := newComposeHarness(t, "ready", 0)
	h.allow.Store(false)
	verbs := []string{
		`attach:["file:///tmp/a"]`,
		`mention:{"Folder":"x","Rel":"a.txt"}`,
		`paste`,
		`detach:abc`,
		`find:q`,
		`folder-add:file:///tmp`,
		`folder-remove:abc`,
		`share-accept`,
		`turn:{"Text":"hi","Items":[],"Confirm":false}`,
		`cancel`,
	}
	for _, v := range verbs {
		if _, derr := h.call(t, v); derr == nil || derr.Name != "org.freedesktop.DBus.Error.AccessDenied" {
			t.Errorf("verb %q bypassed owner check: %v", v, derr)
		}
	}

	// Concurrent attach while polling and changing state (verified with -race).
	h.allow.Store(true)
	img := mustWriteFile(t, t.TempDir(), "r.png", testPNG(t, 32, 32))
	b, _ := json.Marshal([]string{fileURL(img)})
	var wg sync.WaitGroup
	for range 8 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			_, _ = h.call(t, "attach:"+string(b))
		}()
	}
	wg.Add(1)
	go func() {
		defer wg.Done()
		for range 10 {
			_, _ = h.call(t, "poll:0:0")
		}
	}()
	time.Sleep(time.Millisecond)
	_, _ = h.call(t, "logout")
	wg.Wait()

	// After logout, no items may remain staged and no staging dir may remain.
	h.tr.mu.Lock()
	left := len(h.tr.view.Items)
	h.tr.mu.Unlock()
	if left != 0 {
		t.Fatalf("items leaked after concurrent logout: %d", left)
	}
	entries, err := os.ReadDir(h.stageRoot)
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		t.Fatal(err)
	}
	for _, e := range entries {
		t.Fatalf("leftover staging entry after logout: %s", e.Name())
	}
}
