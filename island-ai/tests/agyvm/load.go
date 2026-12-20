package main

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"slices"
	"strings"
	"time"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
)

const (
	loadTurns    = 60
	bursts       = 25
	width        = 64
	helloFrame   = `{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1}}` + "\n"
	sessionFrame = `{"jsonrpc":"2.0","id":2,"result":{"sessionId":"load","configOptions":[{"id":"model","category":"model","type":"select","currentValue":"fixture","options":[{"value":"fixture"}]}]}}` + "\n"
)

// The worker never buffers the transcript. Send 64 ordered 512-byte deltas
// every 40 ms, followed by a separate prompt that must receive session/cancel.
func streamFixture(in io.Reader, out io.Writer, turns int, period time.Duration) error {
	request := bufio.NewScanner(in)
	expect := func(method string, id int) bool {
		var msg struct {
			Method string
			ID     int
		}
		return request.Scan() && json.Unmarshal(request.Bytes(), &msg) == nil && msg.Method == method && msg.ID == id
	}
	for i, method := range []string{"initialize", "session/new"} {
		if !expect(method, i+1) {
			return acp.ErrProtocol
		}
		if _, err := io.WriteString(out, []string{helloFrame, sessionFrame}[i]); err != nil {
			return err
		}
	}
	buf := bufio.NewWriterSize(out, 16<<10)
	const update = `{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"load","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"%06d%s"}}}}` + "\n"
	padding := strings.Repeat("é", 253)
	for i := range turns {
		if !expect("session/prompt", i+3) {
			return acp.ErrProtocol
		}
		start := time.Now()
		for j := range bursts {
			for k := range width {
				fmt.Fprintf(buf, update, (i*bursts+j)*width+k, padding)
			}
			if err := buf.Flush(); err != nil {
				return err
			}
			time.Sleep(time.Until(start.Add(time.Duration(j+1) * period)))
		}
		if _, err := fmt.Fprintf(out, `{"jsonrpc":"2.0","id":%d,"result":{"stopReason":"end_turn"}}`+"\n", i+3); err != nil {
			return err
		}
	}
	if !expect("session/prompt", turns+3) {
		return acp.ErrProtocol
	}
	if _, err := fmt.Fprintf(out, update, 0, "stop"); err != nil {
		return err
	}
	if !expect("session/cancel", 0) {
		return acp.ErrProtocol
	}
	return nil
}

type streamStats struct {
	chunks int
	first  []time.Duration
	stop   time.Duration
}

func streamClient(ctx context.Context, in io.ReadCloser, out io.WriteCloser, turns int) (s streamStats, err error) {
	c := acp.New(in, out)
	if err = c.Open(ctx, ""); err != nil {
		return s, err
	}
	if _, err = c.Select(ctx, "fixture"); err != nil {
		return s, err
	}
	padding := strings.Repeat("é", 253)
	for i := range turns {
		start := time.Now()
		err = c.Prompt(ctx, acp.Turn{Text: "load", Delta: func(text string) error {
			if s.chunks == i*bursts*width {
				s.first = append(s.first, time.Since(start))
			}
			if len(text) != 512 || text[6:] != padding || text[:6] != fmt.Sprintf("%06d", s.chunks) {
				return acp.ErrProtocol
			}
			s.chunks++
			return nil
		}})
		if err != nil || s.chunks != (i+1)*bursts*width {
			return s, acp.ErrProtocol
		}
	}
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	var stop time.Time
	err = c.Prompt(ctx, acp.Turn{Text: "stop", Delta: func(text string) error {
		if text != "000000stop" || !stop.IsZero() {
			return acp.ErrProtocol
		}
		stop = time.Now()
		cancel()
		return nil
	}})
	if stop.IsZero() || err != context.Canceled {
		return s, acp.ErrProtocol
	}
	s.stop = time.Since(stop)
	return s, nil
}

// The unprivileged client has only the two pipes to the worker. Diagnostics
// use a separate descriptor and contain numeric measurements only.
func loadClient(mode string) error {
	ctx, cancel := context.WithTimeout(context.Background(), 75*time.Second)
	defer cancel()
	if mode == "cold" || mode == "hold" {
		start := time.Now()
		if acp.New(os.Stdin, os.Stdout).Open(ctx, "") != acp.ErrSignIn {
			return acp.ErrProtocol
		}
		if mode == "hold" {
			fmt.Fprintf(os.Stderr, "ISLAND_ACP handshake_us=%d\n", time.Since(start).Microseconds())
			select {
			case <-ctx.Done():
				return ctx.Err()
			case <-time.After(time.Minute):
			}
			fmt.Fprintln(os.Stderr, "ISLAND_ACP hold=sign-in-required prompts=0")
		} else {
			fmt.Fprintln(os.Stderr, "ISLAND_ACP cold=sign-in-required")
		}
		return nil
	}
	stats, err := streamClient(ctx, os.Stdin, os.Stdout, loadTurns)
	if err != nil {
		return err
	}
	first := stats.first
	slices.Sort(first)
	fmt.Fprintf(os.Stderr, "ISLAND_ACP chunks=%d first_us_p50=%d p95=%d p99=%d max=%d stop_us=%d\n", stats.chunks, first[29].Microseconds(), first[56].Microseconds(), first[59].Microseconds(), first[len(first)-1].Microseconds(), stats.stop.Microseconds())
	return nil
}
