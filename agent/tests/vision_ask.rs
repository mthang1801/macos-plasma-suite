//! `vision ask` against `vi_engine.py`, with servers on 127.0.0.1 and stubs.

#![allow(clippy::unwrap_used, clippy::expect_used, clippy::indexing_slicing)]

mod common;

use std::collections::BTreeMap;
use std::fs;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::{TcpListener, TcpStream};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

use common::helpers::{Did, Home};
use common::session::Process;
use macosglass_agent::vision::ask::{Question, post};
use serde_json::{Value, json};

const KEY: &str = "SECRET-key";
const PROMPT: &str = "SECRET \"question\"; $(false) %41 \\ é 🙂\nsecond line";
const SEEN: &str = " SECRET = seen, b\n[General]\nrequest=x ";

#[derive(Clone, Debug, PartialEq)]
struct Asked {
    /// `POST /path`
    what: String,
    headers: BTreeMap<String, String>,
    body: Vec<u8>,
}

/// Answers all requests alike, and remembers them.
struct Server {
    address: String,
    asked: Arc<Mutex<Vec<Asked>>>,
}

fn read(stream: &TcpStream) -> Option<Asked> {
    let mut lines = BufReader::new(stream);
    let mut line = String::new();
    lines.read_line(&mut line).ok()?;
    let what = line.rsplit_once(' ')?.0.to_string();
    let mut headers = BTreeMap::new();
    loop {
        line.clear();
        lines.read_line(&mut line).ok()?;
        let Some((name, value)) = line.trim_end().split_once(": ") else {
            break;
        };
        headers.insert(name.to_lowercase(), value.to_string());
    }
    let length = headers
        .get("content-length")
        .map_or(0, |n| n.parse().unwrap());
    let mut body = vec![0; length];
    lines.read_exact(&mut body).ok()?;
    Some(Asked {
        what,
        headers,
        body,
    })
}

impl Server {
    fn start(answer: impl Into<Vec<u8>>) -> Self {
        let answer = answer.into();
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let address = format!("http://{}", listener.local_addr().unwrap());
        let asked = Arc::new(Mutex::new(Vec::new()));
        let all = asked.clone();
        thread::spawn(move || {
            for mut stream in listener.incoming().flatten() {
                if let Some(asked) = read(&stream) {
                    all.lock().unwrap().push(asked);
                    let _ = stream.write_all(&answer);
                }
            }
        });
        Self { address, asked }
    }

    fn with(status: &str, body: &str) -> Self {
        let length = body.len();
        Self::start(format!(
            "HTTP/1.1 {status}\r\nContent-Length: {length}\r\nConnection: close\r\n\r\n{body}"
        ))
    }

    fn json(answer: &Value) -> Self {
        Self::with("200 OK", &answer.to_string())
    }

    fn asked(&self) -> Vec<Asked> {
        std::mem::take(&mut self.asked.lock().unwrap())
    }
}

/// Writes down how it was started and what it was told, and is `curl` then.
/// The fixed address of Gemini becomes that in the file `server`.
const CURL: &str = r#"#!/bin/sh
PATH=/usr/bin
root=${0%/bin/*}
{ echo "$@"; tr '\0' '\n' < /proc/$$/environ; } >> "$root/seen"
config=$(cat)
printf '%s\n' "$config" >> "$root/config"
file=$(printf '%s' "$config" | sed -n 's/^data-binary = "@\(.*\)"$/\1/p')
[ -z "$file" ] || stat -L -c '%h %n' "$file" >> "$root/files"
/usr/bin/grep -rl "SECRE[T]" "$root/run" >> "$root/files"
if [ -f "$root/server" ]; then
    config=$(printf '%s' "$config" | sed "s|https://generativelanguage.googleapis.com|$(cat "$root/server")|")
fi
printf '%s\n' "$config" | /usr/bin/curl "$@"
"#;

const PYTHON: &str = r#"
import os, sys
sys.path.insert(0, sys.argv[1])
import vi_engine
post = vi_engine._http_json_post
google = "https://generativelanguage.googleapis.com"
vi_engine._http_json_post = lambda url, *more, **named: post(url.replace(google, os.environ["SERVER"]), *more, **named)
sys.exit(vi_engine.main(sys.argv[1:]))
"#;

fn room() -> Home {
    let home = Home::new();
    fs::create_dir_all(home.path("run")).unwrap();
    home.program("curl", CURL);
    home
}

fn ours(home: &Home, fields: &Value) -> Did {
    let request = home.request(fields);
    home.agent(&["vision", "ask", "--request-file", &request])
}

fn error_of(home: &Home, fields: &Value) -> String {
    let did = ours(home, fields);
    assert_eq!((did.code, &did.answer["ok"]), (Some(0), &json!(false)));
    let error = did.answer["error"].as_str().unwrap().to_string();
    assert!(!error.contains("SECRET"), "{error}");
    error
}

fn draw(home: &Home, script: &str) -> String {
    let script = format!("import random, sys\nd = sys.argv[1]\nfrom PIL import Image\n{script}");
    let done = Command::new("/usr/bin/python3")
        .args(["-I", "-c", &script, home.root()])
        .status();
    assert!(done.unwrap().success());
    home.path("p.png").to_str().unwrap().to_string()
}

/// The body, with size and pixels in the place of a picture.
fn body(asked: &Asked) -> Value {
    const SCRIPT: &str = r"
import base64, hashlib, io, json, sys
from PIL import Image
def picture(text):
    im = Image.open(io.BytesIO(base64.b64decode(text, validate=True)))
    return [im.format, im.mode, im.size, hashlib.sha256(im.tobytes()).hexdigest()]
def walk(v, name=''):
    if isinstance(v, dict): return {k: walk(x, k) for k, x in v.items()}
    if isinstance(v, list): return [walk(x, name) for x in v]
    if name in ('data', 'images'): return picture(v)
    if name == 'url' and v.startswith('data:image/png;base64,'): return picture(v[22:])
    return v
print(json.dumps(walk(json.load(sys.stdin.buffer))))
";
    let mut child = Command::new("/usr/bin/python3")
        .args(["-I", "-c", SCRIPT])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    child.stdin.take().unwrap().write_all(&asked.body).unwrap();
    serde_json::from_slice(&child.wait_with_output().unwrap().stdout).unwrap()
}

fn openai(text: &str) -> Value {
    json!({"choices": [{"message": {"content": text}}]})
}

fn gemini(text: &str) -> Value {
    json!({"candidates": [{"content": {"parts": [{"text": text}]}}]})
}

#[test]
fn gemini_openai_ollama_as_python() {
    let mut home = room();
    let code =
        Path::new(env!("CARGO_MANIFEST_DIR")).join("../plasmoids/visualintelligence/contents/code");
    let picture = draw(
        &home,
        "Image.frombytes('RGBA', (90, 70), random.randbytes(25200)).save(d + '/p.png')",
    );
    for (provider, answer) in [
        ("gemini", gemini(" an answer é\n")),
        (" OpenAI ", openai(" an answer é\n")),
        ("ollama", json!({"response": " an answer é\n"})),
        ("ollama", json!({})),
    ] {
        let server = Server::json(&answer);
        fs::write(home.path("server"), &server.address).unwrap();
        home.env.insert("SERVER", server.address.clone());
        for more in [
            json!({}),
            json!({"prompt": "", "ocrText": "", "image": "/nonexistent.png"}),
            json!({"model": "other-1", "baseUrl": format!("{}/v1//", server.address)}),
        ] {
            let mut fields = json!({"prompt": PROMPT, "ocrText": SEEN, "image": picture,
                "provider": provider, "apiKey": KEY, "baseUrl": server.address});
            for (name, value) in more.as_object().unwrap() {
                fields[name] = value.clone();
            }
            let request = home.request(&fields);
            let code = code.to_str().unwrap();
            // The first argument stands for the name of the script.
            let theirs = home.python_code(PYTHON, &[code, "ask", "--request-file", &request]);
            assert_eq!(theirs.answer["ok"], true, "{theirs:?}");
            let their = server.asked();
            assert_eq!(ours(&home, &fields), theirs);
            let our = server.asked();
            assert_eq!((our.len(), their.len()), (1, 1));
            assert_eq!(our[0].what, their[0].what);
            for name in ["authorization", "content-type"] {
                assert_eq!(our[0].headers.get(name), their[0].headers.get(name));
            }
            assert_eq!(body(&our[0]), body(&their[0]));
        }
    }
}

#[test]
fn choice_of_the_provider() {
    let mut home = room();
    let local = Server::json(&json!({"response": "local"}));
    let google = Server::json(&gemini("google"));
    let open = Server::json(&openai("open"));
    fs::write(home.path("server"), &google.address).unwrap();
    // Nobody listens there.
    let nobody = TcpListener::bind("127.0.0.1:0")
        .unwrap()
        .local_addr()
        .unwrap();
    home.env.insert("OLLAMA_HOST", format!("http://{nobody}"));
    let ask = |home: &Home, fields: Value| {
        let did = ours(home, &fields);
        assert_eq!(did.answer["ok"], true, "{did:?}");
        did.answer["provider"].as_str().unwrap().to_string()
    };

    let error = error_of(&home, &json!({}));
    assert!(
        error.starts_with("No Vision AI provider configured. "),
        "{error}"
    );
    home.program("claude", "#!/bin/sh\necho hello\n");
    assert_eq!(ask(&home, json!({"provider": "auto"})), "claude");
    home.program("gemini", "#!/bin/sh\necho hello\n");
    assert_eq!(ask(&home, json!({"provider": ""})), "gemini");
    // Also without `http://`.
    for address in [local.address.as_str(), &local.address[7..]] {
        home.env.insert("OLLAMA_HOST", address.to_string());
        assert_eq!(ask(&home, json!({})), "ollama (llama3.2-vision)");
        let asked: Vec<_> = local.asked().into_iter().map(|asked| asked.what).collect();
        assert_eq!(asked, ["GET /api/tags", "POST /api/generate"]);
    }
    // Its usual port, as Ollama itself takes it.
    let other = Home::new();
    other.program(
        "curl",
        "#!/bin/sh\n/usr/bin/grep '^url' > \"${0%/bin/*}/url\"\nexit 7\n",
    );
    for (address, asked) in [
        ("127.0.0.1", "http://127.0.0.1:11434"),
        ("[::1]", "http://[::1]:11434"),
        ("::1", "http://[::1]:11434"),
        ("localhost:", "http://localhost:11434"),
        ("box/a:b", "http://box:11434/a:b"),
        ("box:1234", "http://box:1234"),
        ("[::1]:1234", "http://[::1]:1234"),
        ("https://box", "https://box"),
    ] {
        error_of(&other, &json!({"provider": "ollama", "baseUrl": address}));
        let url = fs::read_to_string(other.path("url")).unwrap();
        assert_eq!(url, format!("url = \"{asked}/api/generate\"\n"));
    }
    home.env.insert("OPENAI_API_KEY", "o".to_string());
    let fields = json!({"baseUrl": open.address});
    assert_eq!(ask(&home, fields), "openai (gpt-4o-mini)");
    home.env.insert("GOOGLE_API_KEY", "second".to_string());
    assert_eq!(ask(&home, json!({})), "gemini (gemini-2.5-flash)");
    home.env.insert("GEMINI_API_KEY", "first".to_string());
    ask(&home, json!({}));
    let keys: Vec<_> = google.asked().into_iter().map(|asked| asked.what).collect();
    assert!(keys[0].ends_with("?key=second") && keys[1].ends_with("?key=first"));

    assert_eq!(
        error_of(&home, &json!({"provider": "strange"})),
        "Unknown AI provider: strange"
    );
}

#[test]
fn keys_of_the_settings_win() {
    let mut home = room();
    for name in ["OPENAI_API_KEY", "GEMINI_API_KEY", "GOOGLE_API_KEY"] {
        home.env.insert(name, "other".to_string());
    }
    let server = Server::json(&openai("x"));
    let fields = json!({"provider": "openai", "apiKey": KEY, "baseUrl": server.address});
    assert_eq!(ours(&home, &fields).answer["ok"], true);
    assert_eq!(
        server.asked()[0].headers["authorization"],
        format!("Bearer {KEY}")
    );
    let home = room();
    for (provider, name) in [("openai", "OPENAI"), ("gemini", "GEMINI")] {
        let error = error_of(&home, &json!({"provider": provider}));
        assert_eq!(error, format!("Missing {name}_API_KEY"));
    }
}

#[test]
fn programs_get_the_prompt_on_standard_input() {
    let home = room();
    for (provider, name, argument) in [("cli_claude", "claude", "-p"), ("cli_gemini", "gemini", "")]
    {
        let fields =
            json!({"provider": provider, "prompt": PROMPT, "ocrText": SEEN, "apiKey": KEY});
        assert_eq!(error_of(&home, &fields), format!("{name} CLI not found"));
        home.program(
            name,
            "#!/bin/sh\nPATH=/usr/bin\nroot=${0%/bin/*}\necho \"$*\" > \"$root/arguments\"\ncat > \"$root/told\"\necho ' hello '\n",
        );
        let did = ours(&home, &fields);
        assert_eq!(
            did.answer,
            json!({"ok": true, "action": "ask", "provider": name, "answer": "hello"})
        );
        assert_eq!(
            fs::read_to_string(home.path("arguments")).unwrap().trim(),
            argument
        );
        let told = fs::read_to_string(home.path("told")).unwrap();
        assert_eq!(
            told,
            format!("{PROMPT}\n\n[Extracted OCR Text]:\n{}", SEEN.trim())
        );
        home.program(name, "#!/bin/sh\necho no quota >&2\nexit 7\n");
        assert_eq!(error_of(&home, &fields), "no quota");
        home.program(name, "#!/bin/sh\nexit 7\n");
        assert_eq!(
            error_of(&home, &fields),
            format!("{name} exited with status 7")
        );
        // As Python: what it says to nobody is an answer when all went well.
        home.program(name, "#!/bin/sh\necho hello >&2\n");
        assert_eq!(ours(&home, &fields).answer["answer"], "hello");
    }
}

#[test]
fn an_error_of_the_server() {
    let home = room();
    let ask = |server: &Server| {
        error_of(
            &home,
            &json!({"provider": "openai", "apiKey": KEY, "baseUrl": server.address}),
        )
    };
    let server = Server::with("429 Too Many", &"é".repeat(999));
    assert_eq!(ask(&server), format!("API HTTP 429: {}", "é".repeat(260)));
    // It may repeat the key.
    let server = Server::with("401 No", &format!("wrong key: {KEY}!"));
    assert_eq!(ask(&server), "API HTTP 401: wrong key: …!");
    // Also Gemini's, which is in the address, and where the text is cut.
    let server = Server::with("403 No", &format!("{}{KEY}", "x".repeat(255)));
    fs::write(home.path("server"), &server.address).unwrap();
    let error = error_of(&home, &json!({"provider": "gemini", "apiKey": KEY}));
    assert_eq!(error, format!("API HTTP 403: {}…", "x".repeat(255)));
    // Not followed.
    let other = Server::json(&openai("x"));
    let server = Server::start(format!(
        "HTTP/1.1 302 Found\r\nLocation: {}/\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
        other.address
    ));
    assert_eq!(ask(&server), "API HTTP 302: ");
    assert_eq!(other.asked(), []);
    // Nobody is there.
    let nobody = TcpListener::bind("127.0.0.1:0")
        .unwrap()
        .local_addr()
        .unwrap();
    let fields =
        json!({"provider": "openai", "apiKey": KEY, "baseUrl": format!("http://{nobody}")});
    let error = error_of(&home, &fields);
    assert!(
        error.starts_with("Ask AI failed: Failed to connect to 127.0.0.1"),
        "{error}"
    );
}

#[test]
fn an_odd_answer() {
    let home = room();
    for text in [
        "",
        "no JSON",
        "[]",
        "{\"choices\": []}",
        "{\"choices\": [{\"message\": {\"content\": null}}]}",
    ] {
        let server = Server::with("200 OK", text);
        let fields = json!({"provider": "openai", "apiKey": KEY, "baseUrl": server.address});
        let error = error_of(&home, &fields);
        assert!(error.starts_with("Ask AI failed: "), "{error}");
    }
    // Half an emoji, and bytes that are no text.
    let text = b"{\"response\": \"a \\ud83d b \xff\"}";
    let mut answer =
        format!("HTTP/1.0 200 OK\r\nContent-Length: {}\r\n\r\n", text.len()).into_bytes();
    answer.extend(text);
    let server = Server::start(answer);
    let did = ours(
        &home,
        &json!({"provider": "ollama", "baseUrl": server.address}),
    );
    assert_eq!(did.answer["answer"], "a \u{fffd} b \u{fffd}");
}

#[test]
fn an_answer_too_long() {
    let home = room();
    let long = openai(&"x".repeat(5 << 20)).to_string();
    let told = Server::with("200 OK", &long);
    let untold = Server::start(format!("HTTP/1.0 200 OK\r\n\r\n{long}"));
    for server in [told, untold] {
        let fields = json!({"provider": "openai", "apiKey": KEY, "baseUrl": server.address});
        let error = error_of(&home, &fields);
        assert!(
            error.starts_with("Ask AI failed: ") && error.len() < 200,
            "{error}"
        );
    }
}

/// Takes no connection: its queue is full.
const FULL: &str = r"
import socket, time
s = socket.socket(); s.bind(('127.0.0.1', 0)); s.listen(0)
others = [socket.socket() for _ in range(4)]
for o in others:
    o.setblocking(False); o.connect_ex(s.getsockname())
time.sleep(0.2)
print(s.getsockname()[1], flush=True)
time.sleep(60)
";

#[test]
fn a_server_that_hangs() {
    let silent = TcpListener::bind("127.0.0.1:0").unwrap();
    let mut full = Process(
        Command::new("/usr/bin/python3")
            .args(["-I", "-c", FULL])
            .stdout(Stdio::piped())
            .spawn()
            .unwrap(),
    );
    let mut port = String::new();
    let output = full.0.stdout.take().unwrap();
    BufReader::new(output).read_line(&mut port).unwrap();
    let body = json!({"SECRET": 1});
    for address in [
        format!("http://{}", silent.local_addr().unwrap()),
        format!("http://127.0.0.1:{}", port.trim()),
    ] {
        let start = Instant::now();
        let question = Question {
            address: &address,
            key: None,
            secret: "",
            body: &body,
            silence: 2,
        };
        let error = post(Path::new("/usr/bin/curl"), &question).unwrap_err();
        let passed = start.elapsed();
        assert!(
            passed > Duration::from_millis(900) && passed < Duration::from_secs(12),
            "{passed:?}"
        );
        assert!(!error.contains("SECRET"), "{error}");
    }
}

#[test]
fn large_bodies_and_pictures() {
    let home = room();
    let server = Server::json(&json!({"response": "x"}));
    let picture = draw(
        &home,
        "Image.frombytes('RGB', (2000, 1000), random.randbytes(6000000)).save(d + '/p.png')",
    );
    let fields = json!({"provider": "ollama", "baseUrl": server.address, "image": picture});
    assert_eq!(ours(&home, &fields).answer["ok"], true);
    let asked = server.asked().remove(0);
    assert!(asked.body.len() > 1 << 20);
    assert_eq!(asked.headers.get("expect"), None);
    assert_eq!(body(&asked)["images"][0][2], json!([1600, 800]));

    fs::write(&picture, "no picture").unwrap();
    assert!(error_of(&home, &fields).starts_with("Ask AI failed: "));
    assert_eq!(server.asked(), []);
}

#[test]
fn an_address_cannot_add_options() {
    let home = room();
    let server = Server::json(&openai("x"));
    let secret = home.path("made");
    let made = secret.to_str().unwrap();
    // Refused before anybody is asked.
    for (name, value) in [
        ("baseUrl", format!("{}\noutput = {made}", server.address)),
        ("apiKey", format!("{KEY}\r\nX-Other: 1")),
        ("apiKey", format!("{KEY}\noutput = {made}")),
    ] {
        let mut fields = json!({"provider": "openai", "apiKey": KEY, "baseUrl": server.address});
        fields[name] = value.into();
        let error = error_of(&home, &fields);
        assert!(error.starts_with("Ask AI failed: "), "{error}");
        assert_eq!(server.asked(), []);
    }
    // The model is a part of Gemini's address.
    let model = format!("x\noutput = {made}");
    let fields = json!({"provider": "gemini", "apiKey": KEY, "model": model});
    assert!(error_of(&home, &fields).starts_with("Ask AI failed: "));
    assert!(!home.path("config").exists());
    // Only signs.
    let key = format!("{KEY}\" \\n\\\" '%{{x}}");
    let fields = json!({"provider": "openai", "apiKey": key, "baseUrl": server.address});
    assert_eq!(ours(&home, &fields).answer["ok"], true);
    assert_eq!(
        server.asked()[0].headers["authorization"],
        format!("Bearer {key}")
    );
    for path in ["/[1-3]", "/{a,b}", "/[", "/a\\b"] {
        let fields = json!({"provider": "openai", "apiKey": KEY, "baseUrl": format!("{}{path}", server.address)});
        assert_eq!(ours(&home, &fields).answer["ok"], true, "{path}");
        let asked = server.asked();
        assert_eq!(asked.len(), 1, "{path}");
        assert_eq!(asked[0].what, format!("POST {path}/chat/completions"));
    }
    let quote = json!({"provider": "openai", "apiKey": KEY, "baseUrl": format!("{}/\" -o {made}", server.address)});
    ours(&home, &quote);
    assert!(!secret.exists());
}

#[test]
fn only_the_web() {
    let home = room();
    home.file("file/chat/completions", &openai("read").to_string());
    let address = format!("file://{}/file", home.root());
    for address in [address.as_str(), "ftp://127.0.0.1", "gopher://127.0.0.1"] {
        let fields = json!({"provider": "openai", "apiKey": KEY, "baseUrl": address});
        let error = error_of(&home, &fields);
        assert!(error.starts_with("Ask AI failed: "), "{error}");
    }
}

fn files_below(dir: &Path) -> Vec<PathBuf> {
    let entries = fs::read_dir(dir).into_iter().flatten().flatten();
    entries
        .flat_map(|entry| {
            let path = entry.path();
            if path.is_dir() && !path.is_symlink() {
                files_below(&path)
            } else {
                vec![path]
            }
        })
        .collect()
}

#[test]
fn no_secret_in_any_argument_or_file() {
    let home = room();
    let good = Server::json(&openai("x"));
    let bad = Server::with("500 No", "x");
    for (provider, address) in [
        ("openai", good.address.as_str()),
        ("openai", &bad.address),
        ("openai", "http://127.0.0.1:1"),
        ("gemini", ""),
        ("ollama", &bad.address),
    ] {
        fs::write(home.path("server"), &bad.address).unwrap();
        let fields = json!({"provider": provider, "prompt": PROMPT, "ocrText": SEEN, "apiKey": KEY, "baseUrl": address});
        let did = ours(&home, &fields);
        assert!(!did.answer.to_string().contains("SECRET"), "{did:?}");
        let seen = fs::read_to_string(home.path("seen")).unwrap();
        assert!(seen.starts_with("-q "), "{seen}");
        assert!(!seen.contains("SECRET"), "{seen}");
        // The body has no name anywhere, so nothing stays when all are killed.
        let file = fs::read_to_string(home.path("files")).unwrap();
        assert!(file.starts_with("0 /proc/"), "{file}");
        assert_eq!(file.lines().count(), 1, "{file}");
        for name in ["seen", "files", "config"] {
            fs::remove_file(home.path(name)).unwrap();
        }
        for file in files_below(Path::new(home.root())) {
            let bytes = fs::read(&file).unwrap_or_default();
            assert!(
                !bytes.windows(6).any(|part| part == b"SECRET"),
                "{}",
                file.display()
            );
        }
        assert_eq!(files_below(&home.path("run")), Vec::<PathBuf>::new());
    }
}

#[test]
fn without_curl_the_request_stays() {
    let home = Home::new();
    let request = home.request(&json!({"prompt": "x"}));
    let did = home.agent(&["vision", "ask", "--request-file", &request]);
    assert_eq!((did.code, did.answer), (Some(2), Value::Null));
    assert!(Path::new(&request).exists());
}

#[test]
fn sandbox_as_python() {
    let mut home = room();
    for on in ["1", " True ", "YES"] {
        home.env.insert("MACOS_GLASS_SANDBOX", on.to_string());
        for seen in ["", SEEN, &"é".repeat(140), &"é".repeat(141)] {
            for prompt in [PROMPT, " "] {
                let fields =
                    json!({"prompt": prompt, "ocrText": seen, "provider": "openai", "apiKey": KEY});
                let request = home.request(&fields);
                let arguments = ["ask", "--request-file", &request];
                let theirs = home.python_of("visualintelligence", "vi_engine.py", &arguments);
                assert_eq!(theirs.answer["sandbox"], true);
                assert_eq!(ours(&home, &fields), theirs);
            }
        }
    }
    assert!(!home.path("seen").exists());
}
