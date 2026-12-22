//! Pure: facts in, the `State` document of the Python probe out.

use std::collections::{HashMap, HashSet};

use serde::Serialize;

use super::pipewire::{PwKind, PwObject};

/// Strings from outside are cut to this many characters.
pub const MAX_STRING: usize = 256;
/// Most entries the document lists.
pub const MAX_SERVICES: usize = 256;

/// Level meters and tools that record without listening.
const IGNORED_MONITOR_APPS: &[&str] = &[
    "plasmashell",
    "pavucontrol",
    "pavucontrol-qt",
    "pw-top",
    "pw-dump",
    "systemsettings",
];

/// The first `limit` characters.
pub(crate) fn bounded(text: &str, limit: usize) -> String {
    text.chars().take(limit).collect()
}

/// The newest facts of all sources.
#[derive(Clone, Debug, Default)]
pub struct Facts {
    /// Running nodes and clients, ascending id.
    pub pipewire: Vec<PwObject>,
    /// `(comm, device path)`, already filtered.
    pub video_users: Vec<(String, String)>,
    pub inhibitions: Vec<Inhibition>,
    /// `None`: not available.
    pub night_light: Option<NightLight>,
    pub location_in_use: bool,
}

/// One sleep or screen lock blocker.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Inhibition {
    pub what: String,
    pub app: String,
    pub reason: String,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct NightLight {
    pub available: bool,
    pub enabled: bool,
    pub running: bool,
    pub inhibited: bool,
    pub temperature: u32,
}

impl Default for NightLight {
    /// What the probe reports when there is no Night Light.
    fn default() -> Self {
        Self {
            available: false,
            enabled: false,
            running: false,
            inhibited: false,
            temperature: 6500,
        }
    }
}

/// One entry of the list in the Control Center.
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Service {
    pub id: String,
    pub category: String,
    pub category_label: String,
    pub app_name: String,
    pub detail: String,
    pub color: String,
    pub active: bool,
}

/// The document of `system_services_probe.py`.
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct State {
    pub ok: bool,
    pub dot_category: String,
    pub dot_color: String,
    pub pill_label: String,
    pub active_count: usize,
    pub night_light: NightLight,
    pub services: Vec<Service>,
}

/// In the order in which they claim the dot of the pill.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
enum Category {
    Camera,
    Microphone,
    Screen,
    AudioCapture,
    Location,
    Inhibition,
}

impl Category {
    const DOT_PRIORITY: [Self; 6] = [
        Self::Camera,
        Self::Microphone,
        Self::Screen,
        Self::AudioCapture,
        Self::Location,
        Self::Inhibition,
    ];

    /// `(name, label, colour)`
    fn words(self) -> (&'static str, &'static str, &'static str) {
        match self {
            Self::Camera => ("camera", "Camera", "#30D158"),
            Self::Microphone => ("microphone", "Microphone", "#FF9F0A"),
            Self::Screen => ("screen", "Screen Recording", "#BF5AF2"),
            Self::AudioCapture => ("audio_capture", "System Audio Capture", "#BF5AF2"),
            Self::Location => ("location", "Location Services", "#0A84FF"),
            Self::Inhibition => ("inhibition", "Preventing Sleep", "#0A84FF"),
        }
    }

    fn entry(self, id: String, app_name: &str, detail: String) -> Service {
        let (name, label, color) = self.words();
        Service {
            id,
            category: name.to_string(),
            category_label: label.to_string(),
            app_name: app_name.to_string(),
            detail,
            color: color.to_string(),
            active: true,
        }
    }
}

/// The entries so far, one per category and name.
#[derive(Default)]
struct List {
    services: Vec<Service>,
    seen: HashSet<(Category, String)>,
    categories: HashSet<Category>,
}

impl List {
    fn add(&mut self, category: Category, name: &str, service: impl FnOnce() -> Service) {
        if self.seen.insert((category, name.to_string())) {
            self.categories.insert(category);
            self.services.push(service());
        }
    }

    /// A stream: its media name says what it does, if it has one.
    fn add_stream(&mut self, category: Category, app: &str, media: &str) {
        self.add(category, app, || {
            let id = format!("pw:{}:{app}", category.words().0);
            let detail = first_of(&[media], category.words().1);
            category.entry(id, app, detail.to_string())
        });
    }
}

/// The media classes [`add_pipewire`] lists; nodes of others are not kept.
pub(crate) const MEDIA_CLASSES: [&str; 5] = [
    "Stream/Input/Audio",
    "Stream/Output/Video",
    "Stream/Input/Video",
    "Audio/Source",
    "Video/Source",
];

fn first_of<'a>(candidates: &[&'a str], otherwise: &'a str) -> &'a str {
    candidates
        .iter()
        .copied()
        .find(|text| !text.is_empty())
        .unwrap_or(otherwise)
}

fn add_pipewire(list: &mut List, objects: &[PwObject]) {
    let clients: HashMap<u32, &str> = objects
        .iter()
        .filter(|object| object.kind == PwKind::Client)
        .map(|client| (client.id, client.application_name.as_str()))
        .collect();

    let mut has_microphone_stream = false;
    let mut has_camera_stream = false;
    // Running devices, listed only when no stream says who uses them.
    let mut microphones = Vec::new();
    let mut cameras = Vec::new();

    for node in objects.iter().filter(|object| object.kind == PwKind::Node) {
        let client = node
            .client_id
            .and_then(|id| clients.get(&id).copied())
            .unwrap_or("");
        let app = first_of(
            &[
                &node.application_name,
                client,
                &node.process_binary,
                &node.node_name,
            ],
            "Unknown App",
        )
        .trim();
        let app_lower = app.to_lowercase();
        let node_lower = node.node_name.to_lowercase();

        match node.media_class.as_str() {
            "Stream/Input/Audio" => {
                if IGNORED_MONITOR_APPS.contains(&app_lower.as_str()) {
                    continue;
                }
                if node_lower.contains("peak")
                    && ["", "plasmashell", "pipewire-pulse"].contains(&app_lower.as_str())
                {
                    continue;
                }
                let category = if node.capture_sink {
                    Category::AudioCapture
                } else {
                    has_microphone_stream = true;
                    Category::Microphone
                };
                list.add_stream(category, app, &node.media_name);
            }
            "Stream/Output/Video" | "Stream/Input/Video" => {
                if app_lower == "plasmashell" && node_lower.contains("plasma-screencast") {
                    continue;
                }
                let media_lower = node.media_name.to_lowercase();
                let is_screen = node_lower.contains("screencast")
                    || app_lower.contains("kwin_wayland")
                    || app_lower.contains("spectacle")
                    || media_lower.contains("screen")
                    || media_lower.contains("desktop");
                let category = if is_screen {
                    Category::Screen
                } else {
                    has_camera_stream = true;
                    Category::Camera
                };
                let shown = if app_lower == "kwin_wayland" {
                    "Screen Cast"
                } else {
                    app
                };
                list.add_stream(category, shown, &node.media_name);
            }
            "Audio/Source" => microphones.push(first_of(
                &[&node.node_description, &node.node_name],
                "Microphone",
            )),
            "Video/Source" => cameras.push(first_of(
                &[&node.node_description, &node.node_name],
                "Camera",
            )),
            _ => {}
        }
    }

    if !has_microphone_stream {
        add_devices(
            list,
            Category::Microphone,
            "mic-hw",
            "Audio Input",
            &microphones,
        );
    }
    if !has_camera_stream {
        add_devices(list, Category::Camera, "cam-hw", "Video Device", &cameras);
    }
}

fn add_devices(list: &mut List, category: Category, kind: &str, app: &str, devices: &[&str]) {
    for device in devices.iter().take(2) {
        list.add(category, device, || {
            let id = format!("pw:{kind}:{device}");
            category.entry(id, app, device.to_string())
        });
    }
}

/// `org.kde.PowerDevil` → `Powerdevil`, `/usr/bin/vlc` → `vlc`.
fn pretty_app(raw: &str) -> String {
    let mut text = raw.trim().to_string();
    if let Some((_, base)) = text.rsplit_once('/') {
        text = base.to_string();
    }
    if text.contains('.') && !text.starts_with('.') {
        let mut parts = text.split('.').filter(|part| !part.is_empty());
        let domain = parts.next().unwrap_or_default().to_lowercase();
        if let Some(last) = parts.next_back()
            && ["org", "com", "net", "io", "dev"].contains(&domain.as_str())
        {
            let mut letters = last.chars();
            text = match letters.next() {
                Some(first) => first
                    .to_uppercase()
                    .chain(letters.flat_map(char::to_lowercase))
                    .collect(),
                None => String::new(),
            };
        }
    }
    if text.is_empty() {
        "System Service".to_string()
    } else {
        text
    }
}

fn add_inhibitions(list: &mut List, inhibitions: &[Inhibition]) {
    for inhibition in inhibitions {
        let what = first_of(&[&inhibition.what], "sleep").trim();
        let app = first_of(&[&inhibition.app], "Power Management");
        let app = bounded(&pretty_app(app), MAX_STRING);
        let reason = inhibition.reason.trim();
        let detail = if reason.is_empty() {
            format!("Blocking {what}")
        } else {
            format!("{reason} ({what})")
        };
        // One entry per app and kind of blocking.
        list.add(Category::Inhibition, &format!("{app}\0{what}"), || {
            Category::Inhibition.entry(format!("inh:{what}:{app}"), &app, detail)
        });
    }
}

pub fn build_state(facts: &Facts) -> State {
    let mut list = List::default();
    add_pipewire(&mut list, &facts.pipewire);
    // A program that opened the camera itself, past PipeWire.
    if !list.categories.contains(&Category::Camera) {
        for (comm, device) in &facts.video_users {
            list.add(Category::Camera, comm, || {
                Category::Camera.entry(format!("v4l2:{comm}"), comm, device.clone())
            });
        }
    }
    add_inhibitions(&mut list, &facts.inhibitions);
    if facts.location_in_use {
        list.add(Category::Location, "geoclue", || {
            Category::Location.entry(
                "geoclue:inuse".to_string(),
                "Location Services",
                "GeoClue2 active".to_string(),
            )
        });
    }

    let mut services = list.services;
    services.truncate(MAX_SERVICES);
    let dot = Category::DOT_PRIORITY
        .iter()
        .map(|category| category.words())
        .find(|(name, ..)| services.iter().any(|service| service.category == *name));
    let pill_label = match services.as_slice() {
        [] => "System Services".to_string(),
        [only] => format!("{} · {}", only.app_name, only.category_label),
        all => format!("System Services ({})", all.len()),
    };

    State {
        ok: true,
        dot_category: dot.map_or("none", |(name, ..)| name).to_string(),
        dot_color: dot.map_or("transparent", |(.., color)| color).to_string(),
        pill_label,
        active_count: services.len(),
        night_light: facts.night_light.clone().unwrap_or_default(),
        services,
    }
}
