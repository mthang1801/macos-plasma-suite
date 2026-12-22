package attach

import (
	"bytes"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"os"
	"path"
	"strings"
	"unicode"
	"unicode/utf8"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
)

var (
	ErrType       = errors.New("attach: unsupported file type")
	ErrTooLarge   = errors.New("attach: file too large")
	ErrUnreadable = errors.New("attach: file unreadable")

	// Each of these is also an ErrTooLarge.
	ErrTextSize  = fmt.Errorf("%w: text", ErrTooLarge)
	ErrImageSize = fmt.Errorf("%w: image", ErrTooLarge)
	ErrPDFSize   = fmt.Errorf("%w: pdf", ErrTooLarge)
)

const (
	maxImageSrcBytes  = 25 << 20
	maxImageOutBytes  = 5 << 20
	maxImageSrcPixels = 50_000_000
	maxImageOutPixels = 8_000_000
	maxPDFBytes       = 10 << 20
	maxTextBytes      = 256 << 10
	maxThumbSide      = 96
	maxShrinkRounds   = 6
	maxNameBytes      = 255
	sniffBytes        = 512
)

var (
	pngMagic  = []byte{0x89, 'P', 'N', 'G', '\r', '\n', 0x1A, '\n'}
	jpegMagic = []byte{0xFF, 0xD8, 0xFF}
	pdfMagic  = []byte("%PDF-")
)

// Item is a validated, sanitized attachment ready for staging and ACP delivery.
type Item struct {
	acp.Attachment
	Thumb []byte
	Warn  string
}

type fileClass uint8

const (
	classText fileClass = iota
	classPNG
	classJPEG
	classPDF
	classReject
)

// Load validates and sanitizes one already-opened file descriptor.
// The caller should open with O_NONBLOCK; non-regular files are rejected after fstat.
func Load(f *os.File, name string) (Item, error) {
	if f == nil {
		return Item{}, ErrUnreadable
	}
	fi, err := f.Stat()
	if err != nil || !fi.Mode().IsRegular() {
		return Item{}, ErrUnreadable
	}

	head, eof, err := readHead(f, sniffBytes)
	if err != nil {
		return Item{}, ErrUnreadable
	}
	if len(head) == 0 {
		return Item{}, ErrUnreadable
	}

	cls := sniff(head)
	if cls == classReject {
		return Item{}, ErrType
	}

	var limit int64
	var tooLarge error
	switch cls {
	case classPNG, classJPEG:
		limit, tooLarge = maxImageSrcBytes, ErrImageSize
	case classPDF:
		limit, tooLarge = maxPDFBytes, ErrPDFSize
	default:
		limit, tooLarge = maxTextBytes, ErrTextSize
	}

	data := head
	if !eof {
		data, err = readRest(f, head, limit)
		if err == ErrTooLarge {
			err = tooLarge
		}
		if err != nil {
			return Item{}, err
		}
	}

	switch cls {
	case classPNG, classJPEG:
		return sanitizeImage(data, cls, name)
	case classPDF:
		return Item{
			Attachment: acp.Attachment{
				Kind: "pdf",
				Name: cleanName(name, "document.pdf"),
				MIME: "application/pdf",
				Data: data,
			},
		}, nil
	default:
		if bytes.IndexByte(data, 0) >= 0 || !utf8.Valid(data) {
			return Item{}, ErrType
		}
		warn := ""
		if hasSecret(data) {
			warn = "secret"
		}
		return Item{
			Attachment: acp.Attachment{
				Kind: "text",
				Name: cleanName(name, "file.txt"),
				MIME: "text/plain",
				Data: data,
			},
			Warn: warn,
		}, nil
	}
}

// FromImage validates and sanitizes raw PNG or JPEG bytes (e.g. from the clipboard).
func FromImage(data []byte, name string) (Item, error) {
	if len(data) == 0 {
		return Item{}, ErrUnreadable
	}
	if len(data) > maxImageSrcBytes {
		return Item{}, ErrImageSize
	}
	switch {
	case bytes.HasPrefix(data, pngMagic):
		return sanitizeImage(data, classPNG, name)
	case bytes.HasPrefix(data, jpegMagic):
		return sanitizeImage(data, classJPEG, name)
	default:
		return Item{}, ErrType
	}
}

func readHead(r io.Reader, n int) ([]byte, bool, error) {
	buf := make([]byte, n)
	read, err := io.ReadFull(r, buf)
	switch err {
	case nil:
		return buf[:read], false, nil
	case io.EOF, io.ErrUnexpectedEOF:
		return buf[:read], true, nil
	default:
		return nil, false, err
	}
}

func readRest(r io.Reader, head []byte, limit int64) ([]byte, error) {
	rest, err := io.ReadAll(io.LimitReader(r, limit+1-int64(len(head))))
	if err != nil {
		return nil, ErrUnreadable
	}
	if int64(len(head))+int64(len(rest)) > limit {
		return nil, ErrTooLarge
	}
	out := make([]byte, len(head)+len(rest))
	copy(out, head)
	copy(out[len(head):], rest)
	return out, nil
}

func sniff(head []byte) fileClass {
	switch {
	case bytes.HasPrefix(head, pngMagic):
		return classPNG
	case bytes.HasPrefix(head, jpegMagic):
		return classJPEG
	case bytes.HasPrefix(head, pdfMagic):
		return classPDF
	case isKnownBinaryContainer(head):
		return classReject
	default:
		return classText
	}
}

var binaryPrefixes = [][]byte{
	[]byte("\x7fELF"),
	[]byte("PK\x03\x04"),
	[]byte("PK\x05\x06"),
	[]byte("PK\x07\x08"),
	[]byte("GIF87a"),
	[]byte("GIF89a"),
	[]byte("OggS"),
	[]byte("fLaC"),
	[]byte("Rar!\x1a\x07"),
	[]byte("7z\xbc\xaf\x27\x1c"),
	[]byte("!<arch>\n"),
	[]byte("ID3\x02"),
	[]byte("ID3\x03"),
	[]byte("ID3\x04"),
	[]byte("FLV\x01"),
	[]byte("MThd"),
	[]byte("SQLite format 3\x00"),
	{0x1F, 0x8B},
	{0xFD, '7', 'z', 'X', 'Z', 0x00},
	{0x28, 0xB5, 0x2F, 0xFD},
	{0x00, 'a', 's', 'm'},
	{0x1A, 'E', 0xDF, 0xA3},
}

var ftypBrands = map[string]bool{
	"isom": true, "iso2": true, "iso3": true, "iso4": true, "iso5": true, "iso6": true,
	"mp41": true, "mp42": true, "M4A ": true, "M4B ": true, "M4P ": true, "M4V ": true,
	"qt  ": true, "avc1": true, "avif": true, "avis": true, "heic": true, "heix": true,
	"hevc": true, "hevx": true, "mif1": true, "msf1": true, "3gp4": true, "3gp5": true,
	"3gp6": true, "3gp7": true, "3g2a": true, "dash": true, "f4v ": true, "f4a ": true,
}

func isKnownBinaryContainer(head []byte) bool {
	for _, p := range binaryPrefixes {
		if bytes.HasPrefix(head, p) {
			return true
		}
	}
	if len(head) >= 12 && string(head[:4]) == "RIFF" {
		switch string(head[8:12]) {
		case "WEBP", "WAVE", "AVI ":
			return true
		}
	}
	if len(head) >= 12 && string(head[4:8]) == "ftyp" {
		size := binary.BigEndian.Uint32(head[:4])
		if size == 0 || (size >= 16 && size <= 256) || ftypBrands[string(head[8:12])] {
			return true
		}
	}
	if len(head) >= 10 && string(head[:3]) == "BZh" && head[3] >= '1' && head[3] <= '9' {
		sig := string(head[4:10])
		if sig == "1AY&SY" || sig == "\x17rE8P\x90" {
			return true
		}
	}
	return false
}

func cleanName(raw, fallback string) string {
	s := strings.ToValidUTF8(raw, "")
	s = strings.TrimRight(s, "/\\")
	if i := strings.LastIndexAny(s, "/\\"); i >= 0 {
		s = s[i+1:]
	}
	var b strings.Builder
	b.Grow(len(s))
	for _, r := range s {
		if unicode.IsControl(r) || r == '/' || r == '\\' {
			continue
		}
		b.WriteRune(r)
	}
	s = b.String()
	if s == "" || s == "." || s == ".." {
		return fallback
	}
	if len(s) > maxNameBytes {
		ext := path.Ext(s)
		if ext == s || len(ext) >= maxNameBytes {
			s = trimUTF8(s, maxNameBytes)
		} else {
			stem := trimUTF8(s[:len(s)-len(ext)], maxNameBytes-len(ext))
			s = stem + ext
		}
		if s == "" || s == "." || s == ".." {
			return fallback
		}
	}
	return s
}

func trimUTF8(s string, maxBytes int) string {
	if len(s) <= maxBytes {
		return s
	}
	for maxBytes > 0 && !utf8.RuneStart(s[maxBytes]) {
		maxBytes--
	}
	return s[:maxBytes]
}
