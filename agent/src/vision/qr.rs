//! QR codes in a picture, and what they hold.

use std::panic::{AssertUnwindSafe, catch_unwind};
use std::path::Path;
use std::sync::mpsc::{Sender, channel};
use std::thread;
use std::time::{Duration, Instant};

use serde_json::{Map, Value, json};

use super::child::{self, Job};
use super::picture::{Gray, Picture};
use super::qr_scan;
use super::{is_space, trim};

/// For `rqrr`, which needs 0.1 s for a whole screen, but minutes for one with
/// many hundreds of marks like the corners of a code.
const LONGEST: Duration = Duration::from_secs(3);

/// The codes in `picture`, each once. `zbarimg` is that program, if there is
/// one, and the file that it can read.
///
/// The others are used only when it finds nothing. Each of the two reads codes
/// that the other one misses: `rqrr` large and slanted ones, `qr_scan` those
/// with spots.
#[must_use]
pub fn codes(picture: &Picture, zbarimg: Option<(&Path, &Path)>) -> Vec<Value> {
    let mut texts: Vec<String> = Vec::new();
    let lines = zbarimg.and_then(|(program, file)| ask_zbarimg(program, file));
    for line in lines.unwrap_or_default().lines() {
        add_to(&mut texts, line);
    }
    if texts.is_empty() {
        let gray = Gray::of(picture);
        let found = {
            let gray = gray.clone();
            guarded(LONGEST, move |found| ask_rqrr(&gray, found))
        };
        let alone = found.is_empty();
        for text in &found {
            add_to(&mut texts, text);
        }
        for code in qr_scan::scan(&gray) {
            // Part of a text that `rqrr` has read to its end is no second code.
            if code.whole || alone {
                add_to(&mut texts, &code.text);
            }
        }
    }
    texts.iter().map(|text| kind(text)).collect()
}

fn add_to(texts: &mut Vec<String>, text: &str) {
    let text = clean(text);
    if !text.is_empty() && !texts.iter().any(|known| known == text) {
        texts.push(text.to_string());
    }
}

fn ask_zbarimg(program: &Path, file: &Path) -> Option<String> {
    let ended = child::run(Job {
        program,
        arguments: &["--quiet", "--raw", file.to_str()?],
        input: None,
        limit: Duration::from_secs(3),
        largest_output: 1 << 20,
    });
    let ended = ended.ok()?;
    // 4: some pictures had none.
    let well = matches!(ended.code, Some(0 | 4));
    well.then(|| String::from_utf8_lossy(&ended.output).into_owned())
}

/// What `find` has found when it ends, when it panics over an odd picture, or
/// when `limit` is over. Then it goes on until this program ends.
pub fn guarded(
    limit: Duration,
    find: impl FnOnce(&Sender<String>) + Send + 'static,
) -> Vec<String> {
    let (found, texts) = channel();
    thread::spawn(move || catch_unwind(AssertUnwindSafe(|| find(&found))));
    let end = Instant::now() + limit;
    let next = || {
        let left = end.saturating_duration_since(Instant::now());
        texts.recv_timeout(left).ok()
    };
    std::iter::from_fn(next).collect()
}

fn ask_rqrr(gray: &Gray, found: &Sender<String>) {
    for gray in [gray, &gray.inverted()] {
        let pixel = |x: usize, y: usize| {
            let pixel = gray.pixels.get(y * gray.width + x);
            pixel.copied().unwrap_or(255)
        };
        let mut picture =
            rqrr::PreparedImage::prepare_from_greyscale(gray.width, gray.height, pixel);
        let grids = picture.detect_grids();
        for (_, text) in grids.iter().filter_map(|grid| grid.decode().ok()) {
            let _ = found.send(text);
        }
    }
}

/// Without what may be around the text in a code.
#[must_use]
pub fn clean(text: &str) -> &str {
    text.trim_matches(['\0', '\r', '\n', ' '])
}

/// What follows `start`, in capitals or not.
fn after<'a>(text: &'a str, start: &str) -> Option<&'a str> {
    let (head, rest) = text.split_at_checked(start.len())?;
    head.eq_ignore_ascii_case(start).then_some(rest)
}

/// What a text is, and what can be done with it.
#[must_use]
pub fn kind(text: &str) -> Value {
    let raw = clean(text);
    let answer = |kind: &str, title: &str, label: &str, meta: Value| json!({"raw": raw, "kind": kind, "title": title, "actionLabel": label, "meta": meta});
    let or_raw = |text: &str| if text.is_empty() { raw } else { text }.to_string();

    let address = after(raw, "http://").or_else(|| after(raw, "https://"));
    if address.is_some_and(|rest| !rest.is_empty() && !rest.contains(is_space)) {
        return answer("url", raw, "Open Link", json!({"url": raw}));
    }
    if let Some(fields) = after(raw, "WIFI:").map(wifi_fields) {
        let field = |name: &str| fields.get(name).and_then(Value::as_str);
        let name = field("S").unwrap_or("");
        let password = field("P").unwrap_or("");
        let shown = if name.is_empty() {
            "Wi-Fi Network"
        } else {
            name
        };
        let security = Some(field("T").unwrap_or("WPA")).filter(|kind| !kind.is_empty());
        let label = if password.is_empty() {
            "Copy SSID"
        } else {
            "Copy Password"
        };
        let meta = json!({
            "ssid": name,
            "password": password,
            "security": security.unwrap_or("nopass"),
            "hidden": field("H").unwrap_or("").to_lowercase() == "true",
        });
        return answer("wifi", &format!("Wi-Fi: {shown}"), label, meta);
    }
    if let Some(rest) = after(raw, "mailto:") {
        let address = or_raw(trim(rest.split('?').next().unwrap_or("")));
        let meta = json!({"email": address});
        return answer("email", &address, "Copy Email", meta);
    }
    if let Some(rest) = after(raw, "tel:") {
        let number = or_raw(trim(rest));
        let meta = json!({"phone": number});
        return answer("phone", &number, "Copy Number", meta);
    }
    if after(raw, "otpauth://").is_some() {
        return answer("otp", "Authenticator Setup URI", "Copy URI", json!({}));
    }
    answer("text", raw, "Copy Text", json!({}))
}

/// `KEY:value;`, with a backslash before `\`, `;`, `:`, `,` and `"`. A field
/// that does not end with `;` does not count.
fn wifi_fields(text: &str) -> Map<String, Value> {
    let mut fields = Map::new();
    let (mut key, mut value, mut in_value) = (String::new(), String::new(), false);
    let mut chars = text.chars();
    while let Some(c) = chars.next() {
        let part = if in_value { &mut value } else { &mut key };
        match c {
            '\\' => match chars.next() {
                Some(c @ ('\\' | ';' | ':' | ',' | '"')) if in_value => part.push(c),
                Some(c) => part.extend(['\\', c]),
                None => part.push('\\'),
            },
            ':' if !in_value => in_value = true,
            ';' => {
                let key = trim(&std::mem::take(&mut key)).to_uppercase();
                let value = std::mem::take(&mut value);
                if !key.is_empty() {
                    fields.insert(key, value.into());
                }
                in_value = false;
            }
            c => part.push(c),
        }
    }
    fields
}
