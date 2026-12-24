//! Addresses, colours, paths and numbers in a text: the patterns of
//! `vi_engine.py`, each written out as a function that says where a match that
//! starts at some place ends. A library for patterns would add 2 MB.

use serde_json::{Value, json};

use super::{is_space, trim};

const MOST: usize = 12;

/// The zeros of all alphabets: what follows them are the digits 1 to 9.
#[rustfmt::skip]
const ZEROS: [u32; 76] = [
    0x30, 0x660, 0x6F0, 0x7C0, 0x966, 0x9E6, 0xA66, 0xAE6, 0xB66, 0xBE6, 0xC66, 0xCE6, 0xD66,
    0xDE6, 0xE50, 0xED0, 0xF20, 0x1040, 0x1090, 0x17E0, 0x1810, 0x1946, 0x19D0, 0x1A80, 0x1A90,
    0x1B50, 0x1BB0, 0x1C40, 0x1C50, 0xA620, 0xA8D0, 0xA900, 0xA9D0, 0xA9F0, 0xAA50, 0xABF0,
    0xFF10, 0x104A0, 0x10D30, 0x10D40, 0x11066, 0x110F0, 0x11136, 0x111D0, 0x112F0, 0x11450,
    0x114D0, 0x11650, 0x116C0, 0x116D0, 0x116DA, 0x11730, 0x118E0, 0x11950, 0x11BF0, 0x11C50,
    0x11D50, 0x11DA0, 0x11F50, 0x16130, 0x16A60, 0x16AC0, 0x16B50, 0x16D70, 0x1CCF0, 0x1D7CE,
    0x1D7D8, 0x1D7E2, 0x1D7EC, 0x1D7F6, 0x1E140, 0x1E2F0, 0x1E4F0, 0x1E5F1, 0x1E950, 0x1FBF0,
];

fn is_digit(c: char) -> bool {
    if c.is_ascii() {
        return c.is_ascii_digit();
    }
    let c = u32::from(c);
    ZEROS.iter().any(|zero| (*zero..zero + 10).contains(&c))
}

fn is_word(c: char) -> bool {
    c.is_alphanumeric() || c == '_'
}

struct Text {
    chars: Vec<char>,
}

impl Text {
    fn is(&self, place: usize, good: impl Fn(char) -> bool) -> bool {
        self.chars.get(place).is_some_and(|c| good(*c))
    }

    /// The end of the characters from `place` that are `good`.
    fn run(&self, place: usize, good: impl Fn(char) -> bool) -> usize {
        let rest = self.chars.get(place..).unwrap_or_default();
        place + rest.iter().take_while(|c| good(**c)).count()
    }

    fn between(&self, from: usize, to: usize) -> String {
        let part = self.chars.get(from..to).unwrap_or_default();
        part.iter().collect()
    }

    /// All matches, from the left and not over each other. `find` tells for a
    /// place where the wanted part starts and ends, if there is a match.
    fn all(&self, find: impl Fn(&Self, usize) -> Option<(usize, usize)>) -> Vec<String> {
        let mut found = Vec::new();
        let mut place = 0;
        while place < self.chars.len() {
            if let Some((from, to)) = find(self, place) {
                found.push(self.between(from, to));
                place = to;
            } else {
                place += 1;
            }
        }
        found
    }

    /// `https?://[^\s<>"')]+`, in capitals or not.
    fn address(&self, start: usize) -> Option<(usize, usize)> {
        let mut place = start;
        for letter in "http".chars() {
            if !self.is(place, |c| c.eq_ignore_ascii_case(&letter)) {
                return None;
            }
            place += 1;
        }
        place += usize::from(self.is(place, |c| c.eq_ignore_ascii_case(&'s')));
        for sign in "://".chars() {
            if !self.is(place, |c| c == sign) {
                return None;
            }
            place += 1;
        }
        let end = self.run(place, |c| !is_space(c) && !"<>\"')".contains(c));
        (end > place).then_some((start, end))
    }

    /// `\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b`
    fn mail(&self, start: usize) -> Option<(usize, usize)> {
        let word_before = start > 0 && self.is(start - 1, is_word);
        if self.is(start, is_word) == word_before {
            return None;
        }
        let at = self.run(start, |c| c.is_ascii_alphanumeric() || "._%+-".contains(c));
        if at == start || !self.is(at, |c| c == '@') {
            return None;
        }
        let host = at + 1;
        let end = self.run(host, |c| c.is_ascii_alphanumeric() || ".-".contains(c));
        // The last dot with a good end behind it.
        let ends = (host + 1..end).rev().filter_map(|dot| {
            let end = self.run(dot + 1, |c| c.is_ascii_alphabetic());
            let good = self.is(dot, |c| c == '.') && end >= dot + 3 && !self.is(end, is_word);
            good.then_some((start, end))
        });
        ends.into_iter().next()
    }

    /// `#[0-9A-Fa-f]{6}\b`
    fn color(&self, start: usize) -> Option<(usize, usize)> {
        let end = start + 7;
        let good = self.is(start, |c| c == '#')
            && (start + 1..end).all(|place| self.is(place, |c| c.is_ascii_hexdigit()))
            && !self.is(end, is_word);
        good.then_some((start, end))
    }

    /// `/name/name…` at the start of the text, after space or after `(`.
    fn path(&self, start: usize) -> Option<(usize, usize)> {
        let from_here = |start: usize| {
            let mut end = start;
            let mut names = 0;
            while self.is(end, |c| c == '/') {
                let next = self.run(end + 1, |c| c.is_ascii_alphanumeric() || "._-".contains(c));
                if next == end + 1 {
                    break;
                }
                end = next;
                names += 1;
            }
            (names >= 2).then_some((start, end))
        };
        let first = (start == 0).then(|| from_here(0)).flatten();
        first.or_else(|| {
            let before = self.is(start, |c| is_space(c) || c == '(');
            before.then(|| from_here(start + 1)).flatten()
        })
    }

    /// The ends of `\d{least,most}`, the longest first.
    fn digits(&self, place: usize, least: usize, most: usize) -> impl Iterator<Item = usize> {
        let count = (0..most)
            .take_while(|n| self.is(place + n, is_digit))
            .count();
        (least..=count).rev().map(move |count| place + count)
    }

    /// With and without one of these signs.
    fn maybe(&self, place: usize, good: impl Fn(char) -> bool) -> impl Iterator<Item = usize> {
        let with = self.is(place, good).then_some(place + 1);
        with.into_iter().chain([place])
    }

    /// `(?<!\d)(?:\+\d{1,3}[\s.-]?)?(?:\(?\d{2,4}\)?[\s.-]?)?\d{3,4}[\s.-]?\d{3,4}(?!\d)`
    fn phone(&self, start: usize) -> Option<(usize, usize)> {
        let gap = |c: char| is_space(c) || c == '.' || c == '-';
        if !self.is(start, |c| is_digit(c) || c == '+' || c == '(')
            || (start > 0 && self.is(start - 1, is_digit))
        {
            return None;
        }
        // The ways are tried in the order in which a pattern tries them.
        let own = |place: usize| {
            self.digits(place, 3, 4)
                .flat_map(|end| self.maybe(end, gap))
                .flat_map(|next| self.digits(next, 3, 4))
                .find(|end| !self.is(*end, is_digit))
        };
        let with_area = |place: usize| {
            self.maybe(place, |c| c == '(')
                .flat_map(|next| self.digits(next, 2, 4))
                .flat_map(|end| self.maybe(end, |c| c == ')'))
                .flat_map(|end| self.maybe(end, gap))
                .chain([place])
                .find_map(own)
        };
        let country = self.is(start, |c| c == '+').then_some(start + 1);
        let end = country
            .into_iter()
            .flat_map(|next| self.digits(next, 1, 3))
            .flat_map(|end| self.maybe(end, gap))
            .chain([start])
            .find_map(with_area);
        end.map(|end| (start, end))
    }
}

/// `2026-12-24` and the like.
fn is_date(text: &str) -> bool {
    let chars: Vec<char> = text.chars().collect();
    let [a, b, year @ .., s, m1, m2, t, d1, d2] = chars.as_slice() else {
        return false;
    };
    let century = matches!((a, b), ('1', '9') | ('2', '0'));
    let digits = year.iter().chain([m1, m2, d1, d2]).all(|c| is_digit(*c));
    century && year.len() == 2 && digits && [s, t].iter().all(|c| "-./".contains(**c))
}

/// At most 12, each once.
#[must_use]
pub fn of(text: &str) -> Vec<Value> {
    let text = Text {
        chars: text.chars().collect(),
    };
    let mut found: Vec<(&str, String)> = Vec::new();
    let mut add = |kind: &'static str, value: &str| {
        let entity = (kind, trim(value).to_string());
        if found.len() < MOST && !entity.1.is_empty() && !found.contains(&entity) {
            found.push(entity);
        }
    };
    for address in text.all(Text::address) {
        add("url", address.trim_end_matches(['.', ',', ';', ':']));
    }
    for mail in text.all(Text::mail) {
        add("email", &mail);
    }
    for color in text.all(Text::color) {
        add("color", &color.to_uppercase());
    }
    for path in text.all(Text::path) {
        add("path", &path);
    }
    for number in text.all(Text::phone) {
        let number = trim(&number);
        let digits = number.chars().filter(|c| is_digit(*c)).count();
        if (8..=15).contains(&digits) && !is_date(number) {
            add("phone", number);
        }
    }
    let entity = |(kind, value)| json!({"kind": kind, "value": value, "label": value});
    found.into_iter().map(entity).collect()
}
