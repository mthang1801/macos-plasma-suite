package acp

import (
	"encoding/json"
	"strings"
)

// SetupShape describes what session/new offered, for diagnosis only.
// It holds counts and fixed labels, never IDs, names or messages.
type SetupShape struct {
	// Options is the number of config options, or -1 without the field.
	Options int
	// Models counts the entries of the older "models" field. It is -1
	// without the field and -2 when the field has an unknown shape.
	Models, GeminiModels int
	// Updates counts config_option_update notifications seen so far.
	Updates int
	Kinds   []OptionShape
}

// OptionShape labels one config option. Unknown words become "other".
type OptionShape struct {
	Category, Type string
	Values, Gemini int
}

const maxShapeOptions = 8

// SetupShape reports the shape of the latest session/new or session/load.
func (c *Client) SetupShape() SetupShape {
	s := c.shape
	s.Updates = c.updates
	return s
}

type sessionReply struct {
	SessionID string
	settings
	shape SetupShape
}

func (r *sessionReply) UnmarshalJSON(raw []byte) error {
	type plain sessionReply
	if err := json.Unmarshal(raw, (*plain)(r)); err != nil {
		return err
	}
	r.shape = shapeOf(raw)
	return nil
}

func shapeOf(raw []byte) SetupShape {
	s := SetupShape{Options: -1, Models: -1}
	var top struct{ ConfigOptions, Models json.RawMessage }
	if json.Unmarshal(raw, &top) != nil {
		return s
	}
	type value struct {
		Value   string
		Options []struct{ Value string }
	}
	var options []struct {
		Category, Type string
		Options        []value
	}
	if present(top.ConfigOptions) && json.Unmarshal(top.ConfigOptions, &options) == nil {
		s.Options = len(options)
		for _, o := range options[:min(len(options), maxShapeOptions)] {
			kind := OptionShape{
				Category: known(o.Category, "model", "mode", "thought_level", "model_config"),
				Type:     known(o.Type, "select", "boolean"),
			}
			count := func(v string) {
				kind.Values++
				if strings.HasPrefix(v, geminiPrefix) {
					kind.Gemini++
				}
			}
			for _, v := range o.Options {
				if len(v.Options) == 0 {
					count(v.Value)
				}
				for _, nested := range v.Options {
					count(nested.Value)
				}
			}
			s.Kinds = append(s.Kinds, kind)
		}
	}
	if present(top.Models) {
		var models struct{ AvailableModels []struct{ ModelID string } }
		if json.Unmarshal(top.Models, &models) != nil {
			s.Models = -2
			return s
		}
		s.Models = len(models.AvailableModels)
		for _, m := range models.AvailableModels {
			if strings.HasPrefix(m.ModelID, geminiPrefix) {
				s.GeminiModels++
			}
		}
	}
	return s
}

// TurnReport counts what happened in the latest turn, for diagnosis only.
// Tool is a fixed ACP tool kind, "other" or "none", never a title or path.
type TurnReport struct {
	Tools, Asked int
	Tool         string
}

// TurnReport reports the latest turn.
func (c *Client) TurnReport() TurnReport {
	r := c.report
	r.Tool = known(r.Tool, "read", "edit", "delete", "move", "search", "execute", "think", "fetch")
	return r
}

func (c *Client) count(f *frame) {
	switch u := f.Params.Update; u.SessionUpdate {
	case "config_option_update":
		c.updates++
	case "tool_call":
		c.report.Tools++
		if c.report.Tool == "" {
			c.report.Tool = u.Kind
		}
	}
}

func present(raw json.RawMessage) bool { return len(raw) > 0 && string(raw) != "null" }

func known(word string, words ...string) string {
	if word == "" {
		return "none"
	}
	for _, w := range words {
		if word == w {
			return w
		}
	}
	return "other"
}
