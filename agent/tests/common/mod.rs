//! Helpers shared by the integration tests. Every wait has a deadline, and
//! every process is killed by a `Drop`, so also when a test panics.

// Each test file uses its own part of this module.
#![allow(
    dead_code,
    clippy::unwrap_used,
    clippy::expect_used,
    clippy::indexing_slicing
)]

pub mod helpers;
pub mod menu;
pub mod session;

use std::fs;
use std::os::unix::fs::{MetadataExt, symlink};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::{Duration, Instant};

use serde_json::Value;

pub const DEADLINE: Duration = Duration::from_secs(10);
pub const STEP: Duration = Duration::from_millis(10);

/// A short path under the temporary directory (Unix socket names are limited).
pub struct TempDir(PathBuf);

impl TempDir {
    pub fn new() -> Self {
        static NEXT: AtomicUsize = AtomicUsize::new(0);
        let path = std::env::temp_dir().join(format!(
            "mga-{}-{}",
            std::process::id(),
            NEXT.fetch_add(1, Ordering::Relaxed)
        ));
        fs::create_dir(&path).expect("temporary directory");
        Self(path.canonicalize().expect("canonical"))
    }

    pub fn path(&self) -> &Path {
        &self.0
    }

    pub fn join(&self, name: &str) -> PathBuf {
        self.0.join(name)
    }

    pub fn create_dir(&self, name: &str) -> PathBuf {
        let path = self.join(name);
        fs::create_dir(&path).expect("directory");
        path
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

/// Blocks until `check` returns a value.
pub fn eventually<T>(what: &str, mut check: impl FnMut() -> Option<T>) -> T {
    let start = Instant::now();
    loop {
        if let Some(value) = check() {
            return value;
        }
        assert!(start.elapsed() < DEADLINE, "timed out waiting for {what}");
        std::thread::sleep(STEP);
    }
}

/// Running, not merely a zombie that waits to be reaped.
pub fn alive(pid: u32) -> bool {
    fs::read_to_string(format!("/proc/{pid}/stat"))
        .ok()
        .and_then(|stat| {
            stat.rsplit_once(") ")
                .map(|(_, rest)| !rest.starts_with('Z'))
        })
        .unwrap_or(false)
}

pub fn current_uid() -> u32 {
    fs::metadata("/proc/self").expect("/proc/self").uid()
}

/// One fake `pw-dump` program in its own directory.
pub struct FakePwDump {
    dir: TempDir,
}

impl FakePwDump {
    /// `behaviour` is Python, see `tests/fake/pw-dump`.
    pub fn new(behaviour: &str) -> Self {
        let dir = TempDir::new();
        let script = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fake/pw-dump");
        symlink(script, dir.join("pw-dump")).expect("link");
        fs::write(dir.join("behaviour.py"), behaviour).expect("behaviour");
        // A typo here must not look like a fault of the agent.
        let compiles = std::process::Command::new("/usr/bin/python3")
            .args([
                "-I",
                "-c",
                "import sys; compile(open(sys.argv[1]).read(), 'b', 'exec')",
            ])
            .arg(dir.join("behaviour.py"))
            .status()
            .expect("python3");
        assert!(compiles.success(), "behaviour:\n{behaviour}");
        Self { dir }
    }

    pub fn program(&self) -> PathBuf {
        self.dir.join("pw-dump")
    }

    /// Lets a `wait_for(name)` of the behaviour continue.
    pub fn signal(&self, name: &str) {
        fs::write(self.dir.join(name), "").expect("signal");
    }

    /// Whether the behaviour has `touch`ed `name`.
    pub fn touched(&self, name: &str) -> bool {
        self.dir.join(name).exists()
    }

    pub fn wait_for(&self, name: &str) {
        eventually(name, || self.touched(name).then_some(()));
    }

    /// `(pid, arguments)` of every start so far.
    pub fn starts(&self) -> Vec<(u32, Vec<String>)> {
        fs::read_to_string(self.dir.join("starts"))
            .unwrap_or_default()
            .split_inclusive('\n')
            .filter(|line| line.ends_with('\n'))
            .map(|line| {
                let start: Value = serde_json::from_str(line).expect("start record");
                let pid = start["pid"].as_u64().expect("pid");
                let args = serde_json::from_value(start["args"].clone()).expect("args");
                (u32::try_from(pid).expect("pid"), args)
            })
            .collect()
    }

    /// Is `pid` still this fake (and not a new process with an old number)?
    fn is_ours(&self, pid: u32) -> bool {
        fs::read(format!("/proc/{pid}/cmdline")).is_ok_and(|cmdline| {
            String::from_utf8_lossy(&cmdline).contains(&*self.program().to_string_lossy())
        })
    }
}

impl Drop for FakePwDump {
    fn drop(&mut self) {
        for (pid, _) in self.starts() {
            if self.is_ours(pid) {
                let _ = std::process::Command::new("kill")
                    .args(["-KILL", &pid.to_string()])
                    .status();
            }
        }
    }
}

/// A process entry in a temporary `/proc`, holding `files` open.
pub fn add_process(proc_root: &Path, pid: u32, comm: &str, files: &[&Path]) {
    let dir = proc_root.join(pid.to_string());
    fs::create_dir_all(dir.join("fd")).expect("fd directory");
    fs::write(dir.join("comm"), format!("{comm}\n")).expect("comm");
    symlink("/dev/null", dir.join("fd/0")).expect("fd 0");
    for (i, file) in files.iter().enumerate() {
        symlink(file, dir.join(format!("fd/{}", i + 3))).expect("fd");
    }
}

pub fn remove_process(proc_root: &Path, pid: u32) {
    fs::remove_dir_all(proc_root.join(pid.to_string())).expect("remove process");
}

/// Whether an inotify instance of this process watches `path`.
pub fn watched(path: &Path) -> bool {
    let Ok(metadata) = fs::metadata(path) else {
        return false;
    };
    let needle = format!(" ino:{:x} ", metadata.ino());
    fs::read_dir("/proc/self/fdinfo")
        .expect("fdinfo")
        .filter_map(|entry| fs::read_to_string(entry.ok()?.path()).ok())
        .any(|info| {
            info.lines()
                .any(|line| line.starts_with("inotify ") && line.contains(&needle))
        })
}
