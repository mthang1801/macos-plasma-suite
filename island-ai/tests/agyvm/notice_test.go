package main

import (
	"slices"
	"strings"
	"testing"
)

// The sentences the owner approved, word for word.
const (
	textSessionFailed      = "Phiên Gemini đã dừng. Đóng và mở lại bản dùng thử để hỏi tiếp."
	textSessionInterrupted = "Phiên bị ngắt. Bắt đầu cuộc mới để hỏi tiếp."
	textAnswerInterrupted  = "Câu trả lời bị ngắt. Lượt này vẫn được tính và không tự gửi lại."
	textModelNotChanged    = "Không đổi được mô hình. Bắt đầu cuộc mới để tiếp tục."
	textSignOutUnfinished  = "Chưa khóa được lịch sử nên chưa đăng xuất xong. Hãy bấm Đăng xuất lại."
)

// The page gets a plain sentence. The reason code is for the broker's log only.
func TestNoticesAreSentencesAndTheCodeIsInTheLog(t *testing.T) {
	// opening is a session being opened, with a model change if wanted.
	opening := func(x *histHarness, model *workerMsg) {
		x.tr.mu.Lock()
		defer x.tr.mu.Unlock()
		x.tr.opening = &openStep{state: "ready", model: model}
		x.tr.view.State = "connecting"
	}
	for name, c := range map[string]struct {
		setup     func(*histHarness)
		act       func(*histHarness)
		want, log string
	}{
		"session failed": {
			act:  func(x *histHarness) { x.tr.failSession("timeout") },
			want: textSessionFailed, log: "session-failed=timeout",
		},
		"sign-in lost while opening": {
			setup: func(x *histHarness) { opening(x, nil) },
			act:   func(x *histHarness) { x.event("open-failed", "sign-in") },
			want:  textSessionInterrupted, log: "open-failed=sign-in",
		},
		"interrupted while opening": {
			setup: func(x *histHarness) { opening(x, nil) },
			act:   func(x *histHarness) { x.event("interrupted", "rpc") },
			want:  textSessionInterrupted, log: "interrupted=rpc",
		},
		"model change interrupted while opening": {
			setup: func(x *histHarness) { opening(x, &workerMsg{Kind: "model"}) },
			act:   func(x *histHarness) { x.event("interrupted", "eof") },
			want:  textModelNotChanged, log: "interrupted=eof",
		},
		"model change interrupted": {
			setup: func(x *histHarness) {
				x.tr.mu.Lock()
				defer x.tr.mu.Unlock()
				x.tr.pendingModel, x.tr.view.State = true, "connecting"
			},
			act:  func(x *histHarness) { x.event("interrupted", "frame") },
			want: textModelNotChanged, log: "interrupted=frame",
		},
		"answer interrupted": {
			setup: func(x *histHarness) {
				x.must("send:hỏi")
				x.expect("send", "")
				x.event("delta", "một phần")
			},
			act:  func(x *histHarness) { x.event("interrupted", "protocol") },
			want: textAnswerInterrupted, log: "interrupted=protocol",
		},
		"answer interrupted before its first word": {
			setup: func(x *histHarness) {
				x.must("send:hỏi")
				x.expect("send", "")
			},
			act:  func(x *histHarness) { x.event("interrupted", "max_tokens") },
			want: textAnswerInterrupted, log: "interrupted=max_tokens",
		},
		"sign-out not finished": {
			setup: func(x *histHarness) {
				x.must("send:hỏi")
				x.expect("send", "")
				x.event("delta", "một phần")
				x.event("done", "")
				unwritable(x.t, x.dir)
			},
			act:  func(x *histHarness) { x.must("logout") },
			want: textSignOutUnfinished, log: "history=not-locked",
		},
	} {
		t.Run(name, func(t *testing.T) {
			x := newHistHarness(t, 0, nil)
			if c.setup != nil {
				c.setup(x)
			}
			log := captureVoiceOutput(t, func() { c.act(x) })
			_, blocks, _ := x.read()
			var notices []string
			for _, block := range blocks {
				if block.Role == "notice" {
					notices = append(notices, block.Text)
				}
			}
			if !slices.Equal(notices, []string{c.want}) {
				t.Errorf("notices %q, want %q", notices, c.want)
			}
			if !strings.Contains(log, "ISLAND_TRIAL "+c.log+"\n") {
				t.Errorf("log lacks %q:\n%s", c.log, log)
			}
		})
	}
}
