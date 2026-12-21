package acp

import (
	"bytes"
	"context"
	"image/png"
	"time"
)

type Turn struct {
	// Only synthetic, already sanitized PNG bytes for the offline transcript.
	PNG        []byte
	ShareImage bool
	Text       string
	Delta      func(string) error
	Review     func(ctx context.Context, toolID, title string) bool
}

type prompt struct {
	SessionID string           `json:"sessionId"`
	Content   []map[string]any `json:"prompt"`
	Turn      `json:"-"`
}

// Prompt performs exactly one turn. Synchronous delivery applies backpressure
// at the reader rather than retaining an unbounded backlog of partial answers.
func (c *Client) Prompt(ctx context.Context, t Turn) error {
	if !c.confirmed {
		return ErrChooseModel
	}
	p := prompt{SessionID: c.session, Content: []map[string]any{{"type": "text", "text": t.Text}}, Turn: t}
	if t.PNG != nil {
		if !c.caps.Image || !t.ShareImage || len(t.PNG) > 5<<20 {
			return ErrDenied
		}
		cfg, err := png.DecodeConfig(bytes.NewReader(t.PNG))
		if err != nil || cfg.Height <= 0 || cfg.Width > 8_000_000/cfg.Height {
			return ErrDenied
		}
		p.Content = append(p.Content, map[string]any{"type": "image", "mimeType": "image/png", "data": t.PNG})
	}
	var reply struct{ StopReason string }
	if err := c.call(ctx, "session/prompt", p, &reply); err != nil {
		return err
	}
	if reply.StopReason != "end_turn" {
		switch reply.StopReason {
		case "max_tokens", "max_turn_requests", "refusal", "cancelled":
			c.failureStage = reply.StopReason
		default:
			c.failureStage = "stop-reason"
		}
		return ErrProtocol
	}
	return nil
}

// Fixture reviews are single-use. A title is untrusted display text and
// cannot authorize a real desktop action.
func (c *Client) review(ctx context.Context, t prompt, f frame) error {
	decision := map[string]string{"outcome": "cancelled"}
	p := f.Params
	var allow, deny string
	seen := map[string]bool{}
	for _, opt := range p.Options {
		if opt.OptionID == "" || seen[opt.OptionID] {
			return ErrProtocol
		}
		seen[opt.OptionID] = true
		switch opt.Kind {
		case "allow_once":
			allow = opt.OptionID
		case "reject_once":
			deny = opt.OptionID
		}
	}
	if t.SessionID != "" && p.SessionID == t.SessionID && p.ToolCall.ToolCallID != "" {
		chosen := deny
		if t.Review != nil && allow != "" {
			reviewCtx, cancel := context.WithTimeout(ctx, 90*time.Second)
			defer cancel()
			if t.Review(reviewCtx, p.ToolCall.ToolCallID, p.ToolCall.Title) && reviewCtx.Err() == nil {
				chosen = allow
			}
		}
		if chosen != "" && ctx.Err() == nil {
			decision = map[string]string{"outcome": "selected", "optionId": chosen}
		}
	}
	return c.out.Encode(map[string]any{"jsonrpc": "2.0", "id": f.ID, "result": map[string]any{"outcome": decision}})
}
