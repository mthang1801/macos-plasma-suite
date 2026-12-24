//! `theme status|dark|light|toggle`: light and dark for all of the desktop.

use std::fs;
use std::io;
use std::os::unix::fs::symlink;
use std::path::{Path, PathBuf};
use std::process;
use std::time::Duration;

use serde_json::{Map, Value, json};

use super::assets::{Places, is_dark, resolve};
use super::ini::{self, Change};
use super::{Desktop, LIMIT, after_mark, turn, wait_for};
use crate::dock::run::which;
use crate::tool::succeeds;

/// For another program that has a configuration file open.
const LOCK_LIMIT: Duration = Duration::from_secs(5);
/// What GTK 4 programs take from a theme.
const STYLES: [&str; 3] = ["assets", "gtk.css", "gtk-dark.css"];
const TINT_SCRIPT: &str = include_str!("tint.js");
const WALLPAPER_SCRIPT: &str = include_str!("wallpaper.js");

#[derive(Default)]
struct Options<'a> {
    keep_wallpaper: bool,
    no_glass_sync: bool,
    dry_run: bool,
    style: &'a str,
    cursor: &'a str,
}

fn options<'a>(arguments: &[&'a str]) -> Option<Options<'a>> {
    let mut options = Options::default();
    let mut arguments = arguments.iter();
    while let Some(argument) = arguments.next() {
        let mut one_of = |known: [&str; 4]| {
            let value = arguments.next()?;
            known.contains(value).then_some(*value)
        };
        match *argument {
            "--keep-wallpaper" => options.keep_wallpaper = true,
            "--no-glass-sync" => options.no_glass_sync = true,
            "--dry-run" => options.dry_run = true,
            "--style" => options.style = one_of(["keep", "darkly", "kvantum", "breeze"])?,
            "--cursor" => options.cursor = one_of(["keep", "auto", "mactahoe", "whitesur"])?,
            _ => return None,
        }
    }
    Some(options)
}

/// Runs `theme ARGUMENTS`: the answer and whether it went well. `None`: wrong
/// arguments.
#[must_use]
pub fn run(arguments: &[String]) -> Option<(Value, bool)> {
    let arguments: Vec<&str> = arguments.iter().map(String::as_str).collect();
    let (action, rest) = arguments.split_first()?;
    let options = options(rest)?;
    let changes = ["toggle", "dark", "light"].contains(action) && !options.dry_run;
    // Before it looks at how things are.
    let _turn = match if changes { turn() } else { Ok(None) } {
        Ok(turn) => turn,
        Err(error) => return Some((json!({"ok": false, "error": error}), false)),
    };
    let places = Places::of_the_user();
    let was_dark = is_dark(&places);
    let dark = match *action {
        "status" => was_dark,
        "toggle" => !was_dark,
        "dark" => true,
        "light" => false,
        _ => return None,
    };
    let mut answer = resolve(&places, dark, options.style, options.cursor);
    answer.insert("ok".to_string(), true.into());
    if *action == "status" {
        return Some((answer.into(), true));
    }
    let mut add = |name: &str, value: Value| answer.insert(name.to_string(), value);
    add("previous", if was_dark { "dark" } else { "light" }.into());
    add("dryRun", options.dry_run.into());
    if options.dry_run {
        return Some((answer.into(), true));
    }
    let switch = Switch {
        places: &places,
        chosen: answer.clone(),
        dark,
    };
    let (did, errors) = wait_for(switch.apply(&options))?;
    answer.extend(did);
    let well = errors.is_empty();
    if !well {
        answer.insert("ok".to_string(), false.into());
        answer.insert("error".to_string(), errors.join("; ").into());
    }
    Some((answer.into(), well))
}

struct Switch<'a> {
    places: &'a Places,
    chosen: Map<String, Value>,
    dark: bool,
}

fn change(group: &str, key: &str, value: &str) -> Change {
    Change {
        group: group.to_string(),
        key: key.to_string(),
        value: value.to_string(),
    }
}

/// Whether there is such a program and it ended well.
async fn tool(name: &str, argument: &str) -> bool {
    match which(name) {
        Some(program) => succeeds(&program, &[argument], LIMIT).await == Ok(true),
        None => false,
    }
}

impl Switch<'_> {
    fn get(&self, name: &str) -> &str {
        let value = self.chosen.get(name).and_then(Value::as_str);
        value.unwrap_or_default()
    }

    /// What it says of itself, and the files that could not be changed.
    async fn apply(&self, options: &Options<'_>) -> (Map<String, Value>, Vec<String>) {
        self.complete_theme();
        // First, so that running programs hear of it from KDE itself.
        for (name, chosen) in [
            ("plasma-apply-colorscheme", "colorScheme"),
            ("plasma-apply-desktoptheme", "plasmaTheme"),
            ("plasma-apply-cursortheme", "cursorTheme"),
        ] {
            tool(name, self.get(chosen)).await;
        }
        let with_gtk = !self.get("gtkDir").is_empty();
        let own = if with_gtk { self.own_gtk() } else { Ok(()) };
        let mut errors = self.write_settings(own.is_ok());
        match own {
            Ok(()) if with_gtk => errors.extend(self.link_gtk()),
            Ok(()) => {}
            Err(e) => errors.push(format!("gtk-4.0: {e}")),
        }
        let mut wallpaper = false;
        let mut widgets = 0;
        if let Ok(desktop) = Desktop::connect().await {
            let kwin = ["org.kde.KWin", "/KWin", "org.kde.KWin", "reconfigure"];
            let _ = desktop.call(kwin, &()).await;
            if !options.keep_wallpaper && !self.get("wallpaper").is_empty() {
                wallpaper = self.set_wallpaper(&desktop).await;
            }
            if !options.no_glass_sync {
                let output = desktop.evaluate(TINT_SCRIPT).await.unwrap_or_default();
                widgets = count(&output, "__AUTO_TINT__|");
            }
        }
        let did = json!({"wallpaperApplied": wallpaper, "widgetsSynced": widgets});
        let did = did.as_object().cloned().unwrap_or_default();
        (did, errors)
    }

    /// The Plasma theme needs a file `colors` to tint the icons of the tray.
    fn complete_theme(&self) {
        let (theme, colors) = (self.get("plasmaThemeDir"), self.get("colorsFile"));
        let copy = Path::new(theme).join("colors");
        if !theme.is_empty() && !colors.is_empty() && !copy.exists() {
            let _ = fs::copy(colors, copy);
        }
    }

    /// Also what the tools have set: they leave out what is a default.
    /// Without `gtk4`, nothing is written there: it is a theme's.
    fn write_settings(&self, gtk4: bool) -> Vec<String> {
        let config = &self.places.config;
        let mut errors = Vec::new();
        let mut update = |file: &str, changes: &[Change]| {
            errors.extend(ini::update(&config.join(file), changes, LOCK_LIMIT).err());
        };

        let colors = ini::load(Path::new(self.get("colorsFile"))).unwrap_or_default();
        let mut kde: Vec<Change> = ini::entries(&colors)
            .into_iter()
            .filter(|(group, ..)| {
                let mut parts = ["Colors:", "ColorEffects:"].iter();
                parts.any(|part| group.starts_with(part)) || group == "WM"
            })
            .map(|(group, key, value)| Change { group, key, value })
            .collect();
        kde.push(change("General", "ColorScheme", self.get("colorScheme")));
        kde.push(change("Icons", "Theme", self.get("iconTheme")));
        let package = self.get("lookAndFeelPackage");
        kde.push(change("KDE", "LookAndFeelPackage", package));
        if !self.get("widgetStyle").is_empty() {
            kde.push(change("KDE", "widgetStyle", self.get("widgetStyle")));
        }
        update("kdeglobals", &kde);
        update(
            "plasmarc",
            &[change("Theme", "name", self.get("plasmaTheme"))],
        );

        let mut mouse = vec![change("Mouse", "cursorTheme", self.get("cursorTheme"))];
        let size = self.places.setting("kcminputrc", "Mouse", "cursorSize");
        if size.is_empty() {
            mouse.push(change("Mouse", "cursorSize", "24"));
        }
        update("kcminputrc", &mouse);

        let decoration = "org.kde.kdecoration2";
        let mut kwin = vec![
            change(decoration, "ButtonsOnLeft", "XIA"),
            change(decoration, "ButtonsOnRight", ""),
        ];
        if !self.get("auroraeTheme").is_empty() {
            kwin.push(change(decoration, "library", "org.kde.kwin.aurorae.v2"));
            kwin.push(change(decoration, "theme", self.get("auroraeTheme")));
        }
        update("kwinrc", &kwin);

        if config.join("Kvantum").is_dir() {
            let theme = change("General", "theme", self.get("kvantumTheme"));
            update("Kvantum/kvantum.kvconfig", &[theme]);
        }
        // Dolphin stays solid.
        if config.join("darklyrc").exists() {
            let solid = [
                change("Style", "TransparentDolphinView", "false"),
                change("Style", "DolphinViewOpacity", "100"),
            ];
            update("darklyrc", &solid);
        }

        if !self.get("gtkDir").is_empty() {
            let font = self
                .places
                .setting("gtk-3.0/settings.ini", "Settings", "gtk-font-name");
            let font = if font.is_empty() {
                "SF Pro Display 10"
            } else {
                &font
            };
            let gtk = [
                ("gtk-theme-name", self.get("gtkTheme")),
                ("gtk-icon-theme-name", self.get("iconTheme")),
                ("gtk-cursor-theme-name", self.get("cursorTheme")),
                ("gtk-cursor-theme-size", "24"),
                ("gtk-font-name", font),
                (
                    "gtk-application-prefer-dark-theme",
                    if self.dark { "1" } else { "0" },
                ),
            ]
            .map(|(key, value)| change("Settings", key, value));
            update("gtk-3.0/settings.ini", &gtk);
            if gtk4 {
                update("gtk-4.0/settings.ini", &gtk);
            }
        }
        errors
    }

    /// Whether this is `gtk-4.0` of an installed theme, wherever that lies.
    fn is_of_a_theme(&self, folder: &Path) -> bool {
        let places = self.places;
        let all = [
            places.themes.clone(),
            places.data.join("themes"),
            places.system.join("themes"),
        ];
        let themes = all.iter().filter_map(|all| fs::read_dir(all).ok());
        themes.flatten().flatten().any(|theme| {
            let own = theme.path().join("gtk-4.0").canonicalize();
            own.is_ok_and(|own| own == folder)
        })
    }

    /// A folder that is a link to that of a theme becomes one of the user's
    /// own. Else the links would be made in the theme.
    fn own_gtk(&self) -> io::Result<()> {
        let folder = self.places.config.join("gtk-4.0");
        let is_link = fs::symlink_metadata(&folder).is_ok_and(|folder| folder.is_symlink());
        let Ok(theirs) = folder.canonicalize() else {
            return Ok(());
        };
        if !is_link || !self.is_of_a_theme(&theirs) {
            return Ok(());
        }
        let new = beside(&folder, &format!(".new-{}", process::id()));
        let old = beside(&folder, &format!(".old-{}", process::id()));
        // A folder cannot replace a link in one step.
        fill(&new, &theirs)
            .and_then(|()| fs::rename(&folder, &old))
            .and_then(|()| {
                fs::rename(&new, &folder).inspect_err(|_| {
                    let _ = fs::rename(&old, &folder);
                })
            })
            .inspect_err(|_| {
                let _ = fs::remove_dir_all(&new);
            })?;
        fs::remove_file(&old)
    }

    /// GTK 4 programs take their style from links to the theme.
    fn link_gtk(&self) -> Vec<String> {
        let theme = Path::new(self.get("gtkDir")).join("gtk-4.0");
        let own = self.places.config.join("gtk-4.0");
        let links = STYLES.map(|name| {
            let (source, place) = (theme.join(name), own.join(name));
            if !source.exists() {
                return None;
            }
            let linked = fs::create_dir_all(&own).and_then(|()| link(&source, &place));
            linked.err().map(|e| format!("{}: {e}", place.display()))
        });
        links.into_iter().flatten().collect()
    }

    /// Whether a desktop showed the wallpaper of the themes.
    async fn set_wallpaper(&self, desktop: &Desktop) -> bool {
        let shell = [
            "org.kde.plasmashell",
            "/PlasmaShell",
            "org.freedesktop.DBus.Peer",
            "Ping",
        ];
        if desktop.call(shell, &()).await.is_err() {
            return false;
        }
        let address = format!("file://{}", self.get("wallpaper"));
        let script = WALLPAPER_SCRIPT.replace("@URL@", &Value::from(address).to_string());
        let output = desktop.evaluate(&script).await.unwrap_or_default();
        count(&output, "__WALLPAPER__|") > 0
    }
}

/// The number that a script printed after `mark`.
fn count(output: &str, mark: &str) -> u32 {
    let number = after_mark(output, mark).and_then(|n| n.trim().parse().ok());
    number.unwrap_or(0)
}

fn beside(place: &Path, suffix: &str) -> PathBuf {
    let mut name = place.as_os_str().to_owned();
    name.push(suffix);
    name.into()
}

/// Makes a folder of the user's own from that of a theme. Its styles are linked
/// later, the rest is there as before.
fn fill(own: &Path, theirs: &Path) -> io::Result<()> {
    fs::create_dir(own)?;
    for entry in fs::read_dir(theirs)? {
        let entry = entry?;
        let (from, to) = (entry.path(), own.join(entry.file_name()));
        if STYLES.iter().any(|name| entry.file_name() == *name) {
            continue;
        }
        if from.is_file() {
            fs::copy(from, to)?;
        } else {
            symlink(from, to)?;
        }
    }
    Ok(())
}

/// Makes `place` a link to `source`. What the user has there is kept beside it,
/// under a name with `backup`.
fn link(source: &Path, place: &Path) -> io::Result<()> {
    let old = match fs::symlink_metadata(place) {
        Ok(old) => Some(old),
        Err(e) if e.kind() == io::ErrorKind::NotFound => None,
        Err(e) => return Err(e),
    };
    // Never in the folder of the theme itself.
    let folder = |file: &Path| file.parent()?.canonicalize().ok();
    if folder(place).is_some_and(|own| folder(source) == Some(own)) {
        return Ok(());
    }
    let is_link = old.as_ref().is_some_and(fs::Metadata::is_symlink);
    if is_link && fs::read_link(place)? == source {
        return Ok(());
    }
    // The theme may take the file from here.
    let same = |place: &Path| Some(place.canonicalize().ok()? == source.canonicalize().ok()?);
    if !is_link && same(place) == Some(true) {
        return Ok(());
    }
    // Made first: if that fails, nothing has happened yet.
    let new = beside(place, &format!(".new-{}", process::id()));
    symlink(source, &new)?;
    let backup = if old.is_some() && !is_link {
        backup_of(place)
    } else {
        None
    };
    let moved = match &backup {
        Some(backup) => fs::rename(place, backup),
        None => Ok(()),
    };
    let linked = moved.and_then(|()| {
        fs::rename(&new, place).inspect_err(|_| {
            if let Some(backup) = &backup {
                let _ = fs::rename(backup, place);
            }
        })
    });
    linked.inspect_err(|_| {
        let _ = fs::remove_file(&new);
    })
}

/// A free name for it. `None`: the same file is kept already, as when a program
/// writes it anew after each switch.
fn backup_of(place: &Path) -> Option<PathBuf> {
    let content = fs::read(place).ok();
    let mut backup = beside(place, ".backup");
    let mut number = 0;
    while fs::symlink_metadata(&backup).is_ok() {
        if content.is_some() && fs::read(&backup).ok() == content {
            return None;
        }
        number += 1;
        backup = beside(place, &format!(".backup-{number}"));
    }
    Some(backup)
}
