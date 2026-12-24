//! What the Top Bar shows of a menu: the documents of `appmenu_bridge.py`.

use std::rc::Rc;

use serde_json::{Value, json};

use super::wire::Node;

/// Most items a search looks at, and how deep.
const SEARCHED: usize = 500;
const SEARCH_DEPTH: usize = 4;
const MAX_FOUND: u32 = 30;

const SETTINGS_WORDS: [&str; 5] = [
    "preference",
    "preferences",
    "settings",
    "cài đặt",
    "tùy chỉnh",
];
/// Settings of one thing, not those of the application. Each also with an `s`.
const PARTS: [&str; 8] = [
    "toolbar",
    "shortcut",
    "notification",
    "language",
    "keyboard",
    "tab",
    "profile",
    "panel",
];

/// The label without its marks: `_File` → `File`, `a__b` → `a_b`.
#[must_use]
pub fn plain(label: &str) -> String {
    let parts: Vec<String> = label
        .split("__")
        .map(|part| part.replace('_', ""))
        .collect();
    parts.join("_").trim().to_string()
}

fn key(name: &str) -> &str {
    match name {
        "Control" => "Ctrl",
        "Return" => "Enter",
        "Delete" => "Del",
        "Escape" => "Esc",
        "BackSpace" => "Backspace",
        "Super_L" | "Super_R" | "Super" => "Meta",
        "plus" => "+",
        "minus" => "−",
        "equal" => "=",
        "underscore" => "_",
        "slash" => "/",
        "backslash" => "\\",
        "comma" => ",",
        "period" => ".",
        "bracketleft" => "[",
        "bracketright" => "]",
        "space" => "Space",
        "Backtab" => "Tab",
        "Left" => "←",
        "Right" => "→",
        "Up" => "↑",
        "Down" => "↓",
        "Prior" => "PgUp",
        "Next" => "PgDn",
        "Insert" => "Ins",
        other => other,
    }
}

/// The first combination, `Ctrl+Shift+S`.
#[must_use]
pub fn format_shortcut(combinations: &[Vec<&str>]) -> String {
    let first = combinations.first().map(Vec::as_slice).unwrap_or_default();
    let keys: Vec<&str> = first
        .iter()
        .filter(|name| !name.is_empty())
        .map(|name| key(name))
        .collect();
    keys.join("+")
}

/// The names in the bar.
#[must_use]
pub fn top_level(revision: u32, root: &Node) -> Value {
    let shown = root
        .children
        .iter()
        .filter(|item| !item.hidden && !item.separator && !item.label.is_empty());
    let items: Vec<Value> = shown
        .map(|item| {
            json!({
                "id": item.id,
                "label": item.label,
                "enabled": item.enabled,
                "hasSubmenu": item.submenu,
            })
        })
        .collect();
    json!({"ok": true, "revision": revision, "items": items})
}

/// One menu. Lines stand only between items, never two together.
#[must_use]
pub fn submenu(revision: u32, parent: i32, root: &Node) -> Value {
    let mut items = Vec::new();
    let mut line = None;
    for item in root.children.iter().filter(|item| !item.hidden) {
        if item.separator {
            if !items.is_empty() {
                line.get_or_insert(item.id);
            }
        } else if !item.label.is_empty() {
            items.extend(line.take().map(|id| json!({"id": id, "type": "separator"})));
            items.push(json!({
                "id": item.id,
                "type": "item",
                "label": item.label,
                "iconName": item.icon,
                "shortcut": item.shortcut,
                "enabled": item.enabled,
                "checkable": item.checkable,
                "checked": item.checked,
                "hasSubmenu": item.submenu,
            }));
        }
    }
    json!({"ok": true, "revision": revision, "parentId": parent, "items": items})
}

struct Found<'a> {
    score: u8,
    /// Shared by the items of a menu.
    crumb: Rc<str>,
    item: &'a Node,
}

struct Search<'a> {
    query: String,
    visited: usize,
    found: Vec<Found<'a>>,
}

impl<'a> Search<'a> {
    fn walk(&mut self, items: &'a [Node], parents: &mut Vec<&'a str>) {
        if parents.len() > SEARCH_DEPTH {
            return;
        }
        let crumb: Rc<str> = parents.join(" › ").into();
        let above = crumb.to_lowercase().contains(&self.query);
        for item in items {
            if self.visited >= SEARCHED {
                return;
            }
            self.visited += 1;
            if item.hidden || item.off || item.separator || item.label.is_empty() {
                continue;
            }
            if item.submenu {
                parents.push(&item.label);
                self.walk(&item.children, parents);
                parents.pop();
                continue;
            }
            let score = self.score(&item.label.to_lowercase());
            if let Some(score) = score.or(above.then_some(3)) {
                let crumb = Rc::clone(&crumb);
                self.found.push(Found { score, crumb, item });
            }
        }
    }

    /// The lower the better.
    fn score(&self, label: &str) -> Option<u8> {
        let query = self.query.as_str();
        if label.starts_with(query) {
            Some(0)
        } else if label.split_whitespace().any(|word| word.starts_with(query)) {
            Some(1)
        } else {
            label.contains(query).then_some(2)
        }
    }
}

/// The items that a text leads to, the best first.
#[must_use]
pub fn search(root: &Node, query: &str, limit: u32) -> Value {
    let mut search = Search {
        query: query.trim().to_lowercase(),
        visited: 0,
        found: Vec::new(),
    };
    if !search.query.is_empty() {
        search.walk(&root.children, &mut Vec::new());
    }
    let mut found = search.found;
    // Stable: equal ones stay in the order of the menu.
    found.sort_by_cached_key(|found| (found.score, found.crumb.chars().count()));
    found.truncate(limit.clamp(1, MAX_FOUND) as usize);
    let items: Vec<Value> = found
        .iter()
        .map(|Found { crumb, item, .. }| {
            json!({
                "id": item.id,
                "type": "item",
                "label": item.label,
                "breadcrumb": &**crumb,
                "iconName": item.icon,
                "shortcut": item.shortcut,
                "enabled": true,
                "checkable": item.checkable,
                "checked": item.checked,
                "hasSubmenu": false,
            })
        })
        .collect();
    json!({"ok": true, "items": items})
}

/// Whether the characters around a part of a text let it be a word.
fn stands_alone(before: &str, after: &str) -> bool {
    let is_word = |c: char| c.is_alphanumeric() || c == '_';
    !before.chars().next_back().is_some_and(is_word) && !after.chars().next().is_some_and(is_word)
}

fn has_word(text: &str, word: &str) -> bool {
    text.match_indices(word).any(|(at, _)| {
        let (before, rest) = text.split_at(at);
        stands_alone(before, rest.strip_prefix(word).unwrap_or_default())
    })
}

/// `view` or `views` after `tool`, with or without a space.
fn has_tool_view(text: &str) -> bool {
    text.match_indices("tool").any(|(at, tool)| {
        let (before, rest) = text.split_at(at);
        let rest = rest.strip_prefix(tool).unwrap_or_default().trim_start();
        let after = rest.strip_prefix("view").map(|rest| {
            let plural = rest.strip_prefix('s');
            plural.unwrap_or(rest)
        });
        after.is_some_and(|after| stands_alone(before, after))
    })
}

fn is_about_a_part(label: &str) -> bool {
    let named = |part: &&str| has_word(label, part) || has_word(label, &format!("{part}s"));
    PARTS.iter().any(named) || has_tool_view(label)
}

/// How likely this opens the settings of the application, the lower the better.
fn settings_score(label: &str) -> Option<u8> {
    let settings = SETTINGS_WORDS.iter().any(|word| has_word(label, word));
    let part = is_about_a_part(label);
    if settings && !part {
        Some(0)
    } else if label.starts_with("configure ") && !part {
        Some(1)
    } else {
        settings.then_some(6)
    }
}

fn place_score(menu: &str) -> u8 {
    let has = |words: &[&str]| words.iter().any(|word| menu.contains(word));
    if has(&["setting", "prefer", "cài đặt", "tùy chỉnh"]) {
        0
    } else if has(&["edit", "file"]) {
        3
    } else {
        5
    }
}

/// The item that opens the settings of the application.
#[must_use]
pub fn find_settings(root: &Node) -> Value {
    let mut best: Option<(u8, &Node)> = None;
    for menu in root.children.iter().filter(|menu| !menu.hidden) {
        let place = place_score(&menu.label.to_lowercase());
        for item in &menu.children {
            if item.hidden || item.off || item.separator || item.submenu || item.label.is_empty() {
                continue;
            }
            if let Some(score) = settings_score(&item.label.to_lowercase())
                && best.is_none_or(|(best, _)| score + place < best)
            {
                best = Some((score + place, item));
            }
        }
    }
    let item = best
        .map(|(_, item)| json!({"id": item.id, "label": item.label, "shortcut": item.shortcut}));
    json!({"ok": true, "item": item})
}
