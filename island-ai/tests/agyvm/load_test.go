package main

import (
	"context"
	"io"
	"strings"
	"testing"
	"time"
)

func TestLoadCompletesTurnsThenCancels(t *testing.T) {
	ctx, cancel := context.WithTimeout(t.Context(), 2*time.Second)
	defer cancel()
	requests, out := io.Pipe()
	in, replies := io.Pipe()
	defer in.Close()
	defer out.Close()
	done := make(chan error, 1)
	go func() {
		defer requests.Close()
		defer replies.Close()
		done <- streamFixture(requests, replies, 2, time.Millisecond)
	}()
	stats, err := streamClient(ctx, in, out, 2)
	if err != nil || stats.chunks != 3200 || len(stats.first) != 2 || stats.stop <= 0 {
		t.Fatal(err, stats)
	}
	if err = <-done; err != nil {
		t.Fatal(err)
	}
}

func TestLoadRejectsEarlyEnd(t *testing.T) {
	in := io.NopCloser(strings.NewReader(helloFrame + sessionFrame + "{\"jsonrpc\":\"2.0\",\"id\":3,\"result\":{\"stopReason\":\"end_turn\"}}\n"))
	if _, err := streamClient(t.Context(), in, nopSink{io.Discard}, 1); err == nil {
		t.Fatal("accepted truncated stream")
	}
}

type nopSink struct{ io.Writer }

func (nopSink) Close() error { return nil }
