//! `vision …`: what Visual Intelligence asks for, as `vi_engine.py` answers it.

pub mod actions;
pub mod ask;
pub mod child;
pub mod entities;
pub mod ocr;
pub mod picture;
pub mod qr;
pub mod qr_scan;
pub mod request;

use std::env;
use std::fs;
use std::os::unix::fs::{MetadataExt, PermissionsExt};
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use picture::{Picture, ReadError};
use serde_json::{Value, json};

use crate::dock::run::which;

/// How long files in the private directory are kept.
const KEPT: Duration = Duration::from_secs(900);

/// What Python takes for space.
fn is_space(c: char) -> bool {
    c.is_whitespace() || ('\x1c'..='\x1f').contains(&c)
}

fn trim(text: &str) -> &str {
    text.trim_matches(is_space)
}

fn millis() -> u128 {
    let now = SystemTime::now().duration_since(UNIX_EPOCH);
    now.unwrap_or_default().as_millis()
}

/// The values of `--name VALUE`, in the order of `names`. `None`: something
/// else is there.
fn values<'a, const N: usize>(
    arguments: &'a [String],
    names: [&str; N],
) -> Option<[Option<&'a str>; N]> {
    let mut values = [None; N];
    let mut rest = arguments;
    while let [name, value, more @ ..] = rest {
        let place = names.iter().position(|known| known == name)?;
        *values.get_mut(place)? = Some(value.as_str());
        rest = more;
    }
    rest.is_empty().then_some(values)
}

/// Runs `vision ARGUMENTS`. `None`, before anything is read or written: wrong
/// arguments, or something that only `vi_engine.py` can do.
#[must_use]
pub fn run(arguments: &[String]) -> Option<(Value, bool)> {
    child::follow_parent();
    let (action, rest) = arguments.split_first()?;
    let answer = match action.as_str() {
        "capture" => {
            let [mode] = values(rest, ["--mode"])?;
            actions::capture(mode.unwrap_or("monitor"))?
        }
        "analyze" => {
            let names = ["--image", "--crop-norm", "--lang"];
            let [image, cut, lang] = values(rest, names)?;
            let cut = cut.filter(|cut| !cut.is_empty());
            analyze(Path::new(image?), cut, lang.unwrap_or("eng"))?
        }
        "ask" | "copy-text" => {
            let [file] = values(rest, ["--request-file"])?;
            let file = file?;
            // Before the request is read, which can be done only once.
            let curl = match action.as_str() {
                "ask" => Some(which("curl")?),
                _ => None,
            };
            let Some(fields) = request::read(Path::new(file)) else {
                let error = "Could not read the request from the widget";
                return Some((json!({"ok": false, "action": action, "error": error}), true));
            };
            match curl {
                Some(curl) => ask::run(&curl, &fields),
                None => actions::copy_text(&request::field(&fields, "text")),
            }
        }
        "copy-image" => {
            let [image] = values(rest, ["--image"])?;
            actions::copy_image(Path::new(image?))
        }
        "save-image" => {
            let [image] = values(rest, ["--image"])?;
            actions::save_image(Path::new(image?))
        }
        "langs" if rest.is_empty() => {
            let (directory, languages) = ocr::languages();
            let directory = directory.unwrap_or_default();
            json!({
                "ok": true,
                "action": "langs",
                "tessdataDir": directory.to_string_lossy(),
                "langs": languages,
            })
        }
        _ => return None,
    };
    Some((answer, true))
}

/// The directory for pictures and requests, which only this user can open.
fn private_dir() -> Result<PathBuf, String> {
    let set = env::var_os("XDG_RUNTIME_DIR").filter(|dir| !dir.is_empty());
    let base = set.map_or_else(
        || {
            let uid = fs::metadata("/proc/self").map_or(0, |file| file.uid());
            format!("/tmp/macos-vi-{uid}").into()
        },
        PathBuf::from,
    );
    let directory = base.join("macos-visual-intelligence");
    let named = |e: std::io::Error| format!("{}: {e}", directory.display());
    fs::create_dir_all(&directory).map_err(named)?;
    let _ = fs::set_permissions(&directory, fs::Permissions::from_mode(0o700));
    Ok(directory)
}

/// What is old goes. Only when a new picture is taken: until then the user may
/// still work with the one before.
fn prune(directory: &Path) {
    for entry in fs::read_dir(directory).into_iter().flatten().flatten() {
        let path = entry.path();
        let kind = path.extension().unwrap_or_default().to_ascii_lowercase();
        let ours = ["png", "jpg", "webp", "ini"].iter().any(|k| kind == *k);
        let is_old = |file: fs::Metadata| {
            let age = file.modified().ok()?.elapsed().ok()?;
            Some(file.is_file() && age > KEPT)
        };
        if ours && fs::metadata(&path).ok().and_then(is_old) == Some(true) {
            let _ = fs::remove_file(&path);
        }
    }
}

/// `analyze`: the text, codes and entities of a picture or a part of it.
/// `None`: it is no PNG file.
fn analyze(file: &Path, cut: Option<&str>, lang: &str) -> Option<Value> {
    let error = |text: String| Some(json!({"ok": false, "action": "analyze", "error": text}));
    if !file.is_file() {
        return error(format!("Image not found: {}", file.display()));
    }
    let whole = match Picture::read(file) {
        Ok(picture) => picture,
        Err(ReadError::NotPng) => return None,
        Err(ReadError::Bad(message)) => return error(format!("Failed to open image: {message}")),
    };
    let (picture, file) = match cut {
        None => (whole, file.to_path_buf()),
        Some(cut) => match cut_out(&whole, cut) {
            Ok(part) => part,
            Err(message) => return error(format!("Invalid crop-norm '{cut}': {message}")),
        },
    };
    let zbarimg = which("zbarimg");
    let zbarimg = zbarimg.as_deref().map(|program| (program, file.as_path()));
    let (reading, codes) = std::thread::scope(|scope| {
        let codes = scope.spawn(|| qr::codes(&picture, zbarimg));
        let reading = ocr::read(&picture, lang);
        (reading, codes.join().unwrap_or_default())
    });
    Some(json!({
        "ok": true,
        "action": "analyze",
        "cropPath": file.to_string_lossy(),
        "cropWidth": picture.width,
        "cropHeight": picture.height,
        "entities": entities::of(&reading.text),
        "text": reading.text,
        "ocrBackend": reading.backend,
        "ocrLang": reading.lang,
        "availableLangs": ocr::languages().1,
        "qrCodes": codes,
    }))
}

/// The part `X,Y,WIDTH,HEIGHT`, each from 0 to 1 of the whole, and its file.
#[allow(
    clippy::cast_precision_loss,
    clippy::cast_possible_truncation,
    clippy::cast_sign_loss,
    reason = "places in a picture, and not negative"
)]
fn cut_out(whole: &Picture, cut: &str) -> Result<(Picture, PathBuf), String> {
    let numbers: Vec<f64> = cut
        .split(',')
        .map(|number| trim(number).parse::<f64>().ok().filter(|n| !n.is_nan()))
        .collect::<Option<_>>()
        .ok_or("these are no numbers")?;
    let [x, y, width, height] = numbers[..] else {
        return Err("four numbers are needed".to_string());
    };
    // At least 8 pixels, also at the end or outside.
    let side = |start: f64, length: f64, all: usize| {
        let start = start.clamp(0.0, 1.0);
        let end = start + length.clamp(0.0, 1.0 - start);
        let place = |part: f64| (part * all as f64).round_ties_even() as usize;
        let first = place(start).min(all.saturating_sub(8));
        (first, place(end).min(all).max(first + 8))
    };
    let (left, right) = side(x, width, whole.width);
    let (top, bottom) = side(y, height, whole.height);
    let part = whole.crop(left, top, right, bottom);
    let file = private_dir()?.join(format!("crop-{}.png", millis()));
    part.write(&file)?;
    Ok((part, file))
}
