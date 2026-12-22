//! The agent must build the same document as `system_services_probe.py`.
//! The goldens in `tests/agent/golden` are the probe's own answers to the raw
//! inputs in `tests/agent/fixtures` (see `tests/agent/golden.py`).

use std::collections::HashMap;
use std::fs;
use std::path::PathBuf;

use macosglass_agent::services::camera::filter_users;
use macosglass_agent::services::dbus_sources::{InhibitionRow, inhibitions_from, night_light_from};
use macosglass_agent::services::model::{Facts, State, build_state};
use macosglass_agent::services::pipewire::ObjectStore;
use serde_json::{Value, json};
use zbus::zvariant::OwnedValue;

fn data_dir() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../tests/agent")
}

fn read_json(path: PathBuf) -> Value {
    let text = fs::read_to_string(&path).unwrap_or_else(|e| panic!("{}: {e}", path.display()));
    serde_json::from_str(&text).unwrap_or_else(|e| panic!("{}: {e}", path.display()))
}

fn property_map(properties: &Value) -> HashMap<String, OwnedValue> {
    properties
        .as_object()
        .expect("night_light is an object")
        .iter()
        .map(|(name, value)| {
            let value = match value {
                Value::Bool(b) => OwnedValue::from(*b),
                Value::Number(n) => {
                    OwnedValue::from(u32::try_from(n.as_u64().expect("unsigned")).expect("u32"))
                }
                other => panic!("property {name}: {other}"),
            };
            (name.clone(), value)
        })
        .collect()
}

/// Raw input of one case, through the agent's own parsers.
fn facts(case: &Value) -> Facts {
    let mut store = ObjectStore::default();
    store.apply(&case["pipewire"]);

    let users: Vec<(String, String)> =
        serde_json::from_value(case["video_users"].clone()).expect("video_users");
    let rows: Option<Vec<InhibitionRow>> =
        serde_json::from_value(case["inhibitions"].clone()).expect("inhibitions");
    let night_light = &case["night_light"];

    Facts {
        pipewire: store.objects(),
        video_users: filter_users(users),
        inhibitions: inhibitions_from(rows.unwrap_or_default()),
        night_light: (!night_light.is_null()).then(|| night_light_from(&property_map(night_light))),
        location_in_use: case["location"].as_bool().unwrap_or(false),
    }
}

fn document(facts: &Facts) -> Value {
    serde_json::to_value(build_state(facts)).expect("State serialises")
}

fn check(name: &str) {
    let fixture = read_json(data_dir().join(format!("fixtures/{name}.json")));
    let golden = read_json(data_dir().join(format!("golden/{name}.json")));
    let cases = fixture["cases"].as_array().expect("cases");
    let answers = golden.as_array().expect("golden is an array");
    assert_eq!(cases.len(), answers.len(), "run tests/agent/golden.py");
    assert!(!cases.is_empty());
    for (case, expected) in cases.iter().zip(answers) {
        assert_eq!(&document(&facts(case)), expected, "case: {}", case["name"]);
    }
}

macro_rules! golden {
    ($($name:ident),* $(,)?) => {
        const COVERED: &[&str] = &[$(stringify!($name)),*];
        $(
            #[test]
            fn $name() {
                check(stringify!($name));
            }
        )*
    };
}

golden!(
    idle,
    mic_stream,
    mic_two_streams_same_app,
    mic_ignored_monitors,
    loopback_capture,
    peak_ignored,
    mic_hardware_only,
    camera_stream,
    camera_hardware_only,
    screen_cast,
    plasmashell_screencast_ignored,
    camera_v4l2_only,
    camera_v4l2_ignored_when_pipewire_has_camera,
    app_name_fallbacks,
    inhibitions,
    night_light_missing,
    night_light_running,
    location,
    dot_priority,
    one_service_label,
    many_services_label,
    malformed,
);

#[test]
fn every_fixture_has_a_test() {
    let mut fixtures: Vec<String> = fs::read_dir(data_dir().join("fixtures"))
        .expect("fixtures")
        .map(|entry| entry.expect("entry").path())
        .map(|path| {
            path.file_stem()
                .expect("name")
                .to_string_lossy()
                .into_owned()
        })
        .collect();
    fixtures.sort();
    let mut covered = COVERED.to_vec();
    covered.sort_unstable();
    assert_eq!(fixtures, covered);
}

fn running_node(id: u32, props: Value) -> Value {
    json!({"id": id, "type": "PipeWire:Interface:Node",
           "info": {"state": "running", "props": props}})
}

fn state_of(objects: Vec<Value>) -> State {
    let mut store = ObjectStore::default();
    store.apply(&Value::Array(objects));
    build_state(&Facts {
        pipewire: store.objects(),
        ..Facts::default()
    })
}

// Intended difference from the probe, so not a golden.
#[test]
fn long_strings_are_cut() {
    // 2, 3 and 4 byte characters: a cut by bytes would split one of them.
    let app = "é€🎙".repeat(100);
    let media = "Đ🎵".repeat(200);
    let state = state_of(vec![running_node(
        50,
        json!({"media.class": "Stream/Input/Audio",
               "application.name": app, "media.name": media}),
    )]);
    let cut = |s: &str| s.chars().take(256).collect::<String>();
    assert_eq!(state.services.len(), 1);
    assert_eq!(state.services[0].app_name, cut(&app));
    assert_eq!(state.services[0].detail, cut(&media));
    assert!(state.services[0].id.chars().count() <= 256 + 16);
    assert!(state.pill_label.chars().count() <= 256 + 32);

    // Strings from D-Bus and /proc are cut too.
    let long = "ü".repeat(1000);
    let state = build_state(&Facts {
        video_users: filter_users(vec![("cam".into(), long.clone())]),
        inhibitions: inhibitions_from(vec![(
            long.clone(),
            long.clone(),
            long.clone(),
            "block".into(),
            1,
        )]),
        ..Facts::default()
    });
    assert_eq!(state.services.len(), 2);
    assert_eq!(state.services[0].detail, cut(&long));
    let inhibition = &state.services[1];
    assert_eq!(inhibition.app_name, cut(&long));
    // "<reason> (<what>)" made of two cut strings.
    assert!(inhibition.detail.chars().count() <= 2 * 256 + 3);
}

// Intended difference from the probe, so not a golden.
#[test]
fn more_than_256_services() {
    let objects = (0..300)
        .map(|i| {
            running_node(
                100 + i,
                json!({"media.class": "Stream/Input/Audio",
                       "application.name": format!("app-{i:03}")}),
            )
        })
        .collect();
    let state = state_of(objects);
    assert_eq!(state.services.len(), 256);
    assert_eq!(state.active_count, 256);
    assert_eq!(state.pill_label, "System Services (256)");
    assert_eq!(state.services[0].app_name, "app-000");
    assert_eq!(state.services[255].app_name, "app-255");
}

// The probe crashes on these; the agent treats them as empty.
#[test]
fn null_info_or_props_of_a_running_object_is_ignored() {
    let state = state_of(vec![
        json!({"id": 31, "type": "PipeWire:Interface:Client", "info": {"props": null}}),
        json!({"id": 32, "type": "PipeWire:Interface:Node", "info": null}),
        running_node(33, Value::Null),
        running_node(
            34,
            json!({"media.class": "Stream/Input/Audio", "client.id": 31,
                   "node.name": "still-listed"}),
        ),
    ]);
    assert_eq!(state.services.len(), 1);
    assert_eq!(state.services[0].app_name, "still-listed");
}

const KEYS: &[&str] = &[
    "id",
    "type",
    "info",
    "state",
    "props",
    "media.class",
    "media.name",
    "node.name",
    "node.description",
    "application.name",
    "application.process.binary",
    "client.id",
    "stream.capture.sink",
];

/// xorshift64, so a failure can be repeated.
struct Random(u64);

impl Random {
    fn below(&mut self, n: u64) -> u64 {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 7;
        self.0 ^= self.0 << 17;
        self.0 % n
    }

    fn pick<'a>(&mut self, from: &[&'a str]) -> &'a str {
        from[usize::try_from(self.below(from.len() as u64)).expect("small")]
    }

    fn value(&mut self, depth: u32) -> Value {
        const WORDS: &[&str] = &[
            "",
            "running",
            "PipeWire:Interface:Node",
            "PipeWire:Interface:Client",
            "Stream/Input/Audio",
            "Stream/Input/Video",
            "Audio/Source",
            "Video/Source",
            "plasmashell",
            "Đường 🎙️",
            "org.kde.x",
            "/",
            ".",
        ];
        match self.below(if depth == 0 { 4 } else { 6 }) {
            0 => Value::Null,
            1 => Value::Bool(self.below(2) == 0),
            2 => match self.below(4) {
                0 => json!(self.below(5)),
                1 => json!(-1),
                2 => json!(u64::MAX),
                _ => json!(1.5),
            },
            3 => json!(self.pick(WORDS)),
            4 => Value::Array((0..self.below(4)).map(|_| self.value(depth - 1)).collect()),
            _ => self.object(depth - 1),
        }
    }

    fn object(&mut self, depth: u32) -> Value {
        // Often shaped like a real object, so the deeper code is reached.
        if self.below(2) == 0 {
            let mut props = serde_json::Map::new();
            for key in [
                "media.class",
                "media.name",
                "node.name",
                "application.name",
                "client.id",
            ] {
                if self.below(3) != 0 {
                    props.insert(key.into(), self.value(depth.min(1)));
                }
            }
            if self.below(2) == 0 {
                props.insert(
                    "media.class".into(),
                    json!(self.pick(&["Stream/Input/Audio", "Video/Source"])),
                );
            }
            return json!({"id": self.below(20),
                          "type": self.pick(&["PipeWire:Interface:Node", "PipeWire:Interface:Client"]),
                          "info": {"state": "running", "props": props}});
        }
        let mut object = serde_json::Map::new();
        for _ in 0..self.below(5) {
            let key = self.pick(KEYS).to_string();
            let value = self.value(depth);
            object.insert(key, value);
        }
        Value::Object(object)
    }
}

#[test]
fn random_input_never_panics() {
    let mut random = Random(0x2026_1222_5eed);
    let mut store = ObjectStore::default();
    for _ in 0..2000 {
        let object = random.object(3);
        store.apply(&Value::Array(vec![object.clone()]));
        // Documents that are not an array of objects, too.
        store.apply(&object);
        let state = build_state(&Facts {
            pipewire: store.objects(),
            ..Facts::default()
        });
        assert_eq!(state.active_count, state.services.len());
    }
}
