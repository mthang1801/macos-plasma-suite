package main

import (
	"regexp"
	"strings"
)

var sampleMark = []struct {
	name string
	re   *regexp.Regexp
}{
	{"image", regexp.MustCompile(`(?i)\bcam\s*47\b`)},
	{"text", regexp.MustCompile(`(?i)\bkiwi\s*58\b`)},
	{"pdf", regexp.MustCompile(`(?i)\blam\s*82\b`)},
	{"voice", regexp.MustCompile(`(?i)\b(36|thirty[ -]six)\b`)},
	{"license", regexp.MustCompile(`(?i)\bvalid license\b`)},
}

// sampleMarks names the markers of our own test files found in a reply. The
// serial trace gets these fixed labels and nothing else of the reply.
func sampleMarks(reply string) string {
	var found []string
	for _, m := range sampleMark {
		if m.re.MatchString(reply) {
			found = append(found, m.name)
		}
	}
	if found == nil {
		return "none"
	}
	return strings.Join(found, ",")
}
