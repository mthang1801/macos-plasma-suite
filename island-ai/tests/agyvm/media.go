package main

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"time"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/worker"
	"golang.org/x/sys/unix"
)

const (
	mediaSamplesDir = "/samples"
	mediaLimit      = 3
	maxMediaLineLen = 4096
	maxMediaValues  = 32
	mediaSetupTries = 3
	mediaSetupWait  = 10 * time.Second
)

type mediaSample struct {
	kind, filename, mime, prompt string
	maxBytes                     int
	match                        *regexp.Regexp
}

var mediaSamples = []mediaSample{
	{
		kind:     "image",
		filename: "sample.png",
		mime:     "image/png",
		prompt:   "Read the text shown in the attached image and reply with it only.",
		maxBytes: 5 << 20,
		match:    regexp.MustCompile(`\b47\b`),
	},
	{
		kind:     "audio",
		filename: "sample.wav",
		mime:     "audio/wav",
		prompt:   "Listen to the attached audio and reply with the words spoken only.",
		maxBytes: 10 << 20,
		match:    regexp.MustCompile(`(?i)\b(?:36|thirty)\b`),
	},
	{
		kind:     "pdf",
		filename: "sample.pdf",
		mime:     "application/pdf",
		prompt:   "Read the text in the attached PDF and reply with it only.",
		maxBytes: 10 << 20,
		match:    regexp.MustCompile(`\b82\b`),
	},
}

func hasMediaArg(cmdline string) bool {
	return strings.Contains(" "+strings.TrimSpace(cmdline)+" ", " island.media=1 ")
}

func isSafeMediaToken(s string) bool {
	if len(s) == 0 || len(s) > 64 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		isAlphaNum := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')
		if !isAlphaNum && c != '.' && c != '_' && c != '-' {
			return false
		}
	}
	return true
}

func formatMediaOptionLine(o acp.ConfigOption) (string, bool) {
	if !isSafeMediaToken(o.ID) {
		return "", false
	}
	vals := make([]string, 0, min(len(o.Values), maxMediaValues))
	for _, v := range o.Values {
		if len(vals) >= maxMediaValues {
			break
		}
		if !isSafeMediaToken(v) {
			continue
		}
		if o.ID == "thought_level" || strings.HasPrefix(v, "gemini-") {
			vals = append(vals, v)
		}
	}
	if o.Category != "model" && o.ID != "thought_level" && len(vals) == 0 {
		return "", false
	}
	return "ISLAND_MEDIA option=" + o.ID + " values=" + strings.Join(vals, ","), true
}

func isMediaLine(line string) bool {
	if len(line) == 0 || len(line) > maxMediaLineLen || !strings.HasPrefix(line, "ISLAND_MEDIA ") {
		return false
	}
	rest := strings.TrimPrefix(line, "ISLAND_MEDIA ")
	if strings.HasPrefix(rest, "setup ") {
		return mediaSetupLine.MatchString(rest)
	}
	if strings.HasPrefix(rest, "reply=") {
		return mediaReplyLine.MatchString(rest)
	}
	if strings.HasPrefix(rest, "turn=") {
		return mediaTurnLine.MatchString(rest)
	}
	if strings.HasPrefix(rest, "option=") {
		id, values, ok := strings.Cut(strings.TrimPrefix(rest, "option="), " values=")
		if !ok || !isSafeMediaToken(id) {
			return false
		}
		if values == "" {
			return true
		}
		parts := strings.Split(values, ",")
		if len(parts) > maxMediaValues {
			return false
		}
		for _, p := range parts {
			if !isSafeMediaToken(p) {
				return false
			}
			if id != "thought_level" && !strings.HasPrefix(p, "gemini-") {
				return false
			}
		}
		return true
	}
	kind, status, ok := strings.Cut(rest, "=")
	if kind == "usage" {
		switch status {
		case "ok", "empty", "license", "other", "quota", "access", "sign-in", "model", "timeout", "protocol", "transport", "denied":
			return true
		}
		return false
	}
	if !ok {
		return false
	}
	switch kind {
	case "image", "pdf", "audio":
	case "session":
		switch status {
		case "opened", "sign-in", "access", "quota", "model", "protocol", "timeout", "transport":
			return true
		}
		return false
	default:
		return false
	}
	switch status {
	case "pass", "miss", "quota", "access", "sign-in", "model", "timeout", "protocol",
		"transport", "denied", "sample", "event", "result", "frame", "response-id",
		"eof", "rpc", "rpc-internal", "max_tokens", "max_turn_requests", "refusal",
		"cancelled", "stop-reason":
		return true
	default:
		return false
	}
}

var mediaSetupLine = regexp.MustCompile(`^setup (options=(none|\d{1,3}) models=(none|other|\d{1,3}) gemini=\d{1,3} updates=\d{1,3}|` +
	`option=(model|mode|thought_level|model_config|other|none)/(select|boolean|other|none)/\d{1,3}/\d{1,3})$`)

var (
	mediaTurnLine = regexp.MustCompile(`^turn=(image|pdf|audio) text=\d{1,5} tools=\d{1,3} ` +
		`tool=(read|edit|delete|move|search|execute|think|fetch|other|none) asked=\d{1,3} saved=\d{1,3} same=\d{1,3} said=(empty|license|unseen|number|text)$`)
	mediaUnseen  = regexp.MustCompile(`(?i)\b(can(no|['’])t|unable|not able|do(n['’]t| not) (see|have)|no (image|picture|file|pdf|document|audio|attachment)|not? (attached|provided))\b`)
	mediaLicense = regexp.MustCompile(`(?i)\bdo not have a valid license\b`)
	mediaNumber  = regexp.MustCompile(`\d`)
)

// writeMediaTurn says how a turn went, in counts and fixed words.
func writeMediaTurn(w io.Writer, kind, reply string, r acp.TurnReport, saved, same int) {
	said := "text"
	switch {
	case strings.TrimSpace(reply) == "":
		said = "empty"
	case mediaLicense.MatchString(reply):
		said = "license"
	case mediaUnseen.MatchString(reply):
		said = "unseen"
	case mediaNumber.MatchString(reply):
		said = "number"
	}
	writeMediaLine(w, fmt.Sprintf("ISLAND_MEDIA turn=%s text=%d tools=%d tool=%s asked=%d saved=%d same=%d said=%s",
		kind, min(len(reply), 99999), min(r.Tools, 999), r.Tool, min(r.Asked, 999), min(saved, 999), min(same, 999), said))
}

var mediaReplyLine = regexp.MustCompile(`^reply=(image|pdf|audio) [A-Za-z0-9 .,:;!?'()_-]{1,240}$`)

// writeMediaReply records an answer about one of our own samples, never about
// user content. Anything but plain words becomes "_".
func writeMediaReply(w io.Writer, kind, reply string) {
	words := strings.Map(func(r rune) rune {
		switch {
		case r == '"':
			return '\''
		case r == '\n', r < 128 && strings.ContainsRune(" .,:;!?'()-", r),
			r >= 'a' && r <= 'z', r >= 'A' && r <= 'Z', r >= '0' && r <= '9':
			return r
		}
		return '_'
	}, reply)
	words = strings.TrimSpace(strings.ReplaceAll(words, "\n", " "))
	if words == "" {
		words = "-"
	}
	writeMediaLine(w, "ISLAND_MEDIA reply="+kind+" "+words[:min(len(words), 240)])
}

// savedMedia counts files in the disposable profile that look like the sample,
// by extension or size, and those of exactly its size. It never opens a file.
func savedMedia(root, name string, size int) (saved, same int) {
	_ = filepath.WalkDir(root, func(path string, entry fs.DirEntry, err error) error {
		if err != nil || !entry.Type().IsRegular() {
			return nil
		}
		info, err := entry.Info()
		if err != nil {
			return nil
		}
		if info.Size() == int64(size) {
			same++
		}
		if filepath.Ext(path) == filepath.Ext(name) || info.Size() == int64(size) {
			saved++
		}
		return nil
	})
	return saved, same
}

// writeMediaSetup says what the CLI offered after sign-in: counts and fixed
// words only. It explains a run that stops before the first turn.
func writeMediaSetup(w io.Writer, s acp.SetupShape) {
	count := func(n int) string {
		switch n {
		case -1:
			return "none"
		case -2:
			return "other"
		}
		return fmt.Sprint(min(n, 999))
	}
	writeMediaLine(w, fmt.Sprintf("ISLAND_MEDIA setup options=%s models=%s gemini=%s updates=%s",
		count(s.Options), count(s.Models), count(s.GeminiModels), count(s.Updates)))
	for _, k := range s.Kinds {
		writeMediaLine(w, fmt.Sprintf("ISLAND_MEDIA setup option=%s/%s/%s/%s", k.Category, k.Type, count(k.Values), count(k.Gemini)))
	}
}

// retryMediaSetup starts a fresh CLI process when no Gemini model was offered.
// Opening a session sends no turn. After a turn it never runs again.
func retryMediaSetup(ctx context.Context, wait time.Duration, run func(sent *bool) error) error {
	for try := 1; ; try++ {
		sent := false
		err := run(&sent)
		if err != acp.ErrChooseModel || sent || try == mediaSetupTries {
			return err
		}
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(wait):
		}
	}
}

func writeMediaLine(w io.Writer, line string) {
	if isMediaLine(line) {
		_, _ = io.WriteString(w, line+"\n")
	}
}

func forwardMediaLines(r io.Reader, w io.Writer) {
	br := bufio.NewReaderSize(r, maxMediaLineLen+1)
	for {
		chunk, err := br.ReadSlice('\n')
		if err == bufio.ErrBufferFull {
			for err == bufio.ErrBufferFull {
				_, err = br.ReadSlice('\n')
			}
			if err != nil {
				return
			}
			continue
		}
		if err != nil {
			if err == io.EOF && len(chunk) > 0 {
				writeMediaLine(w, string(chunk))
			}
			return
		}
		line := string(chunk[:len(chunk)-1])
		writeMediaLine(w, line)
	}
}

func confirmMediaTurn(term *os.File, limit int) bool {
	if limit <= 0 {
		return false
	}
	if !setupTerminal() || unix.IoctlSetInt(0, unix.TCFLSH, unix.TCIFLUSH) != nil {
		return false
	}
	msg := fmt.Sprintf("\nĐã mở phiên ACP. Nhập liệu được ẩn. Trong 60 giây:\n1 + Enter = gửi tối đa %d lượt thử, dừng ở lượt đầu tiên không khớp, 0 = thoát\n", limit)
	if _, err := io.WriteString(term, msg); err != nil {
		return false
	}
	return readConsent(term, time.Now().Add(time.Minute))
}

func loadMediaSample(dir string, s mediaSample) (acp.Attachment, error) {
	root, err := os.OpenRoot(dir)
	if err != nil {
		return acp.Attachment{}, err
	}
	defer root.Close()
	f, err := root.Open(s.filename)
	if err != nil {
		return acp.Attachment{}, err
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil || !info.Mode().IsRegular() || info.Size() <= 0 || info.Size() > int64(s.maxBytes) {
		return acp.Attachment{}, acp.ErrDenied
	}
	data, err := io.ReadAll(io.LimitReader(f, int64(s.maxBytes)+1))
	if err != nil || len(data) == 0 || len(data) > s.maxBytes {
		return acp.Attachment{}, acp.ErrDenied
	}
	return acp.Attachment{Kind: s.kind, Name: s.filename, MIME: s.mime, Data: data}, nil
}

func mediaFailureStage(err error, ctxErr error, client any) string {
	if ctxErr == context.DeadlineExceeded || errors.Is(err, context.DeadlineExceeded) {
		return "timeout"
	}
	if errors.Is(err, context.Canceled) {
		return "cancelled"
	}
	stage := ""
	if fs, ok := client.(interface{ FailureStage() string }); ok {
		stage = fs.FailureStage()
	}
	switch err {
	case acp.ErrQuota:
		return "quota"
	case acp.ErrEntitlement, acp.ErrSuspended:
		return "access"
	case acp.ErrDenied:
		if stage == "rpc" {
			return "access"
		}
		return "denied"
	case acp.ErrSignIn:
		return "sign-in"
	case acp.ErrChooseModel:
		return "model"
	case acp.ErrProtocol:
		if stage != "" && isMediaLine("ISLAND_MEDIA image="+stage) {
			return stage
		}
		return "protocol"
	default:
		return "transport"
	}
}

func runMediaPrompts(ctx context.Context, client worker.Prompter, out io.Writer, samplesDir string, limit int, ask func() bool) error {
	atts := make([]acp.Attachment, len(mediaSamples))
	for i, s := range mediaSamples {
		att, err := loadMediaSample(samplesDir, s)
		if err != nil {
			writeMediaLine(out, "ISLAND_MEDIA "+s.kind+"=sample")
			return err
		}
		atts[i] = att
	}
	if ask == nil || !ask() {
		return nil
	}
	hasCaps := false
	var caps acp.Capabilities
	if cp, ok := client.(interface{ Capabilities() acp.Capabilities }); ok {
		hasCaps = true
		caps = cp.Capabilities()
	}
	used := 0
	for i, s := range mediaSamples {
		if used >= limit {
			break
		}
		if hasCaps {
			allowed := (s.kind == "image" && caps.Image) ||
				(s.kind == "pdf" && caps.Embedded) ||
				(s.kind == "audio" && caps.Audio)
			if !allowed {
				writeMediaLine(out, "ISLAND_MEDIA "+s.kind+"=denied")
				continue
			}
		}
		if err := ctx.Err(); err != nil {
			writeMediaLine(out, "ISLAND_MEDIA "+s.kind+"="+mediaFailureStage(err, ctx.Err(), client))
			return err
		}
		used++
		var reply strings.Builder
		turnCtx, stop := context.WithTimeout(ctx, 65*time.Second)
		err := client.Prompt(turnCtx, acp.Turn{
			Text:        s.prompt,
			Attachments: []acp.Attachment{atts[i]},
			Share:       true,
			Delta: func(delta string) error {
				if len(delta) > worker.OutputLimit-reply.Len() {
					return acp.ErrProtocol
				}
				reply.WriteString(delta)
				return nil
			},
		})
		turnErr := turnCtx.Err()
		stop()
		if tr, ok := client.(interface{ TurnReport() acp.TurnReport }); ok {
			saved, same := savedMedia(home, s.filename, len(atts[i].Data))
			writeMediaTurn(out, s.kind, reply.String(), tr.TurnReport(), saved, same)
			writeMediaReply(out, s.kind, reply.String())
		}
		if err != nil {
			writeMediaLine(out, "ISLAND_MEDIA "+s.kind+"="+mediaFailureStage(err, turnErr, client))
			return err
		}
		if mediaLicense.MatchString(reply.String()) {
			writeMediaLine(out, "ISLAND_MEDIA "+s.kind+"=access")
			return acp.ErrEntitlement
		}
		status := "miss"
		if s.match.MatchString(reply.String()) {
			status = "pass"
		}
		writeMediaLine(out, "ISLAND_MEDIA "+s.kind+"="+status)
		if status == "miss" {
			// Real turns are few. Find out why before spending the next one.
			return nil
		}
	}
	return nil
}

// FD 0 belongs to the CLI login terminal. FD 1 is the broker socketpair that
// forwards only whitelisted ISLAND_MEDIA lines.
var mediaQuota = regexp.MustCompile(`(?i)\d\s*%|\bremaining\b`)

// checkMediaUsage asks for the account quota with /usage, which agy acp answers
// without a model turn (agy changelog, 1.5.31). Only a fixed word is recorded.
func checkMediaUsage(ctx context.Context, client worker.Prompter, out io.Writer) error {
	var reply strings.Builder
	usageCtx, stop := context.WithTimeout(ctx, 35*time.Second)
	defer stop()
	err := client.Prompt(usageCtx, acp.Turn{Text: "/usage", Delta: func(delta string) error {
		if len(delta) > worker.OutputLimit-reply.Len() {
			return acp.ErrProtocol
		}
		reply.WriteString(delta)
		return nil
	}})
	if err != nil {
		stage := "transport"
		switch err {
		case acp.ErrQuota:
			stage = "quota"
		case acp.ErrEntitlement, acp.ErrSuspended:
			stage = "access"
		case acp.ErrSignIn:
			stage = "sign-in"
		case acp.ErrDenied:
			stage = "denied"
		case acp.ErrProtocol:
			stage = "protocol"
		}
		if usageCtx.Err() != nil {
			stage = "timeout"
		}
		writeMediaLine(out, "ISLAND_MEDIA usage="+stage)
		switch stage {
		case "quota", "access", "sign-in", "denied":
			return err
		}
		// The failed exchange closed this session. ErrChooseModel lets
		// retryMediaSetup start another process, which skips this check.
		return acp.ErrChooseModel
	}
	status := "other"
	switch text := reply.String(); {
	case mediaLicense.MatchString(text):
		status = "license"
	case strings.TrimSpace(text) == "":
		status = "empty"
	case mediaQuota.MatchString(text):
		status = "ok"
	}
	writeMediaLine(out, "ISLAND_MEDIA usage="+status)
	if status == "license" {
		return acp.ErrEntitlement
	}
	return nil
}

// sent is set before the first turn can leave.
func mediaProbe(ctx context.Context, c *acp.Client, term *os.File, sent, checked *bool) error {
	setup, stop := context.WithTimeout(ctx, 35*time.Second)
	if err := c.Open(setup, ""); err != nil {
		stop()
		return err
	}
	writeMediaSetup(os.Stdout, c.SetupShape())
	for _, opt := range c.ConfigOptions() {
		if line, ok := formatMediaOptionLine(opt); ok {
			writeMediaLine(os.Stdout, line)
		}
	}
	model, err := c.Select(setup, "")
	stop()
	if err != nil {
		return err
	}
	if !strings.HasPrefix(model, "gemini-") {
		return acp.ErrChooseModel
	}
	writeMediaLine(os.Stdout, "ISLAND_MEDIA session=opened")
	if !*checked {
		*checked = true
		if err := checkMediaUsage(ctx, c, os.Stdout); err != nil {
			return err
		}
	}
	limit := mediaLimit - initialUsed()
	return runMediaPrompts(ctx, c, os.Stdout, mediaSamplesDir, limit, func() bool {
		*sent = confirmMediaTurn(term, limit)
		return *sent
	})
}
