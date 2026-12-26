package broker

import (
	"strings"
	"time"
	"unicode/utf8"
)

// The broker and the parser share the answer. Only the suffix from start can change.
type mdStream struct {
	id, conv     int
	source       *strings.Builder
	start, fixed int
	rows         []trialBlock
	parsed       int
	updated      time.Time
}

func newMDStream(id, conv int) *mdStream {
	return &mdStream{id: id, conv: conv, source: new(strings.Builder)}
}

func (s *mdStream) Feed(chunk string) {
	s.source.WriteString(chunk)
	s.refresh()
}

func (s *mdStream) refresh() {
	size := s.source.Len()
	if size == s.parsed {
		return
	}
	// Grow geometrically during bursts. A quiet poll catches up within five ticks.
	open := s.parsed - s.start
	if open > 1024 && size-s.parsed < open/12 && time.Since(s.updated) < 180*time.Millisecond {
		return
	}
	s.updated = time.Now()
	s.parsed = size
	raw := s.source.String()[s.start:]
	// A byte cut can split a rune or a CRLF.
	for i := len(raw) - 1; i >= 0 && len(raw)-i < utf8.UTFMax; i-- {
		if utf8.RuneStart(raw[i]) {
			if !utf8.FullRuneInString(raw[i:]) {
				raw = raw[:i]
			}
			break
		}
	}
	raw = strings.TrimSuffix(raw, "\r")
	w := mdWriter{id: s.id, conv: s.conv, blocks: s.rows[:s.fixed]}
	clear(s.rows[s.fixed:])
	line, fixed := w.parse(mdNormalize(raw), true)
	// Count source bytes before normalization, including both bytes of CRLF.
	for ; line > 0; line-- {
		i := strings.IndexAny(raw, "\r\n")
		n := i + 1
		if strings.HasPrefix(raw[i:], "\r\n") {
			n++
		}
		s.start += n
		raw = raw[n:]
	}
	// A small completed block must not pin a previous growth of the builder.
	for i := s.fixed; i < fixed; i++ {
		switch w.blocks[i].Kind {
		case "code", "diff", "table":
			w.blocks[i].Text = strings.Clone(w.blocks[i].Text)
		}
	}
	s.rows, s.fixed = w.blocks, fixed
}

// The final row also carries the answer's status and actions.
func (s *mdStream) Published() []trialBlock { return s.rows[:max(0, s.fixed-1)] }
func (s *mdStream) Tail() []trialBlock      { return s.rows[len(s.Published()):] }

func (s *mdStream) Finish() []trialBlock {
	w := mdWriter{id: s.id, conv: s.conv, blocks: s.rows[:s.fixed]}
	return w.finish(s.source.String(), s.start)
}

func mdPartialFence(line string) bool {
	s, ok := mdLeadSpace(line)
	return ok && strings.Trim(s, "`") == ""
}

// Wait for enough of the last line to tell a marker from literal text.
func mdHeldStart(line string) bool {
	t := strings.TrimSpace(line)
	switch t {
	case "-", "+", "*", "--", "---", "@", "@@", "`", "``":
		return true
	}
	if strings.HasPrefix(t, "|") || (len(t) <= 6 && strings.Trim(t, "#") == "") {
		return true
	}
	if len(t) >= 5 && strings.HasPrefix("diff --git ", t) {
		return true
	}
	return len(t) > 1 && strings.HasSuffix(t, ".") && strings.Trim(t[:len(t)-1], "0123456789") == ""
}
