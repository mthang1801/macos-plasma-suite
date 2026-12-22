package voice

import (
	"bytes"
	"encoding/binary"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"
	"unsafe"
)

func writeExec(t *testing.T, dir, name, body string) string {
	t.Helper()
	p := filepath.Join(dir, name)
	if err := os.WriteFile(p, []byte("#!/bin/sh\nset -e\n"+body+"\n"), 0700); err != nil {
		t.Fatal(err)
	}
	return p
}

func helperScript(t *testing.T, name, body string) string {
	return writeExec(t, t.TempDir(), name, body)
}

func waitFor(t *testing.T, d time.Duration, desc string, cond func() bool) {
	t.Helper()
	deadline := time.Now().Add(d)
	for !cond() {
		if time.Now().After(deadline) {
			t.Fatal("timeout waiting for " + desc)
		}
		time.Sleep(time.Millisecond)
	}
}

func checkReaped(t *testing.T, file string) {
	t.Helper()
	raw, err := os.ReadFile(file)
	pid, e := strconv.Atoi(strings.TrimSpace(string(raw)))
	if err != nil || e != nil || pid <= 0 {
		t.Fatal("missing child PID", err, e)
	}
	if _, err = os.Stat(fmt.Sprintf("/proc/%d", pid)); !os.IsNotExist(err) {
		t.Fatal("child still alive or zombie", pid)
	}
}

const source = `{"type":"PipeWire:Interface:Node","info":{"props":{"media.class":"Audio/Source","node.name":"mic"}}}`

// defaults is the metadata object that names the default source.
func defaults(name string) string {
	return `{"type":"PipeWire:Interface:Metadata","props":{"metadata.name":"default"},"metadata":[{"key":"other","value":7},{"key":"default.audio.source","value":{"name":"` + name + `"}}]}`
}

func fakeTools(t *testing.T, missing, body string) string {
	t.Helper()
	dir := t.TempDir()
	t.Setenv("PATH", dir)
	t.Setenv("DIR", dir)
	for _, tool := range []string{"pw-record", "pw-play", "pw-dump"} {
		if tool == missing {
			continue
		}
		script := `echo ran >> "$DIR/audio"`
		if tool == "pw-dump" {
			script = "echo $$ > \"$DIR/pid\"\n" + body
		}
		writeExec(t, dir, tool, script)
	}
	return dir
}

func TestCanRecordNeedsEverything(t *testing.T) {
	second := strings.Replace(source, `"mic"`, `"usb"`, 1)
	for _, missing := range []string{"pw-record", "pw-play", "pw-dump"} {
		fakeTools(t, missing, "printf '["+source+"]'")
		if Microphone(t.Context(), DumpCmd) != "" {
			t.Error("available without", missing)
		}
	}
	for _, tc := range []struct {
		name, body string
		want       string
	}{
		{"source", "printf '[{}," + source + "]'", "mic"},
		{"default", "printf '[" + source + "," + second + "," + defaults("usb") + "]'", "usb"},
		{"default first", "printf '[" + defaults("usb") + "," + source + "," + second + "]'", "usb"},
		{"default is a speaker", "printf '[" + strings.Replace(second, "Audio/Source", "Audio/Sink", 1) + "," + source + "," + defaults("usb") + "]'", "mic"},
		{"only a speaker", "printf '[" + strings.Replace(source, "Audio/Source", "Audio/Sink", 1) + "," + defaults("mic") + "]'", ""},
		{"number as name", "printf '[" + strings.Replace(source, `"mic"`, "47", 1) + "," + second + "]'", "usb"},
		{"unfinished", "printf '[" + source + ",'", ""},
		{"virtual", "printf '[" + strings.Replace(source, "Audio/Source", "Audio/Source/Virtual", 1) + "]'", "mic"},
		{"none", "printf '[]'", ""},
		{"sink", "printf '[" + strings.Replace(source, "Audio/Source", "Audio/Sink", 1) + "]'", ""},
		{"monitor", "printf '[" + strings.Replace(source, "Audio/Source", "Audio/Sink/Monitor", 1) + "]'", ""},
		{"port", "printf '[" + strings.Replace(source, "Node", "Port", 1) + "]'", ""},
		{"broken", "printf '[broken," + source + "]'", ""},
		{"failed", "printf '[" + source + "]'; /bin/sleep 0.002; exit 7", ""},
		{"too large", "printf '%4194304s' ' '; printf '[" + source + "]'", ""},
		{"hang", "exec /bin/sleep 10", ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			dir := fakeTools(t, "", tc.body)
			if tc.name == "hang" {
				before := dumpTimeout
				dumpTimeout = 100 * time.Millisecond
				defer func() { dumpTimeout = before }()
			}
			start := time.Now()
			if got := Microphone(t.Context(), DumpCmd); got != tc.want {
				t.Errorf("microphone = %q", got)
			}
			if elapsed := time.Since(start); elapsed > 1400*time.Millisecond || tc.name == "hang" && (elapsed < 90*time.Millisecond || elapsed > 700*time.Millisecond) {
				t.Error("unexpected probe duration", elapsed)
			}
			checkReaped(t, dir+"/pid")
			if _, err := os.Stat(dir + "/audio"); !os.IsNotExist(err) {
				t.Fatal("probe executed audio tool")
			}
		})
	}
}

// Without a fixed target the session manager records the speakers when the
// microphone goes away.
func TestRecorderNamesItsMicrophone(t *testing.T) {
	file := filepath.Join(t.TempDir(), "args")
	r := New([]string{helperScript(t, "rec", `printf '%s\n' "$@" > `+file+hold), "--raw", "-"}, nil)
	t.Cleanup(r.Cancel)
	if err := r.Start(t.Context(), ""); err != ErrNoMicrophone {
		t.Fatal("recorded without a microphone", err)
	}
	if err := r.Start(t.Context(), "usb mic"); err != nil {
		t.Fatal(err)
	}
	waitFor(t, time.Second, "arguments", func() bool { raw, _ := os.ReadFile(file); return bytes.HasSuffix(raw, []byte("-\n")) })
	if raw, _ := os.ReadFile(file); string(raw) != "--target\nusb mic\n--raw\n-\n" {
		t.Fatalf("arguments %q", raw)
	}
}

func recording(t *testing.T, body string) *Recorder {
	t.Helper()
	r := New([]string{helperScript(t, "rec", body)}, nil)
	t.Cleanup(r.Cancel)
	return r
}
func start(t *testing.T, r *Recorder) {
	t.Helper()
	if err := r.Start(t.Context(), "mic"); err != nil {
		t.Fatal(err)
	}
}
func ended(t *testing.T, r *Recorder) {
	t.Helper()
	select {
	case <-r.Done():
	case <-time.After(2 * time.Second):
		t.Fatal("no automatic end")
	}
}

const hold = "\nexec /bin/sleep 10"

func TestClipIsWav(t *testing.T) {
	pcm := bytes.Repeat([]byte{0, 64}, 8000)
	p := filepath.Join(t.TempDir(), "pcm")
	if err := os.WriteFile(p, append(pcm, 128), 0600); err != nil {
		t.Fatal(err)
	}
	r := recording(t, "cat '"+p+"'"+hold)
	start(t, r)
	if err := r.Start(t.Context(), "mic"); err != ErrBusy {
		t.Fatal("second recording", err)
	}
	waitFor(t, time.Second, "half second", func() bool { return r.Status().Seconds == .5 })
	if level := r.Status().Level; level != .5 {
		t.Errorf("level = %v", level)
	}
	att, info, err := r.Stop()
	if err != nil || att.Kind != "audio" || att.MIME != "audio/wav" || att.Name != "Ghi âm 1.wav" || info.Seconds != .5 || info.Silent || len(att.Data) != 16044 || !bytes.Equal(att.Data[44:], pcm) {
		t.Fatalf("clip info=%+v size=%d err=%v", info, len(att.Data), err)
	}
	const wantPCM = 16000
	h := att.Data[:44]
	if string(h[0:4]) != "RIFF" || binary.LittleEndian.Uint32(h[4:8]) != 36+wantPCM ||
		string(h[8:12]) != "WAVE" || string(h[12:16]) != "fmt " ||
		binary.LittleEndian.Uint32(h[16:20]) != 16 ||
		binary.LittleEndian.Uint16(h[20:22]) != 1 ||
		binary.LittleEndian.Uint16(h[22:24]) != 1 ||
		binary.LittleEndian.Uint32(h[24:28]) != 16000 ||
		binary.LittleEndian.Uint32(h[28:32]) != 32000 ||
		binary.LittleEndian.Uint16(h[32:34]) != 2 ||
		binary.LittleEndian.Uint16(h[34:36]) != 16 ||
		string(h[36:40]) != "data" ||
		binary.LittleEndian.Uint32(h[40:44]) != wantPCM {
		t.Fatalf("invalid WAV header: %x", h)
	}
	r = recording(t, "head -c 12800 '"+p+"'; head -c 3200 /dev/zero"+hold)
	start(t, r)
	waitFor(t, time.Second, "last window", func() bool { return r.Status().Seconds == .5 })
	if r.Status().Level != 0 {
		t.Fatal("level includes older samples")
	}
	if _, info, err := r.Stop(); err != nil || info.Silent {
		t.Fatal("lost earlier loud samples")
	}
}

func TestClipStopsAtTwoMinutes(t *testing.T) {
	r := recording(t, "exec cat /dev/zero")
	start(t, r)
	ended(t, r)
	a, i, err := r.Stop()
	if err != nil || i.Reason != "limit" || i.Seconds != 120 || len(a.Data) != 3840044 || cap(a.Data) > 3840044 {
		t.Fatalf("size=%d info=%+v err=%v", len(a.Data), i, err)
	}
}

func TestSilentAndMissingMicrophone(t *testing.T) {
	for _, tc := range []struct {
		name, body string
		want       error
		silent     bool
	}{
		{"exit", "exit 2", ErrNoMicrophone, false},
		{"wait", hold, ErrNoMicrophone, false},
		{"odd", "printf x" + hold, ErrNoMicrophone, false},
		{"short", "head -c 15999 /dev/zero", ErrTooShort, false},
		{"stall", "head -c 16000 /dev/zero" + hold, nil, true},
		{"32", `printf '\040\000'; head -c 15998 /dev/zero`, nil, true},
		{"33", `printf '\041\000'; head -c 15998 /dev/zero`, nil, false},
		{"min", `printf '\000\200'; head -c 15998 /dev/zero`, nil, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			r := recording(t, tc.body)
			if r.StallTimeout != 1500*time.Millisecond {
				t.Fatal("wrong microphone timeout")
			}
			r.StallTimeout = 120 * time.Millisecond
			start(t, r)
			ended(t, r)
			a, i, err := r.Stop()
			if err != tc.want || err != nil && len(a.Data) != 0 || err == nil && (i.Silent != tc.silent || i.Reason != "microphone" || len(a.Data) != 16044) {
				t.Fatalf("%+v bytes=%d err=%v", i, len(a.Data), err)
			}
		})
	}
}

func TestRecorderStopsWithoutHeartbeat(t *testing.T) {
	pid := filepath.Join(t.TempDir(), "pid")
	r := recording(t, "echo $$ > "+pid+"; head -c 20000 /dev/zero"+hold)
	if r.HeartbeatTimeout != 3*time.Second {
		t.Fatal("wrong heartbeat timeout")
	}
	r.HeartbeatTimeout = 150 * time.Millisecond
	start(t, r)
	for range 4 {
		time.Sleep(50 * time.Millisecond)
		r.Beat()
		if !r.Status().Active {
			t.Fatal("stopped despite heartbeat")
		}
	}
	ended(t, r)
	checkReaped(t, pid)
	a, i, err := r.Stop()
	if err != nil || i.Reason != "heartbeat" || len(a.Data) != 20044 {
		t.Fatalf("heartbeat %+v %v", i, err)
	}
}

func TestRecorderKillsStuckProcess(t *testing.T) {
	base := runtime.NumGoroutine()
	pid := filepath.Join(t.TempDir(), "pid")
	r := recording(t, "trap '' INT; echo $$ > "+pid+"; head -c 16000 /dev/zero"+hold)
	r.KillTimeout = 80 * time.Millisecond
	start(t, r)
	waitFor(t, time.Second, "samples", func() bool { return r.Status().Seconds == .5 })
	before := time.Now()
	r.Cancel()
	if time.Since(before) > time.Second {
		t.Fatal("slow cancellation")
	}
	checkReaped(t, pid)
	waitFor(t, time.Second, "goroutines to exit", func() bool { return runtime.NumGoroutine() <= base })
}

func TestConcurrentStop(t *testing.T) {
	r := recording(t, "trap '' INT; head -c 16000 /dev/zero"+hold)
	r.KillTimeout = 80 * time.Millisecond
	start(t, r)
	waitFor(t, time.Second, "samples", func() bool { return r.Status().Seconds == .5 })
	var wg sync.WaitGroup
	results := make(chan int, 2)
	for range 2 {
		wg.Go(func() { a, _, _ := r.Stop(); results <- len(a.Data) })
	}
	wg.Wait()
	if n := <-results + <-results; n != 16044 {
		t.Fatal("duplicate or missing clip", n)
	}
	r.Cancel()
	if a, _, _ := r.Stop(); len(a.Data) != 0 {
		t.Fatal("duplicate clip")
	}
}

func TestPlayback(t *testing.T) {
	out := filepath.Join(t.TempDir(), "out")
	r := New([]string{helperScript(t, "rec", "printf x; head -c 15999 /dev/zero")}, []string{helperScript(t, "player", `test "$#" = 0; exec cat > `+out)})
	start(t, r)
	ended(t, r)
	a, _, err := r.Stop()
	if err != nil {
		t.Fatal(err)
	}
	if err := r.Play(a.Data); err != nil {
		t.Fatal(err)
	}
	waitFor(t, time.Second, "natural playback end", func() bool { return !r.Playing() })
	got, err := os.ReadFile(out)
	if err != nil || !bytes.Equal(got, a.Data[44:]) {
		t.Fatal("player stdin was not raw PCM", err)
	}
	r = New(nil, []string{helperScript(t, "stuck", hold)})
	defer r.StopPlay()
	if err := r.Play(a.Data); err != nil || !r.Playing() {
		t.Fatal("play", err)
	}
	if err := r.Play(a.Data); err != ErrBusy {
		t.Fatal("duplicate play", err)
	}
	r.StopPlay()
	r.StopPlay()
	if r.Playing() {
		t.Fatal("still playing")
	}
	// Playback has nothing to flush, so a stuck player costs no grace time.
	ready := filepath.Join(t.TempDir(), "ready")
	r = New(nil, []string{helperScript(t, "deaf", "trap '' INT\necho > "+ready+"\n"+hold)})
	defer r.StopPlay()
	if err := r.Play(a.Data); err != nil {
		t.Fatal(err)
	}
	waitFor(t, time.Second, "player", func() bool { _, err := os.Stat(ready); return err == nil })
	before := time.Now()
	if r.StopPlay(); time.Since(before) > 400*time.Millisecond || r.Playing() {
		t.Fatal("slow stop of a stuck player", time.Since(before))
	}
}

func TestCancelDuringStop(t *testing.T) {
	pid := filepath.Join(t.TempDir(), "stopping")
	rec := helperScript(t, "rec", "trap 'echo int > "+pid+"' INT\nhead -c 16000 /dev/zero\nwhile :; do :; done")
	r := New([]string{rec}, nil)
	r.KillTimeout = 120 * time.Millisecond
	if err := r.Start(t.Context(), "mic"); err != nil {
		t.Fatal(err)
	}
	defer r.Cancel()
	waitFor(t, time.Second, "samples", func() bool { return r.Status().Seconds == .5 })
	result := make(chan int, 1)
	go func() { a, _, _ := r.Stop(); result <- len(a.Data) }()
	waitFor(t, time.Second, "interrupt", func() bool { _, err := os.Stat(pid); return err == nil })
	r.Cancel()
	if n := <-result; n != 0 {
		t.Fatalf("cancelled clip returned %d bytes", n)
	}
}

func TestVoiceProcess(t *testing.T) {
	// As the child, check what the kernel actually set before emitting PCM.
	if os.Getenv("VOICE_TEST_CHILD") == "1" {
		if len(os.Args) != 4 || os.Args[2] != "--" || os.Args[3] != "$HOME" {
			os.Exit(2)
		}
		var sig int32
		_, _, errno := syscall.Syscall(syscall.SYS_PRCTL, syscall.PR_GET_PDEATHSIG, uintptr(unsafe.Pointer(&sig)), 0)
		stderr, _ := os.Readlink("/proc/self/fd/2")
		if errno != 0 || sig != int32(syscall.SIGKILL) || syscall.Getpgrp() != os.Getpid() || stderr != "/dev/null" {
			os.Exit(2)
		}
		_, _ = os.Stdout.Write(make([]byte, 16000))
		time.Sleep(5 * time.Second)
		return
	}
	const format = "--raw --rate 16000 --channels 1 --format s16 -"
	if strings.Join(PlayCmd[1:], " ") != format ||
		strings.Join(RecordCmd[1:], " ") != "-P { node.dont-reconnect=true node.dont-fallback=true } "+format {
		t.Error("wrong PipeWire arguments")
	}
	t.Setenv("VOICE_TEST_CHILD", "1")
	script := helperScript(t, "rec", `shift 2; exec '`+os.Args[0]+`' "$@"`) // drops --target
	r := New([]string{script, "-test.run=^TestVoiceProcess$", "--", "$HOME"}, nil)
	t.Cleanup(r.Cancel)
	start(t, r)
	waitFor(t, time.Second, "child process contract", func() bool { return r.Status().Seconds == .5 })
}

func TestNoSamplesAfterTimeout(t *testing.T) {
	r := recording(t, `trap 'head -c 16000 /dev/zero; exit' INT
while :; do :; done`)
	r.StallTimeout = 100 * time.Millisecond
	start(t, r)
	ended(t, r)
	if a, _, err := r.Stop(); err != ErrNoMicrophone || len(a.Data) != 0 {
		t.Fatalf("late samples accepted, err=%v bytes=%d", err, len(a.Data))
	}
}
