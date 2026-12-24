//! What the widget asks with secrets in it: a file that is read once.

use std::fs::{self, File};
use std::io::Read;
use std::path::Path;

use serde_json::{Map, Value};

const MAX_SIZE: u64 = 16 << 20;

/// Reads the file and deletes it, also when it makes no sense.
#[must_use]
pub fn read(path: &Path) -> Option<Map<String, Value>> {
    let mut text = String::new();
    let read = File::open(path).and_then(|file| file.take(MAX_SIZE).read_to_string(&mut text));
    let _ = fs::remove_file(path);
    read.ok()?;
    let line = text
        .lines()
        .find_map(|line| line.strip_prefix("request="))?;
    let json = String::from_utf8(unescape(line)).ok()?;
    serde_json::from_str(&whole_signs(&json)).ok()
}

/// A field as text; empty if it is not there.
#[must_use]
pub fn field(fields: &Map<String, Value>, name: &str) -> String {
    match fields.get(name) {
        Some(Value::String(text)) => text.clone(),
        Some(other) => other.to_string(),
        None => String::new(),
    }
}

/// As `urllib.parse.unquote`.
fn unescape(text: &str) -> Vec<u8> {
    let mut bytes = Vec::with_capacity(text.len());
    let mut rest = text.as_bytes();
    while let [first, more @ ..] = rest {
        let digit = |place: usize| char::from(*more.get(place)?).to_digit(16);
        if *first == b'%'
            && let (Some(high), Some(low)) = (digit(0), digit(1))
            && let Ok(byte) = u8::try_from(high * 16 + low)
        {
            bytes.push(byte);
            rest = more.get(2..).unwrap_or_default();
        } else {
            bytes.push(*first);
            rest = more;
        }
    }
    bytes
}

/// JavaScript can cut an emoji in half, and JSON then has a half of it, which
/// is no text. It becomes the sign for that.
#[must_use]
pub fn whole_signs(json: &str) -> String {
    let unit = |text: &str| -> Option<u16> {
        let digits = text.strip_prefix("\\u")?.get(..4)?;
        u16::from_str_radix(digits, 16).ok()
    };
    let mut whole = String::with_capacity(json.len());
    let mut rest = json;
    while let Some(place) = rest.find('\\') {
        let (before, escape) = rest.split_at(place);
        whole += before;
        // A backslash and the sign after it, `\u` with four more.
        let next = escape.chars().nth(1).map_or(0, char::len_utf8);
        let mut length = 1 + next;
        let mut half = false;
        match unit(escape) {
            Some(0xD800..=0xDBFF) => {
                let second = escape.get(6..).and_then(unit);
                half = !matches!(second, Some(0xDC00..=0xDFFF));
                length = if half { 6 } else { 12 };
            }
            Some(unit) => {
                half = (0xDC00..=0xDFFF).contains(&unit);
                length = 6;
            }
            None => {}
        }
        let (escape, more) = escape.split_at_checked(length).unwrap_or((escape, ""));
        whole += if half { "\\ufffd" } else { escape };
        rest = more;
    }
    whole + rest
}
