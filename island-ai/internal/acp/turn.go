package acp

import (
	"bytes"
	"context"
	"image"
	"image/jpeg"
	"image/png"
	"net/url"
	"strings"
	"sync/atomic"
	"time"
	"unicode/utf8"
)

const (
	maxAttachments     = 5
	maxAttachmentBytes = 20 << 20
	maxImageBytes      = 5 << 20
	maxImagePixels     = 8_000_000
)

// Attachment is one sanitized payload sent as an ACP content block.
// Kind is one of image, audio, text or pdf.
type Attachment struct {
	Kind, Name, MIME string
	Data             []byte
}

type Turn struct {
	Text        string
	Attachments []Attachment
	Share       bool
	Cancel      <-chan struct{}
	Delta       func(string) error
	// Alive, if set, is called for every line of the CLI during the turn.
	Alive  func()
	Review func(ctx context.Context, toolID, title string) bool
}

type prompt struct {
	SessionID  string           `json:"sessionId"`
	Content    []map[string]any `json:"prompt"`
	cancelFlag *atomic.Bool
	Turn       `json:"-"`
}

// Prompt performs exactly one turn. Synchronous delivery applies backpressure
// at the reader rather than retaining an unbounded backlog of partial answers.
func (c *Client) Prompt(ctx context.Context, t Turn) error {
	if !c.confirmed {
		return ErrChooseModel
	}
	if (t.Text == "" && len(t.Attachments) == 0) || len(t.Attachments) > maxAttachments {
		return ErrDenied
	}
	if len(t.Attachments) > 0 && !t.Share {
		return ErrDenied
	}
	content := make([]map[string]any, 0, len(t.Attachments)+1)
	if t.Text != "" {
		content = append(content, map[string]any{"type": "text", "text": t.Text})
	}
	total := 0
	for _, att := range t.Attachments {
		if att.Name == "" || att.Name == "." || att.Name == ".." || strings.ContainsAny(att.Name, "/\\\x00") || !utf8.ValidString(att.Name) {
			return ErrDenied
		}
		if len(att.Data) == 0 || len(att.Data) > maxAttachmentBytes-total {
			return ErrDenied
		}
		total += len(att.Data)
		block, ok := c.attachmentBlock(att)
		if !ok {
			return ErrDenied
		}
		content = append(content, block)
	}
	if t.Cancel != nil {
		select {
		case <-t.Cancel:
			return ErrCancelled
		default:
		}
	}
	var cancelled atomic.Bool
	p := prompt{SessionID: c.session, Content: content, cancelFlag: &cancelled, Turn: t}
	c.report = TurnReport{}
	var reply struct{ StopReason string }
	if err := c.call(ctx, "session/prompt", p, &reply); err != nil {
		return err
	}
	switch reply.StopReason {
	case "end_turn":
		return nil
	case "max_tokens", "max_turn_requests", "refusal", "cancelled":
		// A turn we have stopped is stopped, whatever else ended it.
		if cancelled.Load() {
			return ErrCancelled
		}
		switch reply.StopReason {
		case "max_tokens", "max_turn_requests":
			return ErrLength
		case "refusal":
			return ErrRefused
		}
		c.failureStage = reply.StopReason // cancelled, and not by us
	default:
		c.failureStage = "stop-reason"
	}
	return ErrProtocol
}

func (c *Client) attachmentBlock(att Attachment) (map[string]any, bool) {
	switch att.Kind {
	case "image":
		if !c.caps.Image || len(att.Data) > maxImageBytes {
			return nil, false
		}
		var (
			cfg image.Config
			err error
		)
		switch att.MIME {
		case "image/png":
			cfg, err = png.DecodeConfig(bytes.NewReader(att.Data))
		case "image/jpeg":
			cfg, err = jpeg.DecodeConfig(bytes.NewReader(att.Data))
		default:
			return nil, false
		}
		if err != nil || cfg.Width <= 0 || cfg.Height <= 0 || cfg.Width > maxImagePixels/cfg.Height {
			return nil, false
		}
		return map[string]any{"type": "image", "mimeType": att.MIME, "data": att.Data}, true
	case "audio":
		if !c.caps.Audio || att.MIME != "audio/wav" {
			return nil, false
		}
		return map[string]any{"type": "audio", "mimeType": att.MIME, "data": att.Data}, true
	case "text":
		if !c.caps.Embedded || att.MIME != "text/plain" || !utf8.Valid(att.Data) || bytes.ContainsRune(att.Data, 0) {
			return nil, false
		}
		return map[string]any{
			"type": "resource",
			"resource": map[string]any{
				"uri":      "attachment:///" + url.PathEscape(att.Name),
				"mimeType": att.MIME,
				"text":     string(att.Data),
			},
		}, true
	case "pdf":
		if !c.caps.Embedded || att.MIME != "application/pdf" {
			return nil, false
		}
		return map[string]any{
			"type": "resource",
			"resource": map[string]any{
				"uri":      "attachment:///" + url.PathEscape(att.Name),
				"mimeType": att.MIME,
				"blob":     att.Data,
			},
		}, true
	default:
		return nil, false
	}
}

// Fixture reviews are single-use. A title is untrusted display text and
// cannot authorize a real desktop action.
func (c *Client) review(ctx, cancelCtx context.Context, t prompt, f frame, cancelled *atomic.Bool) error {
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
	if (cancelled == nil || !cancelled.Load()) && t.SessionID != "" && p.SessionID == t.SessionID && p.ToolCall.ToolCallID != "" {
		chosen := deny
		if t.Review != nil && allow != "" {
			reviewCtx, cancel := context.WithTimeout(cancelCtx, 90*time.Second)
			defer cancel()
			if t.Review(reviewCtx, p.ToolCall.ToolCallID, p.ToolCall.Title) && reviewCtx.Err() == nil {
				chosen = allow
			}
		}
		if chosen != "" && ctx.Err() == nil && (cancelled == nil || !cancelled.Load()) {
			decision = map[string]string{"outcome": "selected", "optionId": chosen}
		}
	}
	return c.writeFrame(map[string]any{"jsonrpc": "2.0", "id": f.ID, "result": map[string]any{"outcome": decision}})
}
