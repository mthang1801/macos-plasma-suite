package acp

import (
	"context"
	"errors"
	"strings"
	"unicode"
	"unicode/utf8"
)

const (
	maxModels     = 32
	maxEfforts    = 8
	maxValueBytes = 128
	maxNameRunes  = 64
	geminiPrefix  = "gemini-"
)

var ErrChooseModel = errors.New("explicit model selection required")

// Choice describes a selectable model or reasoning effort.
type Choice struct {
	Value, Name string
	Current     bool
}

type settings struct{ ConfigOptions []option }
type option struct {
	ID, Category, Type, CurrentValue string
	Options                          []struct{ Value, Name string }
}

type modelEntry struct {
	value      string
	name       string
	plainValue string
	efforts    []effortEntry
}

type effortEntry struct {
	value string
	name  string
	wire  string
}

func isBidi(r rune) bool {
	return r == 0x061C || (r >= 0x200E && r <= 0x200F) ||
		(r >= 0x202A && r <= 0x202E) || (r >= 0x2066 && r <= 0x2069)
}

func isSafeValue(s string) bool {
	if len(s) == 0 || len(s) > maxValueBytes || !utf8.ValidString(s) {
		return false
	}
	for _, r := range s {
		ok := (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') ||
			(r >= '0' && r <= '9') || r == '.' || r == '_' || r == '-'
		if !ok {
			return false
		}
	}
	return true
}

// IsSupportedModel reports whether s is a safe Gemini, Claude Sonnet, or Claude Opus model ID.
func IsSupportedModel(s string) bool {
	if !isSafeValue(s) {
		return false
	}
	if strings.HasPrefix(s, geminiPrefix) {
		return true
	}
	for _, family := range []string{"claude-sonnet", "claude-opus"} {
		if s == family || (strings.HasPrefix(s, family+"-") && len(s) > len(family)+1 && !strings.HasSuffix(s, "-")) {
			return true
		}
	}
	return false
}

func isUsableName(s string) bool {
	if !utf8.ValidString(s) || strings.TrimSpace(s) == "" || utf8.RuneCountInString(s) > maxNameRunes {
		return false
	}
	for _, r := range s {
		if unicode.IsControl(r) || isBidi(r) {
			return false
		}
	}
	return true
}

func deriveName(value string) string {
	parts := strings.FieldsFunc(value, func(r rune) bool { return r == '-' || r == '_' })
	for i, p := range parts {
		if p == "" {
			continue
		}
		r, size := utf8.DecodeRuneInString(p)
		parts[i] = string(unicode.ToUpper(r)) + p[size:]
	}
	return strings.Join(parts, " ")
}

func isEffortSuffix(s string) bool {
	switch s {
	case "minimal", "low", "medium", "high", "xhigh", "max":
		return true
	default:
		return false
	}
}

func splitCombinedModel(value string) (base, effort string) {
	idx := strings.LastIndexByte(value, '-')
	if idx < 0 {
		return value, ""
	}
	suffix := value[idx+1:]
	if !isEffortSuffix(suffix) {
		return value, ""
	}
	candidate := value[:idx]
	if !IsSupportedModel(candidate) {
		return value, ""
	}
	return candidate, suffix
}

func stripEffortFromName(name, effort string) string {
	lower := strings.ToLower(name)
	for _, sep := range []string{" (" + effort + ")", " - " + effort, " · " + effort, " " + effort} {
		if strings.HasSuffix(lower, sep) {
			trimmed := strings.TrimSpace(name[:len(name)-len(sep)])
			if trimmed != "" {
				return trimmed
			}
		}
	}
	return name
}

func resolveName(raw, value, effort string) (string, bool) {
	name := strings.TrimSpace(raw)
	if isUsableName(name) && effort != "" {
		name = stripEffortFromName(name, effort)
	}
	if !isUsableName(name) {
		name = deriveName(value)
	}
	if !isUsableName(name) {
		return "", false
	}
	return name, true
}

func parseCatalog(s settings) (entries []modelEntry, curModel, curEffort string, separateThought bool) {
	m := s.model()
	if m.ID == "" {
		return nil, "", "", false
	}
	th := s.thought()
	separateThought = th.ID != ""
	if separateThought {
		efforts := make([]effortEntry, 0, min(len(th.Options), maxEfforts))
		seenEff := make(map[string]bool, len(th.Options))
		for _, opt := range th.Options {
			if len(efforts) >= maxEfforts || !isSafeValue(opt.Value) || seenEff[opt.Value] {
				continue
			}
			name, ok := resolveName(opt.Name, opt.Value, "")
			if !ok {
				continue
			}
			seenEff[opt.Value] = true
			efforts = append(efforts, effortEntry{value: opt.Value, name: name, wire: opt.Value})
		}
		seenModel := make(map[string]bool, len(m.Options))
		for _, opt := range m.Options {
			if len(entries) >= maxModels || !IsSupportedModel(opt.Value) || seenModel[opt.Value] {
				continue
			}
			name, ok := resolveName(opt.Name, opt.Value, "")
			if !ok {
				continue
			}
			seenModel[opt.Value] = true
			ec := make([]effortEntry, len(efforts))
			copy(ec, efforts)
			entries = append(entries, modelEntry{value: opt.Value, name: name, plainValue: opt.Value, efforts: ec})
			if opt.Value == m.CurrentValue {
				curModel = opt.Value
			}
		}
		if curModel != "" && seenEff[th.CurrentValue] {
			curEffort = th.CurrentValue
		}
		return entries, curModel, curEffort, true
	}

	byBase := make(map[string]int)
	for _, opt := range m.Options {
		if !IsSupportedModel(opt.Value) {
			continue
		}
		base, effort := splitCombinedModel(opt.Value)
		idx, exists := byBase[base]
		if !exists {
			if len(entries) >= maxModels {
				continue
			}
			name, ok := resolveName(opt.Name, base, effort)
			if !ok {
				continue
			}
			idx = len(entries)
			byBase[base] = idx
			entries = append(entries, modelEntry{value: base, name: name})
		}
		kept := false
		if effort == "" {
			if entries[idx].plainValue == "" {
				entries[idx].plainValue = opt.Value
				kept = true
			}
		} else if _, dup := findEffortEntry(entries[idx].efforts, effort); !dup && len(entries[idx].efforts) < maxEfforts {
			ename := deriveName(effort)
			if isUsableName(ename) {
				entries[idx].efforts = append(entries[idx].efforts, effortEntry{value: effort, name: ename, wire: opt.Value})
				kept = true
			}
		}
		if kept && opt.Value == m.CurrentValue {
			curModel = base
			curEffort = effort
		}
	}
	return entries, curModel, curEffort, false
}

func findModelEntry(entries []modelEntry, value string) (modelEntry, bool) {
	for _, e := range entries {
		if e.value == value {
			return e, true
		}
	}
	return modelEntry{}, false
}

func findEffortEntry(efforts []effortEntry, value string) (effortEntry, bool) {
	for _, e := range efforts {
		if e.value == value {
			return e, true
		}
	}
	return effortEntry{}, false
}

func pickEffort(efforts []effortEntry, current string) effortEntry {
	if current != "" {
		if e, ok := findEffortEntry(efforts, current); ok {
			return e
		}
	}
	if e, ok := findEffortEntry(efforts, "medium"); ok {
		return e
	}
	return efforts[0]
}

// Models returns the supported models advertised by the current session.
func (c *Client) Models() []Choice {
	entries, curModel, _, _ := parseCatalog(c.config)
	out := make([]Choice, len(entries))
	for i, e := range entries {
		out[i] = Choice{Value: e.value, Name: e.name, Current: e.value == curModel}
	}
	return out
}

// Efforts returns the reasoning efforts for the current supported model.
func (c *Client) Efforts() []Choice {
	entries, curModel, curEffort, _ := parseCatalog(c.config)
	if curModel == "" {
		return []Choice{}
	}
	cur, ok := findModelEntry(entries, curModel)
	if !ok || len(cur.efforts) == 0 {
		return []Choice{}
	}
	out := make([]Choice, len(cur.efforts))
	for i, e := range cur.efforts {
		out[i] = Choice{Value: e.value, Name: e.name, Current: e.value == curEffort}
	}
	return out
}

// SetModel switches to a listed supported model, preserving the current effort when
// offered, otherwise medium, otherwise the first offered effort.
func (c *Client) SetModel(ctx context.Context, value string) error {
	c.confirmed = false
	if c.session == "" || !IsSupportedModel(value) {
		return ErrChooseModel
	}
	m := c.config.model()
	entries, _, curEffort, separateThought := parseCatalog(c.config)
	target, ok := findModelEntry(entries, value)
	if !ok {
		return ErrChooseModel
	}
	if separateThought {
		if err := c.set(ctx, m, target.value); err != nil {
			return err
		}
		th := c.config.thought()
		if th.ID != "" {
			nextEntries, curModel, _, _ := parseCatalog(c.config)
			if curModel != target.value {
				return ErrChooseModel
			}
			nt, ok := findModelEntry(nextEntries, target.value)
			if !ok {
				return ErrChooseModel
			}
			if len(nt.efforts) > 0 {
				wantEffort := pickEffort(nt.efforts, curEffort)
				if err := c.set(ctx, th, wantEffort.wire); err != nil {
					return err
				}
				cm := c.config.model()
				if cm.CurrentValue != target.value || !cm.offers(target.value) || c.config.thought().CurrentValue != wantEffort.wire {
					return ErrChooseModel
				}
			}
		} else if c.config.model().CurrentValue != target.value {
			return ErrChooseModel
		}
		c.confirmed = true
		return nil
	}
	wire := target.plainValue
	if len(target.efforts) > 0 {
		wire = pickEffort(target.efforts, curEffort).wire
	}
	if wire == "" {
		return ErrChooseModel
	}
	if err := c.set(ctx, m, wire); err != nil {
		return err
	}
	if c.config.model().CurrentValue != wire {
		return ErrChooseModel
	}
	c.confirmed = true
	return nil
}

// SetEffort switches the reasoning effort of the current supported model.
func (c *Client) SetEffort(ctx context.Context, value string) error {
	c.confirmed = false
	if c.session == "" || !isSafeValue(value) {
		return ErrChooseModel
	}
	entries, curModel, _, separateThought := parseCatalog(c.config)
	if curModel == "" {
		return ErrChooseModel
	}
	cur, ok := findModelEntry(entries, curModel)
	if !ok {
		return ErrChooseModel
	}
	eff, ok := findEffortEntry(cur.efforts, value)
	if !ok {
		return ErrChooseModel
	}
	if separateThought {
		if err := c.set(ctx, c.config.thought(), eff.wire); err != nil {
			return err
		}
		cm := c.config.model()
		if cm.CurrentValue != cur.value || !cm.offers(cur.value) || c.config.thought().CurrentValue != eff.wire {
			return ErrChooseModel
		}
		c.confirmed = true
		return nil
	}
	if err := c.set(ctx, c.config.model(), eff.wire); err != nil {
		return err
	}
	if c.config.model().CurrentValue != eff.wire {
		return ErrChooseModel
	}
	c.confirmed = true
	return nil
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
	for _, o := range next.ConfigOptions {
		if o.ID == option.ID && o.CurrentValue == value && o.offers(value) {
			c.config = next
			return nil
		}
	}
	if next.model().ID != "" {
		c.config = next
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
	// Without a separate level only a "-medium" model is a default. Say so
	// before anything is sent.
	if auto && c.config.thought().ID == "" && !strings.HasSuffix(choice, "-medium") {
		return "", ErrChooseModel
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
