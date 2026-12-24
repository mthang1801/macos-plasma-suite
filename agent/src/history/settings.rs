//! What Plasma's settings and the installed applications say about a sender.

use std::collections::{HashMap, HashSet};
use std::fs::{self, File};
use std::io::{ErrorKind, Read};
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};

/// Icons and desktop entries remembered, each.
const REMEMBERED: usize = 256;
/// Unknown desktop entries remembered: as many as a batch can hold.
const MAX_MISSING: usize = 5000;
/// Bytes read of a settings or desktop file.
const MAX_FILE: u64 = 1 << 20;
/// Bytes of a name that a file is looked for under.
const MAX_NAME: usize = 255;
/// The icon of a sender that has none.
const BELL: &str = "preferences-desktop-notification-bell";

/// The group a message belongs to: the grouping of Plasma, by the desktop
/// entry or else the app's name, and by the origin.
pub fn app_key(desktop_entry: &str, app_name: &str, origin: &str) -> String {
    let entry = desktop_entry
        .strip_suffix(".desktop")
        .unwrap_or(desktop_entry);
    let app = if entry.is_empty() { app_name } else { entry };
    let clean = |part: &str| part.chars().filter(|c| !c.is_control()).collect::<String>();
    format!("{}\n{}", clean(app), clean(origin))
}

/// Whether `name` can be the name of a file in a directory of ours.
fn file_name(name: &str) -> bool {
    !name.is_empty() && name.len() <= MAX_NAME && !name.contains(['/', '\0'])
}

/// The text of a file, read no further than it can matter.
fn read(path: &Path) -> Option<String> {
    // Only a regular file is opened: a pipe or a device could keep the reader
    // waiting, already in `open`.
    if !fs::metadata(path).ok()?.is_file() {
        return None;
    }
    let file = File::open(path).ok()?;
    let mut bytes = Vec::new();
    file.take(MAX_FILE).read_to_end(&mut bytes).ok()?;
    Some(String::from_utf8_lossy(&bytes).into_owned())
}

/// `(group, key, value)` of each entry of a KDE or desktop settings file.
fn entries(text: &str) -> impl Iterator<Item = (&str, &str, &str)> {
    let mut group = "";
    text.lines().filter_map(move |line| {
        let line = line.trim();
        if line.starts_with('[') {
            group = line;
            return None;
        }
        let (key, value) = line.split_once('=')?;
        Some((group, key.trim_end(), value.trim_start()))
    })
}

/// The value of `key` in `[group]` of the file.
fn value(path: &Path, group: &str, key: &str) -> Option<String> {
    let text = read(path)?;
    let header = format!("[{group}]");
    entries(&text)
        .find(|(found, name, _)| *found == header && *name == key)
        .map(|(_, _, value)| value.to_string())
}

/// The installed applications, and what is remembered of them.
#[derive(Debug)]
pub struct Apps {
    data_dirs: Vec<PathBuf>,
    /// Desktop entry hint → the entry and its file. Only those installed, so
    /// that one installed later is found.
    entries: HashMap<String, (String, PathBuf)>,
    /// Hints that no installed application answered to, since
    /// [`Apps::forget_missing`].
    missing: HashSet<String>,
    /// `(desktop entry, notifyrc name)` → the icon of the application.
    icons: HashMap<(String, String), String>,
}

impl Apps {
    /// `data_dirs`: the XDG data directories, the user's first.
    pub fn new(data_dirs: Vec<PathBuf>) -> Self {
        Self {
            data_dirs,
            entries: HashMap::new(),
            missing: HashSet::new(),
            icons: HashMap::new(),
        }
    }

    /// Looks again for what was not found: it may be installed by now.
    pub fn forget_missing(&mut self) {
        self.missing.clear();
    }

    /// The desktop entry of the hint, `""` when no such one is installed.
    pub fn desktop_entry(&mut self, hint: &str) -> String {
        let name = hint.strip_suffix(".desktop").unwrap_or(hint);
        if !file_name(name) {
            return String::new();
        }
        if let Some((entry, _)) = self.entries.get(name) {
            return entry.clone();
        }
        if self.missing.contains(name) {
            return String::new();
        }
        let lower = name.to_lowercase();
        let found = [name, &lower]
            .into_iter()
            .find_map(|entry| Some((entry.to_string(), self.desktop_file(entry)?)));
        let Some(found) = found else {
            if self.missing.len() >= MAX_MISSING {
                self.missing.clear();
            }
            self.missing.insert(name.to_string());
            return String::new();
        };
        if self.entries.len() >= REMEMBERED {
            self.entries.clear();
        }
        self.entries.insert(name.to_string(), found.clone());
        found.0
    }

    /// `applications/<entry>.desktop`, also one directory deeper.
    fn desktop_file(&self, entry: &str) -> Option<PathBuf> {
        let file = format!("{entry}.desktop");
        self.data_dirs.iter().find_map(|dir| {
            let applications = dir.join("applications");
            let direct = applications.join(&file);
            if direct.is_file() {
                return Some(direct);
            }
            fs::read_dir(applications)
                .ok()?
                .filter_map(Result::ok)
                .filter(|below| below.file_type().is_ok_and(|kind| kind.is_dir()))
                .map(|below| below.path().join(&file))
                .find(|path| path.is_file())
        })
    }

    /// The icon of a message: the image when it names an icon, the icon that
    /// came with it, the one of its desktop file, the one of its events, a bell.
    pub fn icon(&mut self, image: &str, app_icon: &str, desktop: &str, rc: &str) -> String {
        // Paths of images are not kept: the picture is mostly gone soon.
        if !image.is_empty() && !image.contains('/') && !image.starts_with("file:") {
            return image.to_string();
        }
        if let Some(icon) = given_icon(app_icon) {
            return icon;
        }
        // A name that no file can have is not kept either.
        let rc = if file_name(rc) { rc } else { "" };
        let key = (desktop.to_string(), rc.to_string());
        if let Some(icon) = self.icons.get(&key) {
            return icon.clone();
        }
        let icon = self
            .desktop_icon(desktop)
            .or_else(|| self.events_icon(rc))
            .unwrap_or_else(|| BELL.to_string());
        if self.icons.len() >= REMEMBERED {
            self.icons.clear();
        }
        self.icons.insert(key, icon.clone());
        icon
    }

    fn desktop_icon(&mut self, desktop: &str) -> Option<String> {
        if self.desktop_entry(desktop).is_empty() {
            return None;
        }
        let name = desktop.strip_suffix(".desktop").unwrap_or(desktop);
        let (_, path) = self.entries.get(name)?;
        value(path, "Desktop Entry", "Icon").filter(|icon| !icon.is_empty())
    }

    /// `IconName` of `knotifications6/<rc>.notifyrc`.
    fn events_icon(&self, rc: &str) -> Option<String> {
        if !file_name(rc) {
            return None;
        }
        let file = Path::new("knotifications6").join(format!("{rc}.notifyrc"));
        self.data_dirs
            .iter()
            .find_map(|dir| value(&dir.join(&file), "Global", "IconName"))
            .filter(|icon| !icon.is_empty())
    }

    pub fn remembered(&self) -> usize {
        self.entries.len() + self.icons.len()
    }
}

/// The `app_icon` of a notification: a name of the theme, or a file that is
/// there, without `file://`.
fn given_icon(app_icon: &str) -> Option<String> {
    let path = match app_icon.strip_prefix("file://") {
        Some(url) => percent_decoded(url),
        None => app_icon.to_string(),
    };
    if path.is_empty() {
        return None;
    }
    let usable = !path.contains('/') || (path.starts_with('/') && Path::new(&path).is_file());
    usable.then_some(path)
}

fn percent_decoded(text: &str) -> String {
    let mut bytes = Vec::with_capacity(text.len());
    let mut rest = text.as_bytes();
    while let Some((&first, mut after)) = rest.split_first() {
        let mut byte = first;
        if first == b'%'
            && let Some((digits, behind)) = after.split_at_checked(2)
            && digits.iter().all(u8::is_ascii_hexdigit)
            && let Ok(digits) = std::str::from_utf8(digits)
            && let Ok(value) = u8::from_str_radix(digits, 16)
        {
            byte = value;
            after = behind;
        }
        bytes.push(byte);
        rest = after;
    }
    String::from_utf8_lossy(&bytes).into_owned()
}

/// What tells one version of a file from another: replaced, or written to.
type Stamp = (u64, i64, i64, u64);

/// The apps Plasma keeps out of its history.
#[derive(Debug)]
pub struct Excluded {
    file: PathBuf,
    /// Of the file that was read; `None`: there was none.
    stamp: Option<Stamp>,
    /// `[Applications][…]` and `[Services][…]` with `ShowInHistory=false`.
    groups: HashSet<String>,
}

impl Excluded {
    pub fn new(config_dir: &Path) -> Self {
        Self {
            file: config_dir.join("plasmanotifyrc"),
            stamp: None,
            groups: HashSet::new(),
        }
    }

    /// Reads the file again when it is another one than before. One that is
    /// there and cannot be read changes nothing, and is tried again.
    pub fn refresh(&mut self) {
        let stamp = match fs::metadata(&self.file) {
            Ok(is) => Some((is.ino(), is.mtime(), is.mtime_nsec(), is.len())),
            Err(error) if error.kind() == ErrorKind::NotFound => None,
            Err(_) => return,
        };
        if stamp == self.stamp {
            return;
        }
        let groups = match stamp {
            None => HashSet::new(),
            Some(_) => match read(&self.file) {
                Some(text) => off(&text),
                None => return,
            },
        };
        self.stamp = stamp;
        self.groups = groups;
    }

    /// Whether messages of this desktop entry or `notifyRc` name stay out.
    pub fn excludes(&self, desktop_entry: &str, rc: &str) -> bool {
        let listed = |kind: &str, name: &str| {
            !name.is_empty() && self.groups.contains(&format!("[{kind}][{name}]"))
        };
        listed("Applications", desktop_entry) || listed("Services", rc)
    }
}

/// The groups that say no to the history.
fn off(text: &str) -> HashSet<String> {
    entries(text)
        .filter(|(_, key, value)| {
            // `[$i]` and such mark an entry, they are not part of its name.
            let key = key.split_once('[').map_or(*key, |(name, _)| name);
            key == "ShowInHistory"
                && ["false", "0", "off", "no"].contains(&value.to_ascii_lowercase().as_str())
        })
        .map(|(group, _, _)| group.strip_suffix("[$i]").unwrap_or(group).to_string())
        .collect()
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::sync::atomic::{AtomicU32, Ordering};

    use super::*;

    const BELL: &str = "preferences-desktop-notification-bell";

    /// A directory of its own, removed with all in it at the end.
    struct TempDir(PathBuf);

    impl TempDir {
        fn new() -> Self {
            static NEXT: AtomicU32 = AtomicU32::new(0);
            let path = std::env::temp_dir().join(format!(
                "history-settings-{}-{}",
                std::process::id(),
                NEXT.fetch_add(1, Ordering::Relaxed)
            ));
            fs::create_dir(&path).unwrap();
            Self(path)
        }

        fn write(&self, file: &str, text: &str) -> PathBuf {
            let path = self.0.join(file);
            fs::create_dir_all(path.parent().unwrap()).unwrap();
            fs::write(&path, text).unwrap();
            path
        }
    }

    impl Drop for TempDir {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    fn installed() -> (TempDir, Apps) {
        let dir = TempDir::new();
        dir.write(
            "user/applications/org.kde.dolphin.desktop",
            "[Desktop Action x]\nIcon=wrong\n[Desktop Entry]\nName=Dolphin\nIcon[vi]=khong\nIcon = from-desktop \n[Other]\nIcon=wrong\n",
        );
        dir.write(
            "system/applications/vendor/deep.desktop",
            "[Desktop Entry]\nIcon=deep-icon\n",
        );
        dir.write(
            "system/applications/bare.desktop",
            "[Desktop Entry]\nName=Bare\n",
        );
        dir.write(
            "system/knotifications6/rc.notifyrc",
            "[Event/x]\nIconName=wrong\n[Global]\nIconName=from-rc\n",
        );
        let apps = Apps::new(vec![dir.0.join("user"), dir.0.join("system")]);
        (dir, apps)
    }

    #[test]
    fn app_key_is_the_grouping_of_plasma() {
        assert_eq!(
            app_key("org.kde.dolphin", "Dolphin", ""),
            "org.kde.dolphin\n"
        );
        assert_eq!(
            app_key("org.kde.dolphin.desktop", "x", ""),
            "org.kde.dolphin\n"
        );
        assert_eq!(app_key("", "Chat", "web.example"), "Chat\nweb.example");
        assert_eq!(app_key("", "", ""), "\n");
        // Nothing can pretend to be the line break between the two.
        assert_eq!(app_key("", "A\nB\u{1}\u{85}", "o\r\nx\t"), "AB\nox");
    }

    #[test]
    fn a_desktop_entry_counts_when_it_is_installed() {
        let (_dir, mut apps) = installed();
        for (hint, entry) in [
            ("org.kde.dolphin", "org.kde.dolphin"),
            ("org.kde.dolphin.desktop", "org.kde.dolphin"),
            ("ORG.KDE.Dolphin", "org.kde.dolphin"),
            ("deep", "deep"),
            ("com.example.unknown", ""),
            ("", ""),
            ("../applications/org.kde.dolphin", ""),
        ] {
            assert_eq!(apps.desktop_entry(hint), entry, "{hint:?}");
        }
    }

    #[test]
    fn icons_in_their_order() {
        let (dir, mut apps) = installed();
        let file = dir.write("picture.png", "x");
        let file = file.to_str().unwrap();
        let url = format!("file://{file}");
        let spaced = dir.write("a picture é.png", "x");
        let spaced = spaced.to_str().unwrap();
        let encoded = format!(
            "file://{}",
            spaced.replace(' ', "%20").replace('é', "%C3%A9")
        );
        let dolphin = "org.kde.dolphin";
        for (image, given, desktop, rc, icon) in [
            ("", "given", dolphin, "rc", "given"),
            ("", "", dolphin, "rc", "from-desktop"),
            ("", "", "deep", "", "deep-icon"),
            ("", "", "bare", "rc", "from-rc"),
            ("", "", "", "rc", "from-rc"),
            ("", "", "", "../rc", BELL),
            ("", "", "", "", BELL),
            // The image hint, when it names an icon of the theme.
            ("image-name", "given", dolphin, "", "image-name"),
            ("/some/picture.png", "given", dolphin, "", "given"),
            (file, "", dolphin, "", "from-desktop"),
            // A path only if the file is there.
            ("", file, dolphin, "", file),
            ("", url.as_str(), dolphin, "", file),
            ("", encoded.as_str(), dolphin, "", spaced),
            ("", "/nonexistent.png", dolphin, "", "from-desktop"),
            ("", "relative/path.png", "", "", BELL),
        ] {
            assert_eq!(
                apps.icon(image, given, desktop, rc),
                icon,
                "{image:?} {given:?} {desktop:?} {rc:?}"
            );
        }
    }

    #[test]
    fn what_is_remembered_is_bounded() {
        let (_dir, mut apps) = installed();
        for number in 0..50_000 {
            let name = format!("app-{number}");
            assert_eq!(apps.desktop_entry(&name), "");
            assert_eq!(apps.icon("", "", &name, &name), BELL);
            assert!(apps.remembered() <= 512, "{}", apps.remembered());
        }
        assert!(apps.remembered() > 0);
        assert_eq!(apps.desktop_entry("org.kde.dolphin"), "org.kde.dolphin");
    }

    #[test]
    fn a_name_too_long_for_a_file_is_not_remembered() {
        let (_dir, mut apps) = installed();
        assert_eq!(apps.icon("", "", "", ""), BELL);
        let before = apps.remembered();
        // Whatever a sender makes up: it must not stay in memory.
        assert_eq!(apps.icon("", "", "", &"x".repeat(1 << 20)), BELL);
        assert_eq!(apps.remembered(), before);
    }

    #[test]
    fn what_was_not_found_is_looked_for_again_only_when_asked() {
        let (dir, mut apps) = installed();
        assert_eq!(apps.desktop_entry("later"), "");
        dir.write("user/applications/later.desktop", "[Desktop Entry]\n");
        // A burst of one unknown sender searches the directories once.
        assert_eq!(apps.desktop_entry("later"), "");
        apps.forget_missing();
        assert_eq!(apps.desktop_entry("later"), "later");
        // Not without end, whatever a sender makes up.
        for number in 0..MAX_MISSING + 100 {
            apps.desktop_entry(&format!("app-{number}"));
            assert!(apps.missing.len() <= MAX_MISSING);
        }
    }

    #[test]
    fn the_settings_are_looked_at_when_asked() {
        let dir = TempDir::new();
        let mut excluded = Excluded::new(&dir.0);
        excluded.refresh();
        dir.write("plasmanotifyrc", "[Services][y]\nShowInHistory=false\n");
        assert!(!excluded.excludes("", "y"));
        excluded.refresh();
        assert!(excluded.excludes("", "y"));
    }

    /// Messages of an app that is kept out must not be stored because its file
    /// cannot be read for a while.
    #[test]
    fn settings_that_cannot_be_read_leave_the_last_ones_known() {
        use std::os::unix::fs::PermissionsExt;
        let dir = TempDir::new();
        let file = dir.write("plasmanotifyrc", "[Services][y]\nShowInHistory=false\n");
        let mut excluded = Excluded::new(&dir.0);
        excluded.refresh();
        assert!(excluded.excludes("", "y"));

        // Another file in its place, and this one cannot be read.
        let new = dir.write("new", "[Services][z]\nShowInHistory=false\n");
        fs::set_permissions(&new, fs::Permissions::from_mode(0o000)).unwrap();
        assert!(fs::read(&new).is_err(), "not for a user who reads all");
        fs::rename(new, &file).unwrap();
        for _ in 0..2 {
            excluded.refresh();
            assert!(excluded.excludes("", "y"));
        }
        // Only the permissions change: inode, time and length stay.
        fs::set_permissions(&file, fs::Permissions::from_mode(0o600)).unwrap();
        excluded.refresh();
        assert!(excluded.excludes("", "z"));
        assert!(!excluded.excludes("", "y"));

        // Something in its place that is no file is no missing file either.
        fs::remove_file(&file).unwrap();
        fs::create_dir(&file).unwrap();
        excluded.refresh();
        assert!(excluded.excludes("", "z"));
        fs::remove_dir(&file).unwrap();
        // And a link to itself, of which nothing can be said.
        std::os::unix::fs::symlink(&file, &file).unwrap();
        excluded.refresh();
        assert!(excluded.excludes("", "z"));
        fs::remove_file(&file).unwrap();
        excluded.refresh();
        assert!(!excluded.excludes("", "z"));
    }

    #[test]
    fn only_regular_files_are_opened() {
        let dir = TempDir::new();
        let pipe = dir.0.join("pipe");
        let made = std::process::Command::new("/usr/bin/mkfifo")
            .arg(&pipe)
            .status()
            .unwrap();
        assert!(made.success());
        let (done, result) = std::sync::mpsc::channel();
        std::thread::spawn(move || done.send(read(&pipe)));
        let text = result.recv_timeout(std::time::Duration::from_secs(5));
        assert_eq!(text, Ok(None));
    }

    #[test]
    fn what_plasma_keeps_out_of_its_history() {
        let dir = TempDir::new();
        let mut excluded = Excluded::new(&dir.0.join("config"));
        // No directory, no file: nothing is left out.
        excluded.refresh();
        assert!(!excluded.excludes("org.kde.x", "y"));

        dir.write(
            "config/plasmanotifyrc",
            "[Notifications]\nShowInHistory=false\n\
             [Applications][org.kde.x]\nShowPopups=false\nShowInHistory=false\n\
             [Applications][on]\nShowInHistory=true\n\
             [Applications][popups]\nShowPopups=false\n\
             [Applications][locked]\nShowInHistory[$i]=False\n\
             [Services][y]\nShowInHistory=false\n",
        );
        excluded.refresh();
        assert!(excluded.excludes("org.kde.x", ""));
        assert!(excluded.excludes("", "y"));
        assert!(excluded.excludes("other", "y"));
        assert!(excluded.excludes("locked", ""));
        for (desktop, rc) in [
            ("on", ""),
            ("popups", ""),
            ("y", ""),
            ("", "org.kde.x"),
            ("", ""),
        ] {
            assert!(!excluded.excludes(desktop, rc), "{desktop:?} {rc:?}");
        }

        // Replaced, as KConfig writes it: another file under the same name.
        let new = dir.write("config/new", "[Applications][z]\nShowInHistory=false\n");
        fs::rename(new, dir.0.join("config/plasmanotifyrc")).unwrap();
        excluded.refresh();
        assert!(!excluded.excludes("org.kde.x", "y"));
        assert!(excluded.excludes("z", ""));

        fs::remove_file(dir.0.join("config/plasmanotifyrc")).unwrap();
        excluded.refresh();
        assert!(!excluded.excludes("z", ""));
    }
}
