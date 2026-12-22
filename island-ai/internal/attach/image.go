package attach

import (
	"bytes"
	"encoding/binary"
	"image"
	"image/color"
	"image/jpeg"
	"image/png"
	"math"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
)

func sanitizeImage(data []byte, cls fileClass, name string) (Item, error) {
	var (
		cfg      image.Config
		err      error
		mime     string
		fallback string
	)
	switch cls {
	case classPNG:
		mime = "image/png"
		fallback = "image.png"
		cfg, err = png.DecodeConfig(bytes.NewReader(data))
	case classJPEG:
		mime = "image/jpeg"
		fallback = "image.jpg"
		cfg, err = jpeg.DecodeConfig(bytes.NewReader(data))
	default:
		return Item{}, ErrType
	}
	if err != nil || cfg.Width <= 0 || cfg.Height <= 0 {
		return Item{}, ErrUnreadable
	}
	maxPixels := maxImageSrcPixels
	switch cfg.ColorModel {
	case color.RGBA64Model, color.NRGBA64Model:
		maxPixels /= 2 // Decoding takes 8 bytes a pixel instead of 4.
	}
	if cfg.Width > maxPixels/cfg.Height {
		return Item{}, ErrImageSize
	}

	var img image.Image
	switch cls {
	case classPNG:
		img, err = png.Decode(bytes.NewReader(data))
	case classJPEG:
		img, err = jpeg.Decode(bytes.NewReader(data))
	}
	if err != nil {
		return Item{}, ErrUnreadable
	}

	b := img.Bounds()
	w, h := b.Dx(), b.Dy()
	if w <= 0 || h <= 0 {
		return Item{}, ErrUnreadable
	}
	if w > maxImageOutPixels/h {
		dstW, dstH := fitPixels(w, h, maxImageOutPixels)
		img = scaleBox(img, dstW, dstH)
	}
	// Rotate last, so that a large photo is never held twice at full size.
	if cls == classJPEG {
		if orient := parseJPEGEXIFOrientation(data); orient >= 2 && orient <= 8 {
			img = applyOrientation(img, orient)
		}
	}

	out, err := encodeImage(img, cls)
	if err != nil {
		return Item{}, ErrUnreadable
	}
	for round := 0; round < maxShrinkRounds && len(out) > maxImageOutBytes; round++ {
		cur := img.Bounds()
		curW, curH := cur.Dx(), cur.Dy()
		ratio := math.Sqrt(float64(maxImageOutBytes)/float64(len(out))) * 0.9
		if ratio > 0.85 {
			ratio = 0.85
		}
		if ratio < 0.5 {
			ratio = 0.5
		}
		newW := max(1, int(math.Floor(float64(curW)*ratio)))
		newH := max(1, int(math.Floor(float64(curH)*ratio)))
		if newW == curW && newH == curH {
			return Item{}, ErrImageSize
		}
		img = scaleBox(img, newW, newH)
		out, err = encodeImage(img, cls)
		if err != nil {
			return Item{}, ErrUnreadable
		}
	}
	if len(out) > maxImageOutBytes {
		return Item{}, ErrImageSize
	}

	thumb, err := makeThumb(img)
	if err != nil {
		return Item{}, ErrUnreadable
	}

	return Item{
		Attachment: acp.Attachment{
			Kind: "image",
			Name: cleanName(name, fallback),
			MIME: mime,
			Data: out,
		},
		Thumb: thumb,
	}, nil
}

func encodeImage(img image.Image, cls fileClass) ([]byte, error) {
	var buf bytes.Buffer
	var err error
	switch cls {
	case classJPEG:
		// The encoder has a fast path for RGBA. An opaque NRGBA has the same bytes.
		if n, ok := img.(*image.NRGBA); ok {
			img = &image.RGBA{Pix: n.Pix, Stride: n.Stride, Rect: n.Rect}
		}
		err = jpeg.Encode(&buf, img, &jpeg.Options{Quality: 90})
	case classPNG:
		err = png.Encode(&buf, img)
	default:
		return nil, ErrType
	}
	if err != nil {
		return nil, err
	}
	return buf.Bytes(), nil
}

func makeThumb(img image.Image) ([]byte, error) {
	b := img.Bounds()
	w, h := b.Dx(), b.Dy()
	side := min(w, h)
	x0 := b.Min.X + (w-side)/2
	y0 := b.Min.Y + (h-side)/2
	cropRect := image.Rect(x0, y0, x0+side, y0+side)

	var cropped image.Image
	if si, ok := img.(interface {
		SubImage(image.Rectangle) image.Image
	}); ok {
		cropped = si.SubImage(cropRect)
	} else {
		dst := image.NewNRGBA(image.Rect(0, 0, side, side))
		for dy := 0; dy < side; dy++ {
			for dx := 0; dx < side; dx++ {
				dst.Set(dx, dy, img.At(x0+dx, y0+dy))
			}
		}
		cropped = dst
	}

	tside := min(side, maxThumbSide)
	timg := scaleBox(cropped, tside, tside)
	applyRoundedCorners(timg, float64(tside)*6.0/32.0)

	var buf bytes.Buffer
	if err := png.Encode(&buf, timg); err != nil {
		return nil, err
	}
	return buf.Bytes(), nil
}

func applyRoundedCorners(dst *image.NRGBA, radius float64) {
	b := dst.Bounds()
	w, h := b.Dx(), b.Dy()
	if w <= 0 || h <= 0 || radius <= 0 {
		return
	}
	halfW := float64(w) / 2.0
	halfH := float64(h) / 2.0
	innerW := halfW - radius
	innerH := halfH - radius
	for y := 0; y < h; y++ {
		py := math.Abs(float64(y)+0.5-halfH) - innerH
		if py <= -radius {
			continue
		}
		for x := 0; x < w; x++ {
			px := math.Abs(float64(x)+0.5-halfW) - innerW
			if px <= -radius {
				continue
			}
			var d float64
			if px > 0 && py > 0 {
				d = math.Hypot(px, py) - radius
			} else {
				d = math.Max(px, py) - radius
			}
			cov := 0.5 - d
			if cov >= 1 {
				continue
			}
			off := dst.PixOffset(b.Min.X+x, b.Min.Y+y)
			if cov <= 0 {
				dst.Pix[off] = 0
				dst.Pix[off+1] = 0
				dst.Pix[off+2] = 0
				dst.Pix[off+3] = 0
			} else {
				dst.Pix[off+3] = clampByte(float64(dst.Pix[off+3]) * cov)
			}
		}
	}
}

func fitPixels(w, h, maxPixels int) (int, int) {
	if w <= maxPixels/h {
		return w, h
	}
	scale := math.Sqrt(float64(maxPixels) / (float64(w) * float64(h)))
	dstW := max(1, int(math.Floor(float64(w)*scale)))
	dstH := max(1, int(math.Floor(float64(h)*scale)))
	for dstW > maxPixels/dstH {
		if dstW >= dstH && dstW > 1 {
			dstW--
		} else if dstH > 1 {
			dstH--
		} else {
			break
		}
	}
	return dstW, dstH
}

func parseJPEGEXIFOrientation(data []byte) int {
	if len(data) < 4 || data[0] != 0xFF || data[1] != 0xD8 {
		return 1
	}
	i := 2
	for i < len(data) {
		if data[i] != 0xFF {
			return 1
		}
		for i < len(data) && data[i] == 0xFF {
			i++
		}
		if i >= len(data) {
			return 1
		}
		marker := data[i]
		i++
		// Stop at Start of Scan or End of Image.
		if marker == 0xDA || marker == 0xD9 {
			return 1
		}
		// Standalone markers carry no length field.
		if marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7) {
			continue
		}
		if i+2 > len(data) {
			return 1
		}
		segLen := int(binary.BigEndian.Uint16(data[i : i+2]))
		if segLen < 2 || segLen > len(data)-i {
			return 1
		}
		payload := data[i+2 : i+segLen]
		i += segLen
		if marker == 0xE1 && len(payload) >= 6 && string(payload[:6]) == "Exif\x00\x00" {
			return parseTIFFOrientation(payload[6:])
		}
	}
	return 1
}

func parseTIFFOrientation(tiff []byte) int {
	if len(tiff) < 8 {
		return 1
	}
	var bo binary.ByteOrder
	switch string(tiff[:2]) {
	case "II":
		bo = binary.LittleEndian
	case "MM":
		bo = binary.BigEndian
	default:
		return 1
	}
	if bo.Uint16(tiff[2:4]) != 42 {
		return 1
	}
	ifdOff := uint64(bo.Uint32(tiff[4:8]))
	if ifdOff < 8 || ifdOff > uint64(len(tiff)-2) {
		return 1
	}
	off := int(ifdOff)
	numEntries := int(bo.Uint16(tiff[off : off+2]))
	off += 2
	maxEntries := (len(tiff) - off) / 12
	if numEntries > maxEntries {
		numEntries = maxEntries
	}
	for k := 0; k < numEntries; k++ {
		e := off + k*12
		if bo.Uint16(tiff[e:e+2]) != 0x0112 {
			continue
		}
		if bo.Uint16(tiff[e+2:e+4]) != 3 || bo.Uint32(tiff[e+4:e+8]) != 1 {
			return 1
		}
		val := int(bo.Uint16(tiff[e+8 : e+10]))
		if val >= 1 && val <= 8 {
			return val
		}
		return 1
	}
	return 1
}

func applyOrientation(src image.Image, orient int) image.Image {
	b := src.Bounds()
	w, h := b.Dx(), b.Dy()
	dstW, dstH := w, h
	if orient >= 5 {
		dstW, dstH = h, w
	}
	dst := image.NewRGBA(image.Rect(0, 0, dstW, dstH))
	for dy := 0; dy < dstH; dy++ {
		for dx := 0; dx < dstW; dx++ {
			var sx, sy int
			switch orient {
			case 2:
				sx, sy = w-1-dx, dy
			case 3:
				sx, sy = w-1-dx, h-1-dy
			case 4:
				sx, sy = dx, h-1-dy
			case 5:
				sx, sy = dy, dx
			case 6:
				sx, sy = dy, h-1-dx
			case 7:
				sx, sy = w-1-dy, h-1-dx
			case 8:
				sx, sy = w-1-dy, dx
			default:
				sx, sy = dx, dy
			}
			dst.Set(dx, dy, src.At(b.Min.X+sx, b.Min.Y+sy))
		}
	}
	return dst
}

// scaleBox performs area-weighted box averaging in premultiplied RGBA space
// so semi-transparent PNG edges do not bleed transparent RGB fringes.
func scaleBox(src image.Image, dstW, dstH int) *image.NRGBA {
	b := src.Bounds()
	srcW, srcH := b.Dx(), b.Dy()
	dst := image.NewNRGBA(image.Rect(0, 0, dstW, dstH))

	rgba, isRGBA := src.(*image.RGBA)
	nrgba, isNRGBA := src.(*image.NRGBA)
	ycbcr, isYCbCr := src.(*image.YCbCr)

	scaleX := float64(srcW) / float64(dstW)
	scaleY := float64(srcH) / float64(dstH)

	for dy := 0; dy < dstH; dy++ {
		sy0 := float64(dy) * scaleY
		sy1 := float64(dy+1) * scaleY
		iy0 := int(math.Floor(sy0))
		iy1 := int(math.Ceil(sy1))
		if iy1 > srcH {
			iy1 = srcH
		}
		if iy0 >= iy1 {
			iy0 = iy1 - 1
		}
		for dx := 0; dx < dstW; dx++ {
			sx0 := float64(dx) * scaleX
			sx1 := float64(dx+1) * scaleX
			ix0 := int(math.Floor(sx0))
			ix1 := int(math.Ceil(sx1))
			if ix1 > srcW {
				ix1 = srcW
			}
			if ix0 >= ix1 {
				ix0 = ix1 - 1
			}

			var rSum, gSum, bSum, aSum, wSum float64
			for iy := iy0; iy < iy1; iy++ {
				wy := math.Min(sy1, float64(iy+1)) - math.Max(sy0, float64(iy))
				if wy <= 0 {
					continue
				}
				srcY := b.Min.Y + iy
				for ix := ix0; ix < ix1; ix++ {
					wx := math.Min(sx1, float64(ix+1)) - math.Max(sx0, float64(ix))
					if wx <= 0 {
						continue
					}
					w := wx * wy
					srcX := b.Min.X + ix
					var pr, pg, pb, pa float64
					switch {
					case isRGBA:
						off := rgba.PixOffset(srcX, srcY)
						pr = float64(rgba.Pix[off])
						pg = float64(rgba.Pix[off+1])
						pb = float64(rgba.Pix[off+2])
						pa = float64(rgba.Pix[off+3])
					case isNRGBA:
						off := nrgba.PixOffset(srcX, srcY)
						pa = float64(nrgba.Pix[off+3])
						af := pa / 255.0
						pr = float64(nrgba.Pix[off]) * af
						pg = float64(nrgba.Pix[off+1]) * af
						pb = float64(nrgba.Pix[off+2]) * af
					case isYCbCr:
						r8, g8, b8 := color.YCbCrToRGB(
							ycbcr.Y[ycbcr.YOffset(srcX, srcY)],
							ycbcr.Cb[ycbcr.COffset(srcX, srcY)],
							ycbcr.Cr[ycbcr.COffset(srcX, srcY)],
						)
						pr, pg, pb, pa = float64(r8), float64(g8), float64(b8), 255.0
					default:
						r16, g16, b16, a16 := src.At(srcX, srcY).RGBA()
						pr = float64(r16) / 257.0
						pg = float64(g16) / 257.0
						pb = float64(b16) / 257.0
						pa = float64(a16) / 257.0
					}
					rSum += w * pr
					gSum += w * pg
					bSum += w * pb
					aSum += w * pa
					wSum += w
				}
			}

			outOff := dst.PixOffset(dx, dy)
			if wSum <= 0 || aSum <= 0 {
				continue
			}
			invA := 255.0 / aSum
			dst.Pix[outOff] = clampByte(rSum * invA)
			dst.Pix[outOff+1] = clampByte(gSum * invA)
			dst.Pix[outOff+2] = clampByte(bSum * invA)
			dst.Pix[outOff+3] = clampByte(aSum / wSum)
		}
	}
	return dst
}

func clampByte(v float64) uint8 {
	r := math.Round(v)
	if r <= 0 {
		return 0
	}
	if r >= 255 {
		return 255
	}
	return uint8(r)
}
