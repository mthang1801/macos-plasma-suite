//! The text in a picture, read by `libtesseract` or by the program
//! `tesseract`, from the very pixels that `vi_engine.py` gives them.

use std::env;
use std::fs;
use std::path::{Path, PathBuf};
use std::time::Duration;

use macosglass_tesseract::Library;

use super::child::{self, Job};
use super::picture::{Gray, Picture};
use super::trim;
use crate::dock::run::{home, which};

/// What was read, by whom, and in which languages.
pub struct Reading {
    pub text: String,
    pub backend: &'static str,
    pub lang: String,
}

/// The directories with languages that exist, the user's own first.
fn directories() -> Vec<PathBuf> {
    let set = env::var_os("XDG_DATA_HOME").filter(|dir| !dir.is_empty());
    let own = set.map_or_else(|| home().join(".local/share"), PathBuf::from);
    [
        own.join("macos-plasma-suite/tessdata"),
        own.join("tessdata"),
        "/usr/share/tesseract/tessdata".into(),
        "/usr/share/tessdata".into(),
        "/usr/local/share/tessdata".into(),
    ]
    .into_iter()
    .filter(|dir| dir.is_dir())
    .collect()
}

fn file_of(dir: &Path, language: &str) -> PathBuf {
    dir.join(format!("{language}.traineddata"))
}

/// The first directory that has languages, and the names of all of them.
#[must_use]
pub fn languages() -> (Option<PathBuf>, Vec<String>) {
    let mut first = None;
    let mut all: Vec<String> = Vec::new();
    for dir in directories() {
        let names = fs::read_dir(&dir).into_iter().flatten().flatten();
        let mut names: Vec<String> = names
            .filter_map(|entry| {
                let name = entry.file_name().into_string().ok()?;
                let name = name.strip_suffix(".traineddata")?.to_string();
                entry.path().is_file().then_some(name)
            })
            .collect();
        names.sort();
        if !names.is_empty() {
            first.get_or_insert(dir);
        }
        for name in names {
            // `osd` only tells how a page is turned.
            if name != "osd" && !all.contains(&name) {
                all.push(name);
            }
        }
    }
    (first, all)
}

/// What there is of the languages that are asked for, and where.
fn choose(asked: &str) -> (Option<PathBuf>, String) {
    let (first, known) = languages();
    let english = || "eng".to_string();
    let Some(any) = known.first() else {
        return (first, english());
    };
    let asked = if asked.is_empty() { "eng" } else { asked };
    let parts: Vec<&str> = asked
        .split('+')
        .map(trim)
        .filter(|part| known.iter().any(|name| name == part))
        .collect();
    let has = |dir: &PathBuf, parts: &[&str]| parts.iter().all(|part| file_of(dir, part).is_file());
    if !parts.is_empty()
        && let Some(dir) = directories().into_iter().find(|dir| has(dir, &parts))
    {
        return (Some(dir), parts.join("+"));
    }
    if let Some(dir) = directories().into_iter().find(|dir| has(dir, &["eng"])) {
        return (Some(dir), english());
    }
    (first, any.clone())
}

#[must_use]
pub fn read(picture: &Picture, asked: &str) -> Reading {
    let library = Library::open();
    read_with(library, which("tesseract").as_deref(), picture, asked)
}

/// With these two, if there are any.
#[must_use]
pub fn read_with(
    library: Option<Library>,
    program: Option<&Path>,
    picture: &Picture,
    asked: &str,
) -> Reading {
    let (dir, lang) = choose(asked);
    let read = |gray: &Gray| -> (String, &'static str) {
        if let (Some(library), Some(dir)) = (&library, &dir)
            && let Some(text) = library.read(dir, &lang, &gray.pixels, gray.width, gray.height)
        {
            return (trim(&text).to_string(), "libtesseract");
        }
        let text = program.and_then(|program| ask(program, gray, &lang));
        text.map_or_else(
            || (String::new(), "unavailable"),
            |text| (text, "tesseract-cli"),
        )
    };

    let mut gray = Gray::of(picture);
    if gray.width < 420 || gray.height < 180 {
        let small = gray.width.min(gray.height) < 40;
        gray = gray.scaled_smooth(if small { 3 } else { 2 });
    }
    gray = gray.auto_contrast();
    let light = light_of(&gray);
    // Light text on dark ground is read better the other way round.
    if light < 125.0 {
        gray = gray.inverted();
    }
    let (text, backend) = read(&gray);
    if (85.0..=165.0).contains(&light) || text.chars().count() < 6 {
        let (other, other_backend) = read(&gray.inverted());
        if score(&other) > score(&text) + 2.0 {
            return Reading {
                text: other,
                backend: other_backend,
                lang,
            };
        }
    }
    Reading {
        text,
        backend,
        lang,
    }
}

/// The mean of all pixels.
#[allow(clippy::cast_precision_loss, reason = "sums of pixels")]
fn light_of(gray: &Gray) -> f64 {
    let sum: u64 = (0..)
        .zip(gray.histogram())
        .map(|(i, n): (u64, _)| i * n)
        .sum();
    sum as f64 / gray.pixels.len().max(1) as f64
}

/// How much a text looks like one.
fn score(text: &str) -> f64 {
    let count = |good: fn(char) -> bool| text.chars().filter(|c| good(*c)).count();
    let letters = count(char::is_alphanumeric);
    let noise = count(|c| "~`|\\^_[]{}".contains(c));
    let words = text.split(super::is_space);
    let words = words.filter(|word| word.chars().count() >= 2).count();
    #[allow(clippy::cast_precision_loss, reason = "numbers of letters")]
    let [letters, noise, words] = [letters, noise, words].map(|count| count as f64);
    letters + words * 2.5 - noise * 1.5
}

fn ask(program: &Path, gray: &Gray, lang: &str) -> Option<String> {
    let picture = Picture {
        width: gray.width,
        height: gray.height,
        channels: 1,
        pixels: gray.pixels.clone(),
    };
    let ended = child::run(Job {
        program,
        arguments: &["stdin", "stdout", "-l", lang],
        input: Some(picture.png().ok()?),
        limit: Duration::from_secs(8),
        largest_output: 8 << 20,
    });
    let ended = ended.ok().filter(|ended| ended.code == Some(0))?;
    Some(trim(&String::from_utf8_lossy(&ended.output)).to_string())
}
