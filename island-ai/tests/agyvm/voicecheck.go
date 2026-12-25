// Guest-only check of voice clips against the real PipeWire and screen locker.
// The VM has no audio device: a loopback plays a generated sample as microphone.
package main

import (
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"github.com/godbus/dbus/v5"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/broker"
)

const voiceSample = "/run/island/samples/sample.wav"

// What the check reads of a reply.
type voiceView struct {
	CanRecord bool
	Items     []struct {
		ID, Warn string
		Seconds  float64
	}
	Recording            *struct{ Seconds, Level float64 }
	Playing, VoiceNotice string
}

type voiceProbe struct{ t *broker.Broker }

func (p voiceProbe) call(verb string) voiceView {
	var v voiceView
	raw, err := p.t.Dispatch(":voice", verb)
	if err != nil {
		panic(verb + ": " + err.Name)
	}
	if json.Unmarshal([]byte(raw), &v) != nil {
		panic(verb + ": bad reply")
	}
	return v
}

// poll keeps the heartbeat going, as the panel does.
func (p voiceProbe) poll(limit time.Duration, done func(voiceView) bool) voiceView {
	for end := time.Now().Add(limit); ; time.Sleep(250 * time.Millisecond) {
		v := p.call("poll:0:0")
		if done(v) || time.Now().After(end) {
			return v
		}
	}
}

func audioTools() int {
	n := 0
	names, _ := filepath.Glob("/proc/[0-9]*/comm")
	for _, name := range names {
		comm, _ := os.ReadFile(name)
		switch strings.TrimSpace(string(comm)) {
		case "pw-record", "pw-play", "pw-cat":
			n++
		}
	}
	return n
}

func voiceCheck() (code int) {
	args, _ := os.ReadFile("/proc/cmdline")
	if !inGuest() || os.Getuid() != 1000 || !strings.Contains(" "+strings.TrimSpace(string(args))+" ", " island.voice=1 ") {
		return 70
	}
	failed := false
	report := func(name string, ok bool, detail ...any) {
		result := "pass"
		if !ok {
			result, failed = "miss", true
		}
		fmt.Println("ISLAND_VOICE "+name+"="+result, fmt.Sprint(detail...))
	}
	defer func() {
		if r := recover(); r != nil {
			fmt.Println("ISLAND_VOICE panic", r)
			failed = true
		}
		if failed {
			fmt.Println("ISLAND_VOICE fail")
			code = 1
			return
		}
		fmt.Println("ISLAND_VOICE done")
	}()
	bus, err := dbus.ConnectSessionBus()
	if err != nil {
		panic(err)
	}
	defer bus.Close()
	t := broker.New(bus, broker.Config{
		BusName: trialName,
		Limit:   trialLimit,
		Log:     trialLog,
		Owner:   func(dbus.Sender) bool { return true },
	})
	defer t.VoiceOnly()()
	p := voiceProbe{t}
	drop := func(v voiceView) {
		for _, item := range v.Items {
			p.call("detach:" + item.ID)
		}
	}
	idle := func(v voiceView) bool { return v.Recording == nil }

	report("absent", !p.call("rec-check").CanRecord)

	plug := func() (func(), bool) {
		mic := exec.Command("pw-loopback", "--channels", "1",
			"--capture-props", "media.class=Audio/Sink node.name=island_in",
			"--playback-props", "media.class=Audio/Source node.name=island_mic")
		if err := mic.Start(); err != nil {
			panic(err)
		}
		found := false
		for i := 0; i < 20 && !found; i++ {
			time.Sleep(250 * time.Millisecond)
			found = p.call("rec-check").CanRecord
		}
		return sync.OnceFunc(func() { _ = mic.Process.Kill(); _ = mic.Wait() }), found
	}
	unplug, found := plug()
	defer func() { unplug() }()
	report("found", found)

	p.call("rec-start")
	p.poll(1500*time.Millisecond, func(v voiceView) bool { return v.Recording == nil || v.Recording.Seconds > 0 })
	voice := exec.Command("pw-play", "--target", "island_in", voiceSample)
	if err := voice.Start(); err != nil {
		panic(err)
	}
	level, spoken := 0.0, make(chan struct{})
	go func() { _ = voice.Wait(); close(spoken) }()
	p.poll(8*time.Second, func(v voiceView) bool {
		if v.Recording != nil {
			level = max(level, v.Recording.Level)
		}
		select {
		case <-spoken:
			return true
		default:
			return v.Recording == nil
		}
	})
	before := time.Now()
	v := p.call("rec-stop")
	took := time.Since(before)
	ok := len(v.Items) == 1 && v.Items[0].Warn == "" && v.Items[0].Seconds > 1 && level > 0.01 && took < 1100*time.Millisecond
	seconds := 0.0
	if len(v.Items) == 1 {
		seconds = v.Items[0].Seconds
	}
	report("clip", ok, fmt.Sprintf("seconds=%.2f level=%.3f stop=%dms", seconds, level, took.Milliseconds()))
	report("closed", audioTools() == 0)

	if len(v.Items) == 1 {
		playing := p.call("rec-play:"+v.Items[0].ID).Playing != ""
		end := p.poll(time.Duration(seconds*float64(time.Second))+3*time.Second, func(v voiceView) bool { return v.Playing == "" })
		report("replay", playing && end.Playing == "")
	}
	drop(v)

	// Anything the desktop plays reaches this microphone, so mute it.
	mute := func(on string) bool {
		return exec.Command("wpctl", "set-mute", "@DEFAULT_AUDIO_SOURCE@", on).Run() == nil
	}
	muted := mute("1")
	p.call("rec-start")
	time.Sleep(1500 * time.Millisecond)
	v = p.call("rec-stop")
	report("silent", muted && len(v.Items) == 1 && v.Items[0].Warn == "silent")
	mute("0")
	drop(v)

	p.call("rec-start")
	time.Sleep(4200 * time.Millisecond) // no polls: the panel is gone
	left := audioTools()
	v = p.call("poll:0:0")
	report("heartbeat", left == 0 && len(v.Items) == 1 && v.Recording == nil && v.Items[0].Seconds < 3.5)
	drop(v)

	p.call("rec-start")
	time.Sleep(1200 * time.Millisecond)
	if err := bus.Object("org.freedesktop.ScreenSaver", "/ScreenSaver").Call("org.freedesktop.ScreenSaver.Lock", dbus.FlagNoAutoStart).Err; err != nil {
		fmt.Println("ISLAND_VOICE lock-call failed")
	}
	v = p.poll(6*time.Second, idle)
	report("lock", v.Recording == nil && len(v.Items) == 1 && v.VoiceNotice == "" && v.Items[0].Seconds < 6 && audioTools() == 0)
	drop(v)
	_, refused := t.Dispatch(":voice", "rec-start")
	report("locked", refused != nil && audioTools() == 0)
	if err := exec.Command("loginctl", "unlock-session", os.Getenv("XDG_SESSION_ID")).Run(); err != nil {
		fmt.Println("ISLAND_VOICE unlock-call failed")
	}
	for i := 0; i < 40 && refused != nil; i++ {
		time.Sleep(250 * time.Millisecond)
		_, refused = t.Dispatch(":voice", "rec-start")
	}
	report("unlocked", refused == nil)
	if refused == nil {
		drop(p.call("rec-stop"))
	}

	// PipeWire would go on with the monitor of the speakers.
	p.call("rec-start")
	time.Sleep(1200 * time.Millisecond)
	unplug()
	before = time.Now()
	v = p.poll(4*time.Second, idle)
	report("lost", v.Recording == nil && v.VoiceNotice == "microphone" && !v.CanRecord && audioTools() == 0,
		fmt.Sprintf("after=%dms", time.Since(before).Milliseconds()))
	drop(v)
	report("absent-again", !p.call("rec-check").CanRecord)

	unplug, found = plug()
	unplug()
	time.Sleep(500 * time.Millisecond)
	v = p.call("rec-start")
	report("gone-before-start", found && v.Recording == nil && v.VoiceNotice == "microphone" && !v.CanRecord && audioTools() == 0)
	return 0
}
