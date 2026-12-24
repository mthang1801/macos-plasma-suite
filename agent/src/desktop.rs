//! What the Dock and the Top Bar both read of `.desktop` files.

use std::collections::HashMap;
use std::fs::File;
use std::io::{self, Read};
use std::path::Path;

/// The keys of each group. Groups of the same name are one, and the last value
/// of a key counts.
pub type Groups = HashMap<String, HashMap<String, String>>;

/// Largest file that is read.
const MAX_SIZE: u64 = 1 << 20;

pub fn read_groups(path: &Path) -> io::Result<Groups> {
    let mut text = Vec::new();
    File::open(path)?
        .take(MAX_SIZE + 1)
        .read_to_end(&mut text)?;
    if text.len() as u64 > MAX_SIZE {
        return Err(io::ErrorKind::FileTooLarge.into());
    }
    let mut groups = Groups::new();
    let mut group = None;
    for line in String::from_utf8_lossy(&text).split(['\n', '\r']) {
        let line = line.trim();
        if line.is_empty() || line.starts_with(['#', ';']) {
            continue;
        }
        if let Some(name) = line.strip_prefix('[').and_then(|l| l.strip_suffix(']')) {
            group = Some(groups.entry(name.to_string()).or_default());
        } else if let (Some(group), Some((key, value))) = (&mut group, line.split_once('=')) {
            group.insert(key.trim().to_string(), value.trim().to_string());
        }
    }
    Ok(groups)
}

/// As `shlex.split`. `None`: a quote or a backslash is left open.
#[must_use]
pub fn split(line: &str) -> Option<Vec<String>> {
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
