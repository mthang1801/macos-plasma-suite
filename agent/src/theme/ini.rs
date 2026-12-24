//! Changes keys in configuration files and nothing else in them.
//!
//! They belong to the user and to KDE: comments, order and unknown lines stay,
//! a file is replaced in one step, and KDE's own programs are kept out
//! meanwhile by the lock they use among themselves (`QLockFile`).

use std::env;
use std::fs::{self, File, OpenOptions};
use std::io::{self, Read, Write};
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};
use std::process;
use std::thread::sleep;
use std::time::{Duration, Instant};

/// Largest file that is read.
const MAX_SIZE: u64 = 8 << 20;
/// `QLockFile` takes a lock over after that time, unless it is still held.
const OLD: Duration = Duration::from_secs(30);

/// A nested group is written as in its line: `Colors:Header][Inactive`.
#[derive(Debug)]
pub struct Change {
    pub group: String,
    pub key: String,
    pub value: String,
}

enum Line<'a> {
    Group {
        name: &'a str,
        locked: bool,
    },
    Key {
        name: &'a str,
        /// What stands in `[$…]` behind the name: `i` locked by the
        /// administrator, `e` with variables, `d` deleted.
        marks: &'a str,
        value: Option<&'a str>,
    },
    Other,
}

fn read(line: &str) -> Line<'_> {
    let line = line.trim();
    if line.is_empty() || line.starts_with(['#', ';']) {
        return Line::Other;
    }
    if let Some(name) = line.strip_prefix('[').and_then(|l| l.strip_suffix(']')) {
        return match name.strip_suffix("[$i") {
            Some(name) => Line::Group {
                name: name.strip_suffix(']').unwrap_or(name),
                locked: true,
            },
            // On its own it locks the file.
            None => Line::Group {
                name: if name == "$i" { "" } else { name },
                locked: name == "$i",
            },
        };
    }
    let (name, value) = match line.split_once('=') {
        Some((name, value)) => (name.trim_end(), Some(value.trim_start())),
        None => (line, None),
    };
    let marks = name
        .strip_suffix(']')
        .and_then(|name| name.rsplit_once("[$"));
    match (marks, value) {
        (Some((name, marks)), value) => Line::Key { name, marks, value },
        (None, None) => Line::Other,
        (None, value) => Line::Key {
            name,
            marks: "",
            value,
        },
    }
}

/// Every key with its group and its value, in the order of the file.
#[must_use]
pub fn entries(text: &str) -> Vec<(String, String, String)> {
    let mut entries = Vec::new();
    let mut group = None;
    for line in text.lines().map(read) {
        match (line, group) {
            (Line::Group { name, .. }, _) => group = Some(name),
            (
                Line::Key {
                    name,
                    value: Some(value),
                    ..
                },
                Some(group),
            ) => {
                entries.push((group.to_string(), name.to_string(), value.to_string()));
            }
            _ => {}
        }
    }
    entries
}

/// The last value of that key, `""` if there is none.
#[must_use]
pub fn get(text: &str, group: &str, key: &str) -> String {
    let entries = entries(text).into_iter().rev();
    let mut values = entries.filter(|(g, k, _)| g == group && k == key);
    values.next().map(|(.., value)| value).unwrap_or_default()
}

/// Whether anything has changed.
fn apply(lines: &mut Vec<String>, change: &Change) -> bool {
    let mut current = None;
    // Behind the last line of the group that says something.
    let mut end = None;
    let mut found = None;
    for (index, line) in lines.iter().enumerate() {
        match read(line) {
            Line::Group { name, locked } => {
                if locked && (name == change.group || name.is_empty()) {
                    return false;
                }
                current = Some(name.to_string());
            }
            Line::Key { name, marks, value } => {
                if current.as_ref() != Some(&change.group) {
                    continue;
                }
                if name == change.key {
                    if marks.contains('i') {
                        return false;
                    }
                    let same = marks.is_empty() && value == Some(change.value.as_str());
                    found = Some((index, same));
                }
            }
            Line::Other => continue,
        }
        if current.as_ref() == Some(&change.group) {
            end = Some(index + 1);
        }
    }
    let new = format!("{}={}\n", change.key, change.value);
    match (found, end) {
        (Some((_, true)), _) => return false,
        (Some((index, false)), _) => {
            if let Some(line) = lines.get_mut(index) {
                *line = new;
            }
        }
        (None, Some(end)) => lines.insert(end, new),
        (None, None) => {
            if lines.last().is_some_and(|line| !line.trim().is_empty()) {
                lines.push("\n".to_string());
            }
            lines.extend([format!("[{}]\n", change.group), new]);
        }
    }
    true
}

/// The text with these changes; `None`: they are all there already, or locked.
#[must_use]
pub fn change(text: &str, changes: &[Change]) -> Option<String> {
    let mut lines: Vec<String> = text.split_inclusive('\n').map(str::to_string).collect();
    if let Some(last) = lines.last_mut().filter(|last| !last.ends_with('\n')) {
        last.push('\n');
    }
    let mut changed = false;
    for change in changes {
        changed |= apply(&mut lines, change);
    }
    changed.then(|| lines.concat())
}

/// The text of a file, empty when there is none.
pub fn load(path: &Path) -> io::Result<String> {
    let file = match File::open(path) {
        Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(String::new()),
        file => file?,
    };
    let mut text = String::new();
    file.take(MAX_SIZE + 1).read_to_string(&mut text)?;
    if text.len() as u64 > MAX_SIZE {
        return Err(io::ErrorKind::FileTooLarge.into());
    }
    Ok(text)
}

/// The file itself, behind any links.
fn real(path: &Path) -> PathBuf {
    if let Ok(real) = path.canonicalize() {
        return real;
    }
    match (fs::read_link(path), path.parent()) {
        (Ok(target), Some(parent)) => parent.join(target),
        _ => path.to_path_buf(),
    }
}

fn beside(path: &Path, prefix: &str, suffix: &str) -> PathBuf {
    let mut name = std::ffi::OsString::from(prefix);
    name.push(path.file_name().unwrap_or_default());
    name.push(suffix);
    path.with_file_name(name)
}

/// Makes these changes in a file; whether there was anything to change. Waits
/// that long for others who change it.
pub fn update(path: &Path, changes: &[Change], wait: Duration) -> Result<bool, String> {
    let path = real(path);
    let update = || {
        if change(&load(&path)?, changes).is_none() {
            return Ok(false);
        }
        if let Some(directory) = path.parent() {
            fs::create_dir_all(directory)?;
        }
        let _lock = Lock::take(beside(&path, "", ".lock"), wait)?;
        // Again: whoever had the lock may have written.
        let Some(text) = change(&load(&path)?, changes) else {
            return Ok(false);
        };
        replace(&path, &text)?;
        Ok(true)
    };
    update().map_err(|e: io::Error| format!("{}: {e}", path.display()))
}

fn replace(path: &Path, text: &str) -> io::Result<()> {
    let permissions = match OpenOptions::new().append(true).open(path) {
        Ok(old) => Some(old.metadata()?.permissions()),
        Err(e) if e.kind() == io::ErrorKind::NotFound => None,
        // One that the user has made read-only stays as it is.
        Err(e) => return Err(e),
    };
    let new = beside(path, ".", &format!(".{}.new", process::id()));
    let write = || {
        let mut file = File::create(&new)?;
        if let Some(permissions) = permissions {
            file.set_permissions(permissions)?;
        }
        file.write_all(text.as_bytes())?;
        // Else a power cut could leave an empty file in place of the old one.
        file.sync_all()?;
        fs::rename(&new, path)
    };
    write().inspect_err(|_| {
        let _ = fs::remove_file(&new);
    })
}

/// A `QLockFile`: a file with the process that holds it, and `flock` on it.
struct Lock {
    path: PathBuf,
    _file: File,
}

impl Lock {
    fn take(path: PathBuf, wait: Duration) -> io::Result<Self> {
        let start = Instant::now();
        loop {
            match OpenOptions::new().write(true).create_new(true).open(&path) {
                Ok(mut file) => {
                    // Where the file system has none, the file alone must do.
                    let _ = file.try_lock();
                    let written = file.write_all(own_mark().as_bytes());
                    let lock = Self { path, _file: file };
                    return written.map(|()| lock);
                }
                Err(e) if e.kind() != io::ErrorKind::AlreadyExists => return Err(e),
                Err(_) if clear(&path) => {}
                Err(_) if start.elapsed() >= wait => {
                    let error = "another program is changing it";
                    return Err(io::Error::new(io::ErrorKind::TimedOut, error));
                }
                Err(_) => sleep(Duration::from_millis(20)),
            }
        }
    }
}

impl Drop for Lock {
    fn drop(&mut self) {
        let _ = fs::remove_file(&self.path);
    }
}

fn host() -> String {
    fs::read_to_string("/proc/sys/kernel/hostname").unwrap_or_default()
}

fn own_mark() -> String {
    let program = env::current_exe().unwrap_or_default();
    let name = program.file_name().unwrap_or_default().to_string_lossy();
    format!("{}\n{name}\n{}\n", process::id(), host().trim())
}

/// Whether the process in a lock file still runs; `true` when that is not known.
fn is_held(mark: &str) -> bool {
    let mut lines = mark.lines().map(str::trim);
    let (Some(Ok(pid)), Some(name)) = (lines.next().map(str::parse::<u32>), lines.next()) else {
        return true;
    };
    let on = lines.next().unwrap_or_default();
    if !on.is_empty() && on != host().trim() {
        return true;
    }
    let boot = lines.nth(1).unwrap_or_default();
    let now = fs::read_to_string("/proc/sys/kernel/random/boot_id").unwrap_or_default();
    if !boot.is_empty() && !now.is_empty() && boot != now.trim() {
        return false;
    }
    let process = PathBuf::from(format!("/proc/{pid}"));
    // The number may belong to another program by now.
    let program = fs::read_link(process.join("exe")).ok();
    let program = program.and_then(|path| Some(path.file_name()?.to_str()?.to_string()));
    match program {
        Some(program) => {
            let program = program.strip_suffix(" (deleted)").unwrap_or(&program);
            Path::new(name)
                .file_name()
                .is_some_and(|name| name == program)
        }
        None => process.exists(),
    }
}

/// Removes a lock that nobody holds any more; whether it is worth another try.
fn clear(path: &Path) -> bool {
    let mut file = match File::open(path) {
        Ok(file) => file,
        Err(e) => return e.kind() == io::ErrorKind::NotFound,
    };
    let mut mark = String::new();
    let _ = Read::by_ref(&mut file).take(4096).read_to_string(&mut mark);
    let Ok(held) = file.metadata() else {
        return false;
    };
    let age = held.modified().ok().and_then(|time| time.elapsed().ok());
    if is_held(&mark) && age.is_none_or(|age| age < OLD) {
        return false;
    }
    // Who holds it has it locked, and another may have taken it over already.
    file.try_lock().is_ok()
        && fs::metadata(path).is_ok_and(|now| now.ino() == held.ino())
        && fs::remove_file(path).is_ok()
}
