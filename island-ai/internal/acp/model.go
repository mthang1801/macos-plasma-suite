package acp

import (
	"context"
	"errors"
	"strings"
)

var ErrChooseModel = errors.New("explicit model selection required")

type settings struct{ ConfigOptions []option }
type option struct {
	ID, Category, Type, CurrentValue string
	Options                          []struct{ Value string }
}

func (s settings) model() option {
	for _, o := range s.ConfigOptions {
		if o.Category == "model" && o.Type == "select" {
			return o
		}
	}
	return option{}
}

func (o option) offers(value string) bool {
	for _, v := range o.Options {
		if v.Value == value {
			return true
		}
	}
	return false
}

func (s settings) thought() option {
	for _, o := range s.ConfigOptions {
		if o.ID == "thought_level" && o.Type == "select" {
			return o
		}
	}
	return option{}
}

func (c *Client) set(ctx context.Context, option option, value string) error {
	if option.ID == "" || !option.offers(value) {
		return ErrChooseModel
	}
	if option.CurrentValue == value {
		return ctx.Err()
	}
	var next settings
	if err := c.call(ctx, "session/set_config_option", map[string]string{
		"sessionId": c.session, "configId": option.ID, "value": value,
	}, &next); err != nil {
		return err
	}
	c.config = next
	for _, o := range next.ConfigOptions {
		if o.ID == option.ID && o.CurrentValue == value && o.offers(value) {
			return nil
		}
	}
	return ErrChooseModel
}

// ConfigOption is a read-only summary of a selectable session config option.
type ConfigOption struct {
	ID, Category string
	Values       []string
}

// ConfigOptions returns the select options advertised by the current session.
func (c *Client) ConfigOptions() []ConfigOption {
	var out []ConfigOption
	for _, o := range c.config.ConfigOptions {
		if o.Type != "select" || o.ID == "" {
			continue
		}
		values := make([]string, 0, len(o.Options))
		for _, v := range o.Options {
			values = append(values, v.Value)
		}
		out = append(out, ConfigOption{ID: o.ID, Category: o.Category, Values: values})
	}
	return out
}

// Select accepts both combined model IDs and separate thought_level options.
// A missing explicit preference always requires another user decision.
func (c *Client) Select(ctx context.Context, choice string) (string, error) {
	c.confirmed = false
	m := c.config.model()
	auto := choice == ""
	if auto {
		switch {
		case m.offers("gemini-4-hydrogen-medium"):
			choice = "gemini-4-hydrogen-medium"
		case m.offers("gemini-4-hydrogen"):
			choice = "gemini-4-hydrogen"
		case strings.HasPrefix(c.defaultID, "gemini-"):
			choice = c.defaultID
		default:
			return "", ErrChooseModel
		}
	}
	if err := c.set(ctx, m, choice); err != nil {
		return "", err
	}
	if auto {
		effort := c.config.thought()
		if effort.ID != "" {
			if err := c.set(ctx, effort, "medium"); err != nil {
				return "", err
			}
		} else if !strings.HasSuffix(choice, "-medium") {
			return "", ErrChooseModel
		}
	}
	if c.config.model().CurrentValue != choice {
		return "", ErrChooseModel
	}
	c.confirmed = true
	return choice, nil
}
