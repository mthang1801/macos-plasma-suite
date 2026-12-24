//! The text of a notification, made into the markup that the Center shows, and
//! cutting it.
//!
//! Plasma hands a listener the text as the app sent it. Its own list, which the
//! Center has shown until now, reads it as XML and gives up where that is
//! broken: of `From: Alice <alice@example.com>` it shows `From: Alice`. Here
//! nothing is given up. What is a tag is one, everything else is text, so that
//! well formed markup reads the same as in Plasma's list and no text is lost.

/// Characters of a text that are stored.
const MAX_BODY: usize = 4096;
/// Bytes of a text that are looked at: far more than are stored.
pub(super) const MAX_READ: usize = 1 << 16;

/// The elements Plasma keeps and that can be closed. It also keeps `img`, but
/// images are not stored, and `br`, which is never open.
const KEPT: [&str; 7] = ["b", "i", "u", "a", "table", "tr", "td"];
/// Kept elements that are open at once; one more is dropped, what is in it
/// stays. It bounds the search for what a closing tag belongs to.
const MAX_OPEN: usize = 64;

/// The text of a message as it is stored.
pub fn body(raw: &str) -> String {
    stored(raw, sanitize)
}

/// The same for a text that Plasma's list holds: it is markup already, and its
/// line breaks and spaces stay as they are.
pub fn cleaned(markup: &str) -> String {
    stored(markup, write)
}

fn stored(raw: &str, shown: fn(&str) -> String) -> String {
    let read = prefix(raw, MAX_READ);
    let shown = shown(read);
    if read.len() == raw.len() {
        return cut_markup(&shown, MAX_BODY);
    }
    // Something is missing however little is shown.
    let mut start = markup_start(&shown, MAX_BODY - 1).to_string();
    if !start.ends_with('…') {
        start.push('…');
    }
    start
}

/// The start of `text`, at most `bytes` long.
pub(super) fn prefix(text: &str, bytes: usize) -> &str {
    let mut end = bytes.min(text.len());
    while !text.is_char_boundary(end) {
        end -= 1;
    }
    text.get(..end).unwrap_or_default()
}

/// A plain text, a title or a name, of at most `max` characters; a cut one ends
/// in `…`.
pub fn cut(text: &str, max: usize) -> String {
    if text.chars().nth(max).is_none() {
        return text.to_string();
    }
    let kept = text.chars().take(max.saturating_sub(1));
    kept.chain(['…']).collect()
}

/// The same for markup as [`sanitize`] writes it.
fn cut_markup(markup: &str, max: usize) -> String {
    if markup.chars().nth(max).is_none() {
        return markup.to_string();
    }
    format!("{}…", markup_start(markup, max.saturating_sub(1)))
}

/// At most `max` characters of the markup, not ending inside a tag or an
/// entity. A `<`, `>` or `&` of the text is written as an entity, so each one
/// that is there starts or ends something.
fn markup_start(markup: &str, max: usize) -> &str {
    let end = markup.char_indices().nth(max).map(|(at, _)| at);
    let mut start = markup
        .get(..end.unwrap_or(markup.len()))
        .unwrap_or_default();
    for (opens, closes) in [('<', '>'), ('&', ';')] {
        if let Some(at) = start.rfind(opens)
            && !start.get(at..).is_some_and(|rest| rest.contains(closes))
        {
            start = start.get(..at).unwrap_or_default();
        }
    }
    start
}

/// Trimmed, each line break a `<br/>`, other white space one space, and
/// line breaks that follow each other one.
fn flatten(raw: &str) -> String {
    let mut flat = String::with_capacity(raw.len());
    let mut space = false;
    for character in raw.trim().chars() {
        if character == '\n' {
            if std::mem::take(&mut space) {
                flat.push(' ');
            }
            flat.push_str("<br/>");
        } else if character.is_whitespace() {
            space = true;
        } else {
            if std::mem::take(&mut space) {
                flat.push(' ');
            }
            flat.push(character);
        }
    }

    let mut joined = String::with_capacity(flat.len());
    let mut rest = flat.as_str();
    while let Some(at) = rest.find('<') {
        let (before, mut after) = rest.split_at(at);
        joined.push_str(before);
        let mut breaks = false;
        while let Some(next) = line_break(after) {
            after = next;
            breaks = true;
        }
        if breaks {
            joined.push_str("<br/>");
            rest = after;
        } else {
            joined.push('<');
            rest = after.strip_prefix('<').unwrap_or_default();
        }
    }
    joined.push_str(rest);
    joined
}

/// What follows a line break at the start of `text`, and the space after it.
/// `<br />` is not one of them.
fn line_break(text: &str) -> Option<&str> {
    let after = match text.strip_prefix("<br/>") {
        Some(after) => after,
        // `<br>` may also be closed as XML has it.
        None => {
            let after = text.strip_prefix("<br>")?;
            let inside = after.strip_prefix(' ').unwrap_or(after);
            inside.strip_prefix("</br>").unwrap_or(after)
        }
    };
    Some(after.strip_prefix(' ').unwrap_or(after))
}

/// Whether XML 1.0 allows the character.
fn allowed(character: char) -> bool {
    matches!(character, '\t' | '\n' | '\r' | ' '..='\u{fffd}' | '\u{10000}'..)
}

/// The character a reference stands for, and what follows it. `text` starts
/// behind the `&`. `None`: the `&` is one of the text.
fn reference(text: &str) -> Option<(char, &str)> {
    const NAMED: [(&str, char); 5] = [
        ("amp;", '&'),
        ("lt;", '<'),
        ("gt;", '>'),
        ("quot;", '"'),
        ("apos;", '\''),
    ];
    for (name, character) in NAMED {
        if let Some(after) = text.strip_prefix(name) {
            return Some((character, after));
        }
    }
    let number = text.strip_prefix('#')?;
    let (radix, digits) = match number.strip_prefix('x') {
        Some(digits) => (16, digits),
        None => (10, number),
    };
    let (value, after) = split_while(digits, |c| c.is_digit(radix));
    let after = after.strip_prefix(';')?;
    let value = u32::from_str_radix(value, radix).ok()?;
    let character = char::from_u32(value).filter(|c| allowed(*c))?;
    Some((character, after))
}

/// `text` at the first character that `part` does not take.
fn split_while(text: &str, part: impl Fn(char) -> bool) -> (&str, &str) {
    let end = text.find(|c| !part(c)).unwrap_or(text.len());
    text.split_at(end)
}

fn unspaced(text: &str) -> &str {
    text.strip_prefix(' ').unwrap_or(text)
}

struct Tag<'a> {
    name: &'a str,
    /// `</name>`.
    closing: bool,
    /// `<name/>`.
    empty: bool,
    href: Option<String>,
}

/// The tag at the start of `text`, which begins behind the `<`, and what
/// follows it. `None`: it is not one, and the `<` is text.
fn tag(text: &str) -> Option<(Tag<'_>, &str)> {
    let (closing, text) = match text.strip_prefix('/') {
        Some(after) => (true, after),
        None => (false, text),
    };
    let (name, mut rest) = split_while(text, |c| c.is_ascii_alphanumeric());
    if !name.starts_with(|c: char| c.is_ascii_alphabetic()) {
        return None;
    }
    let mut found = Tag {
        name,
        closing,
        empty: false,
        href: None,
    };
    loop {
        // Line breaks and tabs are spaces or `<br/>` by now.
        let spaced = rest.starts_with(' ');
        rest = unspaced(rest);
        if let Some(behind) = rest.strip_prefix('>') {
            return Some((found, behind));
        }
        if closing {
            return None;
        }
        if let Some(behind) = rest.strip_prefix("/>") {
            found.empty = true;
            return Some((found, behind));
        }
        let (attribute, behind) = split_while(rest, |c| {
            c.is_ascii_alphanumeric() || matches!(c, '-' | '_' | ':' | '.')
        });
        if !spaced || !attribute.starts_with(|c: char| c.is_ascii_alphabetic() || c == '_') {
            return None;
        }
        let behind = unspaced(unspaced(behind).strip_prefix('=')?);
        let mut behind = behind.chars();
        let quote = behind.next().filter(|c| matches!(c, '"' | '\''))?;
        let (value, behind) = attribute_value(behind.as_str(), quote)?;
        if attribute == "href" {
            found.href.get_or_insert(value);
        }
        rest = behind;
    }
}

/// The value up to its closing quote, its references resolved, and what follows
/// the quote. `None`: there is no such quote, or a tag opens before it, so that
/// no `<` is read twice.
fn attribute_value(mut text: &str, quote: char) -> Option<(String, &str)> {
    let mut value = String::new();
    loop {
        let at = text.find([quote, '<', '&'])?;
        let (plain, from) = text.split_at(at);
        value.push_str(plain);
        let mut after = from.chars();
        let found = after.next()?;
        text = after.as_str();
        if found == quote {
            return Some((value, text));
        }
        if found == '<' && text.starts_with(|c: char| c.is_ascii_alphabetic() || c == '/') {
            return None;
        }
        match reference(text).filter(|_| found == '&') {
            Some((character, behind)) => {
                value.push(character);
                text = behind;
            }
            None => value.push(found),
        }
    }
}

/// As the XML writer escapes it.
fn escape(into: &mut String, text: &str, attribute: bool) {
    for character in text.chars().filter(|c| allowed(*c)) {
        match character {
            '&' => into.push_str("&amp;"),
            '<' => into.push_str("&lt;"),
            '>' => into.push_str("&gt;"),
            '"' => into.push_str("&quot;"),
            '\t' if attribute => into.push_str("&#9;"),
            '\n' if attribute => into.push_str("&#10;"),
            '\r' if attribute => into.push_str("&#13;"),
            _ => into.push(character),
        }
    }
}

/// The markup that is written out.
#[derive(Default)]
struct Writer<'a> {
    out: String,
    /// The kept elements that are open.
    open: Vec<&'a str>,
    /// Where the last start tag ends: closed right there, its element is empty.
    bare: usize,
}

impl<'a> Writer<'a> {
    fn tag(&mut self, tag: Tag<'a>) {
        if tag.closing {
            // With none of its name open it says nothing.
            if self.open.contains(&tag.name) {
                while self.close().is_some_and(|closed| closed != tag.name) {}
            }
        } else if tag.name == "br" {
            self.out.push_str("<br/>");
        } else if KEPT.contains(&tag.name) && self.open.len() < MAX_OPEN {
            // Every other element goes; what is in it stays.
            self.out.push('<');
            self.out.push_str(tag.name);
            if tag.name == "a" {
                self.out.push_str(" href=\"");
                escape(&mut self.out, &tag.href.unwrap_or_default(), true);
                self.out.push('"');
            }
            self.out.push('>');
            self.bare = self.out.len();
            self.open.push(tag.name);
            if tag.empty {
                self.close();
            }
        }
    }

    /// Ends the element that was opened last, and names it.
    fn close(&mut self) -> Option<&'a str> {
        let name = self.open.pop()?;
        if self.out.len() == self.bare {
            self.out.pop();
            self.out.push_str("/>");
        } else {
            self.out.push_str("</");
            self.out.push_str(name);
            self.out.push('>');
        }
        Some(name)
    }
}

/// The markup of `raw`: the tags of [`KEPT`] and `br`, and all of its text.
pub fn sanitize(raw: &str) -> String {
    write(&flatten(raw))
}

/// [`sanitize`] for a text whose line breaks and spaces are done.
fn write(flat: &str) -> String {
    let mut writer = Writer::default();
    let mut rest = flat;
    while let Some(at) = rest.find(['<', '&']) {
        let (text, from) = rest.split_at(at);
        escape(&mut writer.out, text, false);
        let (mark, after) = from.split_at(1);
        rest = after;
        if mark == "<"
            && let Some((found, behind)) = tag(after)
        {
            writer.tag(found);
            rest = behind;
        } else if mark == "&"
            && let Some((character, behind)) = reference(after)
        {
            escape(&mut writer.out, character.encode_utf8(&mut [0; 4]), false);
            rest = behind;
        } else {
            escape(&mut writer.out, mark, false);
        }
    }
    escape(&mut writer.out, rest, false);
    while writer.close().is_some() {}
    writer.out
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Where Plasma 6.7.6 cuts a text because it cannot read its markup: all of
    /// it is stored.
    const KEPT_WHOLE: &[(&str, &str)] = &[
        (
            "From: Alice <alice@example.com>\nMeet at 3",
            "From: Alice &lt;alice@example.com&gt;<br/>Meet at 3",
        ),
        ("if (a<b && c>d)", "if (a&lt;b &amp;&amp; c&gt;d)"),
        ("Build failed: &#foo", "Build failed: &amp;#foo"),
        ("<b && c>", "&lt;b &amp;&amp; c&gt;"),
        (r#"<b><img src="x"></b> tail"#, "<b/> tail"),
        ("<", "&lt;"),
        ("text<", "text&lt;"),
        (" ?<\n", "?&lt;"),
        (">>>1alt<", "&gt;&gt;&gt;1alt&lt;"),
        ("<<", "&lt;&lt;"),
        ("<<<<", "&lt;&lt;&lt;&lt;"),
        ("a<<b", "a&lt;&lt;b"),
        ("<< x", "&lt;&lt; x"),
        ("<<!--c--> after", "&lt;&lt;!--c--&gt; after"),
        ("x<<<b>z", "x&lt;&lt;<b>z</b>"),
        ("a <<= 2 and more", "a &lt;&lt;= 2 and more"),
        ("<<1 z", "&lt;&lt;1 z"),
        ("<b><<</b>y", "<b>&lt;&lt;</b>y"),
        ("q<</b>y", "q&lt;y"),
        (r#"<a href="<<1">t</a>z"#, r#"<a href="&lt;&lt;1">t</a>z"#),
        // A tag that opens inside a value: that value never ends.
        (r#"<a href="<b>t</b>"#, "&lt;a href=&quot;<b>t</b>"),
        ("<a href='x'>link</a>", r#"<a href="x">link</a>"#),
        (
            "pre <a href='x'>link</a> post",
            r#"pre <a href="x">link</a> post"#,
        ),
        ("<a href=u>noquote</a>", "&lt;a href=u&gt;noquote"),
        (
            r#"<a href="x" href="y">dup</a> t"#,
            r#"<a href="x">dup</a> t"#,
        ),
        ("<b x>y</b>", "&lt;b x&gt;y"),
        ("pre <b >x</b > post", "pre <b>x</b> post"),
        ("pre <b>x</b > post", "pre <b>x</b> post"),
        ("pre <x >y</x> post", "pre y post"),
        ("<b\n>x</b>", "&lt;b<br/>&gt;x"),
        ("a <x1> b", "a  b"),
        // A name is letters and digits.
        ("a <x-y> b</x-y>", "a &lt;x-y&gt; b&lt;/x-y&gt;"),
        ("<b:c>s</b:c> t", "&lt;b:c&gt;s&lt;/b:c&gt; t"),
        ("<3> you", "&lt;3&gt; you"),
        ("a<b", "a&lt;b"),
        ("a </", "a &lt;/"),
        ("a </ b> c", "a &lt;/ b&gt; c"),
        ("a </> b", "a &lt;/&gt; b"),
        ("a <b>1</b> <c", "a <b>1</b> &lt;c"),
        ("<b>x</b", "<b>x&lt;/b</b>"),
        ("<b><i>cross</b></i> tail", "<b><i>cross</i></b> tail"),
        (
            r#"<a href="x">a<b>b</a>c</b>"#,
            r#"<a href="x">a<b>b</b></a>c"#,
        ),
        ("text <b>bold</b> </i> after", "text <b>bold</b>  after"),
        ("</b>x", "x"),
        ("a</html>b", "ab"),
        ("a</br>b", "ab"),
        ("a<br/></br>b", "a<br/>b"),
        ("a<br /></br>b", "a<br/>b"),
        ("a\n</br>b", "a<br/>b"),
        ("a<br>x</br>b", "a<br/>xb"),
        ("a<br >b", "a<br/>b"),
        ("a<br/ >b", "a&lt;br/ &gt;b"),
        ("a &#; b", "a &amp;#; b"),
        ("pre &#X41; post", "pre &amp;#X41; post"),
        ("<b>k</b> pre &# post", "<b>k</b> pre &amp;# post"),
        ("&#x; b", "&amp;#x; b"),
        ("&#99999999; b", "&amp;#99999999; b"),
        ("&#0; b", "&amp;#0; b"),
        ("&#1; b", "&amp;#1; b"),
        // What XML has no place for goes alone.
        ("a\u{1}b", "ab"),
        ("a\u{ffff}b", "ab"),
    ];

    #[test]
    fn markup_that_is_broken_loses_no_text() {
        let wrong: Vec<String> = KEPT_WHOLE
            .iter()
            .filter(|(raw, shown)| sanitize(raw) != *shown)
            .map(|(raw, shown)| format!("{raw:?} -> {:?}, not {shown:?}", sanitize(raw)))
            .collect();
        assert!(wrong.is_empty(), "{}", wrong.join("\n"));
    }

    /// One "…", also when the text that was read is just long enough.
    #[test]
    fn a_body_ends_in_one_ellipsis() {
        for shown in [4094, 4095, 4096, 4097] {
            let raw = format!("{}{}y", "x".repeat(shown), " ".repeat(100_000));
            let text = body(&raw);
            assert_eq!(text.matches('…').count(), 1, "{shown}");
            let kept = shown.min(4095);
            assert_eq!(text, format!("{}…", "x".repeat(kept)), "{shown}");
        }
    }

    #[test]
    fn a_title_keeps_its_angle_brackets() {
        let title = format!("Alert <foo{}> end", "x".repeat(500));
        assert_eq!(cut(&title, 512), format!("Alert <foo{}>…", "x".repeat(500)));
        let title = format!("Alert <foo{}> end", "x".repeat(600));
        assert_eq!(cut(&title, 512), format!("Alert <foo{}…", "x".repeat(501)));
        assert_eq!(cut("AT&amp;T", 4), "AT&…");
    }

    /// What a message said, and what Plasma 6.7.6 made of it in the isolated
    /// session on 2026-12-23 (its `BodyRole`, without the `<html>` around it).
    /// The only difference: images are left out.
    const AS_PLASMA: &[(&str, &str)] = &[
        ("Hello", "Hello"),
        ("", ""),
        (" ", ""),
        ("a < b & c > d", "a &lt; b &amp; c &gt; d"),
        // A `<` with nothing behind it is dropped.
        // `<br />` with its space is an element like any other.
        ("a<br /><br />b", "a<br/><br/>b"),
        ("a<br/><br />b", "a<br/><br/>b"),
        ("a\n<br />b", "a<br/><br/>b"),
        ("a<br /> x", "a<br/> x"),
        ("a<br />  <br />b", "a<br/> <br/>b"),
        ("a<br><br><br />b", "a<br/><br/>b"),
        // Only `<br>` may be closed by `</br>`.
        ("a<br></br>b", "a<br/>b"),
        ("a<br> </br>b", "a<br/>b"),
        // A `<` of the text takes the next character with it: a `<` there has
        // to start a tag.
        ("<<b>x</b>y", "&lt;<b>x</b>y"),
        ("<<br>x", "&lt;<br/>x"),
        ("< <!--c--> after", "&lt; &lt;!--c--&gt; after"),
        ("<!<b>z</b>", "&lt;!<b>z</b>"),
        (
            "x <b>bold</b> <i>i</i> <u>u</u>",
            "x <b>bold</b> <i>i</i> <u>u</u>",
        ),
        (
            r#"<a href="x&amp;y">link</a>"#,
            r#"<a href="x&amp;y">link</a>"#,
        ),
        (r#"<a href="a&b">e</a> t"#, r#"<a href="a&amp;b">e</a> t"#),
        (r#"<a href="a>b">x</a>"#, r#"<a href="a&gt;b">x</a>"#),
        (r#"<a href="<">lt</a> t"#, r#"<a href="&lt;">lt</a> t"#),
        (
            r#"<a href="&bad;">e</a> t"#,
            r#"<a href="&amp;bad;">e</a> t"#,
        ),
        (r#"<a href="it's">s</a>"#, r#"<a href="it's">s</a>"#),
        (r#"<a title="t" href="u">x</a>"#, r#"<a href="u">x</a>"#),
        (r#"<a href = "u">x</a>"#, r#"<a href="u">x</a>"#),
        (
            r#"pre <a  href="u">z</a> post"#,
            r#"pre <a href="u">z</a> post"#,
        ),
        ("<a>x</a >", r#"<a href="">x</a>"#),
        // An apostrophe cannot quote an attribute: all from there on is gone.
        (r#"<b x="1">y</b>"#, "<b>y</b>"),
        // A space before `>` makes it a `>` of the text.
        // As does a digit, or anything but a letter, a quote or a slash.
        (r#"pre <x y="1">z</x> post"#, "pre z post"),
        ("<x>y</x> t", "y t"),
        ("<xml>s</xml> t", "s t"),
        ("<p>para1</p><p>para2</p>", "para1para2"),
        ("<div>d1</div><span>s</span>", "d1s"),
        ("<script>alert(1)</script> after", "alert(1) after"),
        (
            "<table><tr><td>c</td></tr></table>",
            "<table><tr><td>c</td></tr></table>",
        ),
        (r#"<b xml:lang="en">s</b>"#, "<b>s</b>"),
        ("I <3 you", "I &lt;3 you"),
        ("a <_x> b", "a &lt;_x&gt; b"),
        ("a <é> b", "a &lt;é&gt; b"),
        ("a <> b <- c <= d", "a &lt;&gt; b &lt;- c &lt;= d"),
        ("< br>a", "&lt; br&gt;a"),
        ("<<b>>x", "&lt;<b>&gt;x</b>"),
        ("a -> b => c", "a -&gt; b =&gt; c"),
        (">>", "&gt;&gt;"),
        ("a ]]> b", "a ]]&gt; b"),
        ("<!-- c --> t", "&lt;!-- c --&gt; t"),
        ("<![CDATA[x]]> t", "&lt;![CDATA[x]]&gt; t"),
        ("<?pi x?> t", "&lt;?pi x?&gt; t"),
        ("a <b> c", "a <b> c</b>"),
        (r#"<a href="x">unclosed"#, r#"<a href="x">unclosed</a>"#),
        ("x</b>", "x"),
        ("<b></b>", "<b/>"),
        ("<b><b></b> t", "<b><b/> t</b>"),
        // Line breaks.
        ("line1\nline2\n\n\n\nline5", "line1<br/>line2<br/>line5"),
        ("cr\r\nlf", "cr <br/>lf"),
        ("\nlead", "lead"),
        ("trail\n", "trail"),
        ("<br/>lead", "<br/>lead"),
        ("<br>\n", "<br/>"),
        ("<br/><br/><br/>", "<br/>"),
        ("<br/>\n\n<br/>x", "<br/>x"),
        ("a<br>b<br/>c<br />d<br\t/>e", "a<br/>b<br/>c<br/>d<br/>e"),
        ("a<br> <br>b", "a<br/>b"),
        ("a <br> b", "a <br/>b"),
        ("a<br></br><br></br>b", "a<br/>b"),
        ("a<br  />b", "a<br/>b"),
        ("a<BR/>b", "ab"),
        // White space.
        ("tab\there  double  space", "tab here double space"),
        ("  <b>  spaced  </b>  ", "<b> spaced </b>"),
        ("a\u{b}b\u{c}c\u{a0}d\u{2028}e\u{3000}f", "a b c d e f"),
        ("a\u{200b}b", "a\u{200b}b"),
        // References.
        ("&amp;lt;", "&amp;lt;"),
        ("&lt;tag&gt; &quot; &apos;", "&lt;tag&gt; &quot; '"),
        (
            "&nbsp; &copy; &bogus; & alone",
            "&amp;nbsp; &amp;copy; &amp;bogus; &amp; alone",
        ),
        (
            "&amp b &; c & amp; &AMP; x &lt y",
            "&amp;amp b &amp;; c &amp; amp; &amp;AMP; x &amp;lt y",
        ),
        ("pre &#8364; &#x41; post", "pre € A post"),
        ("a&#10;b", "a\nb"),
        ("&#38;amp; t", "&amp;amp; t"),
        // A broken number takes the whole run of text with it.
        // A character XML does not allow ends it.
        ("q \"d\" 's'", "q &quot;d&quot; 's'"),
        ("emoji 😀 Tiếng Việt", "emoji 😀 Tiếng Việt"),
    ];

    #[test]
    fn markup_becomes_what_plasma_shows() {
        let wrong: Vec<String> = AS_PLASMA
            .iter()
            .filter(|(raw, shown)| sanitize(raw) != *shown)
            .map(|(raw, shown)| format!("{raw:?} -> {:?}, not {shown:?}", sanitize(raw)))
            .collect();
        assert!(wrong.is_empty(), "{}", wrong.join("\n"));
    }

    /// Cleaned a second time, a line break would take the space after it and
    /// the line break that follows with it.
    #[test]
    fn what_plasma_has_cleaned_is_not_cleaned_again() {
        // As Plasma's list holds them, seen in the isolated session.
        let held = [
            "&amp; <br/> &gt; &amp;",
            "a<br/><br/>b",
            "'<br/>\n&gt; &quot;t",
        ];
        let wrong: Vec<String> = AS_PLASMA
            .iter()
            .map(|(_, shown)| *shown)
            .chain(held)
            .filter(|shown| cleaned(shown) != *shown)
            .map(|shown| format!("{shown:?} -> {:?}", cleaned(shown)))
            .collect();
        assert!(wrong.is_empty(), "{}", wrong.join("\n"));
        // Only its whitespace is left alone.
        assert_eq!(cleaned("<x>a</x><img src=\"p\"/> <b>b"), "a <b>b</b>");
        let long = "y".repeat(5000);
        assert_eq!(cleaned(&long), body(&long));
    }

    #[test]
    fn images_are_left_out_and_their_tags_still_count() {
        assert_eq!(sanitize(r#"<img alt="q" />z"#), "z");
        assert_eq!(sanitize(r#"<img src="/x.png" alt="logo"/> t"#), " t");
        // Never closed: the end tag of another element does not fit it.
        assert_eq!(sanitize(r#"<img src="x"> t"#), " t");
        assert_eq!(sanitize(r#"<b><img src="x"></b> t"#), "<b/> t");
    }

    #[test]
    fn a_very_long_text_takes_no_time_to_speak_of() {
        // Each of these makes a careless scan quadratic.
        let mismatched = "<b>".repeat(1 << 15) + &"</i>".repeat(1 << 15);
        let units = ["<a ", "&", "<br> ", "<b>", "</", "<x y=\"", "a\n"];
        let repeated = units.map(|unit| unit.repeat(1 << 16));
        for raw in repeated.iter().chain([&mismatched]) {
            let unit = raw.get(..8).unwrap();
            let start = std::time::Instant::now();
            let shown = sanitize(raw);
            assert!(
                start.elapsed().as_secs() < 2,
                "{unit:?}: {:?}",
                start.elapsed()
            );
            assert!(shown.len() <= 6 * raw.len() + 16, "{unit:?}");
        }
        assert_eq!(sanitize("x"), "x");
    }

    #[test]
    fn a_body_far_too_long_is_read_no_further_than_needed() {
        let start = std::time::Instant::now();
        for unit in ["x", "<a ", "&", "<b>"] {
            let shown = body(&unit.repeat(1 << 22));
            assert!(shown.chars().count() <= 4096, "{unit:?}");
        }
        assert!(start.elapsed().as_secs() < 3, "{:?}", start.elapsed());
        assert_eq!(body("a <b>x</b>"), "a <b>x</b>");
        assert_eq!(body(&"y".repeat(5000)), format!("{}…", "y".repeat(4095)));
        // Short once shown, but not all of it was read.
        let spaced = format!("a{}b", " ".repeat(100_000));
        assert_eq!(body(&spaced), "a…");
    }

    #[test]
    fn cut_keeps_what_fits() {
        assert_eq!(cut("", 512), "");
        assert_eq!(cut("abc", 3), "abc");
        let exact = "é".repeat(512);
        assert_eq!(cut(&exact, 512), exact);
    }

    #[test]
    fn cut_ends_in_an_ellipsis_on_a_character_boundary() {
        for max in [512, 4096] {
            let shown = cut(&"é".repeat(max + 100), max);
            assert_eq!(shown, format!("{}…", "é".repeat(max - 1)));
        }
        assert_eq!(cut("abcd", 3), "ab…");
    }

    #[test]
    fn a_cut_of_markup_never_ends_inside_a_tag_or_an_entity() {
        let x = |count| "x".repeat(count);
        let link = format!(r#"{}<a href="https://example.com/a">l</a>"#, x(500));
        assert_eq!(cut_markup(&link, 512), format!("{}…", x(500)));
        let end = format!("{}<b>y</b>{}", x(505), x(40));
        assert_eq!(cut_markup(&end, 512), format!("{}<b>y…", x(505)));
        for entity in ["&amp;", "&lt;", "&quot;", "&#8364;"] {
            for before in 508..511 {
                let text = format!("{}{entity}{}", x(before), x(40));
                let shown = cut_markup(&text, 512);
                let whole = format!("{}{entity}", x(before));
                let kept = if whole.chars().count() <= 511 {
                    let rest = 511 - whole.chars().count();
                    format!("{whole}{}…", x(rest))
                } else {
                    format!("{}…", x(before))
                };
                assert_eq!(shown, kept, "{entity} after {before}");
            }
        }
    }

    #[test]
    fn cut_leaves_a_plain_title_alone() {
        // Neither opens anything.
        for start in ["a < b ", "AT&T ", "x <3 "] {
            let title = format!("{start}{}", "c".repeat(600));
            let shown = cut(&title, 512);
            assert_eq!(shown.chars().count(), 512, "{start}");
            assert!(shown.starts_with(start), "{start}");
        }
    }
}
