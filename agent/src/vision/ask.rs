//! `ask`: a question to an AI about a part of the screen. `curl` sends it, and
//! learns the address and the key on its standard input.

use std::env;
use std::fmt::Write as _;
use std::fs::File;
use std::io::Write as _;
use std::net::Ipv6Addr;
use std::os::fd::AsRawFd;
use std::path::{Path, PathBuf};
use std::process;
use std::time::Duration;

use rustix::fs::{MemfdFlags, memfd_create};
use serde_json::{Map, Value, json};

use super::child::{self, Job};
use super::picture::{Picture, ReadError};
use super::{request, trim};
use crate::dock::run::{home, which};

const QUESTION: &str = "Explain what is shown in this screen region clearly and concisely.";
const NOBODY: &str = "No Vision AI provider configured. Set GEMINI_API_KEY / OPENAI_API_KEY, \
    add an API key in Visual Intelligence Settings, or run local Ollama (`ollama serve`).";
const OLLAMA: &str = "http://127.0.0.1:11434";
/// Of an answer, in bytes.
const LARGEST: usize = 4 << 20;
/// Of a picture that is sent, in pixels.
const LONGEST: usize = 1600;
/// Seconds after which a request ends, whatever still comes.
const LAST: u32 = 180;

/// What is asked, by the names that the widget uses.
struct Wish {
    prompt: String,
    picture: Option<String>,
    provider: String,
    key: String,
    address: String,
    model: String,
}

/// Who answered, and what.
type Answer = Result<(String, String), String>;

/// Runs `ask` with the fields of the request.
#[must_use]
pub fn run(curl: &Path, fields: &Map<String, Value>) -> Value {
    let field = |name: &str| request::field(fields, name);
    let prompt = field("prompt");
    let prompt = Some(trim(&prompt)).filter(|prompt| !prompt.is_empty());
    let prompt = prompt.unwrap_or(QUESTION);
    let seen = field("ocrText");
    let seen = trim(&seen);
    if is_sandbox() {
        return in_sandbox(prompt, seen);
    }
    let key = field("apiKey");
    let answer = picture_of(&field("image")).and_then(|picture| {
        let wish = Wish {
            prompt: if seen.is_empty() {
                prompt.to_string()
            } else {
                format!("{prompt}\n\n[Extracted OCR Text]:\n{seen}")
            },
            picture,
            provider: trim(&field("provider")).to_lowercase(),
            key: key.clone(),
            address: field("baseUrl"),
            model: field("model"),
        };
        ask(curl, &wish)
    });
    match answer {
        Ok((provider, text)) => json!({
            "ok": true,
            "action": "ask",
            "provider": provider,
            "answer": trim(&text),
        }),
        Err(error) => json!({"ok": false, "action": "ask", "error": without(&error, &key)}),
    }
}

/// A server may repeat the key in what it says about it.
fn without(text: &str, key: &str) -> String {
    if key.is_empty() {
        text.to_string()
    } else {
        text.replace(key, "…")
    }
}

fn is_sandbox() -> bool {
    let set = env::var("MACOS_GLASS_SANDBOX").unwrap_or_default();
    ["1", "true", "yes"].contains(&trim(&set).to_lowercase().as_str())
}

fn in_sandbox(prompt: &str, seen: &str) -> Value {
    let start: String = seen.chars().take(140).collect();
    let more = if start.len() < seen.len() { "…" } else { "" };
    let context = if seen.is_empty() {
        "Image inspected cleanly.".to_string()
    } else {
        format!("Context from OCR: \"{start}{more}\"")
    };
    let answer = format!(
        "[Sandbox Offline Visual AI Preview]\nPrompt: {prompt}\n{context}\n\
         Ready to connect Gemini, OpenAI, local Ollama Vision, or CLI (`gemini` / `claude`) \
         outside sandbox."
    );
    json!({"ok": true, "action": "ask", "sandbox": true, "provider": "sandbox", "answer": answer})
}

fn failed(message: impl std::fmt::Display) -> String {
    format!("Ask AI failed: {message}")
}

/// As PNG in base64, not too large. `None`: there is no such file.
fn picture_of(file: &str) -> Result<Option<String>, String> {
    let file = match file.strip_prefix("~/") {
        Some(rest) => home().join(rest),
        None => PathBuf::from(file),
    };
    if !file.is_file() {
        return Ok(None);
    }
    let picture = Picture::read(&file).map_err(|error| match error {
        ReadError::NotPng => failed("the picture is no PNG file"),
        ReadError::Bad(message) => failed(message),
    })?;
    let bytes = picture.rgb().fit(LONGEST).png().map_err(failed)?;
    Ok(Some(base64(&bytes)))
}

fn base64(bytes: &[u8]) -> String {
    const SIGNS: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut text = String::with_capacity(bytes.len().div_ceil(3) * 4);
    for three in bytes.chunks(3) {
        let byte = |place: usize| three.get(place).copied().map_or(0, usize::from);
        let bits = byte(0) << 16 | byte(1) << 8 | byte(2);
        for place in 0..4 {
            let sign = SIGNS.get(bits >> (18 - 6 * place) & 63);
            let sign = sign.filter(|_| place <= three.len());
            text.push(sign.map_or('=', |sign| char::from(*sign)));
        }
    }
    text
}

/// The first of them that is not empty.
fn first_of(own: &str, names: &[&str]) -> String {
    let set = names.iter().filter_map(|name| env::var(name).ok());
    let mut all = std::iter::once(own.to_string()).chain(set);
    all.find(|value| !value.is_empty()).unwrap_or_default()
}

fn or<'a>(text: &'a str, other: &'a str) -> &'a str {
    if text.is_empty() { other } else { text }
}

fn ask(curl: &Path, wish: &Wish) -> Answer {
    let gemini_key = first_of(&wish.key, &["GEMINI_API_KEY", "GOOGLE_API_KEY"]);
    let openai_key = first_of(&wish.key, &["OPENAI_API_KEY"]);
    let mut local = first_of(&wish.address, &["OLLAMA_HOST"]);
    if local.is_empty() {
        local = OLLAMA.to_string();
    } else if !local.contains("://") {
        // As Ollama itself allows it.
        let (host, path) = local.split_at(local.find('/').unwrap_or(local.len()));
        let host = if host.parse::<Ipv6Addr>().is_ok() {
            format!("[{host}]")
        } else {
            host.trim_end_matches(':').to_string()
        };
        let port = host.rsplit_once(':').map_or("", |(_, port)| port);
        let has_port = !port.is_empty() && port.bytes().all(|sign| sign.is_ascii_digit());
        let port = if has_port { "" } else { ":11434" };
        local = format!("http://{host}{port}{path}");
    }
    let local = local.trim_end_matches('/');

    let provider = match or(&wish.provider, "auto") {
        "auto" if !gemini_key.is_empty() => "gemini",
        "auto" if !openai_key.is_empty() => "openai",
        "auto" if is_running(curl, local) => "ollama",
        "auto" if which("gemini").is_some() => "cli_gemini",
        "auto" if which("claude").is_some() => "cli_claude",
        "auto" => return Err(NOBODY.to_string()),
        other => other,
    };
    let send = |address: &str, key: Option<&str>, secret: &str, body: &Value, silence: u32| {
        let question = Question {
            address,
            key,
            secret,
            body,
            silence,
        };
        post(curl, &question)
    };
    let text_in = |answer: &Value, place: &str| {
        let text = answer.pointer(place).and_then(Value::as_str);
        let text = text.ok_or_else(|| failed("there is no text in the answer"))?;
        Ok::<_, String>(text.to_string())
    };
    match provider {
        "gemini" => {
            if gemini_key.is_empty() {
                return Err("Missing GEMINI_API_KEY".to_string());
            }
            let model = or(&wish.model, "gemini-2.5-flash");
            let address = format!(
                "https://generativelanguage.googleapis.com/v1beta/models/{model}:generateContent?key={gemini_key}"
            );
            let mut parts = vec![json!({"text": wish.prompt})];
            if let Some(picture) = &wish.picture {
                parts.push(json!({"inline_data": {"mime_type": "image/png", "data": picture}}));
            }
            let body = json!({"contents": [{"parts": parts}]});
            let answer = send(&address, None, &gemini_key, &body, 25)?;
            let text = text_in(&answer, "/candidates/0/content/parts/0/text")?;
            Ok((format!("gemini ({model})"), text))
        }
        "openai" => {
            if openai_key.is_empty() {
                return Err("Missing OPENAI_API_KEY".to_string());
            }
            let model = or(&wish.model, "gpt-4o-mini");
            let address = or(&wish.address, "https://api.openai.com/v1");
            let address = format!("{}/chat/completions", address.trim_end_matches('/'));
            let mut content = vec![json!({"type": "text", "text": wish.prompt})];
            if let Some(picture) = &wish.picture {
                let address = format!("data:image/png;base64,{picture}");
                content.push(json!({"type": "image_url", "image_url": {"url": address}}));
            }
            let body = json!({
                "model": model,
                "messages": [{"role": "user", "content": content}],
                "max_tokens": 900,
            });
            let answer = send(&address, Some(&openai_key), &openai_key, &body, 25)?;
            let text = text_in(&answer, "/choices/0/message/content")?;
            Ok((format!("openai ({model})"), text))
        }
        "ollama" => {
            let model = or(&wish.model, "llama3.2-vision");
            let mut body = json!({"model": model, "prompt": wish.prompt, "stream": false});
            if let (Some(picture), Some(body)) = (&wish.picture, body.as_object_mut()) {
                body.insert("images".to_string(), json!([picture]));
            }
            let answer = send(&format!("{local}/api/generate"), None, "", &body, 35)?;
            let text = text_in(&answer, "/response").unwrap_or_default();
            Ok((format!("ollama ({model})"), text))
        }
        "cli_gemini" => ask_program("gemini", &[], &wish.prompt),
        "cli_claude" => ask_program("claude", &["-p"], &wish.prompt),
        other => Err(format!("Unknown AI provider: {other}")),
    }
}

/// Both read the question on their standard input.
fn ask_program(name: &str, arguments: &[&str], prompt: &str) -> Answer {
    let program = which(name).ok_or_else(|| format!("{name} CLI not found"))?;
    let ended = child::run(Job {
        program: &program,
        arguments,
        input: Some(prompt.into()),
        limit: Duration::from_secs(28),
        largest_output: LARGEST,
    })
    .map_err(failed)?;
    let [output, errors] =
        [&ended.output, &ended.errors].map(|bytes| String::from_utf8_lossy(bytes).into_owned());
    let said = or(trim(&output), trim(&errors)).to_string();
    match ended.code {
        Some(0) if !said.is_empty() => Ok((name.to_string(), said)),
        _ if !said.is_empty() => Err(said),
        Some(code) => Err(format!("{name} exited with status {code}")),
        None => Err(format!("{name} was stopped")),
    }
}

/// What is sent to a server.
pub struct Question<'a> {
    pub address: &'a str,
    /// For the header.
    pub key: Option<&'a str>,
    /// The key, wherever it is sent; it is taken out of what the server says.
    pub secret: &'a str,
    pub body: &'a Value,
    /// The seconds without any data after which it is given up. About 6 more
    /// after a body was sent, since `curl` takes the mean speed of that time.
    pub silence: u32,
}

/// The body as a file without a name, in memory: nothing of it stays, however
/// this program ends. `curl` opens it through `/proc`, as only this user can.
fn body_file(body: &Value) -> std::io::Result<File> {
    let mut file = File::from(memfd_create("ask", MemfdFlags::CLOEXEC)?);
    file.write_all(body.to_string().as_bytes())?;
    Ok(file)
}

/// A line of `curl`'s configuration. `None`: with a line break or the like,
/// which has no place in an address or a key.
fn option(name: &str, value: &str) -> Option<String> {
    if value.contains(char::is_control) {
        return None;
    }
    let value = value.replace('\\', "\\\\").replace('"', "\\\"");
    Some(format!("{name} = \"{value}\"\n"))
}

/// The code and the page that `curl` gets with `options`.
fn fetch(curl: &Path, options: &str, limit: u32) -> Result<(u16, Vec<u8>), String> {
    let ended = child::run(Job {
        program: curl,
        // First of all: not what the user's `.curlrc` says.
        arguments: &["-q", "--config", "-"],
        input: Some(options.into()),
        limit: Duration::from_secs(limit.into()),
        // With a little more for the last line.
        largest_output: LARGEST + 16,
    })?;
    if ended.code != Some(0) {
        let said = String::from_utf8_lossy(&ended.errors);
        // `curl: (7) Failed to connect …`
        let said = said.lines().next().unwrap_or_default();
        let said = said.split_once(") ").map_or(said, |(_, said)| said);
        return Err(or(trim(said), "curl was stopped").to_string());
    }
    let mut page = ended.output;
    let end = page.iter().rposition(|byte| *byte == b'\n');
    let code = page.split_off(end.ok_or("no status")?);
    let code = String::from_utf8_lossy(&code).trim().parse();
    Ok((code.map_err(|_| "no status")?, page))
}

/// The answer of a server, which is JSON. The error is for the user.
pub fn post(curl: &Path, question: &Question) -> Result<Value, String> {
    let odd = || failed("the address, the model or the key has a sign that cannot be in it");
    let mut options = option("url", question.address).ok_or_else(odd)?;
    if let Some(key) = question.key {
        let header = format!("Authorization: Bearer {key}");
        options += &option("header", &header).ok_or_else(odd)?;
    }
    let body = body_file(question.body).map_err(failed)?;
    let file = format!("@/proc/{}/fd/{}", process::id(), body.as_raw_fd());
    options += &option("data-binary", &file).ok_or_else(odd)?;
    let silence = question.silence;
    // `Expect:` would wait for a second when a body is large.
    let _ = write!(
        options,
        "header = \"Content-Type: application/json\"\n\
         header = \"Expect:\"\n\
         proto = \"=http,https\"\n\
         proto-default = \"https\"\n\
         globoff\n\
         silent\n\
         show-error\n\
         connect-timeout = {silence}\n\
         speed-limit = 1\n\
         speed-time = {silence}\n\
         max-time = {LAST}\n\
         max-filesize = {LARGEST}\n\
         write-out = \"\\n%{{http_code}}\"\n"
    );
    let (code, page) = fetch(curl, &options, LAST + 5).map_err(|message| {
        let tells = message.contains(question.address)
            || (!question.secret.is_empty() && message.contains(question.secret));
        failed(if tells {
            "the server could not be asked"
        } else {
            &message
        })
    })?;
    let page = String::from_utf8_lossy(&page);
    if !(200..300).contains(&code) {
        // All of the key goes before the text is cut.
        let said = without(&page, question.secret);
        let said: String = said.chars().take(260).collect();
        return Err(format!("API HTTP {code}: {said}"));
    }
    serde_json::from_str(&request::whole_signs(&page)).map_err(|_| failed("the answer is no JSON"))
}

/// Whether Ollama answers there, at once.
fn is_running(curl: &Path, address: &str) -> bool {
    let Some(address) = option("url", &format!("{address}/api/tags")) else {
        return false;
    };
    let options = format!(
        "{address}proto = \"=http,https\"\ngloboff\nsilent\noutput = \"/dev/null\"\n\
         connect-timeout = 0.45\nmax-time = 0.9\nwrite-out = \"\\n%{{http_code}}\"\n"
    );
    fetch(curl, &options, 2).is_ok_and(|(code, _)| code == 200)
}
