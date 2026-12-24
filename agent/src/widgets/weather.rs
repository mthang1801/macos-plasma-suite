//! `weather LOCATION UNIT [--force]`: the weather of wttr.in, kept for a while.

use std::fs::{self, File};
use std::io::Read;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{SystemTime, UNIX_EPOCH};

use serde_json::{Map, Value, json};

use crate::dock::run::{which, xdg_dir};

/// How long an answer is fresh, in seconds.
const FRESH: f64 = 1200.0;
/// Largest page that is read; also of the cache.
const MAX_SIZE: usize = 1 << 20;
const DEFAULT_ICON: &str = "weather-few-clouds";

/// The codes of wttr.in, by the icon that stands for them.
const ICONS: &[(&str, &[u16])] = &[
    ("weather-clear", &[113]),
    ("weather-few-clouds", &[116]),
    ("weather-clouds", &[119, 122]),
    ("weather-mist", &[143, 248, 260]),
    (
        "weather-showers-scattered",
        &[176, 185, 263, 266, 281, 284, 293, 296, 311, 353],
    ),
    ("weather-showers", &[299, 302, 305, 308, 314, 356, 359]),
    (
        "weather-snow",
        &[
            179, 182, 227, 230, 317, 320, 323, 326, 329, 332, 335, 338, 350, 362, 365, 368, 371,
            374, 377,
        ],
    ),
    ("weather-storm", &[200, 386, 389, 392, 395]),
];

/// Runs `weather ARGUMENTS`; `None`: wrong arguments, or no `curl` to ask with.
#[must_use]
pub fn run(arguments: &[String]) -> Option<(Value, bool)> {
    let arguments: Vec<&str> = arguments.iter().map(String::as_str).collect();
    let (location, unit, force) = match arguments.as_slice() {
        [location, unit] => (location.trim(), unit, false),
        [location, unit, "--force"] => (location.trim(), unit, true),
        _ => return None,
    };
    let fahrenheit = unit.trim().eq_ignore_ascii_case("F");
    let unit = if fahrenheit { "F" } else { "C" };
    if super::is_sandbox() {
        return Some((demonstration(location, fahrenheit), true));
    }

    let file = xdg_dir("XDG_CACHE_HOME", ".cache").join("macos-plasma-suite/weather-cache.json");
    let mut cache = read_cache(&file);
    let key = format!("{}|{unit}", location.to_lowercase());
    let known = cache.get(&key).and_then(Value::as_object);
    let written = known.and_then(|known| known.get("_ts")?.as_f64());
    let known = known.and_then(|known| known.get("payload")?.as_object().cloned());
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default();
    let now = now.as_secs_f64();
    let marked = |mut weather: Map<String, Value>, mark: &str| {
        weather.insert(mark.to_string(), true.into());
        Some((weather.into(), true))
    };
    if let Some(known) = &known
        && !force
        && now - written.unwrap_or(0.0) < FRESH
    {
        return marked(known.clone(), "cached");
    }

    let curl = which("curl")?;
    let address = format!("https://wttr.in/{}?format=j1", escape(location));
    let page = fetch(&curl, "=https", &address);
    let weather = page.and_then(|page| weather_of(&page, location, fahrenheit));
    match (weather, known) {
        (Ok(weather), _) => {
            cache.insert(key, json!({"_ts": now, "payload": weather}));
            write_cache(&file, cache);
            Some((weather, true))
        }
        (Err(_), Some(known)) => marked(known, "stale"),
        (Err(_), None) => {
            let location = Some(location).filter(|location| !location.is_empty());
            let offline = json!({
                "ok": false,
                "offline": true,
                "location": location.unwrap_or("Local Weather"),
                "condition": "Offline",
                "icon": "weather-none-available",
                "unit": unit,
            });
            Some((offline, true))
        }
    }
}

fn demonstration(location: &str, fahrenheit: bool) -> Value {
    let location = Some(location).filter(|location| !location.is_empty());
    let [temp, feels, high, low] = if fahrenheit {
        [84, 90, 91, 77]
    } else {
        [29, 32, 33, 25]
    };
    json!({
        "ok": true,
        "sandbox": true,
        "location": location.unwrap_or("Ho Chi Minh City"),
        "temp": temp,
        "feelsLike": feels,
        "high": high,
        "low": low,
        "humidity": 68,
        "condition": "Partly Cloudy",
        "icon": DEFAULT_ICON,
        "unit": if fahrenheit { "F" } else { "C" },
    })
}

fn read_cache(file: &Path) -> Map<String, Value> {
    let read = || {
        let mut text = Vec::new();
        let file = File::open(file).ok()?;
        file.take(MAX_SIZE as u64).read_to_end(&mut text).ok()?;
        serde_json::from_slice(&text).ok()
    };
    read().unwrap_or_default()
}

/// In one step. Without a cache the next call asks again, so a failure is none.
fn write_cache(file: &Path, cache: Map<String, Value>) {
    let mut new = file.as_os_str().to_owned();
    new.push(format!(".tmp.{}", std::process::id()));
    let new = PathBuf::from(new);
    if let Some(directory) = file.parent() {
        let _ = fs::create_dir_all(directory);
    }
    let written = fs::write(&new, Value::from(cache).to_string());
    if written.and_then(|()| fs::rename(&new, file)).is_err() {
        let _ = fs::remove_file(&new);
    }
}

/// As `urllib.parse.quote`.
fn escape(text: &str) -> String {
    let mut escaped = String::new();
    for byte in text.bytes() {
        if byte.is_ascii_alphanumeric() || b"_.-~/".contains(&byte) {
            escaped.push(byte.into());
        } else {
            escaped.push_str(&format!("%{byte:02X}"));
        }
    }
    escaped
}

/// The page at `address`, if it is one: with a code of success, whole, and not
/// larger than 1 MiB. `protocols` is what `curl` may speak, also after it was
/// sent elsewhere.
pub fn fetch(curl: &Path, protocols: &str, address: &str) -> Result<Vec<u8>, String> {
    let text = |e: std::io::Error| e.to_string();
    let mut child = Command::new(curl)
        // First of all: not what the user's `.curlrc` says.
        .args(["-q", "--silent", "--fail", "--location"])
        .args(["--proto", protocols, "--proto-redir", protocols])
        .args(["--connect-timeout", "3.5", "--max-time", "10"])
        .args(["--max-filesize", "1048576"])
        .args(["--write-out", "\\n%{http_code}"])
        .args(["--user-agent", "macos-plasma-suite/1.0"])
        .args(["--header", "Accept: application/json"])
        .args(["--url", address])
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .map_err(text)?;
    let mut page = Vec::new();
    let output = child.stdout.take().ok_or("no output")?;
    // With a little more for the last line. Closed then, which ends `curl`.
    let read = output.take(MAX_SIZE as u64 + 16).read_to_end(&mut page);
    let status = child.wait().map_err(text)?;
    read.map_err(text)?;
    if !status.success() {
        return Err(format!("curl: {status}"));
    }
    let end = page.iter().rposition(|byte| *byte == b'\n');
    let code = page.split_off(end.ok_or("no status")?);
    let code = String::from_utf8_lossy(&code).trim().parse::<u16>();
    if !code.is_ok_and(|code| (200..300).contains(&code)) || page.len() > MAX_SIZE {
        return Err("the page is no weather".to_string());
    }
    Ok(page)
}

#[must_use]
pub fn icon_of(code: &str) -> &'static str {
    let code = code.parse().unwrap_or(0);
    ICONS
        .iter()
        .find(|(_, codes)| codes.contains(&code))
        .map_or(DEFAULT_ICON, |(icon, _)| icon)
}

type Part = Map<String, Value>;

/// The first part of a list. `None`: the list is empty or missing.
fn first<'a>(page: &'a Part, name: &str) -> Result<Option<&'a Part>, String> {
    match page.get(name) {
        None | Some(Value::Null) => Ok(None),
        Some(Value::Array(list)) => match list.first() {
            None => Ok(None),
            Some(Value::Object(part)) => Ok(Some(part)),
            Some(_) => Err(format!("{name} is odd")),
        },
        Some(_) => Err(format!("{name} is odd")),
    }
}

/// A text, whichever way it is written.
fn text(part: &Part, name: &str, default: &str) -> String {
    match part.get(name) {
        None => default.to_string(),
        Some(Value::String(text)) => text.trim().to_string(),
        Some(other) => other.to_string(),
    }
}

/// A number, written as a number or as a text.
fn number(part: &Part, name: &str, default: i64) -> Result<i64, String> {
    let number = match part.get(name) {
        None => return Ok(default),
        Some(Value::Number(number)) => number.as_f64(),
        Some(Value::String(text)) => text.trim().parse().ok(),
        Some(_) => None,
    };
    let number = number.filter(|number| number.is_finite());
    let number = number.ok_or_else(|| format!("{name} is no number"))?;
    #[allow(clippy::cast_possible_truncation, reason = "ends at the largest")]
    Ok(number.round_ties_even() as i64)
}

fn weather_of(page: &[u8], location: &str, fahrenheit: bool) -> Result<Value, String> {
    let page: Part =
        serde_json::from_str(&String::from_utf8_lossy(page)).map_err(|e| e.to_string())?;
    let none = Part::new();
    let now = first(&page, "current_condition")?.unwrap_or(&none);
    let day = first(&page, "weather")?.unwrap_or(&none);
    let area = first(&page, "nearest_area")?.unwrap_or(&none);
    let area = first(area, "areaName")?.map(|name| text(name, "value", ""));
    let area = area.filter(|area| !area.is_empty());
    let condition = first(now, "weatherDesc")?.map(|name| text(name, "value", "Fair"));
    let (names, temp, spread) = if fahrenheit {
        (["temp_F", "FeelsLikeF", "maxtempF", "mintempF"], 72, 4)
    } else {
        (["temp_C", "FeelsLikeC", "maxtempC", "mintempC"], 24, 3)
    };
    let [temp_name, feels, high, low] = names;
    let temp = number(now, temp_name, temp)?;
    let location = if location.is_empty() {
        area.unwrap_or_else(|| "Local Weather".to_string())
    } else {
        location.to_string()
    };
    Ok(json!({
        "ok": true,
        "location": location,
        "temp": temp,
        "feelsLike": number(now, feels, temp)?,
        "high": number(day, high, temp.saturating_add(spread))?,
        "low": number(day, low, temp.saturating_sub(spread))?,
        "humidity": number(now, "humidity", 60)?.clamp(0, 100),
        "condition": condition.unwrap_or_else(|| "Fair".to_string()),
        "icon": icon_of(&text(now, "weatherCode", "116")),
        "unit": if fahrenheit { "F" } else { "C" },
    }))
}
