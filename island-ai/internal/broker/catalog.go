package broker

import (
	"encoding/json"
	"io"
	"strings"
	"unicode"
	"unicode/utf8"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/worker"
)

// The catalogue a worker sends is checked before the tab sees it.
const (
	maxCatalogModels  = 32
	maxCatalogEfforts = 8
	maxModelNameRunes = 64
	maxCatalogJSON    = 24 << 10
)

func isBidiRune(r rune) bool {
	return r == 0x061C || (r >= 0x200E && r <= 0x200F) ||
		(r >= 0x202A && r <= 0x202E) || (r >= 0x2066 && r <= 0x2069)
}

func isValidDisplayName(s string) bool {
	if !utf8.ValidString(s) || strings.TrimSpace(s) == "" || utf8.RuneCountInString(s) > maxModelNameRunes {
		return false
	}
	for _, r := range s {
		// Line separators take six bytes each in a page, which must hold a whole catalog.
		if unicode.IsControl(r) || isBidiRune(r) || unicode.In(r, unicode.Zl, unicode.Zp) {
			return false
		}
	}
	return true
}

func validateCatalog(raw string) ([]acp.Choice, []acp.Choice, bool) {
	if len(raw) == 0 || len(raw) > maxCatalogJSON || !utf8.ValidString(raw) {
		return nil, nil, false
	}
	dec := json.NewDecoder(strings.NewReader(raw))
	dec.DisallowUnknownFields()
	var p worker.Catalog
	if err := dec.Decode(&p); err != nil {
		return nil, nil, false
	}
	if err := dec.Decode(&struct{}{}); err != io.EOF {
		return nil, nil, false
	}
	if p.Models == nil || p.Efforts == nil || len(p.Models) > maxCatalogModels || len(p.Efforts) > maxCatalogEfforts {
		return nil, nil, false
	}
	seenModel := make(map[string]bool, len(p.Models))
	curModels := 0
	for _, m := range p.Models {
		if !strings.HasPrefix(m.Value, "gemini-") || !worker.SafeModelValue(m.Value) || !isValidDisplayName(m.Name) || seenModel[m.Value] {
			return nil, nil, false
		}
		seenModel[m.Value] = true
		if m.Current {
			curModels++
		}
	}
	if curModels > 1 {
		return nil, nil, false
	}
	seenEff := make(map[string]bool, len(p.Efforts))
	curEffs := 0
	for _, e := range p.Efforts {
		if !worker.SafeModelValue(e.Value) || !isValidDisplayName(e.Name) || seenEff[e.Value] {
			return nil, nil, false
		}
		seenEff[e.Value] = true
		if e.Current {
			curEffs++
		}
	}
	if curEffs > 1 || (len(p.Efforts) > 0 && curModels == 0) {
		return nil, nil, false
	}
	return p.Models, p.Efforts, true
}
