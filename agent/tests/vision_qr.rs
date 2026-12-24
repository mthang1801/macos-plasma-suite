//! QR codes against `qr_decoder.py`: each code that Python reads, and more.

#![allow(clippy::unwrap_used, clippy::expect_used, clippy::indexing_slicing)]

mod common;

use std::fmt::Write as _;
use std::fs;
use std::path::Path;
use std::process::Command;
use std::time::{Duration, Instant};

use common::TempDir;
use macosglass_agent::vision::picture::{Gray, Picture};
use macosglass_agent::vision::{qr, qr_scan};
use qrcode::{Color, EcLevel, QrCode, Version};
use serde_json::{Value, json};

const LEVELS: [EcLevel; 4] = [EcLevel::L, EcLevel::M, EcLevel::Q, EcLevel::H];

/// How a code is drawn: size of a module, degrees, on a dark ground, margin.
type Look = (usize, f64, bool, usize);

fn draw(text: &str, version: i16, level: EcLevel, (scale, degrees, dark, margin): Look) -> Picture {
    let code = QrCode::with_version(text, Version::Normal(version), level).unwrap();
    let modules = code.width();
    let colors = code.to_colors();
    #[allow(clippy::cast_precision_loss)]
    let inner = ((modules + 2 * margin) * scale) as f64;
    let side = (modules + 2 * margin) * scale * if degrees == 0.0 { 4 } else { 5 } / 4;
    let (sin, cos) = degrees.to_radians().sin_cos();
    #[allow(
        clippy::cast_precision_loss,
        clippy::cast_possible_truncation,
        clippy::cast_sign_loss
    )]
    let pixel = |n: usize| {
        let half = side as f64 / 2.0;
        let (x, y) = (
            (n % side) as f64 + 0.5 - half,
            (n / side) as f64 + 0.5 - half,
        );
        let at = |v: f64| ((v + inner / 2.0) / scale as f64).floor() - margin as f64;
        let (column, row) = (at(cos * x + sin * y), at(cos * y - sin * x));
        let inside = |v: f64| v >= 0.0 && v < modules as f64;
        let black = inside(column)
            && inside(row)
            && colors[row as usize * modules + column as usize] == Color::Dark;
        if black == dark { 255 } else { 0 }
    };
    Picture {
        width: side,
        height: side,
        channels: 1,
        pixels: (0..side * side).map(pixel).collect(),
    }
}

fn found(picture: &Picture) -> Vec<String> {
    let codes = qr::codes(picture, None);
    let raw = |code: &Value| code["raw"].as_str().unwrap().to_string();
    codes.iter().map(raw).collect()
}

/// What `qr_decoder.py` says with those `lines` of Python in the folder.
fn python(dir: &Path, lines: &str) -> Vec<Value> {
    let code =
        Path::new(env!("CARGO_MANIFEST_DIR")).join("../plasmoids/visualintelligence/contents/code");
    let script = format!(
        "import json, sys\nsys.path.insert(0, sys.argv[1])\nd = sys.argv[2]\nimport qr_decoder\nfrom PIL import Image\n{lines}"
    );
    let done = Command::new("/usr/bin/python3")
        .args(["-B", "-c", &script])
        .args([&code, dir])
        // No other decoder.
        .env("PATH", "/nonexistent")
        .output()
        .unwrap();
    assert!(
        done.status.success(),
        "{}",
        String::from_utf8_lossy(&done.stderr)
    );
    serde_json::from_slice(&done.stdout).unwrap()
}

#[test]
fn kinds_as_python() {
    let dir = TempDir::new();
    let texts = json!([
        "https://example.com/a?b=c",
        "HTTP://X.Y",
        "https://a b",
        "https://",
        "ftp://x",
        "WIFI:T:WPA;S:my\\;net\\\\;P:p\\:a\\,\\\"s;H:true;;",
        "wifi:S:open;T:nopass;;",
        "WIFI:S:x;P:secret",
        "WIFI:P:only;;",
        "WIFI:",
        "WIFI:T:;S: space ;P:;;",
        "WIFI:a;b:c:d;S:e;;",
        "WIFI:S:end\\",
        "mailto:me@x.org?subject=hi",
        "MAILTO:",
        "tel:+84 912",
        "tel:  ",
        "otpauth://totp/x?secret=ABC",
        "OTPAUTH://totp",
        "plain text",
        " \u{0}\r\n padded \n",
        "Tiếng Việt 🙂",
        "",
        "https://x/\u{a0}y",
        "WIFI:S:Đà Nẵng;P:mật khẩu;H:TRUE;;",
        "BEGIN:VCARD\nN:x\nEND:VCARD"
    ]);
    fs::write(dir.join("texts"), texts.to_string()).unwrap();
    let theirs = python(
        dir.path(),
        "print(json.dumps([qr_decoder.classify_qr_payload(t) for t in json.load(open(d + '/texts'))]))",
    );
    for (text, theirs) in texts.as_array().unwrap().iter().zip(theirs) {
        assert_eq!(qr::kind(text.as_str().unwrap()), theirs, "{text}");
    }
}

#[test]
fn reads_every_size() {
    let looks: [Look; 4] = [
        (4, 0.0, false, 4),
        (2, 0.0, false, 2),
        (5, 0.0, true, 1),
        (5, 0.0, false, 0),
    ];
    let mut missed = String::new();
    std::thread::scope(|scope| {
        let versions = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 14, 20];
        let of_version = |version: i16| {
            let mut missed = String::new();
            for (number, level) in LEVELS.into_iter().enumerate() {
                for (look, text) in looks.into_iter().zip(["4711", "A-Z 9", "đ1", "HTTP:/"]) {
                    let hits = found(&draw(text, version, level, look));
                    if hits != [text] {
                        writeln!(missed, "{version} {number} {look:?}: {hits:?}").unwrap();
                    }
                }
            }
            missed
        };
        let threads = versions.map(|version| scope.spawn(move || of_version(version)));
        for thread in threads {
            missed += &thread.join().unwrap();
        }
    });
    assert_eq!(missed, "");
}

/// The port alone reads what Python reads: up to version 10.
#[test]
fn scans_as_python() {
    let read: usize = std::thread::scope(|scope| {
        let threads: Vec<_> = (1..=10)
            .map(|version| scope.spawn(move || scan_as_python(version)))
            .collect();
        threads.into_iter().map(|t| t.join().unwrap()).sum()
    });
    assert!(read > 90, "only {read} are good for a comparison");
}

/// How many codes Python has read.
fn scan_as_python(version: i16) -> usize {
    let dir = TempDir::new();
    let mut names = Vec::new();
    for (number, level) in LEVELS.into_iter().enumerate() {
        let text =
            ["1234567", "HELLO/1", "đ 1", "x"][(usize::try_from(version).unwrap() + number) % 4];
        let look = [(3, 0.0, false, 4), (6, 9.0, false, 4), (4, 0.0, true, 3)][number % 3];
        let name = format!("{version}-{number}.png");
        draw(text, version, level, look)
            .write(&dir.join(&name))
            .unwrap();
        names.push(name);
    }
    // Spoiled ones: spots, a gradient, enlarged, slanted.
    let theirs = python(
        dir.path(),
        &format!(
            "names = {}\n{}",
            json!(names),
            r#"
import random
random.seed(3)
out = []
for name in names:
    whole = Image.open(d + "/" + name).convert("L")
    w, h = whole.size
    spots = whole.copy()
    dots = spots.load()
    for _ in range(w * h // 40):
        dots[random.randrange(w), random.randrange(h)] = random.randrange(256)
    shade = Image.linear_gradient("L").resize((w, h))
    faint = Image.composite(whole.point(lambda x: 40 + x * 120 // 255), whole.point(lambda x: 90 + x * 165 // 255), shade)
    large = whole.resize((int(w * 1.37), int(h * 1.37)), Image.Resampling.BICUBIC)
    slanted = whole.transform((w, h), Image.Transform.QUAD, (0, 0, w * 0.03, h, w * 0.98, h * 0.97, w, h * 0.02), Image.Resampling.BILINEAR, fillcolor=255)
    for kind, image in (("whole", whole), ("spots", spots), ("faint", faint), ("large", large), ("slanted", slanted)):
        file = f"{name}.{kind}.png"
        image.save(d + "/" + file)
        out.append([file, qr_decoder._decode_qr_builtin(image)])
print(json.dumps(out))
"#
        ),
    );
    assert_eq!(theirs.len(), 20);
    let mut read = 0;
    for pair in &theirs {
        let file = pair[0].as_str().unwrap();
        let picture = Picture::read(&dir.join(file)).unwrap();
        let ours: Vec<String> = qr_scan::scan(&Gray::of(&picture))
            .into_iter()
            .map(|code| code.text)
            .collect();
        assert_eq!(json!(ours), pair[1], "{file}");
        let both = found(&picture);
        for text in pair[1].as_array().unwrap() {
            assert!(both.contains(&text.as_str().unwrap().to_string()), "{file}");
            read += 1;
        }
        // The other decoder reads what Python misses, and nothing comes twice.
        assert!(both.len() <= 1, "{file}: {both:?}");
    }
    read
}

fn beside(left: &Picture, right: &Picture) -> Picture {
    let height = left.height.max(right.height);
    let (a, b) = (left.crop(0, 0, left.width, left.height), right);
    let mut pixels = Vec::new();
    for y in 0..height {
        for part in [&a, b] {
            let row = part.pixels.chunks(part.width).nth(y);
            pixels.extend(row.map_or_else(|| vec![255; part.width], <[u8]>::to_vec));
        }
    }
    Picture {
        width: left.width + right.width,
        height,
        channels: 1,
        pixels,
    }
}

#[test]
fn two_codes_at_once() {
    let one = draw("first", 2, EcLevel::M, (5, 0.0, false, 4));
    let two = draw("second", 3, EcLevel::L, (4, 0.0, false, 4));
    let mut both = found(&beside(&one, &two));
    both.sort();
    assert_eq!(both, ["first", "second"]);
    // The same code twice is one.
    assert_eq!(found(&beside(&one, &one)), ["first"]);
    let padded = draw(" first \n", 2, EcLevel::M, (5, 0.0, false, 4));
    assert_eq!(found(&beside(&one, &padded)), ["first"]);
}

#[test]
fn a_page_without_a_code() {
    for (width, height) in [(1, 1), (11, 400), (300, 200), (900, 700)] {
        for value in [0, 255] {
            let picture = Picture {
                width,
                height,
                channels: 1,
                pixels: vec![value; width * height],
            };
            assert!(found(&picture).is_empty());
        }
    }
    // Lines as of text.
    let lines = (0..600 * 400).map(|n: u32| {
        if (n / 7 + n / 4200).is_multiple_of(3) {
            0
        } else {
            255
        }
    });
    let picture = Picture {
        width: 600,
        height: 400,
        channels: 1,
        pixels: lines.collect(),
    };
    assert!(found(&picture).is_empty());
}

#[test]
fn damaged_block_is_repaired() {
    let mut picture = draw("https://example.com", 3, EcLevel::H, (6, 0.0, false, 4));
    // Four modules by five in the lower right.
    for y in 22 * 6..26 * 6 {
        for x in 24 * 6..29 * 6 {
            picture.pixels[y * picture.width + x] = 0;
        }
    }
    let scanned = qr_scan::scan(&Gray::of(&picture));
    assert_eq!(scanned.len(), 1);
    assert_eq!(scanned[0].text, "https://example.com");
    assert!(scanned[0].whole);
}

#[test]
fn a_decoder_that_panics_finds_nothing() {
    let long = Duration::from_secs(60);
    assert!(qr::guarded(long, |_| panic!("odd picture")).is_empty());
    let found = qr::guarded(long, |found| {
        found.send("x".to_string()).unwrap();
    });
    assert_eq!(found, ["x"]);
}

/// Rings, dark and light and dark as in the corners of a code.
#[test]
fn a_page_with_a_thousand_marks() {
    let mut page = Picture {
        width: 2458,
        height: 1536,
        channels: 1,
        pixels: vec![255; 2458 * 1536],
    };
    for (at, pixel) in page.pixels.iter_mut().enumerate() {
        let (x, y) = (at % 2458, at / 2458);
        let from_middle = |place: usize| (place % 60).abs_diff(30).pow(2);
        let distance = from_middle(x) + from_middle(y);
        if x < 2400 && y < 1500 && (distance < 21 || (57..110).contains(&distance)) {
            *pixel = 0;
        }
    }
    let start = Instant::now();
    let _ = qr::codes(&page, None);
    // 3 s for `rqrr`, and the other one, which is slow without optimizing.
    assert!(
        start.elapsed() < Duration::from_secs(20),
        "{:?}",
        start.elapsed()
    );
}

/// `rqrr` takes minutes for a page with a thousand marks like corners.
#[test]
fn a_decoder_that_takes_long_is_left() {
    let start = Instant::now();
    let found = qr::guarded(Duration::from_millis(100), |found| {
        found.send("x".to_string()).unwrap();
        std::thread::sleep(Duration::from_secs(60));
    });
    assert_eq!(found, ["x"]);
    assert!(start.elapsed() < Duration::from_secs(5));
}

/// Enlarged until it is 240 wide, it would take gigabytes.
#[test]
fn a_long_strip_is_not_enlarged() {
    let strip = Gray {
        width: 12,
        height: 100_000,
        pixels: vec![200; 1_200_000],
    };
    let start = Instant::now();
    assert!(qr_scan::scan(&strip).is_empty());
    assert!(
        start.elapsed() < Duration::from_secs(1),
        "{:?}",
        start.elapsed()
    );
}

#[test]
fn with_zbarimg() {
    use std::os::unix::fs::PermissionsExt;
    let dir = TempDir::new();
    let tool = dir.join("zbarimg");
    let stub = |script: &str| {
        fs::write(
            &tool,
            format!(
                "#!/bin/sh\necho \"$*\" > \"{}\"\n{script}\n",
                dir.join("log").display()
            ),
        )
        .unwrap();
        fs::set_permissions(&tool, fs::Permissions::from_mode(0o755)).unwrap();
    };
    let picture = draw("in it", 2, EcLevel::M, (5, 0.0, false, 4));
    let raw = |zbarimg: &Path| -> Vec<Value> {
        let codes = qr::codes(&picture, Some((zbarimg, Path::new("/some/file.png"))));
        codes.iter().map(|code| code["raw"].clone()).collect()
    };
    stub("printf 'one\\r\\ntwo\\none\\n\\n'");
    assert_eq!(raw(&tool), ["one", "two"]);
    let log = fs::read_to_string(dir.join("log")).unwrap();
    assert_eq!(log, "--quiet --raw /some/file.png\n");
    // It found nothing, or fails.
    stub("exit 4");
    assert_eq!(raw(&tool), ["in it"]);
    stub("echo wrong; exit 1");
    assert_eq!(raw(&tool), ["in it"]);
}
