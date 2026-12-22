package attach

import "regexp"

// RE2 guarantees linear-time matching with no backtracking on bounded text input.
var secretPatterns = []*regexp.Regexp{
	regexp.MustCompile(`-----BEGIN (?:[A-Z0-9 ]{1,32} )?PRIVATE KEY-----`),
	regexp.MustCompile(`\b(?:AKIA|ASIA)[0-9A-Z]{16}\b`),
	regexp.MustCompile(`\bgh[pousr]_[A-Za-z0-9]{16,255}\b`),
	regexp.MustCompile(`\bAIza[0-9A-Za-z_-]{20,64}\b`),
	regexp.MustCompile(`\bgithub_pat_[A-Za-z0-9_]{20,255}\b`),
	regexp.MustCompile(`\bsk-[A-Za-z0-9_-]{20,255}\b`),
	regexp.MustCompile(`\bxox[abeoprs]-[A-Za-z0-9-]{10,255}\b`),
	// A quoted value, as in source code and JSON.
	regexp.MustCompile(`(?i)(?:password|passwd|pwd|secret|token|api[_-]?key)["']?\s*[:=]\s*["'][^"'\s${}<>]{4,}["']`),
	// A bare value to the end of the line, as in .env, INI and YAML. It needs
	// a digit, so that ordinary code and prose do not match.
	regexp.MustCompile(`(?im)^[ \t]*(?:export[ \t]+)?[a-z0-9_.-]*(?:password|passwd|pwd|secret|token|api[_-]?key)[ \t]*[:=][ \t]*[^\s"'(){}<>$;,]*[0-9][^\s"'(){}<>$;,]*[ \t]*\r?$`),
}

func hasSecret(data []byte) bool {
	for _, re := range secretPatterns {
		if re.Match(data) {
			return true
		}
	}
	return false
}
