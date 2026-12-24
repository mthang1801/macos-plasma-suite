//! Reads the answer to `GetLayout` of `com.canonical.dbusmenu`.
//!
//! It walks the bytes itself instead of having zbus make values of them: menus
//! carry pictures, and an array of bytes takes some seventy times its size as
//! values. What the Top Bar does not show is skipped without a copy.

use crate::menu::layout::{format_shortcut, plain};

/// Most items in one answer.
pub const MAX_NODES: usize = 20_000;
/// Longest label, in characters. Every entry of a menu carries those above it
/// in a search, and no bar is that wide.
const MAX_LABEL: usize = 1000;
/// The signature of the answer.
pub const SIGNATURE: &str = "u(ia{sv}av)";

const ITEM: &[u8] = b"(ia{sv}av)";
/// Deepest item, and deepest value inside a value: D-Bus allows no more.
const MAX_DEPTH: usize = 32;

/// An item of a menu.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Node {
    pub id: i32,
    /// `visible` is exactly the boolean `false`.
    pub hidden: bool,
    pub separator: bool,
    /// `enabled` is exactly the boolean `false`.
    pub off: bool,
    /// What Python takes the property for: 0 and an empty text are false too.
    pub enabled: bool,
    /// Without the marks of access keys.
    pub label: String,
    pub icon: String,
    /// As it is shown, `Ctrl+S`.
    pub shortcut: String,
    pub checkable: bool,
    pub checked: bool,
    pub submenu: bool,
    pub children: Vec<Node>,
}

/// The value of a property, as far as one is needed.
enum Property<'a> {
    Bool(bool),
    Number(i64),
    Text(&'a str),
    Keys(Vec<Vec<&'a str>>),
    Other,
}

impl Property<'_> {
    fn is_false(&self) -> bool {
        matches!(self, Self::Bool(false))
    }

    fn is_text(&self, text: &str) -> bool {
        matches!(self, Self::Text(own) if *own == text)
    }

    /// As `bool(value)` in Python.
    fn holds(&self) -> bool {
        match self {
            Self::Bool(value) => *value,
            Self::Number(value) => *value != 0,
            Self::Text(text) => !text.is_empty(),
            Self::Keys(keys) => !keys.is_empty(),
            Self::Other => true,
        }
    }

    /// As `str(value or "")` in Python.
    fn said(&self) -> String {
        match self {
            Self::Text(text) => (*text).to_string(),
            Self::Number(number) if *number != 0 => number.to_string(),
            Self::Bool(true) => "True".to_string(),
            _ => String::new(),
        }
    }

    fn is_one(&self) -> bool {
        match self {
            Self::Bool(value) => *value,
            Self::Number(value) => *value == 1,
            Self::Text(text) => text.trim() == "1",
            _ => false,
        }
    }
}

fn label(text: &str) -> String {
    match text.char_indices().nth(MAX_LABEL) {
        Some((end, _)) => plain(text.get(..end).unwrap_or_default()) + "…",
        None => plain(text),
    }
}

struct Reader<'a> {
    bytes: &'a [u8],
    at: usize,
    big_endian: bool,
    nodes: usize,
}

type Read<T> = Result<T, String>;

fn broken<T>(what: &str) -> Read<T> {
    Err(format!("the menu cannot be read: {what}"))
}

/// Splits the first complete type off a signature.
fn first_type(signature: &[u8]) -> Read<(&[u8], &[u8])> {
    let mut open = 0_usize;
    for (index, code) in signature.iter().enumerate() {
        match code {
            b'(' | b'{' => open += 1,
            b')' | b'}' if open > 0 => open -= 1,
            b')' | b'}' => break,
            // What the array holds comes next.
            b'a' => continue,
            _ => {}
        }
        if open == 0 {
            let split = signature.split_at_checked(index + 1);
            return split.map_or_else(|| broken("signature"), Ok);
        }
    }
    broken("signature")
}

/// To what its first byte is aligned.
fn alignment(kind: &[u8]) -> usize {
    match kind.first() {
        Some(b'y' | b'g' | b'v') => 1,
        Some(b'n' | b'q') => 2,
        Some(b'x' | b't' | b'd' | b'(' | b'{') => 8,
        _ => 4,
    }
}

/// The types between the brackets of a structure or an entry of a dictionary.
fn between(kind: &[u8]) -> &[u8] {
    kind.get(1..kind.len().saturating_sub(1))
        .unwrap_or_default()
}

impl<'a> Reader<'a> {
    fn align(&mut self, to: usize) {
        self.at = self.at.next_multiple_of(to);
    }

    fn take(&mut self, length: usize) -> Read<&'a [u8]> {
        let end = self.at.checked_add(length);
        let taken = end.and_then(|end| self.bytes.get(self.at..end));
        match taken {
            Some(taken) => {
                self.at += length;
                Ok(taken)
            }
            None => broken("it ends too early"),
        }
    }

    fn array<const N: usize>(&mut self) -> Read<[u8; N]> {
        self.align(N);
        let taken = self.take(N)?.try_into();
        taken.or_else(|_| broken("it ends too early"))
    }

    fn u16(&mut self) -> Read<u16> {
        let bytes = self.array()?;
        Ok(if self.big_endian {
            u16::from_be_bytes(bytes)
        } else {
            u16::from_le_bytes(bytes)
        })
    }

    fn u32(&mut self) -> Read<u32> {
        let bytes = self.array()?;
        Ok(if self.big_endian {
            u32::from_be_bytes(bytes)
        } else {
            u32::from_le_bytes(bytes)
        })
    }

    fn u64(&mut self) -> Read<u64> {
        let bytes = self.array()?;
        Ok(if self.big_endian {
            u64::from_be_bytes(bytes)
        } else {
            u64::from_le_bytes(bytes)
        })
    }

    fn length(&mut self) -> Read<usize> {
        let length = self.u32()?;
        usize::try_from(length).or_else(|_| broken("length"))
    }

    /// Where the array ends that begins here; `kind` is what it holds.
    fn array_end(&mut self, kind: &[u8]) -> Read<usize> {
        let length = self.length()?;
        self.align(alignment(kind));
        match self.at.checked_add(length) {
            Some(end) if end <= self.bytes.len() => Ok(end),
            _ => broken("it ends too early"),
        }
    }

    /// An array has to end where it said.
    fn ends(&self, end: usize) -> Read<()> {
        if self.at == end {
            Ok(())
        } else {
            broken("an array ends elsewhere")
        }
    }

    fn text(&mut self) -> Read<&'a str> {
        let length = self.length()?;
        let text = self.take(length)?;
        self.take(1)?;
        std::str::from_utf8(text).or_else(|_| broken("a text"))
    }

    fn signature(&mut self) -> Read<&'a [u8]> {
        let length = self.take(1)?.first().copied().unwrap_or_default();
        let signature = self.take(length.into())?;
        self.take(1)?;
        Ok(signature)
    }

    /// The signature of a variant: one complete type.
    fn variant(&mut self) -> Read<&'a [u8]> {
        match first_type(self.signature()?)? {
            (kind, []) => Ok(kind),
            _ => broken("signature"),
        }
    }

    fn skip(&mut self, kind: &[u8], depth: usize) -> Read<()> {
        if depth > MAX_DEPTH {
            return broken("it is too deep");
        }
        match kind.first() {
            Some(b's' | b'o') => self.text().map(drop),
            Some(b'g') => self.signature().map(drop),
            Some(b'v') => {
                let kind = self.variant()?;
                self.skip(kind, depth + 1)
            }
            Some(b'a') => {
                let end = self.array_end(kind.get(1..).unwrap_or_default())?;
                self.at = end;
                Ok(())
            }
            Some(b'(' | b'{') => {
                self.align(8);
                let mut rest = between(kind);
                while !rest.is_empty() {
                    let (kind, after) = first_type(rest)?;
                    self.skip(kind, depth + 1)?;
                    rest = after;
                }
                Ok(())
            }
            Some(b'y') => self.take(1).map(drop),
            Some(b'n' | b'q') => self.u16().map(drop),
            Some(b'b' | b'i' | b'u' | b'h') => self.u32().map(drop),
            Some(b'x' | b't' | b'd') => self.u64().map(drop),
            _ => broken("signature"),
        }
    }

    fn keys(&mut self) -> Read<Vec<Vec<&'a str>>> {
        let mut all = Vec::new();
        let end = self.array_end(b"as")?;
        while self.at < end {
            let mut keys = Vec::new();
            let end = self.array_end(b"s")?;
            while self.at < end {
                keys.push(self.text()?);
                if self.at < end {
                    self.align(4);
                }
            }
            self.ends(end)?;
            all.push(keys);
            if self.at < end {
                self.align(4);
            }
        }
        self.ends(end)?;
        Ok(all)
    }

    #[allow(clippy::cast_possible_wrap)] // the bits of a signed number
    fn property(&mut self, depth: usize) -> Read<Property<'a>> {
        if depth > MAX_DEPTH {
            return broken("it is too deep");
        }
        let kind = self.variant()?;
        Ok(match kind {
            b"b" => Property::Bool(self.u32()? != 0),
            b"y" => Property::Number(self.take(1)?.first().copied().unwrap_or_default().into()),
            b"n" => Property::Number((self.u16()? as i16).into()),
            b"q" => Property::Number(self.u16()?.into()),
            b"i" => Property::Number((self.u32()? as i32).into()),
            b"u" => Property::Number(self.u32()?.into()),
            b"x" | b"t" => Property::Number(self.u64()? as i64),
            b"s" | b"o" => Property::Text(self.text()?),
            b"aas" => Property::Keys(self.keys()?),
            b"v" => self.property(depth + 1)?,
            other => {
                self.skip(other, depth)?;
                Property::Other
            }
        })
    }

    #[allow(clippy::cast_possible_wrap)]
    fn node(&mut self, depth: usize) -> Read<Node> {
        self.nodes += 1;
        if self.nodes > MAX_NODES {
            return broken("it has too many items");
        }
        if depth > MAX_DEPTH {
            return broken("it is too deep");
        }
        self.align(8);
        let mut node = Node {
            id: self.u32()? as i32,
            enabled: true,
            ..Node::default()
        };
        let end = self.array_end(b"{sv}")?;
        while self.at < end {
            self.align(8);
            let name = self.text()?;
            let value = self.property(0)?;
            match name {
                "visible" => node.hidden = value.is_false(),
                "type" => node.separator = value.is_text("separator"),
                "enabled" => {
                    node.off = value.is_false();
                    node.enabled = value.holds();
                }
                "label" => {
                    node.label = match value {
                        Property::Text(text) => label(text),
                        _ => String::new(),
                    }
                }
                "icon-name" => node.icon = value.said(),
                "shortcut" => {
                    node.shortcut = match value {
                        Property::Keys(keys) => format_shortcut(&keys),
                        _ => String::new(),
                    }
                }
                "toggle-type" => {
                    node.checkable = value.is_text("checkmark") || value.is_text("radio");
                }
                "toggle-state" => node.checked = value.is_one(),
                "children-display" => node.submenu = value.is_text("submenu"),
                _ => {}
            }
        }
        self.ends(end)?;
        let end = self.array_end(b"v")?;
        while self.at < end {
            if self.variant()? != ITEM {
                return broken("an item of another kind");
            }
            node.children.push(self.node(depth + 1)?);
        }
        self.ends(end)?;
        node.submenu |= !node.children.is_empty();
        Ok(node)
    }
}

/// The revision and the item that was asked for, from a body of [`SIGNATURE`].
pub fn read(bytes: &[u8], big_endian: bool) -> Result<(u32, Node), String> {
    let mut reader = Reader {
        bytes,
        at: 0,
        big_endian,
        nodes: 0,
    };
    let revision = reader.u32()?;
    let node = reader.node(1)?;
    Ok((revision, node))
}
