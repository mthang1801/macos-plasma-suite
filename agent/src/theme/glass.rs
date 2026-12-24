//! `glass apply LEVEL [TINT] [--dry-run]`: one appearance for all widgets.

use serde_json::{Map, Value, json};

use super::{Desktop, after_mark, turn, wait_for};

const SCRIPT: &str = include_str!("glass.js");
const TINTS: [(i64, &str); 5] = [
    (-1, "keep"),
    (0, "auto"),
    (1, "clear"),
    (2, "dark"),
    (3, "light"),
];

/// Runs `glass ARGUMENTS`: the answer and whether it went well. `None`: wrong
/// arguments.
#[must_use]
pub fn run(arguments: &[String]) -> Option<(Value, bool)> {
    let is_dry = |argument: &&String| argument.as_str() == "--dry-run";
    let dry_run = arguments.iter().any(|argument| is_dry(&argument));
    let arguments: Vec<&str> = arguments
        .iter()
        .filter(|argument| !is_dry(argument))
        .map(String::as_str)
        .collect();
    let (level, tint) = match arguments.as_slice() {
        ["apply", level] => (level, "-1"),
        ["apply", level, tint] => (level, *tint),
        _ => return None,
    };
    let level: f64 = level.trim().parse().ok()?;
    if !level.is_finite() {
        return None;
    }
    let level = whole(level.clamp(-1.0, 101.0)).clamp(0, 100);
    let tint = tint.trim().parse().unwrap_or(-1);
    let (tint, name) = TINTS
        .into_iter()
        .find(|(known, _)| *known == tint)
        .unwrap_or((-1, "keep"));

    let profile = profile(level, tint);
    let script = SCRIPT
        .replace("@DRY_RUN@", if dry_run { "true" } else { "false" })
        .replace("@PROFILE@", &profile.to_string());
    let evaluate = async { Desktop::connect().await?.evaluate(&script).await };
    let turn = if dry_run { Ok(None) } else { turn() };
    let output = match turn {
        Ok(_turn) => wait_for(evaluate).unwrap_or_else(|| Err("no runtime".to_string())),
        Err(error) => Err(error),
    };

    let mut answer = Map::from_iter(
        [
            ("dryRun", dry_run.into()),
            ("level", level.into()),
            ("tintMode", tint.into()),
            ("tintName", name.into()),
            ("profile", profile),
        ]
        .map(|(name, value): (&str, Value)| (name.to_string(), value)),
    );
    let mut add = |name: &str, value: Value| answer.insert(name.to_string(), value);
    // What it would set is known without a desktop too.
    let well = output.is_ok() || dry_run;
    add("ok", well.into());
    let mut updated = 0;
    match output {
        Ok(output) => {
            let result = after_mark(&output, "__SYNC_RESULT__|").unwrap_or_default();
            let (number, widgets) = result.split_once('|').unwrap_or((result, ""));
            let widgets = widgets.trim().split(',').filter(|name| !name.is_empty());
            updated = number.parse::<u32>().unwrap_or(0);
            add("widgets", widgets.collect::<Vec<_>>().into());
        }
        Err(error) if dry_run => {
            add("plasmaReachable", false.into());
            add("note", error.into());
        }
        Err(error) => {
            add("widgets", json!([]));
            add("error", error.into());
        }
    }
    add("updated", updated.into());
    Some((answer.into(), well))
}

/// As Python's `round`.
fn whole(number: f64) -> i64 {
    #[allow(clippy::cast_possible_truncation, reason = "0 to 100 or close to it")]
    let whole = number.round_ties_even() as i64;
    whole
}

/// What each widget gets at that level, 0 clear to 100 solid.
#[must_use]
pub fn profile(level: i64, tint: i64) -> Value {
    let intensity = match level {
        ..35 => 2,
        35..75 => 1,
        _ => 0,
    };
    let at = |start: u8, slope: f64| {
        let level = f64::from(i32::try_from(level).unwrap_or(0));
        whole(f64::from(start) + level * slope)
    };
    let widget = |keys: &[(&str, i64)]| {
        let mut widget = Map::from_iter([("glassIntensity".to_string(), intensity.into())]);
        widget.extend(
            keys.iter()
                .map(|(key, value)| ((*key).to_string(), (*value).into())),
        );
        if tint >= 0 {
            widget.insert("glassTintMode".to_string(), tint.into());
        }
        Value::from(widget)
    };
    json!({
        "level": level,
        "intensity": intensity,
        "tintMode": tint,
        "topbar": widget(&[("panelOpacity", at(8, 0.42)), ("menuOpacity", at(22, 0.46))]),
        "controlcenter": widget(&[
            ("tileOpacity", at(18, 0.50)),
            ("sheetOpacity", at(6, 0.36)),
            ("suiteGlassLevel", level),
        ]),
        "dock": widget(&[("glassOpacity", at(4, 0.44))]),
        "island": widget(&[("popupOpacity", at(22, 0.48))]),
        "notifications": widget(&[("popupOpacity", at(38, 0.44))]),
        "visualintelligence": widget(&[("popupOpacity", at(36, 0.44))]),
    })
}
