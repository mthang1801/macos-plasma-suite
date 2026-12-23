package text

import "testing"

func TestFold(t *testing.T) {
	for _, tc := range []struct{ in, want string }{
		{"", ""},
		{"plain name.go", "plain name.go"},
		{"README.MD", "readme.md"},
		{"Lịch đi Đà Lạt", "lich di da lat"},
		// The same words with the marks typed as separate characters.
		{"Li\u0323ch đi Đa\u0300 La\u0323t", "lich di da lat"},
		{"\u00dcBER 日本", "über 日本"},
	} {
		if got := Fold(tc.in); got != tc.want {
			t.Errorf("Fold(%q) = %q, want %q", tc.in, got, tc.want)
		}
	}
}
