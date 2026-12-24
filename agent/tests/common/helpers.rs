//! The Python helpers and the subcommands that replace them, run in the
//! same home, one after the other.

use std::collections::BTreeMap;
use std::fs;
use std::os::unix::fs::{PermissionsExt, symlink};
use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::time::Duration;

use serde_json::Value;

use super::session::{Process, command};
use super::{TempDir, eventually};

/// Writes down its name and its arguments, one per line, in one go.
const RECORDER: &str = "#!/bin/sh\nroot=${0%/bin/*}\n\
    { printf '%s\\n' \"${0##*/}\" \"$@\"; } > \"$root/started.$$\"\n\
    /usr/bin/mv \"$root/started.$$\" \"$root/started\"\n";

pub struct Home {
    dir: TempDir,
    pub env: BTreeMap<&'static str, String>,
}

/// What a helper did.
#[derive(Debug, PartialEq)]
pub struct Did {
    pub answer: Value,
    pub code: Option<i32>,
    /// The program it started, with its arguments.
    pub started: Option<Vec<String>>,
}

impl Home {
    /// The tree of `tests/agent/dock_golden.py`.
    pub fn new() -> Self {
        let dir = TempDir::new();
        let tree = golden("tree");
        let root = dir.path().to_str().expect("path").to_string();
        let names = |key: &str| -> Vec<String> {
            serde_json::from_value(tree[key].clone()).expect("names")
        };
        let put = |path: &str, content: &[u8], mode: u32| {
            let path = dir.join(path);
            fs::create_dir_all(path.parent().expect("parent")).expect("directory");
            fs::write(&path, content).expect("file");
            fs::set_permissions(&path, fs::Permissions::from_mode(mode)).expect("mode");
        };
        for path in names("directories") {
            fs::create_dir_all(dir.join(&path)).expect("directory");
        }
        for (path, item) in tree["files"].as_object().expect("files") {
            let text = item["text"].as_str().expect("text").replace('@', &root);
            let bytes = if item["latin1"] == true {
                text.chars()
                    .map(|c| u8::try_from(c).expect("latin-1"))
                    .collect()
            } else {
                text.into_bytes()
            };
            put(path, &bytes, 0o644);
        }
        for (path, to) in tree["links"].as_object().expect("links") {
            symlink(to.as_str().expect("target"), dir.join(path)).expect("link");
        }
        for path in names("programs") {
            put(&path, b"#!/bin/sh\n", 0o755);
        }
        for path in names("plain").into_iter().chain(names("trash")) {
            put(&path, b"#!/bin/sh\n", 0o644);
        }
        let env = BTreeMap::from([
            ("HOME", format!("{root}/home")),
            ("PATH", format!("{root}/bin")),
            // Without an address a program takes the bus of whoever runs the
            // tests, and opens folders in their Dolphin.
            (
                "DBUS_SESSION_BUS_ADDRESS",
                format!("unix:path={root}/no-bus"),
            ),
            ("XDG_RUNTIME_DIR", format!("{root}/run")),
            (
                "XDG_DATA_DIRS",
                format!("{root}/usr/share: {root}/opt/share :"),
            ),
        ]);
        Self { dir, env }
    }

    pub fn path(&self, name: &str) -> PathBuf {
        self.dir.join(name)
    }

    pub fn root(&self) -> &str {
        self.dir.path().to_str().expect("path")
    }

    /// Programs in `PATH` that only write down how they were started.
    pub fn recorders(&self, names: &[&str]) {
        for name in names {
            self.program(name, RECORDER);
        }
    }

    pub fn program(&self, name: &str, script: &str) {
        let path = self.path("bin").join(name);
        fs::write(&path, script).expect("program");
        fs::set_permissions(&path, fs::Permissions::from_mode(0o755)).expect("mode");
    }

    pub fn file(&self, name: &str, content: &str) {
        let path = self.path(name);
        fs::create_dir_all(path.parent().expect("parent")).expect("directory");
        fs::write(path, content).expect("file");
    }

    fn run(&self, program: &str, arguments: &[&str]) -> Did {
        let started = self.path("started");
        let _ = fs::remove_file(&started);
        let mut child = Process(
            command(program)
                .args(arguments)
                .env_clear()
                .envs(&self.env)
                .current_dir(self.dir.path())
                .stdin(Stdio::null())
                .stdout(Stdio::piped())
                .spawn()
                .expect("helper"),
        );
        // Ends only when nobody holds the pipe any more, as `plasmashell` sees it.
        let output =
            std::io::read_to_string(child.0.stdout.take().expect("stdout")).expect("output");
        let status = eventually("the end", || child.0.try_wait().expect("wait"));
        let answer: Value = serde_json::from_str(&output).unwrap_or(Value::Null);
        // What was started runs on its own. When nothing should have been, a
        // short wait is enough to see it.
        let opened = answer.get("openedInExisting") == Some(&false.into());
        let begun = opened || !answer["launched"].is_null() || !answer["opened"].is_null();
        let promised = answer["ok"] == true && (answer["action"] == "launch" || begun);
        for _ in 0..if promised { 200 } else { 10 } {
            if started.exists() {
                break;
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        let started = fs::read_to_string(&started).ok();
        Did {
            answer,
            code: status.code(),
            started: started.map(|text| text.lines().map(str::to_string).collect()),
        }
    }

    pub fn python(&self, script: &str, arguments: &[&str]) -> Did {
        self.python_of("dock", script, arguments)
    }

    /// A helper of that widget.
    pub fn python_of(&self, widget: &str, script: &str, arguments: &[&str]) -> Did {
        let code = Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../plasmoids")
            .join(widget)
            .join("contents/code")
            .join(script);
        let mut all = vec!["-B", code.to_str().expect("path")];
        all.extend(arguments);
        self.run("/usr/bin/python3", &all)
    }

    /// The weather of `widgets_helper.py`, see `tests/fake/weather.py`.
    pub fn python_weather(&self, arguments: &[&str]) -> Did {
        let root = Path::new(env!("CARGO_MANIFEST_DIR"));
        let fake = root.join("tests/fake/weather.py");
        let code = root.join("../plasmoids/notifications/contents/code/widgets_helper.py");
        let mut all = vec![
            "-B",
            fake.to_str().expect("path"),
            code.to_str().expect("path"),
        ];
        all.push("weather");
        all.extend(arguments);
        self.run("/usr/bin/python3", &all)
    }

    /// Some Python of a test.
    pub fn python_code(&self, code: &str, arguments: &[&str]) -> Did {
        let mut all = vec!["-B", "-c", code];
        all.extend(arguments);
        self.run("/usr/bin/python3", &all)
    }

    /// The file with a request of Visual Intelligence, as the widget writes
    /// it. `HALF` becomes half an emoji.
    pub fn request(&self, fields: &Value) -> String {
        let text = fields.to_string().replace("HALF", "\\ud83d");
        let text: String = text.bytes().map(|byte| format!("%{byte:02X}")).collect();
        let name = "run/macos-visual-intelligence/request-1.ini";
        self.file(name, &format!("[General]\nrequest={text}\n"));
        self.path(name).to_str().expect("path").to_string()
    }

    pub fn agent(&self, arguments: &[&str]) -> Did {
        self.run(env!("CARGO_BIN_EXE_macosglass-agent"), arguments)
    }
}

/// An answer that `tests/agent/dock_golden.py` has recorded.
pub fn golden(name: &str) -> Value {
    let path = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../tests/agent/dock_golden")
        .join(format!("{name}.json"));
    let text = fs::read_to_string(&path).unwrap_or_else(|e| panic!("{}: {e}", path.display()));
    serde_json::from_str(&text).expect("JSON")
}
