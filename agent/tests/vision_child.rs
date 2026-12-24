//! The programs that `vision` starts.

#![allow(clippy::unwrap_used, clippy::expect_used, clippy::indexing_slicing)]

use std::path::Path;
use std::time::{Duration, Instant};

use macosglass_agent::vision::child::{Ended, Job, run};

const LIMIT: Duration = Duration::from_secs(10);

fn shell(script: &str, input: Option<Vec<u8>>, limit: Duration) -> Result<Ended, String> {
    run(Job {
        program: Path::new("/bin/sh"),
        arguments: &["-c", script],
        input,
        limit,
        largest_output: 8 << 20,
    })
    .map_err(String::from)
}

#[test]
fn tells_all_that_a_program_says() {
    let ended = shell(
        "cat; printf '\\377\\n' >&2; exit 3",
        Some(b"in\0\xff".to_vec()),
        LIMIT,
    )
    .unwrap();
    assert_eq!(ended.code, Some(3));
    assert_eq!(ended.output, b"in\0\xff");
    assert_eq!(ended.errors, b"\xff\n");
    let nothing = shell("cat", None, LIMIT).unwrap();
    assert_eq!((nothing.code, nothing.output.len()), (Some(0), 0));
}

#[test]
fn more_than_a_pipe_each_way() {
    let much: Vec<u8> = (0..3 << 20).map(|n: u32| n.to_le_bytes()[0]).collect();
    // Speaks before it listens.
    let script = "head -c 1000000 /dev/zero; head -c 1000000 /dev/zero >&2; cat";
    let ended = shell(script, Some(much.clone()), LIMIT).unwrap();
    assert_eq!(ended.errors.len(), 1_000_000);
    assert!(ended.output[1_000_000..] == much);
}

#[test]
fn a_program_that_does_not_read() {
    let ended = shell("exit 1", Some(vec![7; 3 << 20]), LIMIT).unwrap();
    assert_eq!(ended.code, Some(1));
}

#[test]
fn a_child_that_stays_holds_nothing_up() {
    let start = Instant::now();
    let ended = shell("echo $$; sleep 5 & echo $!", None, LIMIT).unwrap();
    assert!(start.elapsed() < Duration::from_secs(2));
    assert_eq!(ended.code, Some(0));
    let output = String::from_utf8(ended.output).unwrap();
    let stays = output.lines().nth(1).unwrap();
    assert!(Path::new("/proc").join(stays).exists());
}

#[test]
fn a_limit_stops_it() {
    let start = Instant::now();
    let error = shell("exec sleep 5", None, Duration::from_millis(300))
        .err()
        .unwrap();
    assert!(start.elapsed() < Duration::from_secs(2));
    assert!(error.contains("no answer within"), "{error}");
}

#[test]
fn too_much_is_an_error() {
    let error = shell("exec cat /dev/zero", None, LIMIT).err().unwrap();
    assert!(error.contains("too much"), "{error}");
}

#[test]
fn a_program_that_is_not_there() {
    let job = Job {
        program: Path::new("/nonexistent/tool"),
        arguments: &[],
        input: None,
        limit: LIMIT,
        largest_output: 10,
    };
    assert!(run(job).is_err_and(|e| e.to_string().starts_with("tool: ")));
}
