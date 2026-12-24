//! Which themes a switch would choose, of those that are installed.

use std::path::{Path, PathBuf};

use serde_json::{Map, Value};

use super::ini;
use crate::dock::run::{home, xdg_dir};

/// Where themes and settings are.
#[derive(Debug)]
pub struct Places {
    pub config: PathBuf,
    pub data: PathBuf,
    pub icons: PathBuf,
    pub themes: PathBuf,
    /// `/usr/share`, except in tests.
    pub system: PathBuf,
}

impl Places {
    #[must_use]
    pub fn of_the_user() -> Self {
        Self {
            config: xdg_dir("XDG_CONFIG_HOME", ".config"),
            data: xdg_dir("XDG_DATA_HOME", ".local/share"),
            icons: home().join(".icons"),
            themes: home().join(".themes"),
            system: "/usr/share".into(),
        }
    }

    /// A key of a file in the configuration, `""` without one.
    pub(super) fn setting(&self, file: &str, group: &str, key: &str) -> String {
        let text = ini::load(&self.config.join(file)).unwrap_or_default();
        ini::get(&text, group, key)
    }
}

/// Whether the desktop is dark now.
#[must_use]
pub fn is_dark(places: &Places) -> bool {
    let scheme = places.setting("kdeglobals", "General", "ColorScheme");
    let scheme = scheme.to_lowercase();
    if scheme.contains("light") {
        return false;
    }
    if scheme.contains("dark") {
        return true;
    }
    let window = places.setting("kdeglobals", "Colors:Window", "BackgroundNormal");
    let colors = window.split(',').take(3).map(|part| part.trim().parse());
    let colors: Result<Vec<u32>, _> = colors.collect();
    if let Ok([red, green, blue]) = colors.as_deref() {
        let [red, green, blue] = [red, green, blue].map(|color| f64::from(*color));
        return 0.299 * red + 0.587 * green + 0.114 * blue < 128.0;
    }
    let theme = places.setting("plasmarc", "Theme", "name");
    !theme.to_lowercase().contains("light")
}

fn text(path: Option<PathBuf>) -> String {
    path.map(|path| path.display().to_string())
        .unwrap_or_default()
}

/// The choice, under the names that the answer has.
#[must_use]
pub fn resolve(places: &Places, dark: bool, style: &str, cursor: &str) -> Map<String, Value> {
    let tone = if dark { "Dark" } else { "Light" };
    let small = tone.to_lowercase();
    let (data, system) = (&places.data, &places.system);
    let dir = |roots: &[&Path], name: &str| {
        let mut paths = roots.iter().map(|root| root.join(name));
        paths.find(|path| path.is_dir())
    };
    let file = |name: &str| {
        let mut paths = [data, system].into_iter().map(|root| root.join(name));
        paths.find(|path| path.is_file())
    };
    let both: [&Path; 2] = [data, system];

    let scheme = format!("MacSequoia{tone}");
    let colors = file(&format!("color-schemes/{scheme}.colors"));
    let (scheme, colors) = if colors.is_some() {
        (scheme, colors)
    } else {
        let scheme = format!("Breeze{tone}");
        let colors = file(&format!("color-schemes/{scheme}.colors"));
        (scheme, colors)
    };

    let plasma = format!("MacSequoia-{tone}");
    let plasma_dir = dir(&both, &format!("plasma/desktoptheme/{plasma}"));
    let plasma_theme = if plasma_dir.is_some() {
        plasma.clone()
    } else {
        format!("breeze-{small}")
    };

    let package = format!("com.github.vinceliuice.MacSequoia-{tone}");
    let package = if dir(&both, &format!("plasma/look-and-feel/{package}")).is_some() {
        package
    } else if dark {
        "org.kde.breezedark.desktop".to_string()
    } else {
        "org.kde.breeze.desktop".to_string()
    };

    let icons = format!("MacTahoe-{small}");
    let own_icons: [&Path; 2] = [&data.join("icons"), &places.icons];
    let all_icons: [&Path; 3] = [&data.join("icons"), &places.icons, &system.join("icons")];
    let icon_theme = if dir(&all_icons, &icons).is_some() {
        icons.as_str()
    } else if dark {
        "breeze-dark"
    } else {
        "breeze"
    };

    let cursor_theme = match cursor {
        "keep" => Some(places.setting("kcminputrc", "Mouse", "cursorTheme"))
            .filter(|theme| !theme.is_empty())
            .unwrap_or_else(|| "breeze_cursors".to_string()),
        "whitesur" => "WhiteSur-cursors".to_string(),
        _ if dir(&own_icons, &format!("{icons}/cursors")).is_some() => icons.clone(),
        _ if dir(&own_icons, "WhiteSur-cursors").is_some() => "WhiteSur-cursors".to_string(),
        _ => "breeze_cursors".to_string(),
    };

    let aurorae = dir(&both, &format!("aurorae/themes/{plasma}"));
    let widget_style = match style {
        "darkly" => "Darkly",
        "kvantum" => "kvantum",
        "breeze" => "Breeze",
        _ => "",
    };
    let gtk = format!("MacTahoe-{tone}");
    let gtk_dir = dir(&[&places.themes, &system.join("themes")], &gtk);
    let images = if dark { "images_dark" } else { "images" };
    let wallpaper = format!("wallpapers/Plasma-Tahoe/contents/{images}/3840x2160.jpg");

    let found = [
        ("mode", small),
        ("colorScheme", scheme),
        ("colorsFile", text(colors)),
        ("plasmaTheme", plasma_theme),
        ("plasmaThemeDir", text(plasma_dir)),
        ("lookAndFeelPackage", package),
        ("iconTheme", icon_theme.to_string()),
        ("cursorTheme", cursor_theme),
        (
            "auroraeTheme",
            aurorae.map_or_else(String::new, |_| format!("__aurorae__svg__{plasma}")),
        ),
        ("widgetStyle", widget_style.to_string()),
        (
            "kvantumTheme",
            if dark { "MacSequoiaDark" } else { "MacSequoia" }.to_string(),
        ),
        (
            "gtkTheme",
            gtk_dir.as_ref().map_or_else(String::new, |_| gtk),
        ),
        ("gtkDir", text(gtk_dir)),
        ("wallpaper", text(file(&wallpaper))),
    ];
    let found = found.into_iter();
    found
        .map(|(name, value)| (name.to_string(), value.into()))
        .collect()
}
