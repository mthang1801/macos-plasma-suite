//! Pictures: PNG files in and out, and the steps before text recognition,
//! with the very pixels that Pillow makes.

use std::fs::File;
use std::io::{BufReader, BufWriter, ErrorKind, Read, Seek, Write};
use std::path::Path;

use png::{BitDepth, ColorType, Decoder, Encoder, Transformations};

/// Pillow refuses larger ones too.
pub const MAX_PIXELS: u64 = 178_956_970;
pub const SIGNATURE: [u8; 8] = *b"\x89PNG\r\n\x1a\n";

/// With 1 (gray), 2 (gray, alpha), 3 (RGB) or 4 (RGBA) bytes for each pixel.
#[derive(Clone)]
pub struct Picture {
    pub width: usize,
    pub height: usize,
    pub channels: usize,
    pub pixels: Vec<u8>,
}

#[derive(Debug)]
pub enum ReadError {
    /// Something else, which Pillow may be able to read.
    NotPng,
    Bad(String),
}

fn bad(e: impl ToString) -> ReadError {
    ReadError::Bad(e.to_string())
}

fn open(path: &Path) -> Result<Decoder<BufReader<File>>, ReadError> {
    let mut file = BufReader::new(File::open(path).map_err(bad)?);
    let mut start = [0; SIGNATURE.len()];
    match file.read_exact(&mut start) {
        Err(e) if e.kind() != ErrorKind::UnexpectedEof => return Err(bad(e)),
        _ if start != SIGNATURE => return Err(ReadError::NotPng),
        _ => {}
    }
    file.rewind().map_err(bad)?;
    Ok(Decoder::new(file))
}

/// Width and height, from the start of the file.
pub fn size_of(path: &Path) -> Result<(u32, u32), String> {
    let mut decoder = open(path).map_err(|e| match e {
        ReadError::NotPng => "it is no PNG picture".to_string(),
        ReadError::Bad(message) => message,
    })?;
    let info = decoder.read_header_info().map_err(|e| e.to_string())?;
    Ok(info.size())
}

impl Picture {
    pub fn read(path: &Path) -> Result<Self, ReadError> {
        let mut decoder = open(path)?;
        decoder.set_transformations(Transformations::normalize_to_color8());
        let mut reader = decoder.read_info().map_err(bad)?;
        let (width, height) = reader.info().size();
        if u64::from(width) * u64::from(height) > MAX_PIXELS {
            return Err(bad(format!("{width}x{height} pixels are too many")));
        }
        let size = reader.output_buffer_size();
        let mut pixels = vec![0; size.ok_or_else(|| bad("the picture is too large"))?];
        let frame = reader.next_frame(&mut pixels).map_err(bad)?;
        pixels.truncate(frame.buffer_size());
        Ok(Self {
            width: frame.width as usize,
            height: frame.height as usize,
            channels: frame.color_type.samples(),
            pixels,
        })
    }

    pub fn write(&self, path: &Path) -> Result<(), String> {
        let file = File::create(path).map_err(|e| e.to_string())?;
        self.encode(BufWriter::new(file))
    }

    /// As the bytes of a PNG file.
    pub fn png(&self) -> Result<Vec<u8>, String> {
        let mut bytes = Vec::new();
        self.encode(&mut bytes)?;
        Ok(bytes)
    }

    fn encode(&self, file: impl Write) -> Result<(), String> {
        let text = |e: &dyn ToString| e.to_string();
        let side = |side: usize| u32::try_from(side).map_err(|e| text(&e));
        let mut encoder = Encoder::new(file, side(self.width)?, side(self.height)?);
        encoder.set_depth(BitDepth::Eight);
        encoder.set_compression(png::Compression::Fast);
        encoder.set_color(match self.channels {
            1 => ColorType::Grayscale,
            2 => ColorType::GrayscaleAlpha,
            3 => ColorType::Rgb,
            _ => ColorType::Rgba,
        });
        let mut writer = encoder.write_header().map_err(|e| text(&e))?;
        writer
            .write_image_data(&self.pixels)
            .map_err(|e| text(&e))?;
        writer.finish().map_err(|e| text(&e))
    }

    /// From (`x0`, `y0`) up to, but without (`x1`, `y1`). Black outside.
    #[must_use]
    pub fn crop(&self, x0: usize, y0: usize, x1: usize, y1: usize) -> Self {
        let (width, height) = (x1.saturating_sub(x0), y1.saturating_sub(y0));
        let line = width * self.channels;
        let mut pixels = Vec::with_capacity(line * height);
        let rows = self
            .pixels
            .chunks_exact((self.width * self.channels).max(1));
        for row in rows.skip(y0).take(height) {
            let end = pixels.len() + line;
            pixels.extend(row.iter().skip(x0 * self.channels).take(line));
            pixels.resize(end, 0);
        }
        pixels.resize(line * height, 0);
        Self {
            width,
            height,
            channels: self.channels,
            pixels,
        }
    }

    /// Without transparency.
    #[must_use]
    pub fn rgb(&self) -> Self {
        let pixels = self.pixels.chunks_exact(self.channels);
        Self {
            channels: 3,
            pixels: pixels
                .flat_map(|pixel| match *pixel {
                    [r, g, b, ..] => [r, g, b],
                    [gray, ..] => [gray; 3],
                    [] => [0; 3],
                })
                .collect(),
            ..*self
        }
    }

    /// Smaller, if a side is longer than `longest`.
    #[must_use]
    pub fn fit(&self, longest: usize) -> Self {
        let long = self.width.max(self.height);
        if long <= longest {
            return self.clone();
        }
        let side = |side: usize| ((side * longest + long / 2) / long).max(1);
        let (width, height) = (side(self.width), side(self.height));
        Self {
            width,
            height,
            channels: self.channels,
            pixels: resize(self, width, height),
        }
    }
}

#[derive(Clone)]
pub struct Gray {
    pub width: usize,
    pub height: usize,
    pub pixels: Vec<u8>,
}

impl Gray {
    #[must_use]
    pub fn of(picture: &Picture) -> Self {
        let light = |pixel: &[u8]| match *pixel {
            [r, g, b, ..] => {
                let sum = u32::from(r) * 19595 + u32::from(g) * 38470 + u32::from(b) * 7471;
                low_byte((sum + 0x8000) >> 16)
            }
            [gray, ..] => gray,
            [] => 0,
        };
        let pixels = picture.pixels.chunks_exact(picture.channels);
        Self {
            width: picture.width,
            height: picture.height,
            pixels: pixels.map(light).collect(),
        }
    }

    fn with(&self, change: impl Fn(u8) -> u8) -> Self {
        Self {
            pixels: self.pixels.iter().map(|pixel| change(*pixel)).collect(),
            ..*self
        }
    }

    /// As with `Resampling.LANCZOS`.
    #[must_use]
    pub fn scaled_smooth(&self, times: usize) -> Self {
        let (width, height) = (self.width * times, self.height * times);
        let picture = Picture {
            width: self.width,
            height: self.height,
            channels: 1,
            pixels: self.pixels.clone(),
        };
        Self {
            width,
            height,
            pixels: resize(&picture, width, height),
        }
    }

    /// Each pixel as a square.
    #[must_use]
    pub fn scaled_plain(&self, times: usize) -> Self {
        let mut pixels = Vec::with_capacity(self.pixels.len() * times * times);
        for row in self.pixels.chunks_exact(self.width.max(1)) {
            let start = pixels.len();
            pixels.extend(row.iter().flat_map(|p| std::iter::repeat_n(*p, times)));
            let end = pixels.len();
            for _ in 1..times {
                pixels.extend_from_within(start..end);
            }
        }
        Self {
            width: self.width * times,
            height: self.height * times,
            pixels,
        }
    }

    /// With a border of `value` on every side.
    #[must_use]
    pub fn padded(&self, border: usize, value: u8) -> Self {
        let width = self.width + 2 * border;
        let height = self.height + 2 * border;
        let mut pixels = Vec::with_capacity(width * height);
        pixels.resize(border * width, value);
        for row in self.pixels.chunks_exact(self.width.max(1)) {
            pixels.resize(pixels.len() + border, value);
            pixels.extend(row);
            pixels.resize(pixels.len() + border, value);
        }
        pixels.resize(width * height, value);
        Self {
            width,
            height,
            pixels,
        }
    }

    #[must_use]
    pub fn inverted(&self) -> Self {
        self.with(|pixel| 255 - pixel)
    }

    #[must_use]
    pub fn histogram(&self) -> [u64; 256] {
        let mut histogram = [0; 256];
        for pixel in &self.pixels {
            if let Some(count) = histogram.get_mut(usize::from(*pixel)) {
                *count += 1;
            }
        }
        histogram
    }

    /// As `ImageOps.autocontrast` with a cutoff of 1 %.
    #[must_use]
    pub fn auto_contrast(&self) -> Self {
        let histogram = self.histogram();
        let cut = histogram.iter().sum::<u64>() / 100;
        // The first that is left when `cut` pixels are gone.
        let end = |counts: &mut dyn Iterator<Item = (usize, &u64)>| {
            let mut gone = 0;
            let mut counts = counts.skip_while(|(_, count)| {
                gone += **count;
                gone <= cut
            });
            counts.next().map(|(value, _)| value)
        };
        let low = end(&mut histogram.iter().enumerate());
        let high = end(&mut histogram.iter().enumerate().rev());
        let (Some(low), Some(high)) = (low, high) else {
            return self.clone();
        };
        if high <= low {
            return self.clone();
        }
        #[allow(clippy::cast_precision_loss, reason = "at most 255")]
        let scale = 255.0 / (high - low) as f64;
        #[allow(clippy::cast_precision_loss, reason = "at most 255")]
        let offset = -(low as f64) * scale;
        #[allow(
            clippy::cast_possible_truncation,
            clippy::cast_sign_loss,
            reason = "clamped, and cut off as in Python"
        )]
        self.with(|pixel| (f64::from(pixel) * scale + offset).clamp(0.0, 255.0) as u8)
    }
}

#[allow(clippy::cast_possible_truncation, reason = "only used below 256")]
fn low_byte(value: u32) -> u8 {
    value as u8
}

/// Weights are whole numbers with this many bits behind the point.
const PRECISION: u32 = 22;

/// What one new pixel of a line is made of: the first old one, and weights.
struct Mix {
    first: usize,
    weights: Vec<i32>,
}

fn lanczos(x: f64) -> f64 {
    let sinc = |x: f64| {
        let x = x * std::f64::consts::PI;
        if x == 0.0 { 1.0 } else { x.sin() / x }
    };
    if (-3.0..3.0).contains(&x) {
        sinc(x) * sinc(x / 3.0)
    } else {
        0.0
    }
}

/// `precompute_coeffs` and `normalize_coeffs_8bpc` of Pillow.
#[allow(
    clippy::cast_precision_loss,
    clippy::cast_possible_truncation,
    clippy::cast_sign_loss,
    reason = "sides of a picture, and weights around 1"
)]
fn mixes(old: usize, new: usize) -> Vec<Mix> {
    let scale = old as f64 / new as f64;
    let stretch = scale.max(1.0);
    let support = 3.0 * stretch;
    let mix = |position: usize| {
        let center = (position as f64 + 0.5) * scale;
        // A negative number becomes 0.
        let first = (center - support + 0.5) as usize;
        let end = ((center + support + 0.5) as usize).min(old);
        let weight = |x: usize| lanczos((x as f64 - center + 0.5) * (1.0 / stretch));
        let weights: Vec<f64> = (first..end).map(weight).collect();
        let sum: f64 = weights.iter().sum();
        let whole = |weight: &f64| {
            let weight = if sum == 0.0 { *weight } else { weight / sum };
            let weight = weight * f64::from(1 << PRECISION);
            (weight + if weight < 0.0 { -0.5 } else { 0.5 }) as i32
        };
        Mix {
            first,
            weights: weights.iter().map(whole).collect(),
        }
    };
    (0..new).map(mix).collect()
}

#[allow(
    clippy::cast_possible_truncation,
    clippy::cast_sign_loss,
    reason = "clamped"
)]
fn rounded(sum: i32) -> u8 {
    (sum >> PRECISION).clamp(0, 255) as u8
}

/// As Pillow with `LANCZOS`: first the lines, then the columns.
fn resize(picture: &Picture, width: usize, height: usize) -> Vec<u8> {
    const HALF: i32 = 1 << (PRECISION - 1);
    let channels = picture.channels;
    let mut lines = Vec::with_capacity(width * channels * picture.height);
    let across = mixes(picture.width, width);
    for row in picture
        .pixels
        .chunks_exact((picture.width * channels).max(1))
    {
        for mix in &across {
            for channel in 0..channels {
                let old = row.iter().skip(mix.first * channels + channel);
                let parts = old.step_by(channels).zip(&mix.weights);
                lines.push(rounded(
                    parts.fold(HALF, |sum, (p, w)| sum + i32::from(*p) * w),
                ));
            }
        }
    }
    let line = (width * channels).max(1);
    let mut pixels = Vec::with_capacity(line * height);
    let mut sums = vec![HALF; line];
    for mix in mixes(picture.height, height) {
        sums.fill(HALF);
        let rows = lines.chunks_exact(line).skip(mix.first);
        for (row, weight) in rows.zip(&mix.weights) {
            for (sum, pixel) in sums.iter_mut().zip(row) {
                *sum += i32::from(*pixel) * weight;
            }
        }
        pixels.extend(sums.iter().map(|sum| rounded(*sum)));
    }
    pixels
}
