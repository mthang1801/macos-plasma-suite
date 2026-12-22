// Package voice records and plays bounded PCM voice clips via PipeWire.
package voice

import (
	"bytes"
	"context"
	"encoding/binary"
	"encoding/json"
	"errors"
	"io"
	"math"
	"os"
	"os/exec"
	"runtime"
	"slices"
	"sync"
	"syscall"
	"time"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
)

const (
	SampleRate      = 16000
	BytesPerSecond  = 2 * SampleRate
	WAVHeaderBytes  = 44
	MaxClipBytes    = 120 * BytesPerSecond
	MaxClipWAVBytes = MaxClipBytes + WAVHeaderBytes
)

var (
	// Without these the session manager moves a recording whose microphone is
	// gone to the monitor of the speakers.
	RecordCmd = []string{"pw-record", "-P", "{ node.dont-reconnect=true node.dont-fallback=true }",
		"--raw", "--rate", "16000", "--channels", "1", "--format", "s16", "-"}
	PlayCmd         = []string{"pw-play", "--raw", "--rate", "16000", "--channels", "1", "--format", "s16", "-"}
	DumpCmd         = []string{"pw-dump"}
	ErrNoMicrophone = errors.New("voice: no microphone")
	ErrTooShort     = errors.New("voice: clip too short")
	ErrBusy         = errors.New("voice: busy")
	ErrNotRecording = errors.New("voice: not recording")
	ErrInvalidWAV   = errors.New("voice: invalid wav")

	dumpTimeout = time.Second
)

type process struct {
	pgid int
	done chan struct{}
	err  error
}

// Linux delivers Pdeathsig when the creating thread dies. Pin that thread
// through Wait, including the joins of os/exec's stdin and stdout copiers.
func launch(argv []string, in io.Reader, out io.Writer) (*process, error) {
	if len(argv) == 0 {
		return nil, exec.ErrNotFound
	}
	cmd := exec.Command(argv[0], argv[1:]...)
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true, Pdeathsig: syscall.SIGKILL}
	cmd.Stdin, cmd.Stdout = in, out // nil stderr goes to /dev/null
	cmd.WaitDelay = 50 * time.Millisecond
	p := &process{done: make(chan struct{})}
	started := make(chan error)
	go func() {
		runtime.LockOSThread()
		defer runtime.UnlockOSThread()
		if err := cmd.Start(); err != nil {
			started <- err
			return
		}
		p.pgid = cmd.Process.Pid
		started <- nil
		p.err = cmd.Wait()
		// Kill group members that outlived the leader, even on natural exit.
		_ = syscall.Kill(-p.pgid, syscall.SIGKILL)
		close(p.done)
	}()
	return p, <-started
}

func (p *process) stop(grace time.Duration) {
	select {
	case <-p.done:
		return
	default:
	}
	if grace > 0 {
		_ = syscall.Kill(-p.pgid, syscall.SIGINT)
		select {
		case <-p.done:
			return
		case <-time.After(min(grace, time.Second)):
		}
	}
	_ = syscall.Kill(-p.pgid, syscall.SIGKILL)
	<-p.done
}

// Microphone names the source to record from: the default one, else the first.
// The default can be the monitor of a speaker, which is not a microphone.
// It lists nodes only. Never start either audio command here.
func Microphone(ctx context.Context, dump []string) string {
	for _, argv := range [][]string{RecordCmd, PlayCmd, dump} {
		if len(argv) == 0 {
			return ""
		}
		if _, err := exec.LookPath(argv[0]); err != nil {
			return ""
		}
	}
	ctx, cancel := context.WithTimeout(ctx, dumpTimeout)
	defer cancel()
	if ctx.Err() != nil {
		return ""
	}
	rd, wr, err := os.Pipe()
	if err != nil {
		return ""
	}
	defer rd.Close()
	p, err := launch(dump, nil, wr)
	wr.Close()
	if err != nil {
		return ""
	}
	defer p.stop(0)
	stop := context.AfterFunc(ctx, func() { rd.Close() })
	defer stop()
	dec := json.NewDecoder(io.LimitReader(rd, 4<<20))
	if tok, err := dec.Token(); err != nil || tok != json.Delim('[') {
		return ""
	}
	var sources []string
	var preferred string
	for dec.More() {
		var object struct {
			Type string
			Info struct {
				Props struct {
					Class any `json:"media.class"`
					Name  any `json:"node.name"` // pw-dump prints digits as a number
				}
			}
			Props struct {
				Name any `json:"metadata.name"`
			}
			Metadata []struct {
				Key   string
				Value any
			}
		}
		if dec.Decode(&object) != nil {
			return ""
		}
		switch object.Type {
		case "PipeWire:Interface:Node":
			class, name := object.Info.Props.Class, object.Info.Props.Name
			if name, ok := name.(string); ok && name != "" && (class == "Audio/Source" || class == "Audio/Source/Virtual") {
				sources = append(sources, name)
			}
		case "PipeWire:Interface:Metadata":
			for _, entry := range object.Metadata {
				if value, ok := entry.Value.(map[string]any); ok && object.Props.Name == "default" && entry.Key == "default.audio.source" {
					preferred, _ = value["name"].(string)
				}
			}
		}
	}
	if _, err := dec.Token(); err != nil {
		return ""
	}
	select {
	case <-p.done:
	case <-ctx.Done():
	}
	if ctx.Err() != nil || p.err != nil || len(sources) == 0 {
		return ""
	}
	if slices.Contains(sources, preferred) {
		return preferred
	}
	return sources[0]
}

type Info struct {
	Seconds float64
	Silent  bool
	Reason  string
}
type Status struct {
	Active         bool
	Seconds, Level float64
}

type Recorder struct {
	record, play []string
	// Set before use. The first sample and later gaps share the same deadline.
	StallTimeout, HeartbeatTimeout, KillTimeout time.Duration
	mu                                          sync.Mutex
	cur                                         *capture
	player                                      *process
}

func New(record, play []string) *Recorder {
	return &Recorder{
		record: slices.Clone(record), play: slices.Clone(play),
		StallTimeout:     1500 * time.Millisecond,
		HeartbeatTimeout: 3 * time.Second,
		KillTimeout:      800 * time.Millisecond,
	}
}

type capture struct {
	stop, done, limit chan struct{}
	beat, stall       *time.Timer
	gap               time.Duration
	cancelled         bool   // protected by Recorder.mu
	reason            string // published by closing done

	mu     sync.Mutex
	wav    []byte
	silent bool
	closed bool
}

// Write is the stdout sink. Keep the header space in the same allocation.
// Scan only newly completed samples, including pairs split across reads.
func (s *capture) Write(data []byte) (int, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	before := len(s.wav) &^ 1
	if s.closed || before == MaxClipWAVBytes {
		return len(data), nil
	}
	s.wav = append(s.wav, data[:min(len(data), cap(s.wav)-len(s.wav))]...)
	if len(s.wav)&^1 > before {
		s.stall.Reset(s.gap)
		for i := before; s.silent && i+1 < len(s.wav); i += 2 {
			v := int16(binary.LittleEndian.Uint16(s.wav[i:]))
			s.silent = v >= -32 && v <= 32 // -60 dBFS is 32.768
		}
	}
	if len(s.wav) == MaxClipWAVBytes {
		close(s.limit)
	}
	return len(data), nil
}

// Start records from the source that Microphone named, and from no other.
func (r *Recorder) Start(ctx context.Context, source string) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.cur != nil {
		return ErrBusy
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	if source == "" || len(r.record) == 0 {
		return ErrNoMicrophone
	}
	argv := append([]string{r.record[0], "--target", source}, r.record[1:]...)
	s := &capture{
		stop: make(chan struct{}), done: make(chan struct{}), limit: make(chan struct{}),
		wav: make([]byte, WAVHeaderBytes, MaxClipWAVBytes), silent: true,
		gap: r.StallTimeout, stall: time.NewTimer(r.StallTimeout), beat: time.NewTimer(r.HeartbeatTimeout),
	}
	p, err := launch(argv, nil, s)
	if err != nil {
		s.stall.Stop()
		s.beat.Stop()
		return ErrNoMicrophone
	}
	r.cur = s
	go func() {
		select {
		case <-ctx.Done():
			s.reason = "cancel"
		case <-s.stop:
		case <-s.limit:
			s.reason = "limit"
		case <-s.beat.C:
			s.reason = "heartbeat"
		case <-s.stall.C:
			s.reason = "microphone"
		case <-p.done:
			s.reason = "microphone"
		}
		s.mu.Lock()
		s.closed = true
		s.mu.Unlock()
		p.stop(r.KillTimeout)
		s.stall.Stop()
		s.beat.Stop()
		if len(s.wav) == MaxClipWAVBytes && s.reason != "cancel" {
			s.reason = "limit"
		}
		close(s.done)
	}()
	return nil
}

func (r *Recorder) Beat() {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.cur != nil {
		r.cur.beat.Reset(r.HeartbeatTimeout)
	}
}

func (r *Recorder) Status() Status {
	r.mu.Lock()
	defer r.mu.Unlock()
	s := r.cur
	if s == nil {
		return Status{}
	}
	select {
	case <-s.done:
		return Status{}
	default:
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	n := (len(s.wav) - WAVHeaderBytes) &^ 1
	st := Status{Active: true, Seconds: float64(n) / BytesPerSecond}
	window := min(n, BytesPerSecond/10)
	if window > 0 {
		var sum float64
		for i := WAVHeaderBytes + n - window; i < WAVHeaderBytes+n; i += 2 {
			v := float64(int16(binary.LittleEndian.Uint16(s.wav[i:])))
			sum += v * v
		}
		st.Level = math.Sqrt(sum/float64(window/2)) / 32768
	}
	return st
}

// Done closes after the process and its I/O have finished. One caller
// collects the recording with Stop, or discards it with Cancel.
func (r *Recorder) Done() <-chan struct{} {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.cur == nil {
		return nil
	}
	return r.cur.done
}

func (r *Recorder) request(cancel bool) *capture {
	r.mu.Lock()
	defer r.mu.Unlock()
	s := r.cur
	if s != nil {
		s.cancelled = s.cancelled || cancel
		select {
		case <-s.stop:
		default:
			close(s.stop)
		}
	}
	return s
}

// RequestStop lets a single consumer handle both manual and automatic ends.
func (r *Recorder) RequestStop()                        { r.request(false) }
func (r *Recorder) Cancel()                             { r.collect(r.request(true)) }
func (r *Recorder) Stop() (acp.Attachment, Info, error) { return r.collect(r.request(false)) }

func (r *Recorder) collect(s *capture) (acp.Attachment, Info, error) {
	if s == nil {
		return acp.Attachment{}, Info{}, ErrNotRecording
	}
	<-s.done
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.cur != s {
		return acp.Attachment{}, Info{}, ErrNotRecording
	}
	r.cur = nil
	if s.cancelled || s.reason == "cancel" {
		return acp.Attachment{}, Info{}, ErrNotRecording
	}
	n := (len(s.wav) - WAVHeaderBytes) &^ 1
	info := Info{Seconds: float64(n) / BytesPerSecond, Silent: s.silent, Reason: s.reason}
	if n == 0 && s.reason == "microphone" {
		return acp.Attachment{}, info, ErrNoMicrophone
	}
	if n < BytesPerSecond/2 {
		return acp.Attachment{}, info, ErrTooShort
	}
	writeWAVHeader(s.wav, n)
	return acp.Attachment{Kind: "audio", MIME: "audio/wav", Name: "Ghi âm 1.wav", Data: s.wav[:WAVHeaderBytes+n]}, info, nil
}

func writeWAVHeader(dst []byte, pcmLen int) {
	copy(dst[0:4], "RIFF")
	binary.LittleEndian.PutUint32(dst[4:8], uint32(36+pcmLen))
	copy(dst[8:12], "WAVE")
	copy(dst[12:16], "fmt ")
	binary.LittleEndian.PutUint32(dst[16:20], 16)
	binary.LittleEndian.PutUint16(dst[20:22], 1)
	binary.LittleEndian.PutUint16(dst[22:24], 1)
	binary.LittleEndian.PutUint32(dst[24:28], SampleRate)
	binary.LittleEndian.PutUint32(dst[28:32], BytesPerSecond)
	binary.LittleEndian.PutUint16(dst[32:34], 2)
	binary.LittleEndian.PutUint16(dst[34:36], 16)
	copy(dst[36:40], "data")
	binary.LittleEndian.PutUint32(dst[40:44], uint32(pcmLen))
}

func (r *Recorder) Play(wav []byte) error {
	if len(wav) <= WAVHeaderBytes || len(wav) > MaxClipWAVBytes || len(wav)%2 != 0 {
		return ErrInvalidWAV
	}
	var header [WAVHeaderBytes]byte
	writeWAVHeader(header[:], len(wav)-WAVHeaderBytes)
	if !bytes.Equal(header[:], wav[:WAVHeaderBytes]) {
		return ErrInvalidWAV
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.playingLocked() {
		return ErrBusy
	}
	p, err := launch(r.play, bytes.NewReader(wav[WAVHeaderBytes:]), nil)
	if err == nil {
		r.player = p
	}
	return err
}

func (r *Recorder) playingLocked() bool {
	if r.player == nil {
		return false
	}
	select {
	case <-r.player.done:
		r.player = nil
		return false
	default:
		return true
	}
}

func (r *Recorder) Playing() bool {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.playingLocked()
}

func (r *Recorder) StopPlay() {
	r.mu.Lock()
	p := r.player
	r.mu.Unlock()
	if p != nil {
		p.stop(0) // nothing to flush
		r.mu.Lock()
		if r.player == p {
			r.player = nil
		}
		r.mu.Unlock()
	}
}
