//! The C library gives back what it takes.

#![allow(clippy::unwrap_used, clippy::expect_used, clippy::indexing_slicing)]

use std::fs;

use macosglass_agent::vision::ocr;
use macosglass_tesseract::Library;

/// In kB.
fn memory() -> u64 {
    let status = fs::read_to_string("/proc/self/status").unwrap();
    let line = status.lines().find_map(|line| line.strip_prefix("VmRSS:"));
    line.unwrap()
        .trim()
        .trim_end_matches(" kB")
        .parse()
        .unwrap()
}

/// `HI` in black on white, 160x60.
fn picture() -> Vec<u8> {
    let ink = |x: usize, y: usize| {
        let bar = |from: usize| (from..from + 6).contains(&x);
        let cross = (40..66).contains(&x) && (27..33).contains(&y);
        (10..50).contains(&y) && (bar(40) || bar(60) || bar(90) || cross)
    };
    (0..160 * 60)
        .map(|i| if ink(i % 160, i / 160) { 0 } else { 255 })
        .collect()
}

#[test]
fn many_readings_take_no_more_memory() {
    // Without them it would be green and have tested nothing.
    let library = Library::open().expect("libtesseract");
    let (tessdata, languages) = ocr::languages();
    assert!(languages.iter().any(|name| name == "eng"), "no English");
    let tessdata = tessdata.expect("languages");
    let picture = picture();
    let mut after_fifty = 0;
    for n in 1..=300 {
        let text = library.read(&tessdata, "eng", &picture, 160, 60);
        assert!(text.unwrap().starts_with("H"));
        // Also when there is no such language.
        if n % 10 == 0 {
            assert_eq!(library.read(&tessdata, "none", &picture, 160, 60), None);
        }
        if n == 50 {
            after_fifty = memory();
        }
    }
    let grown = memory().saturating_sub(after_fifty);
    eprintln!("{after_fifty} kB after 50 readings, {grown} kB more after 300");
    assert!(grown < 2048, "{grown} kB");
}
