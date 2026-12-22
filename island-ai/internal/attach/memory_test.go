//go:build !race

// The race detector allocates on its own, so its numbers mean nothing here.
// test-offline.sh runs this file in its coverage pass.
package attach

import (
	"bytes"
	"image"
	"image/jpeg"
	"runtime"
	"testing"
	"time"
)

// 48 MP is an ordinary phone photo. Rotating before scaling needs 190 MB more.
func TestPhonePhotoStaysBounded(t *testing.T) {
	src := image.NewYCbCr(image.Rect(0, 0, 8000, 6000), image.YCbCrSubsampleRatio420)
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, src, &jpeg.Options{Quality: 50}); err != nil {
		t.Fatal(err)
	}
	data := withOrientation(buf.Bytes(), 6)
	src = nil
	var before, after runtime.MemStats
	runtime.GC()
	runtime.ReadMemStats(&before)
	start := time.Now()
	item, err := FromImage(data, "a.jpg")
	runtime.ReadMemStats(&after)
	if err != nil {
		t.Fatal(err)
	}
	cfg, _ := jpeg.DecodeConfig(bytes.NewReader(item.Data))
	if cfg.Width >= cfg.Height || cfg.Width*cfg.Height > maxImageOutPixels {
		t.Fatalf("%d x %d", cfg.Width, cfg.Height)
	}
	allocated := (after.TotalAlloc - before.TotalAlloc) >> 20
	t.Logf("%d MiB allocated in %v", allocated, time.Since(start))
	if allocated > 220 {
		t.Errorf("allocated %d MiB", allocated)
	}
}

func withOrientation(jpg []byte, o byte) []byte {
	tiff := []byte{'M', 'M', 0, 42, 0, 0, 0, 8, 0, 1, 0x01, 0x12, 0, 3, 0, 0, 0, 1, 0, o, 0, 0, 0, 0, 0, 0}
	body := append([]byte("Exif\x00\x00"), tiff...)
	seg := append([]byte{0xFF, 0xE1, byte((len(body) + 2) >> 8), byte(len(body) + 2)}, body...)
	return append(append(append([]byte{}, jpg[:2]...), seg...), jpg[2:]...)
}
