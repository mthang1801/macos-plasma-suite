//! `zones LIST`: how far time zones are from UTC now, in minutes.

use std::fs::File;
use std::io::Read;
use std::path::Path;
use std::time::{SystemTime, UNIX_EPOCH};

use jiff::Timestamp;
use jiff::tz::TimeZone;
use serde_json::{Map, Value, json};

/// Where Python looks for them.
const DIRECTORIES: [&str; 4] = [
    "/usr/share/zoneinfo",
    "/usr/lib/zoneinfo",
    "/usr/share/lib/zoneinfo",
    "/etc/zoneinfo",
];
/// Real ones have a few kB.
const MAX_SIZE: u64 = 1 << 20;

/// Runs `zones ARGUMENTS`; `None`: wrong arguments.
#[must_use]
pub fn run(arguments: &[String]) -> Option<(Value, bool)> {
    let [list] = arguments else {
        return None;
    };
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default();
    let now = i64::try_from(now.as_secs()).unwrap_or(0);
    let mut offsets = Map::new();
    for item in list.split(',').map(str::trim) {
        // `Name=Zone` or `Zone`.
        let zone = item.split_once('=').map_or(item, |(_, zone)| zone.trim());
        if offsets.contains_key(zone) {
            continue;
        }
        let mut directories = DIRECTORIES.iter().map(Path::new);
        if let Some(found) = directories.find_map(|directory| offset(directory, zone, now)) {
            offsets.insert(zone.to_string(), found.into());
        }
    }
    Some((json!({"ok": true, "offsets": offsets}), true))
}

/// The minutes at `time`, in seconds since 1970. `None`: there is no such zone.
#[must_use]
pub fn offset(directory: &Path, zone: &str, time: i64) -> Option<i64> {
    // Only names of files below the directory.
    if zone.split('/').any(|part| ["", ".", ".."].contains(&part)) {
        return None;
    }
    let mut data = Vec::new();
    let file = File::open(directory.join(zone)).ok()?;
    file.take(MAX_SIZE).read_to_end(&mut data).ok()?;
    let zone = TimeZone::tzif(zone, &data).ok()?;
    let offset = zone.to_offset(Timestamp::from_second(time).ok()?);
    let minutes = f64::from(offset.seconds()) / 60.0;
    #[allow(clippy::cast_possible_truncation, reason = "less than two days")]
    Some(minutes.round_ties_even() as i64)
}
