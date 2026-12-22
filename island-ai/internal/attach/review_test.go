package attach

import (
	"bytes"
	"encoding/binary"
	"hash/crc32"
	"image"
	"image/color"
	"image/png"
	"testing"
)

func TestSecretInConfigFiles(t *testing.T) {
	for _, text := range []string{
		"DB_PASSWORD=hunter2024\n",
		"export API_KEY=abcd1234efgh\n",
		"  client_secret: 9f8e7d6c5b4a\n",
		`{"api_key": "abcdefgh"}`,
		`{"accessToken":"zyxwvuts"}`,
		"github_pat_11ABCDEFG0123456789_abcdefghijklmnop",
		"sk-proj-abcdefghijklmnopqrstuvwx0123",
		"xoxb-123456789012-abcdefABCDEF",
	} {
		if !hasSecret([]byte(text)) {
			t.Errorf("missed %q", text)
		}
	}
	for _, text := range []string{
		"Đặt password mạnh: ít nhất 12 ký tự.\n",
		"token = nextToken()\n",
		"The API key: see the wiki page.\n",
		"PASSWORD=\n",
		"password: ${DB_PASSWORD}\n",
		"max_tokens = 4096\n",
	} {
		if hasSecret([]byte(text)) {
			t.Errorf("false alarm %q", text)
		}
	}
}

func TestDeepColorIsBounded(t *testing.T) {
	img := image.NewNRGBA64(image.Rect(0, 0, 4, 4))
	img.Set(0, 0, color.White)
	var buf bytes.Buffer
	png.Encode(&buf, img)
	if _, err := FromImage(buf.Bytes(), "a.png"); err != nil {
		t.Fatal(err)
	}
	// 40 MP at 8 bytes a pixel would need 320 MB. Only the header is read.
	huge := makePNGWithDims(8000, 5000)
	huge[24] = 16 // Bit depth, then the checksum of the IHDR chunk.
	binary.BigEndian.PutUint32(huge[29:33], crc32.ChecksumIEEE(huge[12:29]))
	if _, err := FromImage(huge, "b.png"); err != ErrImageSize {
		t.Fatalf("deep colour: %v", err)
	}
}
