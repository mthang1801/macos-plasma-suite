//! `apps list` and `apps launch`, as `apps_scanner.py` answers them.

use std::collections::{HashMap, HashSet};
use std::env;
use std::ffi::OsStr;
use std::fs;
use std::path::{Component, Path, PathBuf};

use serde::Serialize;
use serde_json::{Value, json};

use super::run::{home, start, tidy, which, xdg_dir};

/// Each with the `Categories` that lead to it, the first match counts.
const CATEGORIES: &[(&str, &[&str])] = &[
    (
        "Development",
        &[
            "Development",
            "IDE",
            "RevisionControl",
            "Debugger",
            "Building",
            "WebDevelopment",
            "GUIDesigner",
            "Translation",
        ],
    ),
    (
        "Media",
        &[
            "AudioVideo",
            "Audio",
            "Video",
            "Music",
            "Player",
            "Recorder",
            "Graphics",
            "Photography",
            "2DGraphics",
            "3DGraphics",
            "RasterGraphics",
            "VectorGraphics",
            "Game",
        ],
    ),
    (
        "Internet",
        &[
            "Network",
            "WebBrowser",
            "Email",
            "InstantMessaging",
            "Chat",
            "FileTransfer",
            "IRCClient",
            "News",
            "VideoConference",
        ],
    ),
    (
        "Productivity",
        &[
            "Office",
            "WordProcessor",
            "Spreadsheet",
            "Presentation",
            "Calendar",
            "ProjectManagement",
            "Finance",
            "Documentation",
            "Publishing",
            "Education",
            "Science",
        ],
    ),
    (
        "System",
        &[
            "System",
            "Settings",
            "PackageManager",
            "Monitor",
            "Security",
            "HardwareSettings",
            "DesktopSettings",
            "TerminalEmulator",
            "Filesystem",
        ],
    ),
];
/// The order in which the grid shows them.
const SHOWN: &[&str] = &[
    "All",
    "Utilities",
    "Internet",
    "Productivity",
    "Development",
    "Media",
    "System",
];

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
struct App {
    id: String,
    name: String,
    generic_name: String,
    comment: String,
    icon: String,
    category: &'static str,
    desktop_path: String,
    launcher_url: String,
    exec: String,
    search_text: String,
}

/// Runs `apps ARGUMENTS`: the answer and whether it went well. `None`: there is
/// no such subcommand.
#[must_use]
pub fn run(arguments: &[String]) -> Option<(Value, bool)> {
    let arguments: Vec<&str> = arguments.iter().map(String::as_str).collect();
    match arguments.as_slice() {
        // Without a cache there is nothing to refresh.
        ["list"] | ["list", "--refresh"] => Some((
            json!({"action": "list", "cached": false, "categories": SHOWN, "apps": list()}),
            true,
        )),
        ["launch", target] if !target.trim().is_empty() => Some(launch(target)),
        ["launch"] | ["launch", _] => {
            let error = "Missing target desktop entry";
            Some((
                json!({"action": "launch", "ok": false, "error": error}),
                false,
            ))
        }
        _ => None,
    }
}

/// The key that makes two spellings of a directory one, as `os.path.normpath`.
fn normal(path: &Path) -> PathBuf {
    let mut normal = PathBuf::new();
    for part in path.components() {
        let up = matches!(normal.components().next_back(), Some(Component::Normal(_)));
        match part {
            Component::ParentDir if up => {
                normal.pop();
            }
            Component::ParentDir if normal.is_absolute() => {}
            part => normal.push(part),
        }
    }
    normal
}

/// Where applications are, the user's own first.
fn directories() -> Vec<PathBuf> {
    let data_dirs =
        env::var("XDG_DATA_DIRS").unwrap_or_else(|_| "/usr/local/share:/usr/share".to_string());
    let mut directories = vec![
        xdg_dir("XDG_DATA_HOME", ".local/share").join("applications"),
        home().join(".local/share/flatpak/exports/share/applications"),
        "/var/lib/flatpak/exports/share/applications".into(),
        "/var/lib/snapd/desktop/applications".into(),
    ];
    let system = data_dirs.split(':').map(str::trim);
    directories.extend(
        system
            .filter(|dir| !dir.is_empty())
            .map(|dir| Path::new(dir).join("applications")),
    );
    let mut seen = HashSet::new();
    directories.retain(|dir| seen.insert(normal(dir)));
    directories.iter().map(|dir| tidy(dir)).collect()
}

/// `vi_VN.UTF-8` → `vi_VN`, `vi`.
fn languages() -> Vec<String> {
    let set = ["LC_ALL", "LC_MESSAGES", "LANG", "LC_CTYPE"]
        .iter()
        .find_map(|name| env::var(name).ok().filter(|value| !value.is_empty()))
        .unwrap_or_default();
    let language = set.split(['.', '@']).next().unwrap_or_default().trim();
    if ["", "c", "posix"].contains(&language.to_lowercase().as_str()) {
        return Vec::new();
    }
    let mut languages = vec![language.to_string()];
    languages.extend(language.split_once('_').map(|(short, _)| short.to_string()));
    languages
}

/// The keys of `[Desktop Entry]`, empty when the file cannot be read.
fn entry_of(path: &Path) -> HashMap<String, String> {
    let mut values = HashMap::new();
    let text = fs::read(path).unwrap_or_default();
    let mut inside = false;
    for line in String::from_utf8_lossy(&text).split(['\n', '\r']) {
        let line = line.trim();
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        if let Some(group) = line.strip_prefix('[').and_then(|l| l.strip_suffix(']')) {
            if group.trim() == "Desktop Entry" {
                inside = true;
            } else if inside {
                break;
            }
            continue;
        }
        if let Some((key, value)) = line.split_once('=')
            && inside
            && !key.trim().is_empty()
        {
            values.insert(key.trim().to_string(), value.trim().to_string());
        }
    }
    values
}

/// Which desktops an application is for.
fn is_for_kde(value: &str) -> bool {
    value
        .split(';')
        .any(|desktop| desktop.trim().to_lowercase() == "kde")
}

/// Whether the entry is an application that KDE shows.
fn is_shown(entry: &HashMap<String, String>) -> bool {
    let get = |key: &str| entry.get(key).map_or("", String::as_str);
    let is_true = |key: &str| get(key).to_lowercase() == "true";
    get("Type") == "Application"
        && !is_true("NoDisplay")
        && !is_true("Hidden")
        && (get("OnlyShowIn").is_empty() || is_for_kde(get("OnlyShowIn")))
        && !is_for_kde(get("NotShowIn"))
        && (get("TryExec").is_empty() || which(get("TryExec")).is_some())
}

fn category_of(categories: &str) -> &'static str {
    let named: HashSet<&str> = categories.split(';').map(str::trim).collect();
    CATEGORIES
        .iter()
        .find(|(_, members)| members.iter().any(|member| named.contains(member)))
        .map_or("Utilities", |(category, _)| category)
}

fn app_of(
    id: &str,
    path: &str,
    entry: &HashMap<String, String>,
    languages: &[String],
) -> Option<App> {
    let get = |key: &str| entry.get(key).cloned().unwrap_or_default();
    let localized = |key: &str| {
        languages
            .iter()
            .filter_map(|language| entry.get(&format!("{key}[{language}]")))
            .find(|value| !value.is_empty())
            .cloned()
            .unwrap_or_else(|| get(key))
    };
    let (name, exec) = (localized("Name"), get("Exec"));
    if name.is_empty() || exec.is_empty() {
        return None;
    }
    let (generic_name, comment) = (localized("GenericName"), localized("Comment"));
    let keywords = localized("Keywords").replace(';', " ");
    let category = category_of(&get("Categories"));
    let mut words = vec![
        name.as_str(),
        &generic_name,
        &comment,
        keywords.trim(),
        id,
        category,
    ];
    words.retain(|word| !word.is_empty());
    let search_text = words.join(" ").to_lowercase();
    let icon = Some(get("Icon")).filter(|icon| !icon.is_empty());
    Some(App {
        id: id.to_string(),
        name,
        generic_name,
        comment,
        icon: icon.unwrap_or_else(|| "application-x-executable".to_string()),
        category,
        desktop_path: path.to_string(),
        launcher_url: format!("applications:{id}"),
        exec,
        search_text,
    })
}

/// The `.desktop` files below `directory`, each directory's own first, in the
/// order of their names. `above` are the real paths of the directories on the
/// way here: a link back to one of them is not followed.
fn files_below(directory: &Path, above: &mut Vec<PathBuf>, found: &mut Vec<PathBuf>) {
    let Ok(real) = directory.canonicalize() else {
        return;
    };
    if above.contains(&real) {
        return;
    }
    let mut paths: Vec<PathBuf> = fs::read_dir(directory)
        .into_iter()
        .flatten()
        .filter_map(|entry| Some(entry.ok()?.path()))
        .collect();
    paths.sort_unstable();
    let (directories, files): (Vec<PathBuf>, Vec<PathBuf>) =
        paths.into_iter().partition(|path| path.is_dir());
    found.extend(files.into_iter().filter(|path| {
        path.file_name()
            .and_then(OsStr::to_str)
            .is_some_and(|name| name.ends_with(".desktop"))
    }));
    above.push(real);
    for directory in directories {
        files_below(&directory, above, found);
    }
    above.pop();
}

fn list() -> Vec<App> {
    let languages = languages();
    // Ids that are settled, also those of hidden applications.
    let mut settled = HashSet::new();
    let mut apps = Vec::new();
    for directory in directories() {
        let mut files = Vec::new();
        files_below(&directory, &mut Vec::new(), &mut files);
        for file in files {
            let id = file.strip_prefix(&directory).ok().and_then(Path::to_str);
            let (Some(id), Some(path)) = (id, file.to_str()) else {
                continue;
            };
            let id = id.replace('/', "-");
            if settled.contains(&id) {
                continue;
            }
            let entry = entry_of(&file);
            if entry.is_empty() {
                continue;
            }
            if !is_shown(&entry) {
                settled.insert(id);
            } else if let Some(app) = app_of(&id, path, &entry, &languages) {
                apps.push(app);
                settled.insert(id);
            }
        }
    }
    apps.sort_by_cached_key(|app| (app.name.to_lowercase(), app.id.to_lowercase()));
    apps
}

/// The id of what `target` names, and its file if there is one.
fn resolve(target: &str) -> (String, Option<PathBuf>) {
    let raw = target.trim();
    let raw = raw.strip_prefix("applications:").unwrap_or(raw);
    let raw = raw.strip_prefix("file://").unwrap_or(raw);
    let path = tidy(Path::new(raw));
    if path.is_file() {
        let name = path.file_name().unwrap_or_default();
        return (name.to_string_lossy().into_owned(), Some(path));
    }
    let candidates = if raw.ends_with(".desktop") {
        vec![raw.to_string()]
    } else {
        vec![format!("{raw}.desktop"), raw.to_string()]
    };
    for directory in directories() {
        for candidate in &candidates {
            for name in [candidate.clone(), candidate.replace('-', "/")] {
                let file = tidy(&directory.join(name));
                if file.is_file() {
                    return (candidate.clone(), Some(file));
                }
            }
        }
    }
    (candidates.into_iter().next().unwrap_or_default(), None)
}

/// As `shlex.split`. `None`: a quote or a backslash is left open.
fn split(line: &str) -> Option<Vec<String>> {
    let mut words = Vec::new();
    let mut word: Option<String> = None;
    let mut characters = line.chars();
    while let Some(character) = characters.next() {
        match character {
            ' ' | '\t' | '\r' | '\n' => words.extend(word.take()),
            '\\' => word.get_or_insert_default().push(characters.next()?),
            '\'' => {
                let word = word.get_or_insert_default();
                loop {
                    match characters.next()? {
                        '\'' => break,
                        other => word.push(other),
                    }
                }
            }
            '"' => {
                let word = word.get_or_insert_default();
                loop {
                    match characters.next()? {
                        '"' => break,
                        '\\' => match characters.next()? {
                            escaped @ ('"' | '\\') => word.push(escaped),
                            other => word.extend(['\\', other]),
                        },
                        other => word.push(other),
                    }
                }
            }
            other => word.get_or_insert_default().push(other),
        }
    }
    words.extend(word);
    Some(words)
}

/// The words of an `Exec` line without its field codes.
fn command_of(exec: &str) -> Vec<String> {
    let mut line = String::new();
    let mut characters = exec.chars().peekable();
    while let Some(character) = characters.next() {
        if character != '%' {
            line.push(character);
            continue;
        }
        match characters.peek() {
            Some('%') => {
                line.push('%');
                characters.next();
            }
            Some(code) if "fFuUdDnNickvm".contains(*code) => {
                characters.next();
            }
            _ => line.push('%'),
        }
    }
    let line = line.trim();
    let mut words =
        split(line).unwrap_or_else(|| line.split_whitespace().map(str::to_string).collect());
    words.retain(|word| !word.is_empty());
    words
}

fn launch(target: &str) -> (Value, bool) {
    let (id, file) = resolve(target);
    let started = |method: &str| {
        (
            json!({"action": "launch", "ok": true, "id": id, "method": method}),
            true,
        )
    };
    let kioclient = ["kioclient", "kioclient6", "kioclient5"];
    if let (Some(program), Some(file)) = (kioclient.iter().find_map(|name| which(name)), &file)
        && start(&program, &["exec", &file.to_string_lossy()]).is_some()
    {
        return started("kioclient");
    }
    if let Some(program) = which("gtk-launch")
        && start(&program, &[&id]).is_some()
    {
        return started("gtk-launch");
    }
    if let Some(file) = &file {
        let command = command_of(entry_of(file).get("Exec").map_or("", String::as_str));
        let mut words = command.iter().map(String::as_str);
        if let Some(program) = words.next()
            && start(Path::new(program), &words.collect::<Vec<_>>()).is_some()
        {
            return started("exec");
        }
    }
    let error = "Unable to launch target";
    (
        json!({"action": "launch", "ok": false, "id": id, "error": error}),
        false,
    )
}
