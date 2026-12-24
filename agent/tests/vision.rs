//! `vision` against `vi_engine.py`, in one home and with the same stubs.

#![allow(clippy::unwrap_used, clippy::expect_used, clippy::indexing_slicing)]

mod common;

use std::collections::BTreeMap;
use std::fs;
use std::os::unix::fs::{MetadataExt, PermissionsExt};
use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::{Duration, SystemTime};

use common::helpers::{Did, Home};
use common::session::Bus;
use common::{TempDir, eventually};
use macosglass_agent::vision::entities;
use serde_json::{Value, json};

/// Writes down its name, arguments and input.
const STUB: &str = "#!/bin/sh\nPATH=/usr/bin\nroot=${0%/bin/*}\n\
    { echo \"${0##*/} $*\"; [ -t 0 ] || cat; echo; } >> \"$root/log\"\n";
/// As `spectacle`: the last argument is the file.
const SPECTACLE: &str = "for file; do :; done\n";

struct Room {
    home: Home,
}

impl Room {
    fn new() -> Self {
        let home = Home::new();
        fs::create_dir_all(home.path("run")).unwrap();
        fs::create_dir_all(home.path("pictures")).unwrap();
        let mut room = Self { home };
        let pictures = room.text("pictures");
        room.home.env.insert("XDG_PICTURES_DIR", pictures);
        room.home.env.insert("TZ", "Asia/Ho_Chi_Minh".to_string());
        room
    }

    fn text(&self, name: &str) -> String {
        self.home.path(name).to_str().unwrap().to_string()
    }

    fn stub(&self, name: &str, more: &str) {
        self.home.program(name, &format!("{STUB}{more}\n"));
    }

    fn private(&self) -> PathBuf {
        self.home.path("run/macos-visual-intelligence")
    }

    fn agent(&self, arguments: &[&str]) -> Did {
        let mut all = vec!["vision"];
        all.extend(arguments);
        self.home.agent(&all)
    }

    fn python(&self, arguments: &[&str]) -> Did {
        self.home
            .python_of("visualintelligence", "vi_engine.py", arguments)
    }

    /// The answer of both, which must be the same, and what the stubs wrote.
    #[track_caller]
    fn both(&self, arguments: &[&str]) -> (Value, String) {
        let one = |did: Did| {
            let log = fs::read_to_string(self.home.path("log")).unwrap_or_default();
            let _ = fs::remove_file(self.home.path("log"));
            assert_eq!(did.code, Some(0), "{arguments:?}");
            (without_times(&did.answer), without_times(&json!(log)))
        };
        let theirs = one(self.python(arguments));
        let ours = one(self.agent(arguments));
        assert_eq!(ours, theirs, "{arguments:?}");
        (ours.0, ours.1.as_str().unwrap().to_string())
    }
}

/// `frame-1798114086147.png` as `frame-T.png`, and dates of pictures too.
fn without_times(value: &Value) -> Value {
    let mut text = String::new();
    let mut digits = String::new();
    for c in value.to_string().chars().chain(['\0']) {
        if c.is_ascii_digit() {
            digits.push(c);
            continue;
        }
        if digits.len() >= 13 {
            digits = "T".to_string();
        }
        text += &std::mem::take(&mut digits);
        text.push(c);
    }
    serde_json::from_str(text.trim_end_matches('\0')).unwrap()
}

fn draw(dir: &Path, script: &str) {
    let done = Command::new("/usr/bin/python3")
        .args([
            "-I",
            "-c",
            &format!(
                "import sys\nd = sys.argv[1]\nfrom PIL import Image, ImageDraw, ImageFont\n{script}"
            ),
        ])
        .arg(dir)
        .output()
        .unwrap();
    assert!(
        done.status.success(),
        "{}",
        String::from_utf8_lossy(&done.stderr)
    );
}

/// Pages with text, light and dark, large, small and very small.
const PAGES: &str = r"
def page(name, size, ground, ink, height, lines):
    image = Image.new('RGB', size, ground)
    pen = ImageDraw.Draw(image)
    font = ImageFont.load_default(height)
    for n, line in enumerate(lines):
        pen.text((8, 6 + n * int(height * 1.6)), line, font=font, fill=ink)
    image.save(f'{d}/{name}.png')
words = ['Visit https://example.com/a today', 'Call +84 912 345 678 or mail', 'me@example.org  #12abEF', 'cat /home/me/notes.txt']
page('light', (700, 260), 'white', 'black', 24, words)
page('dark', (700, 260), '#1c1c1e', '#e0e0e0', 24, words)
page('middle', (700, 260), '#808080', '#f8f8f8', 24, words)
page('small', (300, 60), 'white', 'black', 13, words[:2])
page('tiny', (38, 20), 'white', 'black', 12, ['Go'])
page('empty', (500, 300), 'white', 'black', 12, [])
page('odd', (701, 261), '#fafafa', '#202020', 24, words)
Image.new('RGB', (5, 5), 'white').save(d + '/speck.png')
";

#[test]
fn languages_as_python() {
    let mut room = Room::new();
    let none = room.both(&["langs"]).0;
    assert_eq!(none["action"], "langs");
    for name in ["vie", "osd", "eng", "x.y"] {
        room.home.file(
            &format!("home/.local/share/tessdata/{name}.traineddata"),
            "",
        );
    }
    let first = room.both(&["langs"]).0;
    assert_eq!(first["langs"][0], "eng");
    assert_eq!(first["langs"][2], "x.y");
    // Only a direction, but it is the first directory.
    room.home
        .file("data/macos-plasma-suite/tessdata/osd.traineddata", "");
    let data = room.text("data");
    room.home.env.insert("XDG_DATA_HOME", data);
    let other = room.both(&["langs"]).0;
    assert!(
        other["tessdataDir"]
            .as_str()
            .unwrap()
            .ends_with("suite/tessdata")
    );
}

#[test]
fn language_choice_as_python() {
    let room = Room::new();
    draw(
        Path::new(room.home.root()),
        "Image.new('L', (30, 20), 255).save(d + '/p.png')",
    );
    let picture = room.text("p.png");
    for name in ["vie", "fra"] {
        room.home.file(
            &format!("home/.local/share/tessdata/{name}.traineddata"),
            "",
        );
    }
    for (asked, used) in [
        ("vie", "vie"),
        ("vie+fra", "vie+fra"),
        (" vie + nothing+", "vie"),
        ("nothing", "eng"),
        ("", "eng"),
    ] {
        let answer = room
            .both(&["analyze", "--image", &picture, "--lang", asked])
            .0;
        assert_eq!(answer["ocrLang"], used, "{asked}");
    }
}

#[test]
fn analyze_as_python() {
    let room = Room::new();
    let root = PathBuf::from(room.home.root());
    draw(&root, PAGES);
    let file = |name: &str| room.text(&format!("{name}.png"));
    let read = |arguments: &[&str]| {
        let answer = room.both(arguments).0;
        assert_eq!(answer["ok"], true, "{answer}");
        answer
    };
    std::thread::scope(|scope| {
        for name in ["light", "dark", "middle", "small", "tiny", "empty", "speck"] {
            scope.spawn(move || {
                let room = Room::new();
                draw(Path::new(room.home.root()), PAGES);
                let picture = room.text(&format!("{name}.png"));
                let answer = room.both(&["analyze", "--image", &picture]).0;
                assert_eq!(answer["ok"], true, "{answer}");
                if ["light", "dark"].contains(&name) {
                    assert_eq!(answer["ocrBackend"], "libtesseract");
                    let text = answer["text"].as_str().unwrap();
                    assert!(text.contains("https://example.com/a"), "{text}");
                    assert_eq!(answer["entities"].as_array().unwrap().len(), 5, "{answer}");
                }
            });
        }
    });
    let odd = file("odd");
    let mut sizes = BTreeMap::new();
    for cut in [
        "0.0000,0.0000,0.5000,0.5000",
        "0.5000,0.5000,0.5000,0.5000",
        " 0.1, 0.1 ,0.3,0.2",
        "0.9990,0.9990,0.0050,0.0050",
        "-1,-1,9,9",
        "2,2,2,2",
    ] {
        let answer = read(&[
            "analyze",
            "--image",
            &odd,
            "--crop-norm",
            cut,
            "--lang",
            "eng",
        ]);
        sizes.insert(
            cut,
            (answer["cropWidth"].clone(), answer["cropHeight"].clone()),
        );
    }
    // Half of 701 is 350.
    assert_eq!(
        sizes["0.0000,0.0000,0.5000,0.5000"],
        (350.into(), 130.into())
    );
    let speck = file("speck");
    let answer = read(&["analyze", "--image", &speck, "--crop-norm", "0,0,1,1"]);
    assert_eq!(answer["cropWidth"], 8);
}

#[test]
fn analyze_of_a_broken_picture() {
    let room = Room::new();
    draw(
        Path::new(room.home.root()),
        "Image.effect_noise((99, 99), 50).save(d + '/whole.png')\nb = open(d + '/whole.png', 'rb').read()\nopen(d + '/cut.png', 'wb').write(b[:999])\nImage.new('RGB', (40, 40)).save(d + '/other.jpg')",
    );
    let error = |arguments: &[&str]| {
        let did = room.agent(arguments);
        assert_eq!((did.code, &did.answer["ok"]), (Some(0), &json!(false)));
        did.answer["error"].as_str().unwrap().to_string()
    };
    let gone = room.text("gone.png");
    let said = room.both(&["analyze", "--image", &gone]).0;
    assert_eq!(said["error"], format!("Image not found: {gone}"));
    assert!(
        error(&["analyze", "--image", &room.text("cut.png")]).starts_with("Failed to open image: ")
    );
    let whole = room.text("whole.png");
    for cut in ["1,2,3", "a,b,c,d", "nan,0,1,1", "0,0,1,1,1"] {
        let error = error(&["analyze", "--image", &whole, "--crop-norm", cut]);
        assert!(
            error.starts_with(&format!("Invalid crop-norm '{cut}': ")),
            "{error}"
        );
    }
    // Python can read this one.
    let other = room.agent(&["analyze", "--image", &room.text("other.jpg")]);
    assert_eq!((other.code, other.answer), (Some(2), Value::Null));
    assert!(!room.private().exists());
}

#[test]
fn without_the_library() {
    let room = Room::new();
    draw(Path::new(room.home.root()), PAGES);
    let picture = macosglass_agent::vision::picture::Picture::read(&room.home.path("light.png"));
    let picture = picture.ok().unwrap();
    let tool = room.home.path("bin/tesseract");
    let read = |tool| macosglass_agent::vision::ocr::read_with(None, tool, &picture, "eng");
    let none = read(None);
    assert_eq!(
        (none.text.as_str(), none.backend, none.lang.as_str()),
        ("", "unavailable", "eng")
    );
    room.home.program(
        "tesseract",
        "#!/bin/sh\nPATH=/usr/bin\necho \" $* $(head -c 4 | tail -c 3) \"\n",
    );
    let some = read(Some(&tool));
    assert_eq!(
        (some.text.as_str(), some.backend),
        ("stdin stdout -l eng PNG", "tesseract-cli")
    );
    room.home
        .program("tesseract", "#!/bin/sh\necho x; exit 1\n");
    assert_eq!(read(Some(&tool)).backend, "unavailable");
}

const TEXTS: &str = r##"
import json, random, sys
sys.path.insert(0, sys.argv[1])
import vi_engine
random.seed(11)
pieces = ["https://", "HTTP://", "https:/", "example.com", "a@b.co", "me.x+y@mail.example.org", "@", ".", "..", "/", "/home", "/usr", "/x",
    "/home/x", "/a-b/c_d.txt", "//", "#12abEF", "#12abEFG", "#", "+84", "+1", "912", "345", "6789", "12", "0", "(028)", "(", ")", "-", " ", " ", " ",
    "2026-12-24", "1999/01/02", "\n", "\t", "\u00a0", "\x1c", "\u2003", "\u0111", "\u00e9", "\uff11\uff12\uff13\uff14", "\u0663\u0664\u0665\u0666", "\u00b2",
    "_", "word", "Z", "<", ">", "'", '"', ",", ";", ":", "?q=1&r=%20", "\U0001f642", "com", ".vn", "x@y", "tmp", "[", "]", "~", "$"]
texts = ["", "  ", "Call +84 912 345 678 now", "a@b.c", "https://x.y).", "(/etc/passwd)", "/etc/passwd", "#ABCDEF #abcdef #123456", "12345678",
    "tel 2026-12-15 2026-12-15 0123", "+84-(028)-1234-5678", "x" * 5000 + "@", "/a" * 3000, "9" * 3000, "https://" + "\u00e9" * 2000]
texts += [" ".join(f"https://e.com/{n}" for n in range(20))]
texts += ["".join(random.choice(pieces) for _ in range(random.randint(1, 24))) for _ in range(3000)]
print(json.dumps([[t, vi_engine.extract_entities(t)] for t in texts]))
"##;

#[test]
fn entities_as_python() {
    let code =
        Path::new(env!("CARGO_MANIFEST_DIR")).join("../plasmoids/visualintelligence/contents/code");
    let done = Command::new("/usr/bin/python3")
        .args(["-B", "-c", TEXTS])
        .arg(code)
        .output()
        .unwrap();
    assert!(
        done.status.success(),
        "{}",
        String::from_utf8_lossy(&done.stderr)
    );
    let pairs: Vec<(String, Value)> = serde_json::from_slice(&done.stdout).unwrap();
    assert!(pairs.len() > 3000);
    let mut kinds: BTreeMap<String, usize> = BTreeMap::new();
    for (text, theirs) in &pairs {
        let ours = json!(entities::of(text));
        assert_eq!(&ours, theirs, "{text:?}");
        for entity in theirs.as_array().unwrap() {
            *kinds.entry(entity["kind"].to_string()).or_default() += 1;
        }
    }
    assert_eq!(kinds.len(), 5, "{kinds:?}");
    assert!(kinds.values().all(|count| *count >= 100), "{kinds:?}");
}

#[test]
fn capture_modes() {
    let room = Room::new();
    draw(
        Path::new(room.home.root()),
        "Image.effect_noise((64, 48), 50).save(d + '/shot.png')",
    );
    let shoots = format!("{SPECTACLE}cp \"$root/shot.png\" \"$file\"");
    room.stub("spectacle", &shoots);
    for (mode, flag) in [
        ("monitor", "-m"),
        ("fullscreen", "-f"),
        ("window", "-a"),
        ("region", "-r"),
        (" Region ", "-r"),
        ("strange", "-m"),
        ("", "-m"),
    ] {
        let (answer, log) = room.both(&["capture", "--mode", mode]);
        assert_eq!(
            (&answer["width"], &answer["height"]),
            (&json!(64), &json!(48))
        );
        assert!(
            log.starts_with(&format!("spectacle {flag} -b -n -o ")),
            "{log}"
        );
    }
    assert_eq!(room.both(&["capture"]).0["mode"], "monitor");
    // Without screens there is no "current" one.
    room.stub("spectacle", &format!("[ \"$1\" = -f ] || exit 1\n{shoots}"));
    let (answer, log) = room.both(&["capture", "--mode", "monitor"]);
    assert_eq!(answer["ok"], true);
    assert_eq!(log.matches("spectacle").count(), 2);
    let window = room.both(&["capture", "--mode", "window"]).0;
    assert_eq!(window["error"], "Screen capture produced no image");
    // More than a few bytes, but no picture.
    room.stub(
        "spectacle",
        &format!("{SPECTACLE}head -c 99 /dev/zero > \"$file\""),
    );
    let did = room.agent(&["capture", "--mode", "window"]);
    let error = did.answer["error"].as_str().unwrap();
    assert!(error.starts_with("Invalid captured image: "), "{error}");
}

#[test]
fn cancelled_region() {
    let room = Room::new();
    room.stub("spectacle", "exit 1");
    let answer = room.both(&["capture", "--mode", "region"]).0;
    assert_eq!(answer["cancelled"], true);
    room.stub("spectacle", "exit 0");
    let answer = room.both(&["capture", "--mode", "region"]).0;
    assert_eq!(answer.get("cancelled"), None);
}

#[test]
fn only_a_limit_counts_as_cancelled() {
    let room = Room::new();
    room.home.program("spectacle", "#!/nonexistent/sh\n");
    let answer = room.agent(&["capture", "--mode", "window"]).answer;
    assert_eq!(
        (&answer["ok"], answer.get("cancelled")),
        (&json!(false), None)
    );
    let error = answer["error"].as_str().unwrap();
    assert!(error.starts_with("Screen capture failed: "), "{error}");
    room.home
        .program("spectacle", "#!/bin/sh\nexec /usr/bin/sleep 30\n");
    let answer = room.agent(&["capture", "--mode", "window"]).answer;
    assert_eq!(answer["cancelled"], true);
}

#[test]
fn clipboard_picture() {
    let room = Room::new();
    // Over 1 MiB.
    draw(
        Path::new(room.home.root()),
        "import random\nImage.frombytes('RGB', (900, 700), random.randbytes(1890000)).save(d + '/shot.png')",
    );
    assert!(fs::metadata(room.home.path("shot.png")).unwrap().len() > 1 << 20);
    room.stub("wl-paste", "cat \"$root/shot.png\"");
    let (answer, log) = room.both(&["capture", "--mode", "clipboard"]);
    assert_eq!(
        (&answer["ok"], &answer["width"]),
        (&json!(true), &json!(900))
    );
    assert_eq!(log, "wl-paste --type image/png\n\n");
    // It says that it is one. Python can read it, and nothing has been done yet.
    draw(
        Path::new(room.home.root()),
        "Image.effect_noise((99, 99), 50).save(d + '/other.jpg')",
    );
    room.stub("wl-paste", "cat \"$root/other.jpg\"");
    let files = || fs::read_dir(room.private()).unwrap().count();
    let before = files();
    let other = room.agent(&["capture", "--mode", "clipboard"]);
    assert_eq!((other.code, other.answer), (Some(2), Value::Null));
    assert_eq!(files(), before);
    fs::remove_file(room.home.path("log")).unwrap();
    room.stub("wl-paste", "echo short");
    let none = room.both(&["capture", "--mode", "clipboard"]).0;
    assert_eq!(none["error"], "No PNG image currently in clipboard");
    room.stub("wl-paste", "exit 1");
    room.both(&["capture", "--mode", "clipboard"]);
}

#[test]
fn without_tools() {
    let room = Room::new();
    let error = |arguments: &[&str]| {
        room.both(arguments).0["error"]
            .as_str()
            .unwrap()
            .to_string()
    };
    assert_eq!(
        error(&["capture", "--mode", "clipboard"]),
        "wl-paste not found"
    );
    assert_eq!(error(&["capture"]), "spectacle command not found");
    let whole = room.text("p.png");
    fs::write(&whole, "x").unwrap();
    assert_eq!(
        error(&["copy-image", "--image", &whole]),
        "wl-copy not found"
    );
    for action in ["copy-image", "save-image"] {
        assert_eq!(
            error(&[action, "--image", "/nonexistent.png"]),
            "Crop image missing"
        );
        assert_eq!(error(&[action, "--image", ""]), "Crop image missing");
    }
}

#[test]
fn prunes_old_files() {
    let room = Room::new();
    let old = SystemTime::now() - Duration::from_secs(1000);
    let names = [
        "a.png",
        "b.JPG",
        "c.webp",
        "d.ini",
        "e.txt",
        "sub/f.png",
        "young.png",
    ];
    let left = |did: Did| {
        assert_eq!(did.answer["ok"], false);
        let kept = names
            .iter()
            .filter(|name| room.private().join(name).exists());
        kept.copied().collect::<Vec<_>>()
    };
    let mut kept = Vec::new();
    for python in [true, false] {
        for name in names {
            let file = format!("run/macos-visual-intelligence/{name}");
            room.home.file(&file, "x");
            if name != "young.png" {
                let file = fs::File::open(room.home.path(&file)).unwrap();
                file.set_modified(old).unwrap();
            }
        }
        kept.push(left(if python {
            room.python(&["capture"])
        } else {
            room.agent(&["capture"])
        }));
    }
    assert_eq!(kept[0], ["e.txt", "sub/f.png", "young.png"]);
    assert_eq!(kept[0], kept[1]);
}

/// The user may still work with a picture that is older.
#[test]
fn only_a_capture_prunes() {
    let room = Room::new();
    room.home.file("run/macos-visual-intelligence/x", "");
    draw(
        &room.private(),
        "for name in ('frame-1', 'crop-1'): Image.new('L', (90, 60), 255).save(f'{d}/{name}.png')",
    );
    let old = SystemTime::now() - Duration::from_secs(1000);
    let pictures = ["frame-1.png", "crop-1.png"].map(|name| room.private().join(name));
    for picture in &pictures {
        let file = fs::File::open(picture).unwrap();
        file.set_modified(old).unwrap();
    }
    let [frame, crop] = pictures.each_ref().map(|path| path.to_str().unwrap());
    for _ in 0..2 {
        let answer = room.both(&["analyze", "--image", frame, "--crop-norm", "0,0,0.5,0.5"]);
        assert_eq!(answer.0["ok"], true);
    }
    room.home.program("curl", "#!/bin/sh\nexit 1\n");
    let fields = json!({"provider": "openai", "apiKey": "x", "image": crop});
    let request = room.home.request(&fields);
    room.agent(&["ask", "--request-file", &request]);
    assert!(pictures.iter().all(|picture| picture.exists()));
}

#[test]
fn runtime_directory_is_private() {
    let room = Room::new();
    room.agent(&["capture"]);
    let mode = |path: PathBuf| fs::metadata(path).unwrap().permissions().mode() & 0o777;
    assert_eq!(mode(room.private()), 0o700);
    fs::set_permissions(room.private(), fs::Permissions::from_mode(0o755)).unwrap();
    room.agent(&["capture"]);
    assert_eq!(mode(room.private()), 0o700);
}

const TEXT: &str = "first \"line\"; $(false) %41 \\ é 🙂\nrequest=x\n";

#[test]
fn copy_text_on_standard_input() {
    let room = Room::new();
    // Its child stays, and holds the standard error open.
    room.stub("wl-copy", "sleep 3 >/dev/null &");
    for text in [TEXT, "x", &"long ".repeat(50_000)] {
        let mut logs = Vec::new();
        for python in [true, false] {
            let arguments = [
                "copy-text",
                "--request-file",
                &room.home.request(&json!({"text": text})),
            ];
            let start = SystemTime::now();
            let did = if python {
                room.python(&arguments)
            } else {
                room.agent(&arguments)
            };
            if !python {
                assert!(start.elapsed().unwrap() < Duration::from_secs(1));
            }
            assert_eq!(did.answer, json!({"ok": true, "action": "copy-text"}));
            assert!(!Path::new(arguments[2]).exists());
            logs.push(fs::read_to_string(room.home.path("log")).unwrap());
            fs::remove_file(room.home.path("log")).unwrap();
        }
        assert_eq!(logs[0], format!("wl-copy \n{text}\n"));
        assert_eq!(logs[0], logs[1]);
    }
}

#[test]
fn half_an_emoji() {
    let room = Room::new();
    room.stub("wl-copy", "");
    for (text, copied) in [
        ("cut HALF here", "cut \u{fffd} here"),
        ("HALFHALF", "\u{fffd}\u{fffd}"),
        ("end HALF", "end \u{fffd}"),
        ("a \\ud83d stays", "a \\ud83d stays"),
        ("whole 🙂 đ", "whole 🙂 đ"),
    ] {
        let request = room.home.request(&json!({"text": text}));
        room.agent(&["copy-text", "--request-file", &request]);
        let log = fs::read_to_string(room.home.path("log")).unwrap();
        fs::remove_file(room.home.path("log")).unwrap();
        assert_eq!(log, format!("wl-copy \n{copied}\n"));
    }
    // An emoji as two halves, as the widget writes it.
    let file = room.home.request(&json!({}));
    fs::write(&file, "request=%7B%22text%22%3A%22%5Cud83d%5CuDE42%22%7D").unwrap();
    room.agent(&["copy-text", "--request-file", &file]);
    let log = fs::read_to_string(room.home.path("log")).unwrap();
    assert_eq!(log, "wl-copy \n🙂\n");
}

struct Klipper(PathBuf);

#[zbus::interface(name = "org.kde.klipper.klipper")]
impl Klipper {
    #[zbus(name = "setClipboardContents")]
    fn set(&self, text: &str) {
        fs::write(&self.0, text).unwrap();
    }
}

#[test]
fn copy_through_klipper() {
    let mut room = Room::new();
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(1)
        .enable_all()
        .build()
        .unwrap();
    let none = room.home.request(&json!({"text": TEXT}));
    let did = room.agent(&["copy-text", "--request-file", &none]);
    assert_eq!(did.answer["error"], "Clipboard copy unavailable");
    let dir = TempDir::new();
    let bus = Bus::start(&dir);
    room.home
        .env
        .insert("DBUS_SESSION_BUS_ADDRESS", bus.address.clone());
    let copied = room.home.path("klipper");
    let _klipper = runtime.block_on(async {
        let connection = bus.connect().await;
        let klipper = Klipper(copied.clone());
        connection
            .object_server()
            .at("/klipper", klipper)
            .await
            .unwrap();
        connection.request_name("org.kde.klipper").await.unwrap();
        connection
    });
    // Also when `wl-copy` is there and fails.
    for failing in [false, true] {
        if failing {
            room.home.program("wl-copy", "#!/bin/sh\nexit 1\n");
        }
        let request = room.home.request(&json!({"text": TEXT}));
        let did = room.agent(&["copy-text", "--request-file", &request]);
        assert_eq!(did.answer["ok"], true);
        assert_eq!(fs::read_to_string(&copied).unwrap(), TEXT);
        fs::remove_file(&copied).unwrap();
    }
}

#[test]
fn copy_and_save_picture() {
    let mut room = Room::new();
    room.stub("wl-copy", "");
    draw(
        Path::new(room.home.root()),
        "Image.effect_noise((640, 480), 50).save(d + '/p.png')",
    );
    let picture = room.home.path("p.png");
    let bytes = fs::read(&picture).unwrap();
    let time = SystemTime::now() - Duration::from_secs(5000);
    fs::File::open(&picture)
        .unwrap()
        .set_modified(time)
        .unwrap();
    let name = picture.to_str().unwrap();

    room.home.program(
        "wl-copy",
        "#!/bin/sh\nroot=${0%/bin/*}\necho \"$*\" > \"$root/log\"\n/usr/bin/cat > \"$root/copied\"\n",
    );
    let (answer, log) = room.both(&["copy-image", "--image", name]);
    assert_eq!(
        (&answer["ok"], log.as_str()),
        (&json!(true), "--type image/png\n")
    );
    assert!(fs::read(room.home.path("copied")).unwrap() == bytes);
    room.home.program("wl-copy", "#!/bin/sh\nexit 1\n");
    assert_eq!(room.both(&["copy-image", "--image", name]).0["ok"], false);

    for zone in [
        "Asia/Ho_Chi_Minh",
        "<+07>-7",
        "JST-9",
        "CET-1CEST",
        "AEST-10AEDT",
        ":EST5EDT,M3.2.0,M11.1.0",
        "nonsense",
        "",
    ] {
        room.home.env.insert("TZ", zone.to_string());
        saved_as_python(&room, &picture, &bytes);
    }
}

fn saved_as_python(room: &Room, picture: &Path, bytes: &[u8]) {
    let name = picture.to_str().unwrap();
    let mut saved = Vec::new();
    for did in [
        room.python(&["save-image", "--image", name]),
        room.agent(&["save-image", "--image", name]),
    ] {
        let path = PathBuf::from(did.answer["savedPath"].as_str().unwrap());
        assert!(fs::read(&path).unwrap() == bytes);
        assert_eq!(
            fs::metadata(&path).unwrap().mtime(),
            fs::metadata(picture).unwrap().mtime()
        );
        assert_eq!(
            path.parent().unwrap(),
            room.home.path("pictures/VisualIntelligence")
        );
        let name = path.file_name().unwrap().to_str().unwrap().to_string();
        // vi-20261224-190052.png
        assert_eq!(name.len(), 22);
        let time: i64 = name[3..18].replace('-', "").parse().unwrap();
        saved.push(time);
    }
    // Both in the time of the place, so a few seconds apart.
    assert!(
        (saved[1] - saved[0]).abs() < 100 || saved[1] % 10_000 < 100,
        "{saved:?}"
    );
}

#[test]
fn wrong_arguments_do_nothing() {
    let room = Room::new();
    room.stub("wl-copy", "");
    let request = room.home.request(&json!({"text": "x"}));
    for arguments in [
        &[][..],
        &["strange"],
        &["langs", "more"],
        &["analyze"],
        &["analyze", "--image"],
        &["analyze", "--picture", "x"],
        &["copy-text"],
        &["copy-text", "--text", "secret"],
        &["copy-text", "--request-file", &request, "--text", "x"],
        &["copy-image"],
        &["ask", "--request-file", &request, "--api-key", "x"],
        &["ask", "--prompt", "x"],
    ] {
        let did = room.agent(arguments);
        assert_eq!(
            (did.code, did.answer),
            (Some(2), Value::Null),
            "{arguments:?}"
        );
    }
    assert!(Path::new(&request).exists());
    assert!(!room.home.path("log").exists());
}

#[test]
fn a_damaged_request() {
    let room = Room::new();
    let file = room.home.request(&json!({"text": "x"}));
    for content in [
        "",
        "[General]\n",
        "request=%7B%22prompt\n",
        "request=[]",
        "request=%FF",
        "request=đ",
    ] {
        for action in ["copy-text", "ask"] {
            // `ask` needs a `curl` to begin.
            room.home.program("curl", "#!/bin/sh\nexit 1\n");
            fs::write(&file, content).unwrap();
            let did = room.agent(&[action, "--request-file", &file]);
            let error = "Could not read the request from the widget";
            assert_eq!(
                did.answer,
                json!({"ok": false, "action": action, "error": error})
            );
            assert!(!Path::new(&file).exists(), "{content}");
            let did = room.agent(&[action, "--request-file", &file]);
            assert_eq!(did.answer["error"], error);
        }
    }
}

/// The widget is gone: its shell is killed, as `plasmashell` does it.
#[test]
fn the_parent_goes() {
    let room = Room::new();
    room.home.program(
        "spectacle",
        "#!/bin/sh\necho $$ > \"${0%/bin/*}/pid\"\nexec /usr/bin/sleep 30\n",
    );
    let mut shell = Command::new("/bin/sh")
        .args([
            "-c",
            &format!(
                "{} vision capture --mode region; :",
                env!("CARGO_BIN_EXE_macosglass-agent")
            ),
        ])
        .env_clear()
        .envs(&room.home.env)
        .stdout(std::process::Stdio::null())
        .spawn()
        .unwrap();
    let pid = eventually("spectacle", || {
        let pid = fs::read_to_string(room.home.path("pid")).ok()?;
        Some(pid.trim().to_string()).filter(|pid| !pid.is_empty())
    });
    let process = Path::new("/proc").join(pid);
    assert!(process.exists());
    shell.kill().unwrap();
    shell.wait().unwrap();
    eventually("the end of spectacle", || (!process.exists()).then_some(()));
}

/// Also when it is busy itself, and no other program runs.
#[test]
fn a_long_reading_ends_with_its_parent() {
    let room = Room::new();
    draw(
        Path::new(room.home.root()),
        "Image.effect_noise((5000, 4000), 90).save(d + '/p.png', compress_level=1)",
    );
    let mut shell = Command::new("/bin/sh")
        .args([
            "-c",
            &format!(
                "{} vision analyze --image {} & echo $! > {}; wait",
                env!("CARGO_BIN_EXE_macosglass-agent"),
                room.text("p.png"),
                room.text("pid"),
            ),
        ])
        .env_clear()
        .envs(&room.home.env)
        .stdout(std::process::Stdio::null())
        .spawn()
        .unwrap();
    let pid = eventually("its number", || {
        let pid = fs::read_to_string(room.home.path("pid")).ok()?;
        Some(pid.trim().to_string()).filter(|pid| !pid.is_empty())
    });
    // Busy, and long after its start.
    std::thread::sleep(Duration::from_secs(1));
    let process = Path::new("/proc").join(pid);
    assert!(process.exists());
    shell.kill().unwrap();
    shell.wait().unwrap();
    let start = std::time::Instant::now();
    while process.exists() {
        assert!(start.elapsed() < Duration::from_secs(3), "it goes on");
        std::thread::sleep(Duration::from_millis(20));
    }
}
