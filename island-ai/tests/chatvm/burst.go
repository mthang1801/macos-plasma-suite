package main

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"strconv"
	"strings"
	"sync"

	"github.com/godbus/dbus/v5"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
)

// One synthetic transcript per pull, including the part which must not
// reach QML after Stop. No timers, CLI, filesystem or remote transport.
type burstFeed struct {
	mu   sync.Mutex
	next int
}

type requests struct{ bytes.Buffer }

func (*requests) Close() error { return nil }

func (f *burstFeed) Burst() (string, *dbus.Error)     { return f.turn(false) }
func (f *burstFeed) StopBurst() (string, *dbus.Error) { return f.turn(true) }

func (f *burstFeed) turn(stop bool) (string, *dbus.Error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	const width = 64
	var replies strings.Builder
	replies.Grow(12 << 10)
	replies.WriteString(`{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1}}
{"jsonrpc":"2.0","id":2,"result":{"sessionId":"soak","configOptions":[{"id":"model","category":"model","type":"select","currentValue":"fixture","options":[{"value":"fixture"}]}]}}
`)
	for i := range width {
		replies.WriteString(`{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"soak","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"`)
		replies.WriteString(strconv.Itoa(f.next + i))
		replies.WriteString("\"}}}}\n")
	}
	replies.WriteString(`{"jsonrpc":"2.0","id":3,"result":{"stopReason":"end_turn"}}` + "\n")
	var out requests
	c := acp.New(io.NopCloser(strings.NewReader(replies.String())), &out)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	if err := c.Open(ctx, ""); err != nil {
		return "", dbus.MakeFailedError(err)
	}
	if _, err := c.Select(ctx, "fixture"); err != nil {
		return "", dbus.MakeFailedError(err)
	}
	ids := make([]int, 0, width)
	err := c.Prompt(ctx, acp.Turn{Text: "burst", Delta: func(s string) error {
		id, err := strconv.Atoi(s)
		if err != nil || id != f.next+len(ids) {
			return acp.ErrProtocol
		}
		ids = append(ids, id)
		if stop && len(ids) == 13 {
			cancel()
		}
		return nil
	}})
	cancels := bytes.Count(out.Bytes(), []byte(`"method":"session/cancel"`))
	if stop {
		if err != context.Canceled || len(ids) != 13 || cancels != 1 || c.Prompt(context.Background(), acp.Turn{Text: "stale"}) != acp.ErrChooseModel {
			return "", dbus.MakeFailedError(acp.ErrProtocol)
		}
	} else if err != nil || len(ids) != width || cancels != 0 {
		return "", dbus.MakeFailedError(acp.ErrProtocol)
	}
	f.next += width
	data, err := json.Marshal(ids)
	if err != nil {
		return "", dbus.MakeFailedError(err)
	}
	return string(data), nil
}
