//! Pictures of `vision`, byte for byte as Pillow makes them: text recognition
//! reads the same text only from the same pixels.

#![allow(clippy::unwrap_used, clippy::expect_used, clippy::indexing_slicing)]

mod common;

use std::fs;
use std::path::Path;
use std::process::Command;

use common::TempDir;
use macosglass_agent::vision::picture::{Gray, Picture, ReadError, size_of};

/// Draws pictures of several kinds and sizes, and what Pillow makes of them.
const DRAW: &str = r#"
import random, sys
from PIL import Image, ImageOps
random.seed(7)
out = sys.argv[1]
names = []
def keep(name, image, bits=None):
    image.save(f"{out}/{name}.png", **({"bits": bits} if bits else {}))
    names.append(name)
    image = Image.open(f"{out}/{name}.png")
    gray = image.convert("L")
    def raw(kind, result):
        open(f"{out}/{name}.{kind}", "wb").write(result.tobytes())
    raw("gray", gray)
    for times in (2, 3):
        raw(f"smooth{times}", gray.resize((gray.width * times, gray.height * times), Image.Resampling.LANCZOS))
        raw(f"plain{times}", gray.resize((gray.width * times, gray.height * times), Image.Resampling.NEAREST))
    raw("contrast", ImageOps.autocontrast(gray, cutoff=1))
    raw("inverted", ImageOps.invert(gray))
    raw("padded", ImageOps.expand(gray, border=18, fill=255))
    raw("cut", image.convert("RGBA").crop((1, 2, image.width - 1, image.height - 3)))
def noise(mode, size):
    count = len(Image.new(mode, (1, 1)).tobytes())
    return Image.frombytes(mode, size, random.randbytes(size[0] * size[1] * count))
for mode in ("RGB", "RGBA", "L", "LA"):
    for size in ((9, 9), (31, 17), (64, 9), (120, 77)):
        keep(f"{mode}-{size[0]}x{size[1]}", noise(mode, size))
keep("palette", noise("RGB", (40, 30)).quantize(16))
keep("black-white", noise("L", (33, 21)).convert("1"))
keep("one-colour", Image.new("RGB", (20, 12), (30, 60, 90)))
keep("low", Image.linear_gradient("L").resize((90, 40)).point(lambda x: 100 + x // 8))
open(f"{out}/names", "w").write("\n".join(names))
"#;

fn python(script: &str, dir: &Path) {
    let done = Command::new("/usr/bin/python3")
        .args(["-I", "-c", script])
        .arg(dir)
        .status()
        .unwrap();
    assert!(done.success());
}

fn each(check: impl Fn(&str, &Picture, &dyn Fn(&str) -> Vec<u8>)) {
    let dir = TempDir::new();
    python(DRAW, dir.path());
    let names = fs::read_to_string(dir.join("names")).unwrap();
    assert_eq!(names.lines().count(), 20);
    for name in names.lines() {
        let picture = Picture::read(&dir.join(&format!("{name}.png"))).unwrap();
        check(name, &picture, &|kind| {
            fs::read(dir.join(&format!("{name}.{kind}"))).unwrap()
        });
    }
}

#[track_caller]
fn same(name: &str, ours: &Gray, theirs: &[u8]) {
    assert_eq!(ours.pixels.len(), ours.width * ours.height, "{name}");
    let differ = ours.pixels.iter().zip(theirs).filter(|(a, b)| a != b);
    assert_eq!(
        (ours.pixels.len(), differ.count()),
        (theirs.len(), 0),
        "{name}"
    );
}

#[test]
fn gray_as_pillow() {
    each(|name, picture, pillow| {
        let gray = Gray::of(picture);
        assert_eq!((gray.width, gray.height), (picture.width, picture.height));
        same(name, &gray, &pillow("gray"));
        same(name, &gray.inverted(), &pillow("inverted"));
        same(name, &gray.padded(18, 255), &pillow("padded"));
        let histogram = gray.histogram();
        assert_eq!(histogram.iter().sum::<u64>(), gray.pixels.len() as u64);
        assert_eq!(
            histogram[usize::from(gray.pixels[0])],
            gray.pixels.iter().filter(|p| **p == gray.pixels[0]).count() as u64
        );
    });
}

#[test]
fn enlarged_as_pillow() {
    each(|name, picture, pillow| {
        let gray = Gray::of(picture);
        for times in [2, 3] {
            same(
                name,
                &gray.scaled_smooth(times),
                &pillow(&format!("smooth{times}")),
            );
            same(
                name,
                &gray.scaled_plain(times),
                &pillow(&format!("plain{times}")),
            );
        }
    });
}

#[test]
fn contrast_as_pillow() {
    each(|name, picture, pillow| {
        same(
            name,
            &Gray::of(picture).auto_contrast(),
            &pillow("contrast"),
        );
    });
}

#[test]
fn crop_written_and_read_again() {
    let dir = TempDir::new();
    each(|name, picture, pillow| {
        let cut = picture.crop(1, 2, picture.width - 1, picture.height - 3);
        let file = dir.join("cut.png");
        cut.write(&file).unwrap();
        let again = Picture::read(&file).unwrap();
        assert_eq!(again.pixels, cut.pixels, "{name}");
        assert_eq!(again.channels, picture.channels);
        let size = (
            u32::try_from(cut.width).unwrap(),
            u32::try_from(cut.height).unwrap(),
        );
        assert_eq!(size_of(&file).unwrap(), size);
        let theirs = pillow("cut");
        let first = |pixels: &[u8], channels: usize| -> Vec<u8> {
            pixels.chunks(channels).map(|pixel| pixel[0]).collect()
        };
        assert_eq!(
            first(&cut.pixels, cut.channels),
            first(&theirs, 4),
            "{name}"
        );
    });
}

#[test]
fn a_cut_outside_the_picture_is_black() {
    let picture = Picture {
        width: 2,
        height: 1,
        channels: 1,
        pixels: vec![7, 8],
    };
    let cut = picture.crop(1, 0, 4, 2);
    assert_eq!((cut.width, cut.height), (3, 2));
    assert_eq!(cut.pixels, [8, 0, 0, 0, 0, 0]);
}

#[test]
fn fits_into_a_size() {
    let dir = TempDir::new();
    python(
        "import sys\nfrom PIL import Image\nImage.linear_gradient('L').resize((900, 300)).convert('RGBA').save(sys.argv[1] + '/wide.png')",
        dir.path(),
    );
    let picture = Picture::read(&dir.join("wide.png")).unwrap();
    let rgb = picture.rgb();
    assert_eq!((rgb.channels, rgb.pixels.len()), (3, 900 * 300 * 3));
    let small = rgb.fit(100);
    assert_eq!((small.width, small.height, small.channels), (100, 33, 3));
    // Dark at the top, light at the bottom.
    assert!(small.pixels[0] < 12 && small.pixels[small.pixels.len() - 1] > 243);
    assert_eq!(rgb.fit(900).pixels, rgb.pixels);
}

#[test]
fn refuses_bad_pictures() {
    let dir = TempDir::new();
    python(
        "import sys, struct, zlib\nfrom PIL import Image\nd = sys.argv[1]\nImage.effect_noise((200, 200), 90).save(d + '/whole.png')\nb = open(d + '/whole.png', 'rb').read()\nopen(d + '/cut.png', 'wb').write(b[:len(b) // 2])\nh = b'IHDR' + struct.pack('>IIBBBBB', 60000, 60000, 8, 2, 0, 0, 0)\nopen(d + '/huge.png', 'wb').write(b[:8] + struct.pack('>I', 13) + h + struct.pack('>I', zlib.crc32(h)) + b[33:])\nopen(d + '/text.png', 'w').write('no picture')\nopen(d + '/empty.png', 'w')",
        dir.path(),
    );
    assert!(Picture::read(&dir.join("whole.png")).is_ok());
    for name in ["cut", "huge"] {
        let file = dir.join(&format!("{name}.png"));
        assert!(
            matches!(Picture::read(&file), Err(ReadError::Bad(_))),
            "{name}"
        );
    }
    for name in ["text", "empty"] {
        let file = dir.join(&format!("{name}.png"));
        assert!(
            matches!(Picture::read(&file), Err(ReadError::NotPng)),
            "{name}"
        );
        assert!(size_of(&file).is_err());
    }
    assert!(matches!(
        Picture::read(&dir.join("gone.png")),
        Err(ReadError::Bad(_))
    ));
}
