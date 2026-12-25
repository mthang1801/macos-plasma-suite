package acp

import (
	"context"
	"errors"
	"io"
	"strings"
	"syscall"
	"testing"
	"testing/synctest"
	"time"
)

// brokenAt takes all but the last missing bytes of what it is given, and then
// the reader is gone.
type brokenAt struct{ missing int }

func (b brokenAt) Write(p []byte) (int, error) { return len(p) - b.missing, syscall.EPIPE }
func (brokenAt) Close() error                  { return nil }

// A request that lacks only its final newline may have been read whole.
func TestOnlyARequestThatLacksMoreThanItsNewlineIsUnwritten(t *testing.T) {
	for missing, unwritten := range map[int]bool{0: false, 1: false, 2: true, 40: true} {
		c := New(io.NopCloser(strings.NewReader("")), brokenAt{missing})
		err := c.call(context.Background(), "session/prompt", map[string]string{"sessionId": "s"}, &struct{}{})
		if !errors.Is(err, syscall.EPIPE) || errors.Is(err, ErrUnwritten) != unwritten {
			t.Errorf("%d bytes missing: %v", missing, err)
		}
		c.Close()
	}
}

// An unfinished line at EOF differs from a malformed line the CLI finished.
func TestLastACPLine(t *testing.T) {
	for _, tc := range []struct{ line, stage string }{
		{`{"jsonrpc":`, "eof"},
		{`{"jsonrpc":` + "\n", "frame"},
		{`{"jsonrpc":"2.0","id":1,"result":{}}`, ""},
	} {
		c := New(io.NopCloser(strings.NewReader(tc.line)), discardRequests{io.Discard})
		err := c.call(t.Context(), "session/new", nil, &struct{}{})
		c.Close()
		if c.FailureStage() != tc.stage || (err == nil) != (tc.stage == "") {
			t.Errorf("%q: stage %q, want %q, err %v", tc.line, c.FailureStage(), tc.stage, err)
		}
	}
}

type discardRequests struct{ io.Writer }

func (discardRequests) Close() error { return nil }

// The reader can be descheduled after seeing EOF until after the deadline.
type lateEOF struct{ io.ReadCloser }

func (r lateEOF) Read(p []byte) (int, error) {
	n, err := r.ReadCloser.Read(p)
	if err == io.EOF {
		time.Sleep(cancelGrace)
	}
	return n, err
}

func TestCancelDeadlineCannotHidePeerEOF(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		in, peer := io.Pipe()
		c := New(lateEOF{in}, discardRequests{io.Discard})
		defer c.Close()
		c.session, c.confirmed = "s", true
		stop := make(chan struct{})
		time.AfterFunc(time.Second, func() { close(stop) })
		time.AfterFunc(2*time.Second, func() { peer.Close() })
		if err := c.Prompt(t.Context(), Turn{Text: "hỏi", Cancel: stop}); err != ErrProtocol || c.FailureStage() != "eof" {
			t.Fatal(err, c.FailureStage())
		}
	})
}
