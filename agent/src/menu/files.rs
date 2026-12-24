//! `menu recent`, `actions`, `launch` and `open`: what the Top Bar shows of
//! files, as `appmenu_bridge.py` answers it.

use std::collections::HashSet;
use std::env;
use std::fs::File;
use std::io::{BufReader, Read};
use std::path::{Path, PathBuf};

use quick_xml::Reader;
use quick_xml::events::{BytesStart, Event};
use serde_json::{Value, json};

use crate::desktop::{read_groups, split};
use crate::dock::run::{home, normal, start};

/// Most files that are listed.
const MOST: usize = 25;
/// Of a longer list the end is missing, so it counts as unreadable.
const MAX_LIST: u64 = 32 << 20;

/// Runs `menu ARGUMENTS`: the answer, and that it went as in Python, which ends
/// with 0 also after an error. `None`: there is no such subcommand.
#[must_use]
pub fn run(arguments: &[String]) -> Option<(Value, bool)> {
    let arguments: Vec<&str> = arguments.iter().map(String::as_str).collect();
    let answer = match arguments.as_slice() {
        ["recent"] => recent(10),
        ["recent", limit] => {
            let limit: i64 = limit.parse().ok()?;
            recent(usize::try_from(limit).unwrap_or(0).clamp(1, MOST))
        }
        ["actions", reference] => actions(reference),
        ["launch", file, action] => launch(file, action),
        ["open", path] => open(path),
        _ => return None,
    };
    let answer = answer.unwrap_or_else(|error| json!({"ok": false, "error": error}));
    Some((answer, true))
}

type Answer = Result<Value, String>;

/// `%C3%A9` → `é`. What is no code stays.
fn unescape(text: &str) -> String {
    let mut bytes = Vec::with_capacity(text.len());
    let mut rest = text.as_bytes();
    while let Some((&first, after)) = rest.split_first() {
        let code = after.get(..2).filter(|_| first == b'%');
        let code = code.filter(|code| code.iter().all(u8::is_ascii_hexdigit));
        let code = code.and_then(|code| std::str::from_utf8(code).ok());
        if let Some(byte) = code.and_then(|code| u8::from_str_radix(code, 16).ok()) {
            bytes.push(byte);
            rest = after.get(2..).unwrap_or_default();
        } else {
            bytes.push(first);
            rest = after;
        }
    }
    String::from_utf8_lossy(&bytes).into_owned()
}

/// `~` and `~/x`, of this user only.
fn expand(path: &str) -> PathBuf {
    match path.strip_prefix('~') {
        Some("") => home(),
        Some(rest) if rest.starts_with('/') => home().join(rest.trim_start_matches('/')),
        _ => path.into(),
    }
}

/// An entry of `recently-used.xbel`.
#[derive(Default)]
struct Used {
    /// When it was used, and when it was added.
    time: (String, String),
    address: String,
    mime: String,
}

fn attribute(element: &BytesStart<'_>, name: &str) -> Result<String, String> {
    let found = element.try_get_attribute(name).map_err(|e| e.to_string())?;
    let Some(found) = found else {
        return Ok(String::new());
    };
    let text = quick_xml::escape::unescape(&found.value).map_err(|e| e.to_string())?;
    Ok(text.into_owned())
}

fn used_of(element: &BytesStart<'_>) -> Result<Used, String> {
    let added = attribute(element, "added")?;
    let mut time = attribute(element, "visited")?;
    if time.is_empty() {
        time = attribute(element, "modified")?;
    }
    if time.is_empty() {
        time.clone_from(&added);
    }
    Ok(Used {
        time: (time, added),
        address: attribute(element, "href")?,
        mime: String::new(),
    })
}

/// Everything in the list, in its order. An error when the file is no XML from
/// its beginning to its end: a program may be writing it.
fn read_used(path: &Path) -> Result<Vec<Used>, String> {
    let file = File::open(path).map_err(|e| e.to_string())?;
    let mut reader = Reader::from_reader(BufReader::new(file.take(MAX_LIST)));
    reader.config_mut().expand_empty_elements = true;
    let mut all = Vec::new();
    // The bookmark that is being read, with its depth and whether its type is
    // known.
    let mut current: Option<(Used, usize, bool)> = None;
    let mut depth = 0_usize;
    let mut roots = 0;
    let mut buffer = Vec::new();
    loop {
        buffer.clear();
        match reader.read_event_into(&mut buffer) {
            Err(e) => return Err(e.to_string()),
            Ok(Event::Eof) => break,
            Ok(Event::Start(element)) => {
                roots += usize::from(depth == 0);
                depth += 1;
                let name = element.local_name();
                if name.as_ref().ends_with("mime-type") {
                    if let Some((used, _, known @ false)) = &mut current {
                        used.mime = attribute(&element, "type")?;
                        *known = true;
                    }
                } else if name.as_ref().ends_with("bookmark") && current.is_none() {
                    current = Some((used_of(&element)?, depth, false));
                }
            }
            Ok(Event::End(_)) => {
                if current.as_ref().is_some_and(|(_, at, _)| *at == depth) {
                    all.extend(current.take().map(|(used, ..)| used));
                }
                depth = depth.saturating_sub(1);
            }
            Ok(Event::Text(text)) if depth == 0 => {
                if !text.trim().is_empty() {
                    return Err("text outside of the list".to_string());
                }
            }
            Ok(_) => {}
        }
    }
    if depth == 0 && roots == 1 {
        Ok(all)
    } else {
        Err("the list is not whole".to_string())
    }
}

fn icon_of(path: &str, mime: &str, is_dir: bool) -> &'static str {
    const TEXTS: [&str; 11] = [
        ".md", ".txt", ".py", ".qml", ".js", ".ts", ".json", ".sh", ".xml", ".yaml", ".yml",
    ];
    let (path, mime) = (path.to_lowercase(), mime.to_lowercase());
    if is_dir {
        "folder-symbolic"
    } else if mime.starts_with("image/") {
        "image-x-generic-symbolic"
    } else if mime.starts_with("audio/") {
        "audio-x-generic-symbolic"
    } else if mime.starts_with("video/") {
        "video-x-generic-symbolic"
    } else if mime.contains("pdf") || path.ends_with(".pdf") {
        "application-pdf-symbolic"
    } else if mime.starts_with("text/") || TEXTS.iter().any(|end| path.ends_with(end)) {
        "text-x-generic-symbolic"
    } else {
        "document-open-recent-symbolic"
    }
}

/// With `~` for the home.
fn short(path: &Path) -> String {
    match path.strip_prefix(home()) {
        Ok(rest) if rest.as_os_str().is_empty() => "~".to_string(),
        Ok(rest) => format!("~/{}", rest.display()),
        Err(_) => path.display().to_string(),
    }
}

/// The path of a `file://` address: without its host, query and fragment.
fn path_of(address: &str) -> Option<PathBuf> {
    let rest = address.strip_prefix("file://")?;
    let rest = rest.split(['?', '#']).next()?;
    let path = unescape(rest.get(rest.find('/')?..)?);
    Some(normal(Path::new(&path)))
}

fn recent(limit: usize) -> Answer {
    let list = home().join(".local/share/recently-used.xbel");
    // One that cannot be read is an empty one, as ever.
    let mut all = read_used(&list).unwrap_or_default();
    all.sort_by(|a, b| b.time.cmp(&a.time));
    let mut seen = HashSet::new();
    let mut items = Vec::new();
    for used in &all {
        if items.len() == limit {
            break;
        }
        let Some(path) = path_of(&used.address) else {
            continue;
        };
        if seen.contains(&path) || !path.exists() {
            continue;
        }
        let is_dir = path.is_dir();
        let text = path.display().to_string();
        let name = path.file_name().map(|name| name.display().to_string());
        items.push(json!({
            "label": name.unwrap_or_else(|| text.clone()),
            "subtitle": short(path.parent().unwrap_or(&path)),
            "iconName": icon_of(&text, &used.mime, is_dir),
            "isDir": is_dir,
            "path": text,
        }));
        seen.insert(path);
    }
    Ok(json!({"ok": true, "items": items}))
}

/// Where the Top Bar looks for applications.
fn directories() -> Vec<PathBuf> {
    let mut directories = vec![
        home().join(".local/share/applications"),
        home().join(".local/share/flatpak/exports/share/applications"),
        "/var/lib/flatpak/exports/share/applications".into(),
        "/usr/local/share/applications".into(),
        "/usr/share/applications".into(),
    ];
    let system = env::var("XDG_DATA_DIRS").unwrap_or_default();
    let system = system.split(':').filter(|dir| !dir.is_empty());
    directories.extend(system.map(|dir| Path::new(dir).join("applications")));
    directories
}

/// The file of what a task or a launcher calls its application.
fn desktop_file(reference: &str) -> Option<PathBuf> {
    let is_desktop = |path: &str| path.ends_with(".desktop") && Path::new(path).is_file();
    let raw = reference.trim().split(['?', '#']).next()?;
    if raw.is_empty() {
        return None;
    }
    let raw = if let Some(path) = raw.strip_prefix("file://") {
        unescape(path)
    } else if let Some(id) = raw.strip_prefix("applications:") {
        id.trim_start_matches('/').to_string()
    } else {
        raw.to_string()
    };
    if raw.starts_with('/') && is_desktop(&raw) {
        return Some(raw.into());
    }
    let name = raw.rsplit('/').next()?;
    let name = name.strip_suffix(".desktop").unwrap_or(name);
    let names = [name.to_string(), name.to_lowercase()];
    let files = directories().into_iter().flat_map(|directory| {
        names
            .clone()
            .map(|name| directory.join(format!("{name}.desktop")))
    });
    files.into_iter().find(|file| file.is_file())
}

fn actions(reference: &str) -> Answer {
    let nothing = json!({
        "ok": true, "desktopFile": "", "appName": "", "comment": "", "actions": [],
    });
    let Some(file) = desktop_file(reference) else {
        return Ok(nothing);
    };
    let groups = read_groups(&file).map_err(|e| e.to_string())?;
    let Some(entry) = groups.get("Desktop Entry") else {
        return Ok(nothing);
    };
    let get = |key: &str| entry.get(key).map_or("", String::as_str);
    let comment = [get("Comment"), get("GenericName")];
    let comment = comment.iter().find(|text| !text.is_empty());
    let action = |id: &str| {
        let action = groups.get(&format!("Desktop Action {id}"))?;
        let get = |key: &str| action.get(key).map_or("", String::as_str);
        let complete = !get("Name").is_empty() && !get("Exec").is_empty();
        complete.then(|| json!({"id": id, "label": get("Name"), "iconName": get("Icon")}))
    };
    let ids = get("Actions").split(';').map(str::trim);
    let actions: Vec<Value> = ids.filter(|id| !id.is_empty()).filter_map(action).collect();
    Ok(json!({
        "ok": true,
        "desktopFile": file.display().to_string(),
        "appName": get("Name"),
        "comment": comment.unwrap_or(&""),
        "actions": actions,
    }))
}

/// A word of an `Exec` line without its field codes.
fn without_codes(word: &str) -> String {
    let mut text = String::new();
    let mut characters = word.chars().peekable();
    while let Some(character) = characters.next() {
        let code = |next: &char| character == '%' && "fFuUdDnNickvm".contains(*next);
        if characters.next_if(code).is_none() {
            text.push(character);
        }
    }
    text.replace("%%", "%").trim().to_string()
}

fn launch(file: &str, action: &str) -> Answer {
    if !file.ends_with(".desktop") || !Path::new(file).is_file() {
        return Err("Desktop file not found".to_string());
    }
    let groups = read_groups(Path::new(file)).map_err(|e| e.to_string())?;
    let group = groups
        .get(&format!("Desktop Action {action}"))
        .ok_or_else(|| format!("Action '{action}' not found"))?;
    let exec = group.get("Exec").map_or("", String::as_str);
    let words = split(exec).ok_or_else(|| format!("A quote is left open in '{action}'"))?;
    let words: Vec<String> = words.iter().map(|word| without_codes(word)).collect();
    let mut words = words.iter().map(String::as_str).filter(|w| !w.is_empty());
    let program = words
        .next()
        .ok_or_else(|| format!("Empty Exec for action '{action}'"))?;
    start(Path::new(program), &words.collect::<Vec<_>>())
        .ok_or_else(|| format!("Unable to start {program}"))?;
    Ok(json!({"ok": true, "launched": action}))
}

fn open(path: &str) -> Answer {
    let path = path.trim();
    let target = expand(path);
    if path.is_empty() || !target.exists() {
        return Err("Path does not exist".to_string());
    }
    let target = target.display().to_string();
    start(Path::new("xdg-open"), &[&target]).ok_or("Unable to start xdg-open")?;
    Ok(json!({"ok": true, "opened": target}))
}
