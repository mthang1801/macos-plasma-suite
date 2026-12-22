package attach

import (
	"bytes"
	"encoding/binary"
	"errors"
	"fmt"
	"hash/crc32"
	"image"
	"image/color"
	"image/jpeg"
	"image/png"
	"math"
	"math/rand/v2"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"
	"unicode/utf8"
)

func openNonBlock(t *testing.T, path string) *os.File {
	t.Helper()
	fd, err := syscall.Open(path, syscall.O_RDONLY|syscall.O_NONBLOCK|syscall.O_CLOEXEC, 0)
	if err != nil {
		t.Fatalf("open %s: %v", path, err)
	}
	f := os.NewFile(uintptr(fd), path)
	t.Cleanup(func() { _ = f.Close() })
	return f
}

func writeTempFile(t *testing.T, name string, data []byte) *os.File {
	t.Helper()
	p := filepath.Join(t.TempDir(), name)
	if err := os.WriteFile(p, data, 0o600); err != nil {
		t.Fatalf("write %s: %v", p, err)
	}
	return openNonBlock(t, p)
}

func encodePNG(t *testing.T, img image.Image) []byte {
	t.Helper()
	var buf bytes.Buffer
	if err := png.Encode(&buf, img); err != nil {
		t.Fatalf("png.Encode: %v", err)
	}
	return buf.Bytes()
}

func insertPNGChunkBeforeIEND(t *testing.T, raw []byte, chunkType string, payload []byte) []byte {
	t.Helper()
	if len(chunkType) != 4 {
		t.Fatalf("bad chunk type %q", chunkType)
	}
	var chunk bytes.Buffer
	var lenBuf [4]byte
	binary.BigEndian.PutUint32(lenBuf[:], uint32(len(payload)))
	chunk.Write(lenBuf[:])
	chunk.WriteString(chunkType)
	chunk.Write(payload)
	crc := crc32.NewIEEE()
	crc.Write([]byte(chunkType))
	crc.Write(payload)
	binary.BigEndian.PutUint32(lenBuf[:], crc.Sum32())
	chunk.Write(lenBuf[:])

	// IEND chunk is always the final 12 bytes of a valid PNG.
	if len(raw) < 12 || string(raw[len(raw)-8:len(raw)-4]) != "IEND" {
		t.Fatal("missing IEND chunk")
	}
	out := make([]byte, 0, len(raw)+chunk.Len())
	out = append(out, raw[:len(raw)-12]...)
	out = append(out, chunk.Bytes()...)
	out = append(out, raw[len(raw)-12:]...)
	return out
}

func makePNGWithDims(w, h uint32) []byte {
	var buf bytes.Buffer
	buf.WriteString("\x89PNG\r\n\x1a\n")
	var ihdr [13]byte
	binary.BigEndian.PutUint32(ihdr[0:4], w)
	binary.BigEndian.PutUint32(ihdr[4:8], h)
	ihdr[8] = 8 // bit depth
	ihdr[9] = 6 // RGBA
	var lenBuf [4]byte
	binary.BigEndian.PutUint32(lenBuf[:], uint32(len(ihdr)))
	buf.Write(lenBuf[:])
	buf.WriteString("IHDR")
	buf.Write(ihdr[:])
	crc := crc32.NewIEEE()
	crc.Write([]byte("IHDR"))
	crc.Write(ihdr[:])
	binary.BigEndian.PutUint32(lenBuf[:], crc.Sum32())
	buf.Write(lenBuf[:])
	buf.Write([]byte{0, 0, 0, 0, 'I', 'E', 'N', 'D', 0xAE, 0x42, 0x60, 0x82})
	return buf.Bytes()
}

func makeJPEGWithDims(w, h uint16) []byte {
	var buf bytes.Buffer
	buf.Write([]byte{0xFF, 0xD8})
	// APP0 JFIF header so jpeg.DecodeConfig returns right after SOF0.
	buf.Write([]byte{0xFF, 0xE0, 0x00, 0x10, 'J', 'F', 'I', 'F', 0x00, 0x01, 0x01, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00})
	// SOF0 baseline DCT with 1 component.
	buf.Write([]byte{0xFF, 0xC0, 0x00, 0x0B, 0x08})
	var dims [4]byte
	binary.BigEndian.PutUint16(dims[0:2], h)
	binary.BigEndian.PutUint16(dims[2:4], w)
	buf.Write(dims[:])
	buf.Write([]byte{0x01, 0x01, 0x11, 0x00})
	buf.Write([]byte{0xFF, 0xD9})
	return buf.Bytes()
}

func buildEXIFPayload(orient uint16, bigEndian bool, note string) []byte {
	var bo binary.ByteOrder = binary.LittleEndian
	orderMark := "II"
	if bigEndian {
		bo = binary.BigEndian
		orderMark = "MM"
	}
	numEntries := uint16(1)
	if note != "" {
		numEntries = 2
	}
	tiff := make([]byte, 0, 128)
	tiff = append(tiff, orderMark...)
	var tmp2 [2]byte
	var tmp4 [4]byte
	bo.PutUint16(tmp2[:], 42)
	tiff = append(tiff, tmp2[:]...)
	bo.PutUint32(tmp4[:], 8) // IFD0 offset
	tiff = append(tiff, tmp4[:]...)
	bo.PutUint16(tmp2[:], numEntries)
	tiff = append(tiff, tmp2[:]...)

	// Tag 0x0112: Orientation (SHORT, count 1)
	bo.PutUint16(tmp2[:], 0x0112)
	tiff = append(tiff, tmp2[:]...)
	bo.PutUint16(tmp2[:], 3) // SHORT
	tiff = append(tiff, tmp2[:]...)
	bo.PutUint32(tmp4[:], 1)
	tiff = append(tiff, tmp4[:]...)
	bo.PutUint16(tmp2[:], orient)
	tiff = append(tiff, tmp2[:]...)
	tiff = append(tiff, 0, 0)

	if note != "" {
		noteBytes := append([]byte(note), 0)
		// Offset points right after IFD0 entries + 4-byte next-IFD pointer.
		noteOff := uint32(8 + 2 + int(numEntries)*12 + 4)
		// Tag 0x010E: ImageDescription (ASCII)
		bo.PutUint16(tmp2[:], 0x010E)
		tiff = append(tiff, tmp2[:]...)
		bo.PutUint16(tmp2[:], 2) // ASCII
		tiff = append(tiff, tmp2[:]...)
		bo.PutUint32(tmp4[:], uint32(len(noteBytes)))
		tiff = append(tiff, tmp4[:]...)
		bo.PutUint32(tmp4[:], noteOff)
		tiff = append(tiff, tmp4[:]...)
		tiff = append(tiff, 0, 0, 0, 0) // next IFD = 0
		tiff = append(tiff, noteBytes...)
	} else {
		tiff = append(tiff, 0, 0, 0, 0)
	}

	payload := append([]byte("Exif\x00\x00"), tiff...)
	return payload
}

func injectJPEGAPP1(t *testing.T, raw, payload []byte) []byte {
	t.Helper()
	if len(raw) < 2 || raw[0] != 0xFF || raw[1] != 0xD8 {
		t.Fatal("not a JPEG")
	}
	segLen := len(payload) + 2
	out := make([]byte, 0, len(raw)+len(payload)+4)
	out = append(out, raw[:2]...)
	out = append(out, 0xFF, 0xE1, byte(segLen>>8), byte(segLen))
	out = append(out, payload...)
	out = append(out, raw[2:]...)
	return out
}

func encodeJPEG(t *testing.T, img image.Image, q int) []byte {
	t.Helper()
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, img, &jpeg.Options{Quality: q}); err != nil {
		t.Fatalf("jpeg.Encode: %v", err)
	}
	return buf.Bytes()
}

func makeCornerImage() *image.RGBA {
	img := image.NewRGBA(image.Rect(0, 0, 40, 20))
	gray := color.RGBA{128, 128, 128, 255}
	red := color.RGBA{255, 0, 0, 255}
	green := color.RGBA{0, 255, 0, 255}
	blue := color.RGBA{0, 0, 255, 255}
	yellow := color.RGBA{255, 255, 0, 255}
	for y := 0; y < 20; y++ {
		for x := 0; x < 40; x++ {
			c := gray
			switch {
			case x < 10 && y < 10:
				c = red
			case x >= 30 && y < 10:
				c = green
			case x < 10 && y >= 10:
				c = blue
			case x >= 30 && y >= 10:
				c = yellow
			}
			img.SetRGBA(x, y, c)
		}
	}
	return img
}

func classifyColor(c color.Color) string {
	r, g, b, _ := c.RGBA()
	r8, g8, b8 := r>>8, g>>8, b>>8
	switch {
	case r8 > 180 && g8 < 80 && b8 < 80:
		return "red"
	case r8 < 80 && g8 > 180 && b8 < 80:
		return "green"
	case r8 < 80 && g8 < 80 && b8 > 180:
		return "blue"
	case r8 > 180 && g8 > 180 && b8 < 80:
		return "yellow"
	default:
		return fmt.Sprintf("rgb(%d,%d,%d)", r8, g8, b8)
	}
}

func TestTypeComesFromContent(t *testing.T) {
	pngBytes := encodePNG(t, makeCornerImage())
	jpegBytes := encodeJPEG(t, makeCornerImage(), 85)

	item, err := Load(writeTempFile(t, "a.txt", pngBytes), "a.txt")
	if err != nil {
		t.Fatalf("PNG named a.txt: %v", err)
	}
	if item.Kind != "image" || item.MIME != "image/png" {
		t.Fatalf("got kind=%q mime=%q, want image/png", item.Kind, item.MIME)
	}
	if item.Thumb == nil {
		t.Fatal("expected PNG thumbnail")
	}

	item, err = Load(writeTempFile(t, "a.md", jpegBytes), "a.md")
	if err != nil {
		t.Fatalf("JPEG named a.md: %v", err)
	}
	if item.Kind != "image" || item.MIME != "image/jpeg" {
		t.Fatalf("got kind=%q mime=%q, want image/jpeg", item.Kind, item.MIME)
	}

	bomText := append([]byte{0xEF, 0xBB, 0xBF}, []byte("xin chào")...)
	item, err = Load(writeTempFile(t, "bom.txt", bomText), "bom.txt")
	if err != nil {
		t.Fatalf("BOM text: %v", err)
	}
	if item.Kind != "text" || item.MIME != "text/plain" || !bytes.Equal(item.Data, bomText) {
		t.Fatalf("BOM text mismatch: kind=%q mime=%q data=%x", item.Kind, item.MIME, item.Data)
	}
	if item.Thumb != nil || item.Warn != "" {
		t.Fatalf("unexpected thumb/warn on clean text: thumb=%d warn=%q", len(item.Thumb), item.Warn)
	}

	// Text whose bytes 4..8 happen to spell "ftyp" must still be accepted as text.
	item, err = Load(writeTempFile(t, "code.go", []byte("var ftype = 1\n")), "code.go")
	if err != nil || item.Kind != "text" {
		t.Fatalf("var ftype text rejected: item=%+v err=%v", item, err)
	}

	// Known binary containers must return ErrType even when they are valid UTF-8 without NUL.
	rejected := []struct {
		name string
		data []byte
	}{
		{"a.md", []byte("\x7fELF\x02\x01\x01")},
		{"a.zip", []byte("PK\x03\x04\x14\x01\x01\x01")},
		{"a.docx", []byte("PK\x03\x04word/document.xml")},
		{"a.mp4", []byte("\x00\x00\x00\x18ftypisom\x00\x00\x02\x00")},
		{"utf8.mp4", []byte("    ftypisom    ")},
		{"a.gif", []byte("GIF89a")},
		{"a.wav", []byte("RIFF    WAVEfmt ")},
		{"a.webp", []byte("RIFF    WEBPVP8 ")},
		{"a.ogg", []byte("OggS\x02")},
		{"a.flac", []byte("fLaC")},
	}
	for _, tc := range rejected {
		_, err := Load(writeTempFile(t, tc.name, tc.data), tc.name)
		if !errors.Is(err, ErrType) {
			t.Errorf("%s: got err=%v, want ErrType", tc.name, err)
		}
	}
}

func TestImageDropsMetadata(t *testing.T) {
	const gpsMarker = "SECRET_GPS_COORD_37.7749"
	const pngMarker = "SECRET_PNG_TEXT_METADATA"

	rawJPEG := injectJPEGAPP1(t, encodeJPEG(t, makeCornerImage(), 90), buildEXIFPayload(1, false, gpsMarker))
	item, err := FromImage(rawJPEG, "photo.jpg")
	if err != nil {
		t.Fatalf("FromImage JPEG: %v", err)
	}
	if item.Kind != "image" || item.MIME != "image/jpeg" {
		t.Fatalf("got kind=%q mime=%q", item.Kind, item.MIME)
	}
	if bytes.Contains(item.Data, []byte(gpsMarker)) || bytes.Contains(item.Data, []byte("Exif\x00\x00")) {
		t.Fatal("JPEG output retained EXIF/GPS metadata")
	}
	if _, err := jpeg.Decode(bytes.NewReader(item.Data)); err != nil {
		t.Fatalf("JPEG output invalid: %v", err)
	}

	// PNG with alpha + tEXt chunk: metadata dropped, alpha preserved.
	alphaImg := image.NewNRGBA(image.Rect(0, 0, 120, 60))
	for y := 0; y < 60; y++ {
		for x := 0; x < 120; x++ {
			alphaImg.SetNRGBA(x, y, color.NRGBA{R: 20, G: 140, B: 220, A: 128})
		}
	}
	rawPNG := insertPNGChunkBeforeIEND(t, encodePNG(t, alphaImg), "tEXt", []byte("Comment\x00"+pngMarker))
	item, err = FromImage(rawPNG, "alpha.png")
	if err != nil {
		t.Fatalf("FromImage PNG: %v", err)
	}
	if item.Kind != "image" || item.MIME != "image/png" {
		t.Fatalf("got kind=%q mime=%q", item.Kind, item.MIME)
	}
	if bytes.Contains(item.Data, []byte(pngMarker)) || bytes.Contains(item.Data, []byte("tEXt")) {
		t.Fatal("PNG output retained tEXt metadata")
	}
	decoded, err := png.Decode(bytes.NewReader(item.Data))
	if err != nil {
		t.Fatalf("PNG output invalid: %v", err)
	}
	_, _, _, a := decoded.At(10, 10).RGBA()
	if got := a >> 8; got < 120 || got > 136 {
		t.Fatalf("PNG alpha lost: got %d, want ~128", got)
	}

	// Thumb for 120x60 is centred square crop 60x60 with rounded corners; 40x20 is 20x20 (never upscaled).
	thumb, err := png.Decode(bytes.NewReader(item.Thumb))
	if err != nil {
		t.Fatalf("thumb PNG invalid: %v", err)
	}
	if b := thumb.Bounds(); b.Dx() != 60 || b.Dy() != 60 {
		t.Fatalf("thumb size=%dx%d, want 60x60", b.Dx(), b.Dy())
	}
	if _, _, _, ta := thumb.At(0, 0).RGBA(); ta != 0 {
		t.Fatalf("thumb corner (0,0) alpha=%d, want 0", ta)
	}
	if _, _, _, ca := thumb.At(30, 30).RGBA(); ca>>8 < 120 || ca>>8 > 136 {
		t.Fatalf("thumb center alpha=%d, want ~128", ca>>8)
	}

	smallItem, err := FromImage(encodePNG(t, makeCornerImage()), "small.png")
	if err != nil {
		t.Fatalf("FromImage small PNG: %v", err)
	}
	smallThumb, err := png.Decode(bytes.NewReader(smallItem.Thumb))
	if err != nil {
		t.Fatalf("small thumb PNG invalid: %v", err)
	}
	if b := smallThumb.Bounds(); b.Dx() != 20 || b.Dy() != 20 {
		t.Fatalf("small thumb size=%dx%d, want 20x20", b.Dx(), b.Dy())
	}
	if _, _, _, ta := smallThumb.At(0, 0).RGBA(); ta != 0 {
		t.Fatalf("small thumb corner (0,0) alpha=%d, want 0", ta)
	}
}

func TestThumbSquareCropAndCorners(t *testing.T) {
	makeBands := func(w, h int) *image.RGBA {
		img := image.NewRGBA(image.Rect(0, 0, w, h))
		red := color.RGBA{255, 0, 0, 255}
		green := color.RGBA{0, 255, 0, 255}
		blue := color.RGBA{0, 0, 255, 255}
		for y := 0; y < h; y++ {
			for x := 0; x < w; x++ {
				if w >= h {
					switch {
					case x < w/3:
						img.SetRGBA(x, y, red)
					case x < (2*w)/3:
						img.SetRGBA(x, y, green)
					default:
						img.SetRGBA(x, y, blue)
					}
				} else {
					switch {
					case y < h/3:
						img.SetRGBA(x, y, red)
					case y < (2*h)/3:
						img.SetRGBA(x, y, green)
					default:
						img.SetRGBA(x, y, blue)
					}
				}
			}
		}
		return img
	}

	cases := []struct {
		name string
		w, h int
		want int
	}{
		{"square_large", 200, 200, 96},
		{"very_wide", 1200, 120, 96},
		{"very_tall", 120, 1200, 96},
		{"small_wide", 80, 40, 40},
		{"small_square", 32, 32, 32},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			item, err := FromImage(encodePNG(t, makeBands(tc.w, tc.h)), tc.name+".png")
			if err != nil {
				t.Fatalf("FromImage: %v", err)
			}
			th, err := png.Decode(bytes.NewReader(item.Thumb))
			if err != nil {
				t.Fatalf("png.Decode thumb: %v", err)
			}
			b := th.Bounds()
			if b.Dx() != tc.want || b.Dy() != tc.want {
				t.Fatalf("thumb size=%dx%d, want %dx%d", b.Dx(), b.Dy(), tc.want, tc.want)
			}
			// All 4 corners must be transparent.
			corners := [][2]int{{0, 0}, {tc.want - 1, 0}, {0, tc.want - 1}, {tc.want - 1, tc.want - 1}}
			for _, pt := range corners {
				if _, _, _, a := th.At(pt[0], pt[1]).RGBA(); a != 0 {
					t.Errorf("corner (%d,%d) alpha=%d, want 0", pt[0], pt[1], a)
				}
			}
			// Center must be opaque and green (from the centred crop).
			cx, cy := tc.want/2, tc.want/2
			cr, cg, cb, ca := th.At(cx, cy).RGBA()
			if ca != 0xFFFF {
				t.Fatalf("center alpha=%d, want 65535", ca)
			}
			if cr>>8 > 40 || cg>>8 < 215 || cb>>8 > 40 {
				t.Fatalf("center RGB=(%d,%d,%d), want green from centred crop", cr>>8, cg>>8, cb>>8)
			}
			// Edge midpoints must stay opaque (rounded corners cut only near 6/32 radius).
			mids := [][2]int{{tc.want / 2, 0}, {tc.want / 2, tc.want - 1}, {0, tc.want / 2}, {tc.want - 1, tc.want / 2}}
			for _, pt := range mids {
				if _, _, _, a := th.At(pt[0], pt[1]).RGBA(); a != 0xFFFF {
					t.Errorf("midpoint (%d,%d) alpha=%d, want 65535", pt[0], pt[1], a)
				}
			}
			// Pixel just inside the rounded arc on diagonal (proportion 6/32) must be opaque.
			r := float64(tc.want) * 6.0 / 32.0
			inOff := int(math.Ceil(r*(1.0-math.Sqrt2/2.0) + 1.5))
			if inOff < tc.want/2 {
				if _, _, _, a := th.At(inOff, inOff).RGBA(); a != 0xFFFF {
					t.Errorf("inside corner arc (%d,%d) alpha=%d, want 65535", inOff, inOff, a)
				}
			}
		})
	}
}

func TestImageAppliesOrientation(t *testing.T) {
	baseJPEG := encodeJPEG(t, makeCornerImage(), 95)
	cases := []struct {
		orient    uint16
		wantW     int
		wantH     int
		tl, tr    string
		bl, br    string
		bigEndian bool
	}{
		{1, 40, 20, "red", "green", "blue", "yellow", false},
		{2, 40, 20, "green", "red", "yellow", "blue", true},
		{3, 40, 20, "yellow", "blue", "green", "red", false},
		{4, 40, 20, "blue", "yellow", "red", "green", true},
		{5, 20, 40, "red", "blue", "green", "yellow", false},
		{6, 20, 40, "blue", "red", "yellow", "green", true},
		{7, 20, 40, "yellow", "green", "blue", "red", false},
		{8, 20, 40, "green", "yellow", "red", "blue", true},
	}
	for _, tc := range cases {
		t.Run(fmt.Sprintf("orient_%d", tc.orient), func(t *testing.T) {
			in := injectJPEGAPP1(t, baseJPEG, buildEXIFPayload(tc.orient, tc.bigEndian, ""))
			item, err := FromImage(in, "photo.jpg")
			if err != nil {
				t.Fatalf("FromImage: %v", err)
			}
			got, err := jpeg.Decode(bytes.NewReader(item.Data))
			if err != nil {
				t.Fatalf("jpeg.Decode: %v", err)
			}
			b := got.Bounds()
			if b.Dx() != tc.wantW || b.Dy() != tc.wantH {
				t.Fatalf("size=%dx%d, want %dx%d", b.Dx(), b.Dy(), tc.wantW, tc.wantH)
			}
			checks := []struct {
				label string
				x, y  int
				want  string
			}{
				{"TL", 4, 4, tc.tl},
				{"TR", b.Dx() - 5, 4, tc.tr},
				{"BL", 4, b.Dy() - 5, tc.bl},
				{"BR", b.Dx() - 5, b.Dy() - 5, tc.br},
			}
			for _, ch := range checks {
				if c := classifyColor(got.At(ch.x, ch.y)); c != ch.want {
					t.Errorf("%s (%d,%d): got %s, want %s", ch.label, ch.x, ch.y, c, ch.want)
				}
			}
		})
	}

	// Malformed EXIF must fall back to orientation 1 and never panic.
	badEXIFs := [][]byte{
		[]byte("Exif\x00\x00"),
		[]byte("Exif\x00\x00XX\x2a\x00\x08\x00\x00\x00"),
		[]byte("Exif\x00\x00II\x99\x00\x08\x00\x00\x00"),
		[]byte("Exif\x00\x00II\x2a\x00\xff\xff\xff\xff"),
		[]byte("Exif\x00\x00II\x2a\x00\x08\x00\x00\x00\xff\xff"),
		buildEXIFPayload(9, false, ""),
		buildEXIFPayload(0, true, ""),
	}
	for i, bad := range badEXIFs {
		in := injectJPEGAPP1(t, baseJPEG, bad)
		item, err := FromImage(in, "bad.jpg")
		if err != nil {
			t.Fatalf("bad EXIF %d: %v", i, err)
		}
		got, err := jpeg.Decode(bytes.NewReader(item.Data))
		if err != nil {
			t.Fatalf("bad EXIF %d decode: %v", i, err)
		}
		if b := got.Bounds(); b.Dx() != 40 || b.Dy() != 20 {
			t.Fatalf("bad EXIF %d size=%dx%d, want 40x20", i, b.Dx(), b.Dy())
		}
	}
}

func TestLargeImageIsScaled(t *testing.T) {
	// Refuse headers claiming > 50,000,000 pixels before allocating pixels.
	if _, err := FromImage(makePNGWithDims(60000, 60000), "bomb.png"); !errors.Is(err, ErrTooLarge) {
		t.Fatalf("60000x60000 PNG: got %v, want ErrTooLarge", err)
	}
	if _, err := FromImage(makeJPEGWithDims(60000, 60000), "bomb.jpg"); !errors.Is(err, ErrTooLarge) {
		t.Fatalf("60000x60000 JPEG: got %v, want ErrTooLarge", err)
	}

	// Refuse sources above 25 MiB before decoding.
	oversized := make([]byte, (25<<20)+1)
	copy(oversized, "\x89PNG\r\n\x1a\n")
	if _, err := FromImage(oversized, "huge.png"); !errors.Is(err, ErrTooLarge) {
		t.Fatalf(">25MiB image: got %v, want ErrTooLarge", err)
	}

	// 4000x3000 scaled to <= 8,000,000 pixels keeping aspect ratio within 1 px.
	big := image.NewRGBA(image.Rect(0, 0, 4000, 3000))
	raw := encodeJPEG(t, big, 70)
	item, err := FromImage(raw, "big.jpg")
	if err != nil {
		t.Fatalf("4000x3000 JPEG: %v", err)
	}
	got, err := jpeg.DecodeConfig(bytes.NewReader(item.Data))
	if err != nil {
		t.Fatalf("DecodeConfig: %v", err)
	}
	if got.Width*got.Height > 8_000_000 {
		t.Fatalf("scaled pixels=%d > 8,000,000", got.Width*got.Height)
	}
	wantH := float64(got.Width) * 3000.0 / 4000.0
	if math.Abs(float64(got.Height)-wantH) > 1.0 {
		t.Fatalf("aspect mismatch: %dx%d (want H≈%.2f)", got.Width, got.Height, wantH)
	}

	// High-entropy PNG exceeding 5 MiB after initial encode is scaled down until it fits.
	noise := image.NewRGBA(image.Rect(0, 0, 2000, 1000))
	rng := rand.New(rand.NewPCG(1, 2))
	for i := 0; i < len(noise.Pix); i += 4 {
		v := rng.Uint32()
		noise.Pix[i] = byte(v)
		noise.Pix[i+1] = byte(v >> 8)
		noise.Pix[i+2] = byte(v >> 16)
		noise.Pix[i+3] = 255
	}
	noisePNG := encodePNG(t, noise)
	if len(noisePNG) <= 5<<20 {
		t.Fatalf("test fixture PNG too small: %d bytes", len(noisePNG))
	}
	item, err = FromImage(noisePNG, "noise.png")
	if err != nil {
		t.Fatalf("noise PNG failed: %v", err)
	}
	if len(item.Data) > 5<<20 {
		t.Fatalf("noise PNG output %d > 5 MiB", len(item.Data))
	}
}

func TestTextLimits(t *testing.T) {
	exact := bytes.Repeat([]byte("a"), 262144)
	item, err := Load(writeTempFile(t, "ok.txt", exact), "ok.txt")
	if err != nil || item.Kind != "text" || len(item.Data) != 262144 {
		t.Fatalf("262144 bytes: item=%d err=%v", len(item.Data), err)
	}

	over := bytes.Repeat([]byte("a"), 262145)
	if _, err := Load(writeTempFile(t, "over.txt", over), "over.txt"); !errors.Is(err, ErrTooLarge) {
		t.Fatalf("262145 bytes: got %v, want ErrTooLarge", err)
	}

	if _, err := Load(writeTempFile(t, "nul.txt", []byte("ab\x00cd")), "nul.txt"); !errors.Is(err, ErrType) {
		t.Fatalf("NUL text: got %v, want ErrType", err)
	}
	if _, err := Load(writeTempFile(t, "bad.txt", []byte{0xFF, 0xFE, 'a'}), "bad.txt"); !errors.Is(err, ErrType) {
		t.Fatalf("invalid UTF-8: got %v, want ErrType", err)
	}
	if _, err := Load(writeTempFile(t, "empty.txt", nil), "empty.txt"); !errors.Is(err, ErrUnreadable) {
		t.Fatalf("empty file: got %v, want ErrUnreadable", err)
	}
}

func TestPDF(t *testing.T) {
	const pdfLimit = 10 << 20
	pdf := make([]byte, pdfLimit)
	copy(pdf, "%PDF-1.4\nAKIAIOSFODNN7EXAMPLE\n")
	item, err := Load(writeTempFile(t, "ok.pdf", pdf), "ok.pdf")
	if err != nil {
		t.Fatalf("10 MiB PDF: %v", err)
	}
	if item.Kind != "pdf" || item.MIME != "application/pdf" || item.Thumb != nil || item.Warn != "" {
		t.Fatalf("unexpected PDF item: kind=%q mime=%q thumb=%d warn=%q", item.Kind, item.MIME, len(item.Thumb), item.Warn)
	}

	over := make([]byte, pdfLimit+1)
	copy(over, "%PDF-1.4\n")
	if _, err := Load(writeTempFile(t, "big.pdf", over), "big.pdf"); !errors.Is(err, ErrTooLarge) {
		t.Fatalf("10 MiB + 1 PDF: got %v, want ErrTooLarge", err)
	}
}

func TestOnlyRegularFiles(t *testing.T) {
	dir := t.TempDir()
	fifo := filepath.Join(dir, "pipe")
	if err := syscall.Mkfifo(fifo, 0o600); err != nil {
		t.Fatalf("mkfifo: %v", err)
	}

	cases := []struct {
		name string
		path string
	}{
		{"fifo", fifo},
		{"device", "/dev/null"},
		{"directory", dir},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			f := openNonBlock(t, tc.path)
			start := time.Now()
			_, err := Load(f, tc.name)
			if elapsed := time.Since(start); elapsed > time.Second {
				t.Fatalf("Load took %v (> 1s)", elapsed)
			}
			if !errors.Is(err, ErrUnreadable) {
				t.Fatalf("got err=%v, want ErrUnreadable", err)
			}
		})
	}
	if _, err := Load(nil, "nil.txt"); !errors.Is(err, ErrUnreadable) {
		t.Fatalf("nil file: got err=%v, want ErrUnreadable", err)
	}
}

func TestSecretWarning(t *testing.T) {
	positives := []struct {
		name string
		body string
	}{
		{"pem_rsa", "-----BEGIN RSA PRIVATE KEY-----\nMIIB..."},
		{"pem_generic", "-----BEGIN PRIVATE KEY-----\nMIIE..."},
		{"aws", "export AWS_KEY=AKIAIOSFODNN7EXAMPLE\n"},
		{"ghp", "token: ghp_1234567890abcdefghij1234567890ab\n"},
		{"google", "key = AIzaSyDummyKeyForTest1234567890abcdef\n"},
		{"password_assign", `password = "super-secret-value"`},
	}
	for _, tc := range positives {
		t.Run(tc.name, func(t *testing.T) {
			item, err := Load(writeTempFile(t, tc.name+".txt", []byte(tc.body)), tc.name+".txt")
			if err != nil {
				t.Fatalf("Load: %v", err)
			}
			if item.Warn != "secret" {
				t.Fatalf("got warn=%q, want secret", item.Warn)
			}
		})
	}

	prose := "# Auth guide\nChoose a strong password before saving your account settings.\n"
	item, err := Load(writeTempFile(t, "guide.md", []byte(prose)), "guide.md")
	if err != nil {
		t.Fatalf("prose Load: %v", err)
	}
	if item.Warn != "" {
		t.Fatalf("prose flagged as secret: %q", item.Warn)
	}
}

func TestNameSanitization(t *testing.T) {
	cases := []struct {
		in   string
		want string
	}{
		{"/home/user/dir/photo.png", "photo.png"},
		{"sub/a\x00\n\x1bfile.txt", "afile.txt"},
		{"dir/sub/file.txt/", "file.txt"},
		{".", "file.txt"},
		{"..", "file.txt"},
		{"/", "file.txt"},
	}
	for _, tc := range cases {
		in := tc.in
		item, err := Load(writeTempFile(t, "x.txt", []byte("hi")), in)
		if err != nil {
			t.Fatalf("name %q: %v", in, err)
		}
		if item.Name != tc.want {
			t.Errorf("name %q: got %q, want %q", in, item.Name, tc.want)
		}
		if strings.ContainsAny(item.Name, "/\\\x00") || !utf8.ValidString(item.Name) {
			t.Errorf("name %q: unsafe result %q", in, item.Name)
		}
	}

	longName := strings.Repeat("ế", 100) + ".md"
	item, err := Load(writeTempFile(t, "long.md", []byte("hi")), longName)
	if err != nil {
		t.Fatalf("long name: %v", err)
	}
	if len(item.Name) > 255 || !strings.HasSuffix(item.Name, ".md") || !utf8.ValidString(item.Name) {
		t.Fatalf("long name invalid: len=%d name=%q", len(item.Name), item.Name)
	}
}

func TestMalformedImagesNeverPanic(t *testing.T) {
	samples := [][]byte{
		injectJPEGAPP1(t, encodeJPEG(t, makeCornerImage(), 80), buildEXIFPayload(6, false, "meta")),
		insertPNGChunkBeforeIEND(t, encodePNG(t, makeCornerImage()), "tEXt", []byte("k\x00v")),
	}
	rng := rand.New(rand.NewPCG(42, 99))
	for si, sample := range samples {
		// Every truncated prefix.
		for n := 0; n <= len(sample); n++ {
			_, _ = FromImage(sample[:n], "trunc.bin")
		}
		// Random byte mutations.
		for m := 0; m < 400; m++ {
			mut := bytes.Clone(sample)
			flips := 1 + rng.IntN(8)
			for f := 0; f < flips; f++ {
				pos := rng.IntN(len(mut))
				mut[pos] = byte(rng.IntN(256))
			}
			_, _ = FromImage(mut, fmt.Sprintf("mut-%d-%d.bin", si, m))
		}
	}
}
