//! Takes pictures of the screen, and copies and saves.

use std::env;
use std::fs::{self, File, FileTimes};
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use serde_json::{Value, json};
use zbus::connection::Builder;

use super::child::{self, Job};
use super::{millis, picture, private_dir, prune, trim};
use crate::dock::run::{home, which};
use crate::widgets::zones;

/// Of a picture in the clipboard.
const MAX_PICTURE: usize = 512 << 20;
/// Files with fewer bytes are no picture.
const MIN_PICTURE: u64 = 64;

/// `capture`: a picture of the screen, or the one in the clipboard, as a file.
/// `None`, and there is no file: the one in the clipboard is no PNG.
#[must_use]
pub fn capture(mode: &str) -> Option<Value> {
    let error = |text: String| json!({"ok": false, "action": "capture", "error": text});
    let directory = match private_dir() {
        Ok(directory) => directory,
        Err(message) => return Some(error(message)),
    };
    prune(&directory);
    let file = directory.join(format!("frame-{}.png", millis()));
    let mode = trim(if mode.is_empty() { "monitor" } else { mode }).to_lowercase();
    let taken = if mode == "clipboard" {
        match paste() {
            Ok(bytes) if !bytes.starts_with(&picture::SIGNATURE) => return None,
            Ok(bytes) => {
                fs::write(&file, bytes).map_err(|e| error(format!("Clipboard capture failed: {e}")))
            }
            Err(message) => Err(error(message)),
        }
    } else {
        shoot(&mode, &file)
    };
    if let Err(answer) = taken {
        return Some(answer);
    }
    Some(match picture::size_of(&file) {
        Ok((width, height)) => json!({
            "ok": true,
            "action": "capture",
            "mode": mode,
            "imagePath": file.to_string_lossy(),
            "width": width,
            "height": height,
        }),
        Err(message) => error(format!("Invalid captured image: {message}")),
    })
}

fn paste() -> Result<Vec<u8>, String> {
    let program = which("wl-paste").ok_or("wl-paste not found")?;
    let ended = child::run(Job {
        program: &program,
        arguments: &["--type", "image/png"],
        input: None,
        limit: Duration::from_secs(3),
        largest_output: MAX_PICTURE,
    })
    .map_err(|e| format!("Clipboard capture failed: {e}"))?;
    if ended.code != Some(0) || (ended.output.len() as u64) < MIN_PICTURE {
        return Err("No PNG image currently in clipboard".to_string());
    }
    Ok(ended.output)
}

/// The error is the whole answer.
fn shoot(mode: &str, file: &Path) -> Result<(), Value> {
    let error = |text: &str| json!({"ok": false, "action": "capture", "error": text});
    let program = which("spectacle").ok_or_else(|| error("spectacle command not found"))?;
    let flag = match mode {
        "fullscreen" => "-f",
        "window" => "-a",
        "region" => "-r",
        _ => "-m",
    };
    // The user needs time to choose a region.
    let seconds = if mode == "region" { 45 } else { 8 };
    let name = file.to_string_lossy();
    let run = |flag: &str, seconds: u64| {
        let job = Job {
            program: &program,
            arguments: &[flag, "-b", "-n", "-o", &name],
            input: None,
            limit: Duration::from_secs(seconds),
            largest_output: 0,
        };
        child::run(job).map_err(|failure| {
            let mut answer = error(&format!("Screen capture failed: {failure}"));
            // Then the widget says nothing.
            if let Some(answer) = answer.as_object_mut().filter(|_| failure.late) {
                answer.insert("cancelled".to_string(), true.into());
            }
            answer
        })
    };
    let there = || fs::metadata(file).is_ok_and(|file| file.is_file() && file.len() >= MIN_PICTURE);
    let ended = run(flag, seconds)?;
    // Without real screens there may be no current one.
    if mode == "monitor" && !there() {
        run("-f", 8)?;
    }
    if there() {
        Ok(())
    } else if mode == "region" && ended.code != Some(0) {
        Err(json!({"ok": false, "action": "capture", "cancelled": true, "mode": mode}))
    } else {
        Err(error("Screen capture produced no image"))
    }
}

/// Gives `input` to `wl-copy`; whether it took it.
fn wl_copy(program: &Path, arguments: &[&str], input: Vec<u8>) -> bool {
    let ended = child::run(Job {
        program,
        arguments,
        input: Some(input),
        limit: Duration::from_secs(3),
        // A child of it stays and holds them.
        largest_output: 0,
    });
    ended.is_ok_and(|ended| ended.code == Some(0))
}

/// `copy-text`: with `wl-copy`, else through Klipper on the session bus, where
/// a command line would show the text.
#[must_use]
pub fn copy_text(text: &str) -> Value {
    let copied = which("wl-copy").is_some_and(|program| wl_copy(&program, &[], text.into()));
    if copied || ask_klipper(text).is_some() {
        json!({"ok": true, "action": "copy-text"})
    } else {
        json!({"ok": false, "action": "copy-text", "error": "Clipboard copy unavailable"})
    }
}

fn ask_klipper(text: &str) -> Option<()> {
    const LIMIT: Duration = Duration::from_millis(2500);
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .ok()?;
    let ask = async {
        let session = Builder::session().ok()?.method_timeout(LIMIT);
        let session = session.build().await.ok()?;
        let name = Some("org.kde.klipper");
        let interface = Some("org.kde.klipper.klipper");
        let member = "setClipboardContents";
        let call = session.call_method(name, "/klipper", interface, member, &text);
        call.await.ok().map(|_| ())
    };
    runtime.block_on(async { tokio::time::timeout(LIMIT * 2, ask).await.ok().flatten() })
}

fn missing(action: &str) -> Value {
    json!({"ok": false, "action": action, "error": "Crop image missing"})
}

/// `copy-image`
#[must_use]
pub fn copy_image(file: &Path) -> Value {
    if !file.is_file() {
        return missing("copy-image");
    }
    let error = |text: &str| json!({"ok": false, "action": "copy-image", "error": text});
    let Some(program) = which("wl-copy") else {
        return error("wl-copy not found");
    };
    match fs::read(file) {
        Ok(bytes) => {
            let copied = wl_copy(&program, &["--type", "image/png"], bytes);
            json!({"ok": copied, "action": "copy-image"})
        }
        Err(e) => error(&e.to_string()),
    }
}

/// `save-image`: into the user's pictures, with the time in the name.
#[must_use]
pub fn save_image(file: &Path) -> Value {
    if !file.is_file() {
        return missing("save-image");
    }
    match save(file) {
        Ok(saved) => json!({
            "ok": true,
            "action": "save-image",
            "savedPath": saved.to_string_lossy(),
        }),
        Err(e) => json!({"ok": false, "action": "save-image", "error": e.to_string()}),
    }
}

fn save(file: &Path) -> std::io::Result<PathBuf> {
    let set = env::var_os("XDG_PICTURES_DIR").filter(|dir| !dir.is_empty());
    let pictures = set.map_or_else(|| home().join("Pictures"), PathBuf::from);
    let directory = pictures.join("VisualIntelligence");
    fs::create_dir_all(&directory)?;
    let now = SystemTime::now().duration_since(UNIX_EPOCH);
    let stamp = zones::local_stamp(now.unwrap_or_default().as_secs());
    let saved = directory.join(format!("vi-{stamp}.png"));
    fs::copy(file, &saved)?;
    let old = fs::metadata(file)?;
    let times = FileTimes::new()
        .set_accessed(old.accessed()?)
        .set_modified(old.modified()?);
    File::options().write(true).open(&saved)?.set_times(times)?;
    Ok(saved)
}
