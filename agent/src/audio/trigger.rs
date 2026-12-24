//! Pure: does a PipeWire document change anything the audio state shows?
//!
//! The values themselves come from `wpctl` and `pactl`, which know the rules of
//! WirePlumber. So an answer too many costs one reading, and nothing more.

use std::collections::BTreeMap;
use std::hash::{DefaultHasher, Hash, Hasher};

use serde_json::Value;

/// Most objects that are remembered.
pub const MAX_OBJECTS: usize = 4096;

/// The nodes `wpctl` and `pactl` can name.
const CLASSES: &[&str] = &[
    "Audio/Sink",
    "Audio/Source",
    "Audio/Source/Virtual",
    "Audio/Duplex",
];
/// What the state shows of a node or a device, as JSON pointers.
const SHOWN: &[&str] = &[
    "/info/props/media.class",
    "/info/props/node.name",
    "/info/props/node.description",
    "/info/params/Props",
    "/info/params/Profile",
    "/info/params/Route",
];

/// What `pw-dump` has described so far, as far as the audio state shows it.
#[derive(Debug, Default)]
pub struct Trigger {
    /// A digest of what the state shows of each object.
    objects: BTreeMap<u32, u64>,
}

/// `None`: the state does not show this object.
fn digest(entry: &Value) -> Option<u64> {
    let class = |pointer| entry.pointer(pointer).and_then(Value::as_str);
    let mut hasher = DefaultHasher::new();
    match entry.get("type")?.as_str()? {
        "PipeWire:Interface:Node" => {
            CLASSES
                .contains(&class("/info/props/media.class")?)
                .then_some(())?;
        }
        "PipeWire:Interface:Device" => {
            (class("/info/props/media.class")? == "Audio/Device").then_some(())?;
        }
        // Its documents name only the keys that changed, a deleted one not at
        // all: each of them counts.
        "PipeWire:Interface:Metadata" => {
            return (class("/props/metadata.name")? == "default").then_some(0);
        }
        _ => return None,
    }
    for pointer in SHOWN {
        entry
            .pointer(pointer)
            .map(Value::to_string)
            .hash(&mut hasher);
    }
    // 0 is the metadata.
    Some(hasher.finish().max(1))
}

impl Trigger {
    /// How many objects are remembered.
    #[must_use]
    pub fn known(&self) -> usize {
        self.objects.len()
    }

    /// Takes one document (an array of objects, `"info": null` removes).
    pub fn apply(&mut self, document: &Value) -> bool {
        let mut changed = false;
        for entry in document.as_array().into_iter().flatten() {
            let Some(id) = entry
                .get("id")
                .and_then(Value::as_u64)
                .and_then(|id| u32::try_from(id).ok())
            else {
                continue;
            };
            let Some(digest) = digest(entry) else {
                changed |= self.objects.remove(&id).is_some();
                continue;
            };
            changed |= digest == 0 || self.objects.get(&id) != Some(&digest);
            if self.objects.len() < MAX_OBJECTS || self.objects.contains_key(&id) {
                self.objects.insert(id, digest);
            }
        }
        changed
    }
}

#[cfg(test)]
#[allow(clippy::unwrap_used, clippy::indexing_slicing)]
mod tests {
    use super::*;
    use serde_json::json;

    fn node(id: u32, class: &str) -> Value {
        json!({"id": id, "type": "PipeWire:Interface:Node", "info": {
            "state": "suspended",
            "props": {"media.class": class, "node.name": "name", "node.description": "Label"},
            "params": {"Props": [{"volume": 1.0, "mute": false, "channelVolumes": [0.5, 0.5]}, {}]}}})
    }

    fn device(id: u32) -> Value {
        json!({"id": id, "type": "PipeWire:Interface:Device", "info": {
            "props": {"media.class": "Audio/Device", "device.name": "card"},
            "params": {
                "Profile": [{"index": 1, "name": "HiFi"}],
                "Route": [{"index": 3, "direction": "Output", "device": 3,
                           "props": {"mute": false, "channelVolumes": [0.5, 0.5]}}]}}})
    }

    fn metadata(name: &str, sink: &str) -> Value {
        json!({"id": 39, "type": "PipeWire:Interface:Metadata", "props": {"metadata.name": name},
               "metadata": [{"subject": 0, "key": "default.audio.sink", "value": {"name": sink}}]})
    }

    fn gone(id: u32) -> Value {
        json!({"id": id, "info": null})
    }

    fn knows(objects: &[Value]) -> Trigger {
        let mut trigger = Trigger::default();
        trigger.apply(&Value::Array(objects.to_vec()));
        trigger
    }

    /// `object` with the value at the JSON pointer `path` replaced.
    fn with(mut object: Value, path: &str, value: Value) -> Value {
        *object.pointer_mut(path).unwrap() = value;
        object
    }

    #[test]
    fn a_sink_or_source_comes_and_goes() {
        for class in [
            "Audio/Sink",
            "Audio/Source",
            "Audio/Source/Virtual",
            "Audio/Duplex",
        ] {
            let mut trigger = Trigger::default();
            assert!(trigger.apply(&json!([node(5, class)])), "{class} new");
            assert!(!trigger.apply(&json!([node(5, class)])), "{class} again");
            assert!(trigger.apply(&json!([gone(5)])), "{class} gone");
            assert!(!trigger.apply(&json!([gone(5)])), "{class} gone twice");
        }
    }

    #[test]
    fn what_the_state_shows_of_a_node() {
        let props = "/info/params/Props/0";
        for (path, value) in [
            (format!("{props}/volume"), json!(0.5)),
            (format!("{props}/mute"), json!(true)),
            (format!("{props}/channelVolumes"), json!([0.5, 0.4])),
            ("/info/props/node.description".into(), json!("Other")),
            ("/info/props/node.name".into(), json!("other")),
        ] {
            let mut trigger = knows(&[node(5, "Audio/Sink")]);
            let changed = with(node(5, "Audio/Sink"), &path, value);
            assert!(trigger.apply(&json!([changed])), "{path}");
            assert!(!trigger.apply(&json!([changed])), "{path} again");
        }
    }

    #[test]
    fn playing_and_stopping_is_no_change() {
        let mut trigger = knows(&[node(5, "Audio/Sink")]);
        let running = with(node(5, "Audio/Sink"), "/info/state", json!("running"));
        assert!(!trigger.apply(&json!([running])));
    }

    #[test]
    fn a_device_has_routes_and_profiles() {
        let mut trigger = Trigger::default();
        assert!(trigger.apply(&json!([device(44)])));
        assert!(!trigger.apply(&json!([device(44)])));
        for (path, value) in [
            ("/info/params/Route/0/props/mute", json!(true)),
            ("/info/params/Route/0/props/channelVolumes", json!([0.1])),
            ("/info/params/Route/0/index", json!(4)),
            ("/info/params/Profile/0/index", json!(2)),
        ] {
            let mut trigger = knows(&[device(44)]);
            assert!(
                trigger.apply(&json!([with(device(44), path, value)])),
                "{path}"
            );
        }
        assert!(trigger.apply(&json!([gone(44)])));
        let camera = with(device(45), "/info/props/media.class", json!("Video/Device"));
        assert!(!trigger.apply(&json!([camera])));
    }

    #[test]
    fn default_devices_always_count() {
        let mut trigger = Trigger::default();
        assert!(trigger.apply(&json!([metadata("default", "a")])));
        // A deleted key leaves a document that names nothing.
        let empty = with(metadata("default", "a"), "/metadata", json!([]));
        assert!(trigger.apply(&json!([empty])));
        assert!(trigger.apply(&json!([gone(39)])));
        assert!(!trigger.apply(&json!([metadata("settings", "a")])));
        assert!(!trigger.apply(&json!([gone(39)])));
    }

    #[test]
    fn other_objects_change_nothing() {
        let mut trigger = Trigger::default();
        for class in ["Stream/Output/Audio", "Stream/Input/Audio", "Video/Source"] {
            assert!(!trigger.apply(&json!([node(7, class)])), "{class}");
            assert!(!trigger.apply(&json!([gone(7)])), "{class} gone");
        }
        assert!(
            !trigger.apply(&json!([{"id": 8, "type": "PipeWire:Interface:Client",
                                        "info": {"props": {"application.name": "x"}}}]))
        );
    }

    #[test]
    fn an_id_used_again_is_a_new_object() {
        let mut trigger = knows(&[node(5, "Audio/Sink")]);
        assert!(trigger.apply(&json!([node(5, "Stream/Output/Audio")])));
        assert!(!trigger.apply(&json!([gone(5)])));
    }

    #[test]
    fn one_change_among_many_counts() {
        let mut trigger = knows(&[node(5, "Audio/Sink")]);
        let muted = with(
            node(5, "Audio/Sink"),
            "/info/params/Props/0/mute",
            json!(true),
        );
        assert!(trigger.apply(&json!([node(9, "Video/Source"), muted, gone(77)])));
    }

    #[test]
    fn it_remembers_a_bounded_number() {
        let many: Vec<Value> = (0..5000).map(|id| node(id, "Audio/Sink")).collect();
        let mut trigger = knows(&many);
        assert!(trigger.known() <= MAX_OBJECTS);
        // One it does not remember still counts.
        assert!(trigger.apply(&json!([node(4999, "Audio/Sink")])));
    }

    #[test]
    fn odd_documents_are_harmless() {
        let mut trigger = Trigger::default();
        for document in [
            json!(null),
            json!({}),
            json!([null, 1, "x", {}]),
            json!([{"id": -1, "info": null}, {"id": 1.5}, {"id": 5, "type": 7}]),
            json!([{"id": 5, "type": "PipeWire:Interface:Node", "info": 3}]),
        ] {
            assert!(!trigger.apply(&document), "{document}");
        }
    }
}
