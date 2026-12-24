//! Finds programs and starts them so that they outlive this one.

use std::env;
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::os::unix::process::CommandExt;
use std::path::{Component, Path, PathBuf};
use std::process::{Command, Stdio};

/// The directory of an XDG variable, else `fallback` in the home.
#[must_use]
pub fn xdg_dir(name: &str, fallback: &str) -> PathBuf {
    let set = env::var(name).unwrap_or_default();
    match set.trim() {
        "" => home().join(fallback),
        set => set.into(),
    }
}

#[must_use]
pub fn home() -> PathBuf {
    env::home_dir().unwrap_or_else(|| "/nonexistent".into())
}

/// Without `.`, empty parts and a slash at the end.
#[must_use]
pub fn tidy(path: &Path) -> PathBuf {
    path.components().collect()
}

/// As `os.path.normpath`: also without `..`, whatever is a link.
#[must_use]
pub fn normal(path: &Path) -> PathBuf {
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

/// A file that can be run.
#[must_use]
pub fn is_program(path: &Path) -> bool {
    fs::metadata(path).is_ok_and(|file| file.is_file() && file.permissions().mode() & 0o111 != 0)
}

/// As `shutil.which`.
#[must_use]
pub fn which(program: &str) -> Option<PathBuf> {
    if program.contains('/') {
        return Some(PathBuf::from(program)).filter(|path| is_program(path));
    }
    let path = env::var_os("PATH").unwrap_or_else(|| "/bin:/usr/bin".into());
    env::split_paths(&path)
        .map(|dir| dir.join(program))
        .find(|path| is_program(path))
}

/// Starts a program on its own: without this one's pipes and in a process group
/// of its own. Its process id, `None` if it cannot be started.
#[must_use]
pub fn start(program: &Path, arguments: &[&str]) -> Option<u32> {
    Command::new(program)
        .args(arguments)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .process_group(0)
        .spawn()
        .ok()
        .map(|child| child.id())
}
