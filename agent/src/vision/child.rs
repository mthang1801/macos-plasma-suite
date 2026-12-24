//! Runs a program with bytes in and bytes out, and stops it when nobody waits
//! for the answer any more.

use std::fmt;
use std::io::{Read, Write};
use std::os::unix::process::parent_id;
use std::path::Path;
use std::process::{Child, Command, ExitStatus, Stdio};
use std::sync::OnceLock;
use std::sync::mpsc::{self, Receiver};
use std::thread;
use std::time::{Duration, Instant};

use rustix::process::{Signal, getpid, kill_process};

pub struct Job<'a> {
    pub program: &'a Path,
    pub arguments: &'a [&'a str],
    pub input: Option<Vec<u8>>,
    pub limit: Duration,
    /// In bytes, for each of the two outputs. 0: nobody wants to know them, and
    /// a child that stays holds nothing up.
    pub largest_output: usize,
}

pub struct Ended {
    /// `None`: ended by a signal.
    pub code: Option<i32>,
    pub output: Vec<u8>,
    pub errors: Vec<u8>,
}

/// Why there is no answer. It names the program, never its arguments or input.
#[derive(Debug)]
pub struct Failure {
    /// Whether the limit was over.
    pub late: bool,
    message: String,
}

impl fmt::Display for Failure {
    fn fmt(&self, to: &mut fmt::Formatter) -> fmt::Result {
        to.write_str(&self.message)
    }
}

impl From<Failure> for String {
    fn from(failure: Failure) -> Self {
        failure.message
    }
}

const STEP: Duration = Duration::from_millis(4);
/// How long the outputs may stay open after the end: a child that stays, as of
/// `wl-copy`, can hold them for good.
const REST: Duration = Duration::from_millis(200);

/// Who started this program. When the widget goes, its shell is killed, and
/// this program gets another parent.
static PARENT: OnceLock<u32> = OnceLock::new();

/// From now on this program ends when its parent goes, also while it is busy
/// itself.
pub fn follow_parent() {
    PARENT.get_or_init(|| {
        thread::spawn(|| {
            while !is_alone() {
                thread::sleep(REST);
            }
            // Time for `wait` to stop its program, and for files to go.
            thread::sleep(REST * 3);
            // Not `exit`, which takes the C library down below other threads.
            let _ = kill_process(getpid(), Signal::KILL);
        });
        parent_id()
    });
}

fn is_alone() -> bool {
    PARENT.get().is_some_and(|parent| *parent != parent_id())
}

enum Part {
    Bytes(Vec<u8>),
    End,
}

/// Reads on a thread of its own, up to one part more than `largest`.
fn follow(mut pipe: impl Read + Send + 'static, largest: usize) -> Receiver<Part> {
    let (parts, received) = mpsc::channel();
    thread::spawn(move || {
        let mut size = 0;
        let mut buffer = vec![0; 1 << 16];
        while size <= largest {
            match pipe.read(&mut buffer) {
                Ok(0) | Err(_) => break,
                Ok(count) => {
                    size += count;
                    let bytes = buffer.get(..count).unwrap_or_default().to_vec();
                    if parts.send(Part::Bytes(bytes)).is_err() {
                        break;
                    }
                }
            }
        }
        let _ = parts.send(Part::End);
    });
    received
}

/// What has come until the end of the output, or until `until`.
fn collect(parts: &Receiver<Part>, until: Instant) -> Vec<u8> {
    let mut all = Vec::new();
    let left = || until.saturating_duration_since(Instant::now());
    while let Ok(Part::Bytes(bytes)) = parts.recv_timeout(left()) {
        all.extend(bytes);
    }
    all
}

fn wait(child: &mut Child, limit: Duration) -> Result<ExitStatus, Failure> {
    let failure = |late, message| Err(Failure { late, message });
    let end = Instant::now() + limit;
    loop {
        if let Some(status) = child.try_wait().map_err(|e| Failure {
            late: false,
            message: e.to_string(),
        })? {
            return Ok(status);
        }
        if is_alone() {
            return failure(false, "nobody waits for it".to_string());
        }
        if Instant::now() >= end {
            return failure(true, format!("no answer within {} s", limit.as_secs_f32()));
        }
        thread::sleep(STEP);
    }
}

pub fn run(job: Job) -> Result<Ended, Failure> {
    let name = job.program.file_name().unwrap_or_default();
    let named = |late, message: String| Failure {
        late,
        message: format!("{}: {message}", name.to_string_lossy()),
    };
    let input = match job.input {
        Some(_) => Stdio::piped(),
        None => Stdio::null(),
    };
    let output = || match job.largest_output {
        0 => Stdio::null(),
        _ => Stdio::piped(),
    };
    let mut child = Command::new(job.program)
        .args(job.arguments)
        .stdin(input)
        .stdout(output())
        .stderr(output())
        .spawn()
        .map_err(|e| named(false, e.to_string()))?;
    if let (Some(input), Some(mut pipe)) = (job.input, child.stdin.take()) {
        // A program that does not read it all closes the pipe, which is no error.
        thread::spawn(move || pipe.write_all(&input));
    }
    let largest = job.largest_output;
    let output = child.stdout.take().map(|pipe| follow(pipe, largest));
    let errors = child.stderr.take().map(|pipe| follow(pipe, largest));
    let status = wait(&mut child, job.limit).map_err(|failure| {
        let _ = child.kill();
        let _ = child.wait();
        named(failure.late, failure.message)
    })?;
    let until = Instant::now() + REST;
    let bytes =
        |parts: Option<Receiver<Part>>| parts.map_or_else(Vec::new, |parts| collect(&parts, until));
    let (output, errors) = (bytes(output), bytes(errors));
    if output.len() > largest || errors.len() > largest {
        return Err(named(false, "too much output".to_string()));
    }
    Ok(Ended {
        code: status.code(),
        output,
        errors,
    })
}
