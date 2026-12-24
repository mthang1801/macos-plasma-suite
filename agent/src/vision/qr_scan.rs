//! The QR decoder of `qr_decoder.py`: versions 1 to 10. It finds the three
//! large squares line by line, and reads codes with spots that `rqrr` misses.

use super::picture::Gray;

pub struct Code {
    pub text: String,
    /// Whether all of it could be read. After Japanese signs, for example, only
    /// the start is known.
    pub whole: bool,
}

/// Of an enlarged picture, in pixels: the size of four 4K screens. More are
/// needed only for a strip that is hundreds of times as long as it is wide.
const LARGEST: usize = 4 * 3840 * 2160;

type Point = (f64, f64);

#[must_use]
pub fn scan(gray: &Gray) -> Vec<Code> {
    let shortest = gray.width.min(gray.height);
    if shortest < 12 {
        return Vec::new();
    }
    let large;
    let gray = if shortest < 220 {
        let times = 240_usize.div_ceil(shortest).max(2);
        if gray.pixels.len().saturating_mul(times * times) > LARGEST {
            return Vec::new();
        }
        large = gray.scaled_plain(times);
        &large
    } else {
        gray
    };
    let normal = gray.padded(18, 255);
    let mut found: Vec<Code> = Vec::new();
    for gray in [&normal, &normal.inverted()] {
        let threshold = i32::from(best_threshold(&gray.histogram()));
        for change in [0, -24, 24] {
            let threshold = (threshold + change).clamp(15, 240);
            let ground = Ground {
                width: gray.width,
                height: gray.height,
                dark: gray
                    .pixels
                    .iter()
                    .map(|pixel| i32::from(*pixel) < threshold)
                    .collect(),
            };
            for corners in corners(&squares(&ground)) {
                if let Some(code) = read(&ground, &corners)
                    && !found.iter().any(|known| known.text == code.text)
                {
                    found.push(code);
                }
            }
            if !found.is_empty() {
                return found;
            }
        }
    }
    found
}

/// Otsu's: what parts light and dark best.
#[allow(clippy::cast_precision_loss, reason = "numbers of pixels")]
fn best_threshold(histogram: &[u64; 256]) -> u8 {
    let total: f64 = histogram.iter().sum::<u64>() as f64;
    let each = || (0_u8..=255).zip(histogram.iter().map(|count| *count as f64));
    let sum: f64 = each().map(|(value, count)| f64::from(value) * count).sum();
    let (mut below, mut sum_below) = (0.0, 0.0);
    let (mut best, mut most) = (128, -1.0);
    for (value, count) in each() {
        below += count;
        if below <= 0.0 {
            continue;
        }
        let above = total - below;
        if above <= 0.0 {
            break;
        }
        sum_below += f64::from(value) * count;
        let apart = sum_below / below - (sum - sum_below) / above;
        let between = below * above * apart * apart;
        if between > most {
            (best, most) = (value, between);
        }
    }
    best
}

struct Ground {
    width: usize,
    height: usize,
    dark: Vec<bool>,
}

impl Ground {
    /// Dark inside of the picture; `None` outside.
    fn at(&self, x: i64, y: i64) -> Option<bool> {
        let x = usize::try_from(x).ok().filter(|x| *x < self.width)?;
        let y = usize::try_from(y).ok()?;
        self.dark.get(y * self.width + x).copied()
    }

    fn row(&self, y: usize, from: usize, to: usize) -> impl Iterator<Item = bool> {
        let start = y * self.width + from;
        let row = self.dark.get(start..start + to.saturating_sub(from));
        row.unwrap_or_default().iter().copied()
    }

    fn column(&self, x: usize, from: usize, to: usize) -> impl Iterator<Item = bool> {
        let column = self.dark.iter().skip(from * self.width + x);
        let count = to.saturating_sub(from);
        column.step_by(self.width).take(count).copied()
    }
}

/// As `int(round(…))`.
#[allow(clippy::cast_possible_truncation, reason = "a place in a picture")]
fn round(value: f64) -> i64 {
    value.round_ties_even() as i64
}

#[allow(clippy::cast_precision_loss, reason = "a place in a picture")]
fn float(value: usize) -> f64 {
    value as f64
}

/// Dark, light, dark, light, dark as 1:1:3:1:1: the middle, and the size of 1.
fn square_lines(line: impl Iterator<Item = bool>) -> Vec<(f64, f64)> {
    let mut runs: Vec<(bool, usize, usize)> = Vec::new();
    for (place, dark) in line.enumerate() {
        match runs.last_mut() {
            Some((known, _, length)) if *known == dark => *length += 1,
            _ => runs.push((dark, place, 1)),
        }
    }
    let mut hits = Vec::new();
    for five in runs.windows(5) {
        let [(true, start, a), (_, _, b), (_, _, c), (_, _, d), (_, _, e)] = *five else {
            continue;
        };
        let unit = float(a + b + c + d + e) / 7.0;
        if unit < 1.0 {
            continue;
        }
        let near = |length: usize| (float(length) - unit).abs() <= unit * 0.65;
        if [a, b, d, e].into_iter().all(near) && (float(c) - 3.0 * unit).abs() <= 3.0 * unit * 0.5 {
            hits.push((float(start) + (float(a + b) + float(c) * 0.5), unit));
        }
    }
    hits
}

/// The large squares: where they are, the size of a module, how often seen.
#[derive(Clone, Copy)]
struct Square {
    x: f64,
    y: f64,
    unit: f64,
    seen: u32,
}

/// The up to 12 squares that were seen most.
fn squares(ground: &Ground) -> Vec<Square> {
    let (width, height) = (ground.width, ground.height);
    let step = match width.min(height) {
        ..260 => 1,
        260..700 => 2,
        _ => 3,
    };
    let mut seen = Vec::new();
    // For each hit in a line, looks across it around that place.
    let mut across = |place: usize,
                      end: usize,
                      hits: Vec<(f64, f64)>,
                      crossing: &dyn Fn(usize, usize, usize) -> Vec<(f64, f64)>,
                      lines: usize,
                      swapped: bool| {
        for (along, unit) in hits {
            let Some(at) = usize::try_from(round(along)).ok().filter(|at| *at < end) else {
                continue;
            };
            let middle = float(place);
            let from = usize::try_from(round(middle - unit * 4.5)).unwrap_or(0);
            let to = usize::try_from(round(middle + unit * 4.5)).unwrap_or(0);
            for (other, other_unit) in crossing(at, from, to.min(lines)) {
                let other = float(from) + other;
                if (other - middle).abs() <= f64::max(2.0, unit * 1.5)
                    && (other_unit - unit).abs() <= f64::max(1.5, unit * 0.55)
                {
                    let (x, y) = if swapped {
                        (other, along)
                    } else {
                        (along, other)
                    };
                    seen.push((x, y, (unit + other_unit) * 0.5));
                }
            }
        }
    };
    for y in (0..height).step_by(step) {
        let hits = square_lines(ground.row(y, 0, width));
        let column = |x: usize, from: usize, to: usize| square_lines(ground.column(x, from, to));
        across(y, width, hits, &column, height, false);
    }
    for x in (0..width).step_by(step) {
        let hits = square_lines(ground.column(x, 0, height));
        let row = |y: usize, from: usize, to: usize| square_lines(ground.row(y, from, to));
        across(x, height, hits, &row, width, true);
    }

    // Sums; `mean` makes a square of them.
    let mut groups: Vec<Square> = Vec::new();
    let mean = |group: &Square| {
        let count = f64::from(group.seen);
        Square {
            x: group.x / count,
            y: group.y / count,
            unit: group.unit / count,
            seen: group.seen,
        }
    };
    for (x, y, unit) in seen {
        let radius = f64::max(6.0, unit * 3.0);
        let group = groups.iter_mut().find(|group| {
            let mean = mean(group);
            (x - mean.x).hypot(y - mean.y) <= radius
                && (unit - mean.unit).abs() <= f64::max(2.0, mean.unit * 0.6)
        });
        if let Some(group) = group {
            group.x += x;
            group.y += y;
            group.unit += unit;
            group.seen += 1;
        } else {
            groups.push(Square {
                x,
                y,
                unit,
                seen: 1,
            });
        }
    }
    let mut squares: Vec<Square> = groups.iter().map(mean).collect();
    squares.sort_by_key(|square| std::cmp::Reverse(square.seen));
    squares.truncate(12);
    squares
}

/// The middles of three squares of one code, and the size of a module.
struct Corners {
    top_left: Point,
    top_right: Point,
    bottom_left: Point,
    unit: f64,
}

fn corners(squares: &[Square]) -> Vec<Corners> {
    let mut all = Vec::new();
    for (i, a) in squares.iter().enumerate() {
        for (j, b) in squares.iter().enumerate().skip(i + 1) {
            for c in squares.iter().skip(j + 1) {
                let unit = (a.unit + b.unit + c.unit) / 3.0;
                for (p, q, r) in [(a, b, c), (b, a, c), (c, a, b)] {
                    let (ux, uy) = (q.x - p.x, q.y - p.y);
                    let (vx, vy) = (r.x - p.x, r.y - p.y);
                    let (u, v) = (ux.hypot(uy), vx.hypot(vy));
                    if u < unit * 10.0 || v < unit * 10.0 {
                        continue;
                    }
                    if !(0.72..=1.38).contains(&(u / v))
                        || ((ux * vx + uy * vy) / (u * v)).abs() > 0.32
                    {
                        continue;
                    }
                    let (right, left) = if ux * vy - uy * vx > 0.0 {
                        (q, r)
                    } else {
                        (r, q)
                    };
                    all.push(Corners {
                        top_left: (p.x, p.y),
                        top_right: (right.x, right.y),
                        bottom_left: (left.x, left.y),
                        unit,
                    });
                }
            }
        }
    }
    all
}

/// The centers of the small squares, for each version.
const SMALL_SQUARES: [&[usize]; 10] = [
    &[],
    &[6, 18],
    &[6, 22],
    &[6, 26],
    &[6, 30],
    &[6, 34],
    &[6, 22, 38],
    &[6, 24, 42],
    &[6, 26, 46],
    &[6, 28, 50],
];

/// For a version and a level: the bytes for correction in each block, and the
/// blocks as (number, bytes of data).
type Blocks = (usize, &'static [(usize, usize)]);

/// With the levels L, M, Q and H.
const BLOCKS: [[Blocks; 4]; 10] = [
    [
        (7, &[(1, 19)]),
        (10, &[(1, 16)]),
        (13, &[(1, 13)]),
        (17, &[(1, 9)]),
    ],
    [
        (10, &[(1, 34)]),
        (16, &[(1, 28)]),
        (22, &[(1, 22)]),
        (28, &[(1, 16)]),
    ],
    [
        (15, &[(1, 55)]),
        (26, &[(1, 44)]),
        (18, &[(2, 17)]),
        (22, &[(2, 13)]),
    ],
    [
        (20, &[(1, 80)]),
        (18, &[(2, 32)]),
        (26, &[(2, 24)]),
        (16, &[(4, 9)]),
    ],
    [
        (26, &[(1, 108)]),
        (24, &[(2, 43)]),
        (18, &[(2, 15), (2, 16)]),
        (22, &[(2, 11), (2, 12)]),
    ],
    [
        (18, &[(2, 68)]),
        (16, &[(4, 27)]),
        (24, &[(4, 19)]),
        (28, &[(4, 15)]),
    ],
    [
        (20, &[(2, 78)]),
        (18, &[(4, 31)]),
        (18, &[(2, 14), (4, 15)]),
        (26, &[(4, 13), (1, 14)]),
    ],
    [
        (24, &[(2, 97)]),
        (22, &[(2, 38), (2, 39)]),
        (22, &[(4, 18), (2, 19)]),
        (26, &[(4, 14), (2, 15)]),
    ],
    [
        (30, &[(2, 116)]),
        (22, &[(3, 36), (2, 37)]),
        (20, &[(4, 16), (4, 17)]),
        (24, &[(4, 12), (4, 13)]),
    ],
    [
        (18, &[(2, 68), (2, 69)]),
        (26, &[(4, 43), (1, 44)]),
        (24, &[(6, 19), (2, 20)]),
        (28, &[(6, 15), (2, 16)]),
    ],
];

/// The modules of a code.
struct Modules {
    side: usize,
    dark: Vec<bool>,
}

impl Modules {
    fn at(&self, row: usize, column: usize) -> bool {
        let module = self.dark.get(row * self.side + column);
        module.copied().unwrap_or(false)
    }
}

fn read(ground: &Ground, corners: &Corners) -> Option<Code> {
    let (left, right, below) = (corners.top_left, corners.top_right, corners.bottom_left);
    let long = |to: Point| (to.0 - left.0).hypot(to.1 - left.1);
    let span = (long(right) + long(below)) * 0.5;
    let side = round(span / corners.unit.max(1.0) + 7.0);
    #[allow(clippy::cast_precision_loss, reason = "modules of a code")]
    let guess = (round((side - 21) as f64 / 4.0) + 1).clamp(1, 10);
    [guess, guess - 1, guess + 1]
        .into_iter()
        .filter_map(|version| usize::try_from(version).ok())
        .filter(|version| (1..=10).contains(version))
        .find_map(|version| {
            let modules = sample(ground, corners, version);
            let (level, mask) = level_and_mask(&modules)?;
            let bytes = data(&modules, version, level, mask)?;
            text_of(&bytes, version)
        })
}

/// Looks at the middle of each module.
fn sample(ground: &Ground, corners: &Corners, version: usize) -> Modules {
    let side = 17 + 4 * version;
    let n = float(side);
    let (left, right, below) = (corners.top_left, corners.top_right, corners.bottom_left);
    let step = |to: Point| ((to.0 - left.0) / (n - 7.0), (to.1 - left.1) / (n - 7.0));
    let (u, v) = (step(right), step(below));

    // How far the small square at the lower right is from where it should be.
    let mut bend = (0.0, 0.0);
    if version >= 2 {
        let expected = (
            left.0 + (n - 10.5) * u.0 + (n - 10.5) * v.0,
            left.1 + (n - 10.5) * u.1 + (n - 10.5) * v.1,
        );
        let mut best = (-1, expected);
        let radius = round(corners.unit * 2.5).max(2);
        #[allow(clippy::cast_precision_loss, reason = "a few pixels")]
        let shifted = |from: f64, by: i64| round(from + by as f64);
        #[allow(clippy::cast_possible_wrap, reason = "sides of a picture")]
        let (width, height) = (ground.width as i64, ground.height as i64);
        for dy in -radius..=radius {
            let y = shifted(expected.1, dy);
            if y - 2 < 0 || y + 2 >= height {
                continue;
            }
            for dx in -radius..=radius {
                let x = shifted(expected.0, dx);
                if x - 2 < 0 || x + 2 >= width || ground.at(x, y) != Some(true) {
                    continue;
                }
                let mut hits = 0;
                for (far, dark) in [(1.0, false), (2.0, true)] {
                    for (ox, oy) in [(-1.0, 0.0), (1.0, 0.0), (0.0, -1.0), (0.0, 1.0)] {
                        #[allow(clippy::cast_precision_loss, reason = "a place")]
                        let (rx, ry) = (
                            round(x as f64 + ox * far * corners.unit),
                            round(y as f64 + oy * far * corners.unit),
                        );
                        hits += i32::from(ground.at(rx, ry) == Some(dark));
                    }
                }
                if hits > best.0 {
                    #[allow(clippy::cast_precision_loss, reason = "a place")]
                    let place = (x as f64, y as f64);
                    best = (hits, place);
                }
            }
        }
        if best.0 >= 6 {
            bend = (best.1.0 - expected.0, best.1.1 - expected.1);
        }
    }

    let part = |module: usize| ((float(module) - 3.5) / (n - 10.5).max(1.0)).clamp(0.0, 1.0);
    let mut dark = Vec::with_capacity(side * side);
    for row in 0..side {
        let dr = float(row) - 3.5;
        for column in 0..side {
            let dc = float(column) - 3.5;
            let bent = part(column) * part(row);
            let x = left.0 + dc * u.0 + dr * v.0 + bent * bend.0;
            let y = left.1 + dc * u.1 + dr * v.1 + bent * bend.1;
            dark.push(ground.at(round(x), round(y)) == Some(true));
        }
    }
    Modules { side, dark }
}

/// The level (0 to 3 for L, M, Q, H) and the mask, from the better one of the
/// two places where they are written.
fn level_and_mask(modules: &Modules) -> Option<(usize, usize)> {
    let n = modules.side;
    let first = (0..6)
        .map(|column| (8, column))
        .chain([(8, 7), (8, 8), (7, 8)])
        .chain((0..6).rev().map(|row| (row, 8)));
    let second = (n - 7..n)
        .rev()
        .map(|row| (row, 8))
        .chain((n - 8..n).map(|column| (8, column)));
    let word = |places: &mut dyn Iterator<Item = (usize, usize)>| {
        places.fold(0_u32, |word, (row, column)| {
            word << 1 | u32::from(modules.at(row, column))
        })
    };
    let words = [word(&mut first.into_iter()), word(&mut second.into_iter())];
    let mut best = (99, 0);
    for word in words {
        for format in 0..32_u32 {
            let mut rest = format << 10;
            for bit in (10..15).rev() {
                if rest & 1 << bit != 0 {
                    rest ^= 0x537 << (bit - 10);
                }
            }
            let differ = (word ^ 0x5412 ^ (format << 10 | rest)).count_ones();
            if differ < best.0 {
                best = (differ, format);
            }
        }
    }
    let (differ, format) = best;
    if differ > 3 {
        return None;
    }
    let level = match format >> 3 {
        1 => 0,
        0 => 1,
        3 => 2,
        _ => 3,
    };
    Some((level, (format & 7) as usize))
}

fn is_masked(mask: usize, r: usize, c: usize) -> bool {
    match mask {
        0 => (r + c).is_multiple_of(2),
        1 => r.is_multiple_of(2),
        2 => c.is_multiple_of(3),
        3 => (r + c).is_multiple_of(3),
        4 => (r / 2 + c / 3).is_multiple_of(2),
        5 => (r * c) % 2 + (r * c) % 3 == 0,
        6 => ((r * c) % 2 + (r * c) % 3).is_multiple_of(2),
        _ => ((r + c) % 2 + (r * c) % 3).is_multiple_of(2),
    }
}

/// Whether a module is no data: squares, lines, format and version.
fn is_fixed(version: usize, n: usize, r: usize, c: usize) -> bool {
    let far = n - 8;
    if (r < 9 && (c < 9 || c >= far)) || (r >= far && c < 9) || r == 6 || c == 6 {
        return true;
    }
    let near_end = |place: usize| (n - 11..far).contains(&place);
    if version >= 7 && ((r < 6 && near_end(c)) || (near_end(r) && c < 6)) {
        return true;
    }
    let centers = SMALL_SQUARES.get(version - 1).copied().unwrap_or(&[]);
    let near = |place: usize| centers.iter().find(|center| center.abs_diff(place) <= 2);
    let (Some(row), Some(column)) = (near(r), near(c)) else {
        return false;
    };
    // Not where the large ones are.
    let corner = |a: usize, b: usize| (a <= 8 && b <= 8) || (a <= 8 && b >= far);
    !corner(*row, *column) && !corner(*column, *row)
}

/// The bytes of a code, corrected.
fn data(modules: &Modules, version: usize, level: usize, mask: usize) -> Option<Vec<u8>> {
    let n = modules.side;
    let (extra, groups) = *BLOCKS.get(version - 1)?.get(level)?;
    let sizes: Vec<usize> = groups
        .iter()
        .flat_map(|(count, size)| std::iter::repeat_n(*size, *count))
        .collect();

    // In pairs of columns from the right, up and down, without column 6.
    let mut bits = Vec::new();
    let pairs = (1..n).rev().filter(|column| match column {
        7.. => column.is_multiple_of(2),
        _ => !column.is_multiple_of(2),
    });
    for (number, column) in pairs.enumerate() {
        for step in 0..n {
            let row = if number.is_multiple_of(2) {
                n - 1 - step
            } else {
                step
            };
            for column in [column, column - 1] {
                if !is_fixed(version, n, row, column) {
                    bits.push(modules.at(row, column) != is_masked(mask, row, column));
                }
            }
        }
    }
    let byte = |bits: &[bool]| bits.iter().fold(0, |byte, bit| byte << 1 | u8::from(*bit));
    let mut bytes = bits.as_chunks::<8>().0.iter().map(|bits| byte(bits));

    // The blocks take turns, first for data.
    let mut blocks: Vec<Vec<u8>> = vec![Vec::new(); sizes.len()];
    for place in 0..sizes.iter().copied().max()? {
        for (block, size) in blocks.iter_mut().zip(&sizes) {
            if place < *size {
                block.push(bytes.next()?);
            }
        }
    }
    for _ in 0..extra {
        for block in &mut blocks {
            block.push(bytes.next()?);
        }
    }
    let mut all = Vec::new();
    for (mut block, size) in blocks.into_iter().zip(sizes) {
        correct(&mut block, extra)?;
        all.extend(block.into_iter().take(size));
    }
    Some(all)
}

/// Product in GF(256) with the polynomial 0x11D.
fn times(a: u8, b: u8) -> u8 {
    let (mut a, mut b, mut product) = (a, b, 0);
    while b != 0 {
        if b & 1 != 0 {
            product ^= a;
        }
        a = a << 1 ^ if a & 0x80 != 0 { 0x1D } else { 0 };
        b >>= 1;
    }
    product
}

fn power(base: u8, exponent: usize) -> u8 {
    let (mut square, mut exponent, mut product) = (base, exponent % 255, 1);
    while exponent != 0 {
        if exponent & 1 != 0 {
            product = times(product, square);
        }
        square = times(square, square);
        exponent >>= 1;
    }
    product
}

/// Of a number other than 0.
fn inverse(a: u8) -> u8 {
    power(a, 254)
}

/// Of a polynomial, the factor of the highest power first.
fn value_at<'a>(polynomial: impl Iterator<Item = &'a u8>, x: u8) -> u8 {
    polynomial.fold(0, |value, factor| times(value, x) ^ factor)
}

/// Reed-Solomon: corrects up to `extra / 2` wrong bytes. `None`: too many.
fn correct(block: &mut [u8], extra: usize) -> Option<()> {
    let checks = |block: &[u8]| -> Vec<u8> {
        let check = |i| value_at(block.iter(), power(2, i));
        (0..extra).map(check).collect()
    };
    let sums = checks(block);
    if sums.iter().all(|sum| *sum == 0) {
        return Some(());
    }

    // Berlekamp and Massey: the polynomial whose zeros tell the wrong places,
    // the factor of the lowest power first.
    let mut places: Vec<u8> = vec![1];
    let mut old: Vec<u8> = vec![1];
    for i in 0..extra {
        let past = sums.iter().take(i + 1).rev();
        let wrong = past.zip(&places).fold(0, |w, (s, p)| w ^ times(*s, *p));
        old.insert(0, 0);
        if wrong == 0 {
            continue;
        }
        let better = add(&places, &scaled(&old, wrong));
        if old.len() > places.len() {
            old = scaled(&places, inverse(wrong));
        }
        places = better;
    }
    while places.len() > 1 && places.last() == Some(&0) {
        places.pop();
    }
    let count = places.len() - 1;
    if count == 0 || count * 2 > extra {
        return None;
    }

    let mut omega = vec![0; extra];
    for (i, sum) in sums.iter().enumerate() {
        for (value, place) in omega.iter_mut().skip(i).zip(&places) {
            *value ^= times(*sum, *place);
        }
    }

    let length = block.len();
    let mut corrected = 0;
    for (position, byte) in block.iter_mut().enumerate() {
        let from_end = length - 1 - position;
        let root = power(2, 255 - from_end % 255);
        if value_at(places.iter().rev(), root) != 0 {
            continue;
        }
        // Forney: how wrong the byte is.
        let odd = places.iter().skip(1).step_by(2);
        let slope = value_at(odd.collect::<Vec<_>>().into_iter().rev(), times(root, root));
        if slope == 0 {
            return None;
        }
        let amount = times(power(2, from_end), value_at(omega.iter().rev(), root));
        *byte ^= times(amount, inverse(slope));
        corrected += 1;
    }
    let good = corrected == count && checks(block).iter().all(|sum| *sum == 0);
    good.then_some(())
}

fn scaled(polynomial: &[u8], by: u8) -> Vec<u8> {
    polynomial.iter().map(|factor| times(*factor, by)).collect()
}

fn add(a: &[u8], b: &[u8]) -> Vec<u8> {
    let (long, short) = if a.len() < b.len() { (b, a) } else { (a, b) };
    let short = short.iter().chain(std::iter::repeat(&0));
    long.iter().zip(short).map(|(a, b)| a ^ b).collect()
}

/// Bits, read from the front.
struct Bits<'a> {
    bytes: &'a [u8],
    next: usize,
}

impl Bits<'_> {
    fn has(&self, count: usize) -> bool {
        self.next + count <= self.bytes.len() * 8
    }

    /// Up to 16 bits; `None` and nothing read if there are fewer.
    fn take(&mut self, count: usize) -> Option<usize> {
        if !self.has(count) {
            return None;
        }
        let places = self.next..self.next + count;
        self.next += count;
        Some(places.fold(0, |value, place| {
            let byte = self.bytes.get(place / 8).copied().unwrap_or(0);
            value << 1 | usize::from(byte >> (7 - place % 8) & 1)
        }))
    }
}

const SIGNS: &[u8; 45] = b"0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ $%*+-./:";

/// `None`: there is no text, or it is broken.
fn text_of(bytes: &[u8], version: usize) -> Option<Code> {
    let mut bits = Bits { bytes, next: 0 };
    let mut text = String::new();
    let mut whole = true;
    let small = version <= 9;
    let sign = |value: usize| SIGNS.get(value).map(|sign| char::from(*sign));
    while let Some(mode) = bits.take(4) {
        // The length of the part, where one follows.
        let length = match mode {
            1 => bits.take(if small { 10 } else { 12 }),
            2 => bits.take(if small { 9 } else { 11 }),
            4 => bits.take(if small { 8 } else { 16 }),
            7 => bits.take(8),
            0 => break,
            _ => None,
        };
        let Some(length) = length else {
            whole = false;
            break;
        };
        match mode {
            1 => {
                let mut left = length;
                while left > 0 {
                    let digits = left.min(3);
                    let value = bits.take(digits * 3 + 1)?;
                    text += &format!("{value:0digits$}");
                    left -= digits;
                }
            }
            2 => {
                for _ in 0..length / 2 {
                    let pair = bits.take(11)?;
                    text.extend([sign(pair / 45)?, sign(pair % 45)?]);
                }
                if !length.is_multiple_of(2) {
                    text.push(sign(bits.take(6)?)?);
                }
            }
            4 => {
                if !bits.has(length * 8) {
                    whole = false;
                    break;
                }
                let bytes = (0..length).filter_map(|_| u8::try_from(bits.take(8)?).ok());
                text += &String::from_utf8_lossy(&bytes.collect::<Vec<u8>>());
            }
            // Which alphabet; of one to three bytes. It is taken for UTF-8.
            _ => {
                let more = match length {
                    0x80..0xC0 => 8,
                    0xC0..0xE0 => 16,
                    _ => 0,
                };
                if bits.take(more).is_none() {
                    whole = false;
                    break;
                }
            }
        }
    }
    let text = text.trim_matches('\0').to_string();
    (!text.is_empty()).then_some(Code { text, whole })
}
