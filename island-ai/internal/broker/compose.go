package broker

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"net/url"
	"os"
	"os/exec"
	"path"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"syscall"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/godbus/dbus/v5"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/attach"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/folders"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/pref"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/voice"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/worker"
)

const (
	maxTurnBytes  = 20 << 20
	maxAttachURLs = 20
	maxPasteBytes = 25 << 20
	pasteTimeout  = 2 * time.Second
	findTimeout   = 5 * time.Second
	maxQueryBytes = 4096
	maxNameBytes  = 255
	stageDirName  = "island-ai"
)

// Serialize image decoding across the whole process.
var imageDecodeMu sync.Mutex

type stagedItem struct {
	ID, Kind, Name, Warn, Thumb string
	Bytes                       int
	Seconds                     float64 `json:",omitempty"`
}

type internalStaged struct {
	meta      stagedItem
	att       acp.Attachment
	thumbPath string
}

type rejectedItem struct {
	Name, Reason string
}

type attachReply struct {
	trialView
	Rejected []rejectedItem
}

type findReply struct {
	trialView
	Folders []folderItem
	Matches []folders.Match
	Partial bool
}

type folderItem struct {
	ID, Name, Parent string
}

type folderReply struct {
	trialView
	Folders []folderItem
}

func newBroker(view trialView, bus *dbus.Conn, pipe *os.File, cancel context.CancelFunc, prefDir, stageRoot string) *Broker {
	if view.Items == nil {
		view.Items = []stagedItem{}
	}
	if stageRoot == "" {
		stageRoot = defaultStageRoot()
	}
	voiceCtx, voiceCancel := context.WithCancel(context.Background())
	t := &Broker{
		view:        view,
		bus:         bus,
		pipe:        pipe,
		cancel:      cancel,
		prefDir:     prefDir,
		stageRoot:   stageRoot,
		folderPaths: map[string]string{},
		voiceCtx:    voiceCtx,
		voiceCancel: voiceCancel,
		recorder:    voice.New(voice.RecordCmd, voice.PlayCmd),
		dumpCmd:     voice.DumpCmd,
	}
	if prefDir != "" {
		p, _ := pref.Load(prefDir)
		t.pref = p
		t.view.ShareAccepted = p.ShareAccepted
		for _, fp := range p.Folders {
			if id, err := t.addFolderLockedFree(fp); err == nil && id != "" {
				t.folderPaths[id] = fp
			}
		}
	}
	return t
}

func defaultStageRoot() string {
	rt := os.Getenv("XDG_RUNTIME_DIR")
	if rt == "" || !filepath.IsAbs(rt) {
		return ""
	}
	return filepath.Join(rt, stageDirName)
}

func composeAllowedState(state string) bool {
	return state == "ready" || state == "streaming" || state == "interrupted" || state == "idle"
}

func (t *Broker) checkOwner(sender dbus.Sender) bool {
	if t.ownerCheck != nil {
		return t.ownerCheck(sender)
	}
	if t.bus == nil {
		return false
	}
	var owner string
	return t.bus.BusObject().Call("org.freedesktop.DBus.GetNameOwner", 0, "org.kde.plasmashell").Store(&owner) == nil && owner == string(sender)
}

// copyView returns a shallow copy with an independent Items slice and omits catalog slices. Caller must hold t.mu.
func (t *Broker) copyView() trialView {
	v := t.view
	v.ChatView = t.chatViewLocked()
	items := make([]stagedItem, len(v.Items))
	copy(items, v.Items)
	v.Items = items
	v.Models = nil
	v.Efforts = nil
	v.Audio = t.hasAudioCap
	if v.Recording != nil && t.recDone != nil {
		st := t.recorder.Status()
		v.Recording = &recView{Seconds: st.Seconds, Level: st.Level}
	}
	if v.Playing != "" && !t.recorder.Playing() {
		v.Playing = ""
	}
	return v
}

func (t *Broker) snapshotView() trialView {
	t.mu.Lock()
	defer t.mu.Unlock()
	return t.copyView()
}

func (t *Broker) rebuildItemsLocked() {
	if len(t.staged) == 0 {
		t.view.Items = []stagedItem{}
		return
	}
	items := make([]stagedItem, len(t.staged))
	for i, s := range t.staged {
		items[i] = s.meta
	}
	t.view.Items = items
}

func (t *Broker) stageLocked(readTok uint64, item internalStaged) {
	if t.editing != nil && readTok <= t.asideThrough {
		t.aside = append(t.aside, item)
		return
	}
	t.staged = append(t.staged, item)
	t.rebuildItemsLocked()
}

// Files put aside still need their slots when the edit ends.
func (t *Broker) draftCountLocked(chat string) int {
	if chat == t.chat {
		return len(t.staged) + len(t.aside)
	}
	return len(t.drafts[chat])
}

func (t *Broker) beginReadLocked(chat string) uint64 {
	t.readSeq++
	tok := t.readSeq
	if t.reads == nil {
		t.reads = map[uint64]string{}
	}
	t.reads[tok] = chat
	return tok
}

func (t *Broker) hasReadLocked(tok uint64) bool {
	_, ok := t.reads[tok]
	return ok
}

func (t *Broker) endReadLocked(tok uint64) {
	t.touchLocked() // an attachment or a recording was at work until now
	delete(t.reads, tok)
	if len(t.reads) == 0 {
		t.reads = nil
	}
}

func (t *Broker) endRead(tok uint64) {
	t.mu.Lock()
	t.endReadLocked(tok)
	t.mu.Unlock()
}

// dropReadsLocked removes in-flight read tokens for conversations being deleted.
// New-chat reads ("") survive delete-all. If the delete then fails for a
// conversation, its dropped reads are lost while its draft stays.
func (t *Broker) dropReadsLocked(ids []string, deleteAll bool) {
	for tok, chat := range t.reads {
		if chat != "" && (deleteAll || slices.Contains(ids, chat)) {
			delete(t.reads, tok)
		}
	}
	if len(t.reads) == 0 {
		t.reads = nil
	}
}

// stagedBytesLocked counts every conversation's items: the limit is on memory.
func (t *Broker) stagedBytesLocked() int {
	total := 0
	for _, m := range t.queue.messages {
		for _, s := range m.items {
			total += len(s.att.Data)
		}
	}
	for _, s := range t.aside {
		total += len(s.att.Data)
	}
	for _, s := range t.staged {
		total += len(s.att.Data)
	}
	for _, list := range t.drafts {
		for _, s := range list {
			total += len(s.att.Data)
		}
	}
	return total
}

// endStagingLocked stops voice and rejects what is still being read.
func (t *Broker) endStagingLocked() {
	t.gen++
	t.reads = nil
	t.hasAudioCap = false
	t.view.CanRecord = false
	t.view.Recording = nil
	t.view.Playing = ""
	t.view.VoiceNotice = ""
	if t.voiceCancel != nil {
		t.voiceCancel()
	}
}

// takeStageCleanupLocked invalidates in-flight staging, drops every draft and
// queued message, and returns paths to delete outside t.mu.
func (t *Broker) takeStageCleanupLocked() (string, []string) {
	return t.takeDraftCleanupLocked(false)
}

// takeDraftCleanupLocked drops non-queue drafts; keepQueue leaves queued
// messages held with their thumbnails until dropped or broker cleanup runs.
func (t *Broker) takeDraftCleanupLocked(keepQueue bool) (string, []string) {
	t.endEditLocked()
	t.endStagingLocked()
	var dir string
	var paths []string
	if keepQueue && len(t.queue.messages) > 0 {
		t.holdQueueLocked()
	} else {
		dir = t.stageDir
		t.stageDir = ""
		paths = t.clearQueueLocked()
	}
	lists := [][]internalStaged{t.staged}
	for _, list := range t.drafts {
		lists = append(lists, list)
	}
	for _, list := range lists {
		for _, s := range list {
			if s.thumbPath != "" {
				paths = append(paths, s.thumbPath)
			}
		}
	}
	t.staged, t.drafts = nil, nil
	t.view.Items = []stagedItem{}
	return dir, paths
}

func removeStageFiles(dir string, paths []string) {
	for _, p := range paths {
		if p != "" {
			_ = os.Remove(p)
		}
	}
	if dir != "" {
		_ = os.Remove(dir)
	}
}

func (t *Broker) cleanupStaging() {
	t.mu.Lock()
	dir, paths := t.takeStageCleanupLocked()
	t.mu.Unlock()
	t.cancelVoice()
	removeStageFiles(dir, paths)
}

// cleanStaleStaging removes leftover directories inside root that belong to this
// uid and contain only regular non-symlink *.png files (or are empty).
func cleanStaleStaging(root string) {
	if root == "" || !filepath.IsAbs(root) {
		return
	}
	fi, err := os.Lstat(root)
	if err != nil || !fi.IsDir() {
		return
	}
	st, ok := fi.Sys().(*syscall.Stat_t)
	if !ok || st.Uid != uint32(os.Getuid()) {
		return
	}
	entries, err := os.ReadDir(root)
	if err != nil {
		return
	}
	uid := uint32(os.Getuid())
	for _, de := range entries {
		if de.Type() == fs.ModeSymlink || !de.IsDir() {
			continue
		}
		sub := filepath.Join(root, de.Name())
		sfi, err := os.Lstat(sub)
		if err != nil || !sfi.IsDir() {
			continue
		}
		sst, ok := sfi.Sys().(*syscall.Stat_t)
		if !ok || sst.Uid != uid {
			continue
		}
		files, err := os.ReadDir(sub)
		if err != nil {
			continue
		}
		safe := true
		pngPaths := make([]string, 0, len(files))
		for _, fe := range files {
			if fe.Type() == fs.ModeSymlink || !strings.HasSuffix(fe.Name(), ".png") {
				safe = false
				break
			}
			fp := filepath.Join(sub, fe.Name())
			ffi, err := os.Lstat(fp)
			if err != nil || !ffi.Mode().IsRegular() {
				safe = false
				break
			}
			pngPaths = append(pngPaths, fp)
		}
		if !safe {
			continue
		}
		removeStageFiles(sub, pngPaths)
	}
}

func (t *Broker) ensureStageDir(startGen uint64) (string, bool) {
	t.mu.Lock()
	if t.gen != startGen {
		t.mu.Unlock()
		return "", false
	}
	if t.stageDir != "" {
		dir := t.stageDir
		t.mu.Unlock()
		return dir, true
	}
	root := t.stageRoot
	if root == "" {
		root = defaultStageRoot()
		t.stageRoot = root
	}
	t.mu.Unlock()

	if root == "" || !filepath.IsAbs(root) {
		return "", false
	}
	if err := os.MkdirAll(root, 0o700); err != nil {
		return "", false
	}
	rfi, err := os.Lstat(root)
	if err != nil || !rfi.IsDir() {
		return "", false
	}
	rst, ok := rfi.Sys().(*syscall.Stat_t)
	if !ok || rst.Uid != uint32(os.Getuid()) {
		return "", false
	}
	if err := os.Chmod(root, 0o700); err != nil {
		return "", false
	}
	dir := filepath.Join(root, rand.Text())
	if err := os.Mkdir(dir, 0o700); err != nil {
		return "", false
	}
	if err := os.Chmod(dir, 0o700); err != nil {
		_ = os.Remove(dir)
		return "", false
	}

	t.mu.Lock()
	if t.gen != startGen {
		t.mu.Unlock()
		_ = os.Remove(dir)
		return "", false
	}
	if t.stageDir != "" {
		existing := t.stageDir
		t.mu.Unlock()
		_ = os.Remove(dir)
		return existing, true
	}
	t.stageDir = dir
	t.mu.Unlock()
	return dir, true
}

func (t *Broker) commitItem(startGen uint64, chat string, readTok uint64, item attach.Item, rejectName string) (dropped bool, rej *rejectedItem) {
	id := rand.Text()
	var dir, thumbPath, thumbURL string
	if len(item.Thumb) > 0 {
		var ok bool
		dir, ok = t.ensureStageDir(startGen)
		if !ok {
			return true, nil
		}
		thumbPath = filepath.Join(dir, id+".png")
		f, err := os.OpenFile(thumbPath, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600)
		if err != nil {
			return false, &rejectedItem{Name: rejectName, Reason: "unreadable"}
		}
		_, werr := f.Write(item.Thumb)
		cerr := f.Close()
		if werr != nil || cerr != nil {
			_ = os.Remove(thumbPath)
			return false, &rejectedItem{Name: rejectName, Reason: "unreadable"}
		}
		thumbURL = (&url.URL{Scheme: "file", Path: thumbPath}).String()
	}

	t.mu.Lock()
	// Everything that ends the session raises gen. A reset does not, so it
	// keeps the items, including one that is still being read.
	if t.gen != startGen {
		t.mu.Unlock()
		removeStageFiles(dir, []string{thumbPath})
		return true, nil
	}
	if !t.hasReadLocked(readTok) {
		t.mu.Unlock()
		if thumbPath != "" {
			_ = os.Remove(thumbPath)
		}
		return true, nil
	}
	slots, total := t.draftCountLocked(chat), t.stagedBytesLocked()
	if t.view.Recording != nil {
		slots++
		total += voice.MaxClipWAVBytes
	}
	if slots >= worker.MaxItems {
		t.mu.Unlock()
		if thumbPath != "" {
			_ = os.Remove(thumbPath)
		}
		return false, &rejectedItem{Name: rejectName, Reason: "count"}
	}
	if total+len(item.Data) > maxTurnBytes {
		t.mu.Unlock()
		if thumbPath != "" {
			_ = os.Remove(thumbPath)
		}
		return false, &rejectedItem{Name: rejectName, Reason: "total"}
	}
	meta := stagedItem{
		ID:    id,
		Kind:  item.Kind,
		Name:  item.Name,
		Warn:  item.Warn,
		Thumb: thumbURL,
		Bytes: len(item.Data),
	}
	staged := internalStaged{meta: meta, att: item.Attachment, thumbPath: thumbPath}
	if chat == t.chat {
		t.stageLocked(readTok, staged)
	} else {
		if t.drafts == nil {
			t.drafts = map[string][]internalStaged{}
		}
		t.drafts[chat] = append(t.drafts[chat], staged)
	}
	t.mu.Unlock()
	return false, nil
}

func loadWithDecodeLock(f *os.File, name string) (attach.Item, error) {
	imageDecodeMu.Lock()
	defer imageDecodeMu.Unlock()
	return attach.Load(f, name)
}

func fromImageWithDecodeLock(data []byte, name string) (attach.Item, error) {
	imageDecodeMu.Lock()
	defer imageDecodeMu.Unlock()
	return attach.FromImage(data, name)
}

func attachErrReason(err error) string {
	switch {
	case errors.Is(err, attach.ErrType):
		return "type"
	case errors.Is(err, attach.ErrTextSize):
		return "text-size"
	case errors.Is(err, attach.ErrPDFSize):
		return "pdf-size"
	case errors.Is(err, attach.ErrTooLarge):
		return "image-size"
	default:
		return "unreadable"
	}
}

func parseFileURL(raw string) (string, bool) {
	if !strings.HasPrefix(raw, "file://") || strings.ContainsRune(raw, 0) {
		return "", false
	}
	u, err := url.Parse(raw)
	if err != nil || u.Scheme != "file" || u.User != nil || u.RawQuery != "" || u.Fragment != "" {
		return "", false
	}
	if u.Host != "" && !strings.EqualFold(u.Host, "localhost") {
		return "", false
	}
	if strings.Contains(strings.ToLower(u.RawPath), "%2f") || strings.Contains(strings.ToLower(u.RawPath), "%00") {
		return "", false
	}
	p := u.Path
	if p == "" || !filepath.IsAbs(p) || strings.ContainsRune(p, 0) {
		return "", false
	}
	return p, true
}

func cleanDisplayName(raw, fallback string) string {
	s := strings.ToValidUTF8(raw, "")
	s = strings.TrimRight(s, "/\\")
	if i := strings.LastIndexAny(s, "/\\"); i >= 0 {
		s = s[i+1:]
	}
	var b strings.Builder
	b.Grow(len(s))
	for _, r := range s {
		if unicode.IsControl(r) || r == '/' || r == '\\' {
			continue
		}
		b.WriteRune(r)
	}
	s = b.String()
	if s == "" || s == "." || s == ".." {
		return fallback
	}
	if len(s) > maxNameBytes {
		ext := path.Ext(s)
		if ext == s || len(ext) >= maxNameBytes {
			s = s[:cutUTF8(s, maxNameBytes)]
		} else {
			stem := s[:len(s)-len(ext)]
			s = stem[:cutUTF8(stem, maxNameBytes-len(ext))] + ext
		}
		if s == "" || s == "." || s == ".." {
			return fallback
		}
	}
	return s
}

func runPaste(ctx context.Context) ([]byte, error) {
	pctx, stop := context.WithTimeout(ctx, pasteTimeout)
	defer stop()
	data, err := pasteType(pctx, "image/png")
	if err == attach.ErrUnreadable {
		data, err = pasteType(pctx, "image/jpeg")
	}
	return data, err
}

func pasteType(ctx context.Context, mime string) ([]byte, error) {
	ctx, stop := context.WithCancel(ctx)
	defer stop()
	cmd := exec.CommandContext(ctx, "wl-paste", "--no-newline", "--type", mime)
	cmd.WaitDelay = 200 * time.Millisecond
	cmd.Stderr = io.Discard
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		return nil, attach.ErrUnreadable
	}
	if err := cmd.Start(); err != nil {
		return nil, attach.ErrUnreadable
	}
	data, rerr := io.ReadAll(io.LimitReader(stdout, maxPasteBytes+1))
	if len(data) > maxPasteBytes {
		stop()
		_ = stdout.Close()
		_ = cmd.Wait()
		return nil, attach.ErrTooLarge
	}
	werr := cmd.Wait()
	if rerr != nil || werr != nil || len(data) == 0 {
		return nil, attach.ErrUnreadable
	}
	return data, nil
}

// sendWorkerMsg writes to the line of the run the message is meant for, which is
// 0 for a broker with one worker.
func (t *Broker) sendWorkerMsg(run int, msg worker.Message) error {
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(msg); err != nil {
		return err
	}
	t.pipeMu.Lock()
	defer t.pipeMu.Unlock()
	if t.pipe == nil || run != t.pipeRun {
		return io.ErrClosedPipe
	}
	_, err := t.pipe.Write(buf.Bytes())
	return err
}

func (t *Broker) savePref() {
	t.prefMu.Lock()
	defer t.prefMu.Unlock()
	t.mu.Lock()
	dir := t.prefDir
	p := t.pref
	if p.Folders != nil {
		cp := make([]string, len(p.Folders))
		copy(cp, p.Folders)
		p.Folders = cp
	}
	t.mu.Unlock()
	if dir == "" {
		return
	}
	_ = p.Save(dir)
}

func (t *Broker) addFolderLockedFree(p string) (string, error) {
	before := t.folders.List()
	seen := make(map[string]bool, len(before))
	for _, f := range before {
		seen[f.ID] = true
	}
	if err := t.folders.Add(p); err != nil {
		return "", err
	}
	for _, f := range t.folders.List() {
		if !seen[f.ID] {
			return f.ID, nil
		}
	}
	return "", folders.ErrRejected
}

func (t *Broker) folderList() []folderItem {
	live := t.folders.List()
	counts := make(map[string]int, len(live))
	for _, f := range live {
		counts[f.Name]++
	}
	t.mu.Lock()
	out := make([]folderItem, len(live))
	for i, f := range live {
		parent := ""
		if counts[f.Name] > 1 {
			if p, ok := t.folderPaths[f.ID]; ok {
				dir := filepath.Base(filepath.Dir(filepath.Clean(p)))
				if dir != "" && dir != "." && dir != "/" {
					parent = cleanDisplayName(dir, "")
				}
			}
		}
		out[i] = folderItem{ID: f.ID, Name: f.Name, Parent: parent}
	}
	t.mu.Unlock()
	return out
}

func (t *Broker) dispatchCompose(request string) (bool, string, *dbus.Error) {
	switch {
	case strings.HasPrefix(request, "attach:"):
		raw := strings.TrimPrefix(request, "attach:")
		res, derr := t.handleAttach(raw)
		return true, res, derr
	case strings.HasPrefix(request, "mention:"):
		raw := strings.TrimPrefix(request, "mention:")
		res, derr := t.handleMention(raw)
		return true, res, derr
	case request == "paste":
		res, derr := t.handlePaste()
		return true, res, derr
	case strings.HasPrefix(request, "detach:"):
		id := strings.TrimPrefix(request, "detach:")
		res, derr := t.handleDetach(id)
		return true, res, derr
	case strings.HasPrefix(request, "find:"):
		query := strings.TrimPrefix(request, "find:")
		res, derr := t.handleFind(query)
		return true, res, derr
	case request == "folders":
		data, _ := json.Marshal(folderReply{trialView: t.snapshotView(), Folders: t.folderList()})
		return true, string(data), nil
	case strings.HasPrefix(request, "folder-add:"):
		raw := strings.TrimPrefix(request, "folder-add:")
		res, derr := t.handleFolderAdd(raw)
		return true, res, derr
	case strings.HasPrefix(request, "folder-remove:"):
		id := strings.TrimPrefix(request, "folder-remove:")
		res, derr := t.handleFolderRemove(id)
		return true, res, derr
	case request == "share-accept":
		res, derr := t.handleShareAccept()
		return true, res, derr
	case request == "queue-send":
		res, derr := t.sendQueue()
		return true, res, derr
	case strings.HasPrefix(request, "queue-drop:"):
		res, derr := t.dropQueue(strings.TrimPrefix(request, "queue-drop:"))
		return true, res, derr
	case strings.HasPrefix(request, "queue:"):
		res, derr := t.handleTurn(strings.TrimPrefix(request, "queue:"), true)
		return true, res, derr
	case strings.HasPrefix(request, "turn:"):
		raw := strings.TrimPrefix(request, "turn:")
		res, derr := t.handleTurn(raw, false)
		return true, res, derr
	case request == "cancel":
		res, derr := t.handleCancel()
		return true, res, derr
	case request == "rec-stop", request == "rec-cancel":
		t.voiceMu.Lock()
		done := t.requestRecordingEnd(request == "rec-cancel")
		t.voiceMu.Unlock()
		// A concurrent cancellation can still win while the child shuts down.
		if done != nil {
			<-done
		} else if request == "rec-cancel" {
			// The recording ended by itself while the panel still offered Huỷ.
			t.mu.Lock()
			id := t.unseenClip
			t.unseenClip = ""
			t.mu.Unlock()
			if id != "" {
				_, _ = t.handleDetach(id)
			}
		}
		data, _ := json.Marshal(t.snapshotView())
		return true, string(data), nil
	case request == "rec-check":
		// The UI asks once each time the tab is shown. Polls never look for devices.
		t.mu.Lock()
		if !t.hasAudioCap || t.view.Recording != nil || !(composeAllowedState(t.view.State) || t.view.State == "choose") {
			t.mu.Unlock()
			return true, "", busError("InvalidAction")
		}
		t.checkCanRecordLocked()
		data, _ := json.Marshal(t.copyView())
		t.mu.Unlock()
		return true, string(data), nil
	case request == "rec-start", request == "rec-play-stop", strings.HasPrefix(request, "rec-play:"):
		res, derr := t.handleVoice(request)
		return true, res, derr
	default:
		return false, "", nil
	}
}

func (t *Broker) handleAttach(raw string) (string, *dbus.Error) {
	var urls []string
	if json.Unmarshal([]byte(raw), &urls) != nil || len(urls) == 0 || len(urls) > maxAttachURLs {
		return "", busError("InvalidAction")
	}
	t.mu.Lock()
	if !composeAllowedState(t.view.State) || t.view.Recording != nil || t.isMutatingLocked(t.chat) {
		t.mu.Unlock()
		return "", busError("InvalidAction")
	}
	t.view.VoiceNotice = ""
	startGen, chat := t.gen, t.chat
	readTok := t.beginReadLocked(chat)
	t.mu.Unlock()
	defer t.endRead(readTok)

	rejected := []rejectedItem{}
	for _, u := range urls {
		p, ok := parseFileURL(u)
		if !ok {
			rejected = append(rejected, rejectedItem{Name: "file", Reason: "unreadable"})
			continue
		}
		base := cleanDisplayName(filepath.Base(p), "file")

		t.mu.Lock()
		if t.gen != startGen || !t.hasReadLocked(readTok) {
			t.mu.Unlock()
			break
		}
		if t.draftCountLocked(chat) >= worker.MaxItems {
			t.mu.Unlock()
			rejected = append(rejected, rejectedItem{Name: base, Reason: "count"})
			continue
		}
		t.mu.Unlock()

		fd, err := syscall.Open(p, syscall.O_RDONLY|syscall.O_NONBLOCK|syscall.O_CLOEXEC, 0)
		if err != nil {
			rejected = append(rejected, rejectedItem{Name: base, Reason: "unreadable"})
			continue
		}
		f := os.NewFile(uintptr(fd), p)
		item, lerr := loadWithDecodeLock(f, base)
		_ = f.Close()
		if lerr != nil {
			rejected = append(rejected, rejectedItem{Name: base, Reason: attachErrReason(lerr)})
			continue
		}
		dropped, rej := t.commitItem(startGen, chat, readTok, item, base)
		if dropped {
			break
		}
		if rej != nil {
			rejected = append(rejected, *rej)
		}
	}
	data, _ := json.Marshal(attachReply{trialView: t.snapshotView(), Rejected: rejected})
	return string(data), nil
}

func (t *Broker) handleMention(raw string) (string, *dbus.Error) {
	var req struct{ Folder, Rel string }
	if json.Unmarshal([]byte(raw), &req) != nil || req.Folder == "" || req.Rel == "" {
		return "", busError("InvalidAction")
	}
	base := cleanDisplayName(path.Base(req.Rel), "file")
	rejected := []rejectedItem{}
	t.mu.Lock()
	if !composeAllowedState(t.view.State) || t.view.Recording != nil || t.isMutatingLocked(t.chat) {
		t.mu.Unlock()
		return "", busError("InvalidAction")
	}
	t.view.VoiceNotice = ""
	startGen, chat := t.gen, t.chat
	if t.draftCountLocked(t.chat) >= worker.MaxItems {
		t.mu.Unlock()
		rejected = append(rejected, rejectedItem{Name: base, Reason: "count"})
		data, _ := json.Marshal(attachReply{trialView: t.snapshotView(), Rejected: rejected})
		return string(data), nil
	}
	readTok := t.beginReadLocked(chat)
	t.mu.Unlock()
	defer t.endRead(readTok)

	f, err := t.folders.Open(req.Folder, req.Rel)
	if err != nil {
		rejected = append(rejected, rejectedItem{Name: base, Reason: "unreadable"})
		data, _ := json.Marshal(attachReply{trialView: t.snapshotView(), Rejected: rejected})
		return string(data), nil
	}
	item, lerr := loadWithDecodeLock(f, base)
	_ = f.Close()
	if lerr != nil {
		rejected = append(rejected, rejectedItem{Name: base, Reason: attachErrReason(lerr)})
	} else if _, rej := t.commitItem(startGen, chat, readTok, item, base); rej != nil {
		rejected = append(rejected, *rej)
	}
	data, _ := json.Marshal(attachReply{trialView: t.snapshotView(), Rejected: rejected})
	return string(data), nil
}

func (t *Broker) handlePaste() (string, *dbus.Error) {
	rejected := []rejectedItem{}
	t.mu.Lock()
	if !composeAllowedState(t.view.State) || t.view.Recording != nil || t.isMutatingLocked(t.chat) {
		t.mu.Unlock()
		return "", busError("InvalidAction")
	}
	t.view.VoiceNotice = ""
	startGen, chat := t.gen, t.chat
	pasteFn := t.pasteCmd
	if t.draftCountLocked(t.chat) >= worker.MaxItems {
		t.mu.Unlock()
		rejected = append(rejected, rejectedItem{Name: "clipboard", Reason: "count"})
		data, _ := json.Marshal(attachReply{trialView: t.snapshotView(), Rejected: rejected})
		return string(data), nil
	}
	readTok := t.beginReadLocked(chat)
	t.mu.Unlock()
	defer t.endRead(readTok)
	if pasteFn == nil {
		pasteFn = runPaste
	}
	pctx, stop := context.WithTimeout(context.Background(), pasteTimeout)
	raw, err := pasteFn(pctx)
	stop()
	if err != nil || len(raw) == 0 {
		reason := "unreadable"
		if errors.Is(err, attach.ErrTooLarge) {
			reason = "image-size"
		}
		rejected = append(rejected, rejectedItem{Name: "clipboard", Reason: reason})
		data, _ := json.Marshal(attachReply{trialView: t.snapshotView(), Rejected: rejected})
		return string(data), nil
	}
	if len(raw) > maxPasteBytes {
		rejected = append(rejected, rejectedItem{Name: "clipboard", Reason: "image-size"})
		data, _ := json.Marshal(attachReply{trialView: t.snapshotView(), Rejected: rejected})
		return string(data), nil
	}
	name := "clipboard.png"
	if len(raw) >= 3 && raw[0] == 0xFF && raw[1] == 0xD8 && raw[2] == 0xFF {
		name = "clipboard.jpg"
	}
	item, ierr := fromImageWithDecodeLock(raw, name)
	if ierr != nil {
		rejected = append(rejected, rejectedItem{Name: name, Reason: attachErrReason(ierr)})
	} else if _, rej := t.commitItem(startGen, chat, readTok, item, name); rej != nil {
		rejected = append(rejected, *rej)
	}
	data, _ := json.Marshal(attachReply{trialView: t.snapshotView(), Rejected: rejected})
	return string(data), nil
}

func (t *Broker) handleDetach(id string) (string, *dbus.Error) {
	if id == "" {
		return "", busError("InvalidAction")
	}
	t.mu.Lock()
	if !composeAllowedState(t.view.State) && t.view.State != "choose" {
		t.mu.Unlock()
		return "", busError("InvalidAction")
	}
	t.view.VoiceNotice = ""
	var thumbPath string
	stopPlay := false
	t.touchLocked() // it held the CLI until now
	for i, s := range t.staged {
		if s.meta.ID == id {
			thumbPath = s.thumbPath
			copy(t.staged[i:], t.staged[i+1:])
			t.staged[len(t.staged)-1] = internalStaged{}
			t.staged = t.staged[:len(t.staged)-1]
			t.rebuildItemsLocked()
			if t.view.Playing == id {
				t.view.Playing = ""
				stopPlay = true
			}
			break
		}
	}
	tv := t.copyView()
	t.mu.Unlock()
	if stopPlay {
		t.stopRemovedPlayer()
	}
	if thumbPath != "" {
		_ = os.Remove(thumbPath)
	}
	data, _ := json.Marshal(tv)
	return string(data), nil
}

func (t *Broker) handleFind(query string) (string, *dbus.Error) {
	if len(query) > maxQueryBytes || !utf8.ValidString(query) {
		return "", busError("InvalidAction")
	}
	t.mu.Lock()
	allowed := composeAllowedState(t.view.State) && t.view.Recording == nil
	t.mu.Unlock()
	if !allowed {
		return "", busError("InvalidAction")
	}
	ctx, stop := context.WithTimeout(context.Background(), findTimeout)
	matches, partial := t.folders.Search(ctx, query)
	stop()
	if matches == nil {
		matches = []folders.Match{}
	}
	data, _ := json.Marshal(findReply{
		trialView: t.snapshotView(),
		Folders:   t.folderList(),
		Matches:   matches,
		Partial:   partial,
	})
	return string(data), nil
}

func (t *Broker) handleFolderAdd(raw string) (string, *dbus.Error) {
	p, ok := parseFileURL(raw)
	if !ok {
		return "", busError("InvalidAction")
	}
	t.folderMu.Lock()
	defer t.folderMu.Unlock()

	t.mu.Lock()
	allowed := composeAllowedState(t.view.State)
	t.mu.Unlock()
	if !allowed {
		return "", busError("InvalidAction")
	}
	id, err := t.addFolderLockedFree(p)
	if err == folders.ErrExists {
		data, _ := json.Marshal(folderReply{trialView: t.snapshotView(), Folders: t.folderList()})
		return string(data), nil
	}
	if err != nil {
		return "", busError("FolderRejected")
	}
	t.mu.Lock()
	if t.folderPaths == nil {
		t.folderPaths = map[string]string{}
	}
	t.folderPaths[id] = p
	clean := filepath.Clean(p)
	exists := false
	for _, fp := range t.pref.Folders {
		if filepath.Clean(fp) == clean {
			exists = true
			break
		}
	}
	if !exists {
		t.pref.Folders = append(t.pref.Folders, p)
	}
	t.mu.Unlock()
	t.savePref()

	data, _ := json.Marshal(folderReply{trialView: t.snapshotView(), Folders: t.folderList()})
	return string(data), nil
}

func (t *Broker) handleFolderRemove(id string) (string, *dbus.Error) {
	if id == "" {
		return "", busError("InvalidAction")
	}
	t.folderMu.Lock()
	defer t.folderMu.Unlock()

	t.mu.Lock()
	allowed := composeAllowedState(t.view.State)
	if !allowed {
		t.mu.Unlock()
		return "", busError("InvalidAction")
	}
	p, had := t.folderPaths[id]
	delete(t.folderPaths, id)
	t.mu.Unlock()

	t.folders.Remove(id)
	if had {
		clean := filepath.Clean(p)
		t.mu.Lock()
		kept := make([]string, 0, len(t.pref.Folders))
		for _, fp := range t.pref.Folders {
			if filepath.Clean(fp) != clean {
				kept = append(kept, fp)
			}
		}
		t.pref.Folders = kept
		t.mu.Unlock()
		t.savePref()
	}
	data, _ := json.Marshal(folderReply{trialView: t.snapshotView(), Folders: t.folderList()})
	return string(data), nil
}

func (t *Broker) handleShareAccept() (string, *dbus.Error) {
	t.mu.Lock()
	if !composeAllowedState(t.view.State) {
		t.mu.Unlock()
		return "", busError("InvalidAction")
	}
	t.pref.ShareAccepted = true
	t.view.ShareAccepted = true
	tv := t.copyView()
	t.mu.Unlock()
	t.savePref()
	data, _ := json.Marshal(tv)
	return string(data), nil
}

// Like startTurnLocked, this releases mu before returning.
func (t *Broker) rejectTurnLocked(name string) (string, *dbus.Error) {
	if t.editing != nil {
		t.rev++
	}
	t.mu.Unlock()
	return "", busError(name)
}

type turnRequest struct {
	After       string
	Text        string
	QuickAction string
	ReplyStyle  json.RawMessage
	Items       []string
	Confirm     bool
	Token, Chat string
	Edits       int
}

func decodeTurnRequest(raw string) (req turnRequest, hasReplyStyle bool, ok bool) {
	fields, ok := decodeExactObject(raw, 0, "After", "Text", "QuickAction", "ReplyStyle", "Items", "Confirm", "Token", "Chat", "Edits")
	if !ok {
		return turnRequest{}, false, false
	}
	for key, val := range fields {
		switch key {
		case "After":
			if json.Unmarshal(val, &req.After) != nil {
				return turnRequest{}, false, false
			}
		case "Text":
			if json.Unmarshal(val, &req.Text) != nil {
				return turnRequest{}, false, false
			}
		case "QuickAction":
			if json.Unmarshal(val, &req.QuickAction) != nil {
				return turnRequest{}, false, false
			}
		case "ReplyStyle":
			req.ReplyStyle = val
			hasReplyStyle = true
		case "Items":
			if json.Unmarshal(val, &req.Items) != nil {
				return turnRequest{}, false, false
			}
		case "Confirm":
			if json.Unmarshal(val, &req.Confirm) != nil {
				return turnRequest{}, false, false
			}
		case "Token":
			if json.Unmarshal(val, &req.Token) != nil {
				return turnRequest{}, false, false
			}
		case "Chat":
			if json.Unmarshal(val, &req.Chat) != nil {
				return turnRequest{}, false, false
			}
		case "Edits":
			if json.Unmarshal(val, &req.Edits) != nil {
				return turnRequest{}, false, false
			}
		}
	}
	return req, hasReplyStyle, true
}

func (t *Broker) handleTurn(raw string, queue bool) (string, *dbus.Error) {
	req, hasReplyStyle, valid := decodeTurnRequest(raw)
	var style pref.ReplyStyle
	valid = valid && validToken(req.Token)
	if valid && hasReplyStyle {
		if t.desk == nil {
			valid = false
		} else if s, err := pref.DecodeReplyStyle(req.ReplyStyle); err != nil {
			valid = false
		} else {
			style = s
		}
	}
	if valid {
		stylePrompt := resolveReplyStyle(style)
		valid = (req.QuickAction == "" || (t.desk != nil && pref.ValidQuickActionPrompt(req.QuickAction))) &&
			composedPromptLen(stylePrompt, req.QuickAction, req.Text) <= worker.InputLimit
	}
	t.mu.Lock()
	target := 0
	if t.editing != nil {
		target = t.editing.Message
	}
	if req.Edits != target {
		t.rev++ // The other screen may already have ended the edit.
		t.mu.Unlock()
		return "", busError("InvalidTurn")
	}
	// The page of today names no conversation.
	named := req.Token != "" || req.Chat != "" || req.Edits != 0
	if valid && !named && !queue {
		t.leaveOldChatLocked()
	}
	// 1. State, budget, recording lock and the conversation.
	if !valid || queue && !t.canQueueLocked(req) || !queue && (!t.canSendLocked() || named && req.Chat != t.chat) {
		return t.rejectTurnLocked("InvalidTurn")
	}
	// 2. Text.
	if len(req.Items) == 0 {
		if !worker.ValidText(req.Text) {
			return t.rejectTurnLocked("InvalidTurn")
		}
	} else if len(req.Text) > worker.InputLimit || !utf8.ValidString(req.Text) || strings.ContainsRune(req.Text, 0) {
		return t.rejectTurnLocked("InvalidTurn")
	}
	// Opening files still belong to the turn being written.
	items := t.staged
	if queue {
		items = t.queueableStagedLocked()
	}
	if len(req.Items) != len(items) {
		return t.rejectTurnLocked("ItemsChanged")
	}
	for i, id := range req.Items {
		if items[i].meta.ID != id {
			return t.rejectTurnLocked("ItemsChanged")
		}
	}
	// 4. Consent.
	if len(items) > 0 && !t.pref.ShareAccepted {
		return t.rejectTurnLocked("ConsentRequired")
	}
	// 5. Secret confirm.
	if !req.Confirm {
		for _, s := range items {
			if s.meta.Warn == "secret" {
				return t.rejectTurnLocked("SecretWarning")
			}
		}
	}

	if queue {
		return t.enqueueLocked(req, style, items)
	}
	// Accepted. The items stay staged until the message goes out.
	return t.beginTurnLocked(req.Token, req.Text, req.QuickAction, style, false)
}

func validToken(token string) bool {
	return len(token) <= maxToken && strings.IndexFunc(token, func(r rune) bool {
		return r > unicode.MaxASCII || !(unicode.IsLetter(r) || unicode.IsDigit(r) || strings.ContainsRune("-_.:", r))
	}) < 0
}

func (t *Broker) handleCancel() (string, *dbus.Error) {
	t.mu.Lock()
	if t.live != nil {
		t.live.stopped = true
	}
	switch {
	case t.waitingLocked():
		// Once its session is asked for, the answer to that ends it.
		if t.opening.run != 0 {
			break
		}
		lt := t.opening.live
		t.mu.Unlock()
		t.step("stop-waiting")
		t.endUnsent(lt)
		t.mu.Lock()
	case t.live != nil && t.live.writing:
		t.live.cancelled = true
	case t.view.State == "connecting":
		if o := t.opening; o != nil && t.sup != nil && o.run == 0 {
			// No CLI has any part of it yet.
			t.opening = nil
			t.refuseLocked(o.turn, reasonCancelled)
			t.pendingModel = false
			t.view.State = t.restingLocked()
			break
		}
		// The worker ignores "cancel" while it opens a session.
		if t.pending != nil {
			t.pending.cancelled = true
		}
		if t.opening != nil && t.opening.model != nil {
			t.opening.cancelled = true
		}
	case t.view.State == "streaming":
		tv, n := t.copyView(), t.runLocked()
		t.mu.Unlock()
		t.step("cancel")
		data, _ := json.Marshal(tv)
		return t.sendCancel(n, string(data)), nil
	}
	data, _ := json.Marshal(t.copyView())
	t.mu.Unlock()
	return string(data), nil
}

// Called with mu held. Other callers share the in-flight result. Neither
// waiting nor starting the probe may block unrelated broker operations.
func (t *Broker) checkCanRecordLocked() {
	if pending := t.voiceChecking; pending != nil {
		t.mu.Unlock()
		<-pending
		t.mu.Lock()
		return
	}
	pending := make(chan struct{})
	t.voiceChecking = pending
	gen, enabled := t.gen, t.hasAudioCap && t.lockSubscribed
	t.mu.Unlock()
	ok := enabled && t.microphone() != ""
	t.mu.Lock()
	close(pending)
	t.voiceChecking = nil
	if gen != t.gen {
		return
	}
	t.view.CanRecord = ok && t.hasAudioCap // a run may have said otherwise meanwhile
	if !t.voiceChecked {
		t.voiceChecked = true
		if ok {
			t.log("voice=ok")
		} else {
			t.log("voice=none")
		}
	}
}

// Never hold mu here: it lists the devices.
func (t *Broker) microphone() string {
	if t.microphoneCmd != nil {
		return t.microphoneCmd(t.voiceCtx, t.dumpCmd)
	}
	return voice.Microphone(t.voiceCtx, t.dumpCmd)
}

func (t *Broker) beforeReadyLocked(model string) bool {
	if t.voiceChecked {
		return true
	}
	gen, state := t.gen, t.view.State
	t.checkCanRecordLocked()
	return t.gen == gen && t.view.State == state && worker.CurrentChoice(t.view.Models) == model
}

func (t *Broker) subscribeScreenLock() {
	const iface = "org.freedesktop.ScreenSaver"
	ch := make(chan *dbus.Signal, 16)
	t.bus.Signal(ch)
	if t.bus.AddMatchSignal(dbus.WithMatchInterface(iface), dbus.WithMatchMember("ActiveChanged")) != nil {
		t.bus.RemoveSignal(ch)
		return
	}
	t.lockSubscribed = true
	go func() {
		defer t.bus.RemoveSignal(ch)
		// It may be locked already. A change after this answer waits in ch.
		var active bool
		if t.bus.Object(iface, "/ScreenSaver").Call(iface+".GetActive", dbus.FlagNoAutoStart).Store(&active) == nil && active {
			t.handleScreenLock(true)
		}
		for {
			select {
			case <-t.voiceCtx.Done():
				return
			case sig, ok := <-ch:
				if !ok {
					return
				}
				if sig != nil && sig.Name == iface+".ActiveChanged" && len(sig.Body) == 1 {
					active, _ := sig.Body[0].(bool)
					t.handleScreenLock(active)
				}
			}
		}
	}()
}

// voiceMu serializes starts, stops and replacements. Never acquire it
// under mu. Recording completion needs only mu, so we can join it here.
func (t *Broker) handleVoice(request string) (string, *dbus.Error) {
	t.voiceMu.Lock()
	defer t.voiceMu.Unlock()
	switch request {
	case "rec-start":
		return t.startRecording()
	case "rec-play-stop":
		t.mu.Lock()
		t.view.VoiceNotice = ""
		t.view.Playing = ""
		t.mu.Unlock()
		if t.recorder != nil {
			t.recorder.StopPlay()
		}
	default:
		id := strings.TrimPrefix(request, "rec-play:")
		t.mu.Lock()
		var wav []byte
		if id != "" && t.view.Recording == nil && (composeAllowedState(t.view.State) || t.view.State == "choose") {
			for _, item := range t.staged {
				if item.meta.ID == id && item.att.Kind == "audio" {
					wav = item.att.Data
					break
				}
			}
		}
		if wav == nil {
			t.mu.Unlock()
			return "", busError("InvalidAction")
		}
		t.view.VoiceNotice = ""
		t.view.Playing = id
		t.mu.Unlock()
		t.recorder.StopPlay()
		t.mu.Lock()
		stillStaged := t.view.Playing == id
		t.mu.Unlock()
		if stillStaged {
			_ = t.recorder.Play(wav)
		}
	}
	data, _ := json.Marshal(t.snapshotView())
	return string(data), nil
}

func (t *Broker) startRecording() (string, *dbus.Error) {
	t.mu.Lock()
	if t.view.State != "ready" && t.view.State != "idle" || !t.view.CanRecord || t.screenLocked || t.view.Recording != nil || t.draftCountLocked(t.chat) >= worker.MaxItems || t.isMutatingLocked(t.chat) {
		t.mu.Unlock()
		return "", busError("InvalidAction")
	}
	if t.stagedBytesLocked()+voice.MaxClipWAVBytes > maxTurnBytes {
		t.mu.Unlock()
		return "", busError("NoRoom")
	}
	if t.sup != nil {
		t.wantLocked() // the clip will need the CLI
	}
	gen := t.gen
	readTok := t.beginReadLocked(t.chat)
	t.view.VoiceNotice = ""
	t.view.Playing = ""
	t.unseenClip = ""
	t.view.Recording = &recView{} // reserves one item and the full WAV size
	t.mu.Unlock()

	r := t.recorder
	r.StopPlay()
	err := r.Start(t.voiceCtx, t.microphone())
	t.mu.Lock()
	if err != nil {
		t.endReadLocked(readTok)
		if gen == t.gen {
			t.view.Recording = nil
			t.loseMicrophoneLocked()
		}
	} else {
		t.recDone = make(chan struct{})
		t.discardClip = false
		go t.collectRecording(gen, readTok, r, r.Done())
	}
	v := t.copyView()
	t.mu.Unlock()
	data, _ := json.Marshal(v)
	return string(data), nil
}

// isClip reports a recording among the staged items.
func isClip(s internalStaged) bool { return s.att.Kind == "audio" }

// Offer no recording again until rec-check finds a microphone.
func (t *Broker) loseMicrophoneLocked() {
	t.view.VoiceNotice = "microphone"
	t.view.CanRecord = false
}

// The sole collector publishes the item and releases the reservation in
// the same critical section, even if Stop races the last sample.
func (t *Broker) collectRecording(gen, readTok uint64, r *voice.Recorder, done <-chan struct{}) {
	<-done
	att, info, err := r.Stop()
	t.mu.Lock()
	defer t.mu.Unlock()
	defer close(t.recDone)
	defer t.endReadLocked(readTok)
	t.recDone = nil
	if t.gen != gen {
		return
	}
	t.view.Recording = nil
	if t.discardClip {
		return
	}
	if info.Reason == "microphone" {
		t.loseMicrophoneLocked()
	} else if !t.hasReadLocked(readTok) {
		return
	} else if err == voice.ErrTooShort {
		t.view.VoiceNotice = "short"
	}
	if err != nil || !t.hasReadLocked(readTok) {
		return
	}
	t.recCount++
	att.Name = fmt.Sprintf("Ghi âm %d.wav", t.recCount)
	meta := stagedItem{ID: rand.Text(), Kind: att.Kind, Name: att.Name, Bytes: len(att.Data), Seconds: info.Seconds}
	if info.Silent {
		meta.Warn = "silent"
	}
	t.stageLocked(readTok, internalStaged{meta: meta, att: att})
	if info.Reason != "" {
		t.unseenClip = meta.ID
	}
}

// Caller holds voiceMu. Keep the reservation until the collector exits.
func (t *Broker) requestRecordingEnd(discard bool) <-chan struct{} {
	t.mu.Lock()
	defer t.mu.Unlock()
	if t.recDone != nil {
		t.discardClip = t.discardClip || discard
		t.recorder.RequestStop()
	}
	return t.recDone
}

func (t *Broker) cancelVoice() {
	t.voiceMu.Lock()
	defer t.voiceMu.Unlock()
	if done := t.requestRecordingEnd(true); done != nil {
		<-done
	}
	if t.recorder != nil {
		t.recorder.StopPlay()
	}
}

func (t *Broker) handleScreenLock(active bool) {
	t.voiceMu.Lock()
	defer t.voiceMu.Unlock()
	t.mu.Lock()
	t.screenLocked = active
	t.syncCompactBusyLocked()
	if active && len(t.queue.messages) > 0 {
		t.queue.held = true
		if o := t.opening; o != nil && t.sup != nil && o.run == 0 && o.turn != nil && o.turn.queued {
			t.opening = nil
			t.refuseLocked(o.turn, reasonCancelled)
			t.view.State = t.restingLocked()
		}
	}
	t.mu.Unlock()
	if !active {
		return
	}
	if done := t.requestRecordingEnd(false); done != nil {
		<-done
	}
	t.mu.Lock()
	t.view.Playing = ""
	t.mu.Unlock()
	t.recorder.StopPlay()
}

// A replacement may have started since detach or turn released mu.
func (t *Broker) stopRemovedPlayer() {
	t.voiceMu.Lock()
	defer t.voiceMu.Unlock()
	t.mu.Lock()
	stop := t.view.Playing == ""
	t.mu.Unlock()
	if stop {
		t.recorder.StopPlay()
	}
}
