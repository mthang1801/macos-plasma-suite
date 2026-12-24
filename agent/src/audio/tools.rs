//! `wpctl`, `pactl` and `kwriteconfig6`, and what the first two say as the
//! document of `audio_bridge.py status`.

use std::path::PathBuf;
use std::time::Duration;

use serde::Serialize;
use serde_json::Value;

use crate::tool;

/// How long one tool may take.
const LIMIT: Duration = Duration::from_secs(2);
const DEFAULT_SINK: &str = "@DEFAULT_AUDIO_SINK@";
const DEFAULT_SOURCE: &str = "@DEFAULT_AUDIO_SOURCE@";
const NO_LABEL: &str = "Audio Output";

/// The document of `audio_bridge.py status`.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct AudioState {
    /// There is a default sink.
    pub ok: bool,
    /// Percent, 0 to 150.
    pub volume: u32,
    pub muted: bool,
    pub mic_available: bool,
    pub mic_muted: bool,
    pub default_sink: String,
    pub default_sink_label: String,
    pub sinks: Vec<Sink>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct Sink {
    /// An identifier, so never cut.
    pub name: String,
    pub label: String,
    pub active: bool,
}

/// Where the programs are.
#[derive(Clone, Debug, Default)]
pub struct Tools {
    /// `None`: in `PATH`.
    pub dir: Option<PathBuf>,
}

impl Tools {
    async fn run(&self, program: &str, arguments: &[&str]) -> Result<Option<String>, String> {
        let path = match &self.dir {
            Some(dir) => dir.join(program),
            None => program.into(),
        };
        tool::run(&path, arguments, LIMIT).await
    }

    /// Asks the tools for everything.
    pub async fn read(&self) -> Result<Outputs, String> {
        Ok(Outputs {
            sink: self.run("wpctl", &["get-volume", DEFAULT_SINK]).await?,
            source: self.run("wpctl", &["get-volume", DEFAULT_SOURCE]).await?,
            info: self.run("pactl", &["--format=json", "info"]).await?,
            sinks: self
                .run("pactl", &["--format=json", "list", "sinks"])
                .await?,
        })
    }

    pub async fn set_volume(&self, percent: u32) -> Result<(), String> {
        let percent = format!("{percent}%");
        let arguments = ["set-volume", DEFAULT_SINK, &percent];
        self.run("wpctl", &arguments).await.map(drop)
    }

    pub async fn toggle_mute(&self) -> Result<(), String> {
        let arguments = ["set-mute", DEFAULT_SINK, "toggle"];
        self.run("wpctl", &arguments).await.map(drop)
    }

    pub async fn toggle_mic_mute(&self) -> Result<(), String> {
        let arguments = ["set-mute", DEFAULT_SOURCE, "toggle"];
        self.run("wpctl", &arguments).await.map(drop)
    }

    pub async fn set_sink(&self, name: &str) -> Result<(), String> {
        let arguments = ["set-default-sink", name];
        self.run("pactl", &arguments).await.map(drop)
    }

    pub async fn write_night_light(&self, active: bool) -> Result<(), String> {
        let active = if active { "true" } else { "false" };
        let arguments = [
            "--file",
            "kwinrc",
            "--group",
            "NightColor",
            "--key",
            "Active",
            active,
        ];
        self.run("kwriteconfig6", &arguments).await.map(drop)
    }
}

/// What each tool printed; `None`: it failed.
#[derive(Clone, Debug, Default)]
pub struct Outputs {
    /// `wpctl get-volume @DEFAULT_AUDIO_SINK@`
    pub sink: Option<String>,
    /// `wpctl get-volume @DEFAULT_AUDIO_SOURCE@`
    pub source: Option<String>,
    /// `pactl --format=json info`
    pub info: Option<String>,
    /// `pactl --format=json list sinks`
    pub sinks: Option<String>,
}

/// Percent and mute from the line of `wpctl get-volume`.
fn volume_of(output: &str) -> (u32, bool) {
    let number = output.split_once("Volume:").and_then(|(_, rest)| {
        let rest = rest.trim_start();
        let digits = |text: &str| text.bytes().take_while(u8::is_ascii_digit).count();
        let whole = digits(rest);
        let fraction = rest
            .get(whole..)
            .and_then(|rest| rest.strip_prefix('.'))
            .map_or(0, digits);
        let length = if fraction > 0 {
            whole + 1 + fraction
        } else {
            whole
        };
        rest.get(..length)?.parse::<f64>().ok()
    });
    let percent = number.map_or(0.0, |number| (number * 100.0).round_ties_even());
    // In range, so the cast is exact.
    #[allow(clippy::cast_possible_truncation, clippy::cast_sign_loss)]
    (percent.clamp(0.0, 150.0) as u32, output.contains("[MUTED]"))
}

/// Python's `str(value or "")`, for what `pactl` can say.
fn text(value: Option<&Value>) -> String {
    match value {
        Some(Value::String(text)) => text.clone(),
        Some(Value::Number(n)) if n.as_f64() != Some(0.0) => n.to_string(),
        _ => String::new(),
    }
}

impl Outputs {
    /// `pactl` did not work. (`wpctl` also fails when there is no device.)
    #[must_use]
    pub fn incomplete(&self) -> bool {
        self.info.is_none() || self.sinks.is_none()
    }

    #[must_use]
    pub fn state(&self) -> AudioState {
        let parse = |output: &Option<String>| -> Value {
            let output = output.as_deref().unwrap_or_default();
            serde_json::from_str(output).unwrap_or_default()
        };
        let default_sink = text(parse(&self.info).get("default_sink_name"));
        let sinks: Vec<Sink> = parse(&self.sinks)
            .as_array()
            .into_iter()
            .flatten()
            // The helper stops at an entry it cannot read.
            .map_while(Value::as_object)
            .map(|sink| {
                let name = text(sink.get("name"));
                let label = Some(text(sink.get("description")));
                Sink {
                    label: label.filter(|l| !l.is_empty()).unwrap_or(name.clone()),
                    active: !name.is_empty() && name == default_sink,
                    name,
                }
            })
            .collect();
        let label = match sinks.iter().rfind(|sink| sink.active) {
            Some(sink) => sink.label.clone(),
            None => NO_LABEL.to_string(),
        };
        let (volume, muted) = self.sink.as_deref().map_or((0, false), volume_of);
        AudioState {
            ok: self.sink.is_some(),
            volume,
            muted,
            mic_available: self.source.is_some(),
            mic_muted: self.source.as_deref().is_some_and(|line| volume_of(line).1),
            default_sink,
            default_sink_label: label,
            sinks,
        }
    }
}

#[cfg(test)]
#[allow(clippy::unwrap_used, clippy::indexing_slicing)]
mod tests {
    use super::*;
    use serde_json::Value;
    use std::fs;
    use std::path::Path;

    fn output(tool: &Value) -> Option<String> {
        (tool["code"] == 0).then(|| tool["output"].as_str().unwrap().to_string())
    }

    /// `tests/agent/audio_golden.py` recorded the answers of the Python helper.
    #[test]
    fn answers_like_the_python_helper() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("../tests/agent/audio_golden");
        let mut cases = 0;
        let mut wrong = Vec::new();
        for file in fs::read_dir(dir).unwrap() {
            let path = file.unwrap().path();
            let case: Value = serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
            let tools = &case["tools"];
            let outputs = Outputs {
                sink: output(&tools["sink"]),
                source: output(&tools["source"]),
                info: output(&tools["info"]),
                sinks: output(&tools["sinks"]),
            };
            let state = serde_json::to_value(outputs.state()).unwrap();
            if state != case["answer"] {
                wrong.push(format!(
                    "{}\n  is     {state}\n  should {}",
                    path.file_stem().unwrap().display(),
                    case["answer"]
                ));
            }
            cases += 1;
        }
        assert!(cases >= 21, "only {cases} cases");
        assert!(wrong.is_empty(), "{}", wrong.join("\n"));
    }

    #[test]
    fn without_any_tool_nothing_is_ok() {
        let state = Outputs::default().state();
        assert!(!state.ok && !state.mic_available && state.sinks.is_empty());
        assert_eq!(state.default_sink_label, "Audio Output");
    }

    #[test]
    fn absurd_numbers_stay_in_range() {
        for (text, percent) in [
            ("Volume: 99999999999999999999999999", 150),
            ("Volume: -1", 0),
            ("Volume: 0.", 0),
            ("Volume:0.5", 50),
            ("Volume: 0.5.5", 50),
        ] {
            let outputs = Outputs {
                sink: Some(text.into()),
                ..Outputs::default()
            };
            assert_eq!(outputs.state().volume, percent, "{text}");
        }
    }
}
