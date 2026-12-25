package broker

import "testing"

func TestSampleMarks(t *testing.T) {
	for _, c := range []struct{ reply, want string }{
		{"Ảnh ghi **CAM 47**, còn ghi chú là KIWI 58.", "image,text"},
		{"Mã là LAM 82.", "pdf"},
		{"The speaker says “eleven thirty-six”.", "voice"},
		{"Đoạn ghi âm nói số 36", "voice"},
		{"Mã 136 và 361", "none"},
		{"You do not have a valid license of this product.", "license"},
		{"", "none"},
	} {
		if got := sampleMarks(c.reply); got != c.want {
			t.Errorf("sampleMarks(%q) = %q, want %q", c.reply, got, c.want)
		}
	}
}
