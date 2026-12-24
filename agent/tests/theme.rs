//! `theme` and `glass` against `theme_switcher.py` and `suite_glass_sync.py`,
//! in two homes that are the same, with a desktop that writes everything down.

#![allow(clippy::unwrap_used, clippy::expect_used, clippy::indexing_slicing)]

mod common;

use std::fmt::Write as _;
use std::fs::{self, OpenOptions};
use std::io::Write as _;
use std::os::unix::fs::{PermissionsExt, symlink};
use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::{Duration, Instant};

use common::TempDir;
use common::helpers::{Did, Home};
use common::session::Bus;
use macosglass_agent::theme::assets::{Places, resolve};
use serde_json::{Value, json};
use zbus::Connection;

/// Adds a line to `log`: its name and its arguments.
const TOOL: &str = "#!/bin/sh\nroot=${0%/bin/*}\necho \"${0##*/} $*\" >> \"$root/log\"\n";
const TOOLS: [&str; 4] = [
    "plasma-apply-colorscheme",
    "plasma-apply-desktoptheme",
    "plasma-apply-cursortheme",
    "plasma-apply-wallpaperimage",
];

/// Both KWin and `plasmashell`.
struct Desktop {
    log: PathBuf,
}

impl Desktop {
    fn note(&self, text: &str) {
        let mut log = OpenOptions::new()
            .create(true)
            .append(true)
            .open(&self.log)
            .unwrap();
        writeln!(log, "{text}").unwrap();
    }
}

struct KWin(Desktop);

#[zbus::interface(name = "org.kde.KWin")]
impl KWin {
    #[zbus(name = "reconfigure")]
    fn reconfigure(&self) {
        self.0.note("KWin reconfigure");
    }
}

struct Shell(Desktop);

#[zbus::interface(name = "org.kde.PlasmaShell")]
impl Shell {
    #[zbus(name = "evaluateScript")]
    fn evaluate_script(&self, script: &str) -> zbus::fdo::Result<String> {
        // The keys of the profile come in another order.
        let mut script = script.trim().to_string();
        if let Some((start, rest)) = script.split_once("const PROFILE = ") {
            let (profile, end) = rest.split_once(";\n").unwrap();
            let profile: Value = serde_json::from_str(profile).unwrap();
            script = format!("{start}const PROFILE = {profile};\n{end}");
        }
        self.0.note(&script);
        if script.contains("__WALLPAPER__") {
            // Of one desktop, or of none for the light one.
            let shown = u8::from(script.contains("images_dark"));
            Ok(format!("__WALLPAPER__|{shown}\n"))
        } else if script.contains("__AUTO_TINT__") {
            Ok("something else\n__AUTO_TINT__|6\n".to_string())
        } else if script.contains("\"level\":13,") {
            Err(zbus::fdo::Error::Failed("no layout".to_string()))
        } else if script.contains("__SYNC_RESULT__") {
            Ok("__SYNC_RESULT__|2|com.macosglass.dock#3,com.macosglass.topbar#4\n".to_string())
        } else {
            Ok(String::new())
        }
    }
}

struct Desk {
    home: Home,
    _bus: Bus,
    _dir: TempDir,
    _desktop: Option<Connection>,
    /// Runs the desktop.
    _runtime: tokio::runtime::Runtime,
}

/// A home with themes and settings, and a desktop unless `alone`.
fn desk(alone: bool) -> Desk {
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(1)
        .enable_all()
        .build()
        .unwrap();
    let mut home = Home::new();
    let dir = TempDir::new();
    let bus = Bus::start(&dir);
    home.env
        .insert("DBUS_SESSION_BUS_ADDRESS", bus.address.clone());
    symlink("/usr/bin/qdbus", home.path("bin/qdbus")).unwrap();
    let log = home.path("log");
    let desktop = (!alone).then(|| {
        runtime.block_on(async {
            let desktop = bus.connect().await;
            let server = desktop.object_server();
            let kwin = KWin(Desktop { log: log.clone() });
            server.at("/KWin", kwin).await.unwrap();
            let shell = Shell(Desktop { log });
            server.at("/PlasmaShell", shell).await.unwrap();
            desktop.request_name("org.kde.KWin").await.unwrap();
            desktop.request_name("org.kde.plasmashell").await.unwrap();
            desktop
        })
    });
    Desk {
        home,
        _bus: bus,
        _dir: dir,
        _desktop: desktop,
        _runtime: runtime,
    }
}

const SHARE: &str = "home/.local/share";

/// Every theme that the switch knows.
fn install(home: &Home) {
    for (scheme, dark) in [("MacSequoiaDark", true), ("MacSequoiaLight", false)] {
        let color = if dark { "20,20,22" } else { "240,240,242" };
        home.file(
            &format!("{SHARE}/color-schemes/{scheme}.colors"),
            &format!(
                "[ColorEffects:Disabled]\nColor=56,56,56\n\n[Colors:Header][Inactive]\n\
                 BackgroundNormal={color}\n\n[Colors:Window]\nBackgroundNormal={color}\n\
                 DecorationFocus=0,122,255\n\n[General]\nColorScheme={scheme}\nName=x\n\n\
                 [WM]\nactiveBackground={color}\n"
            ),
        );
    }
    for tone in ["Dark", "Light"] {
        for path in [
            format!("{SHARE}/plasma/desktoptheme/MacSequoia-{tone}/metadata.json"),
            format!("{SHARE}/plasma/look-and-feel/com.github.vinceliuice.MacSequoia-{tone}/x"),
            format!("{SHARE}/aurorae/themes/MacSequoia-{tone}/x"),
            format!("home/.themes/MacTahoe-{tone}/gtk-4.0/gtk.css"),
            format!("home/.themes/MacTahoe-{tone}/gtk-4.0/gtk-dark.css"),
            format!("home/.themes/MacTahoe-{tone}/gtk-4.0/assets/x.svg"),
            format!("home/.icons/MacTahoe-{}/cursors/x", tone.to_lowercase()),
        ] {
            home.file(&path, "x");
        }
    }
    for images in ["images", "images_dark"] {
        let path = format!("{SHARE}/wallpapers/Plasma-Tahoe/contents/{images}/3840x2160.jpg");
        home.file(&path, "x");
    }
}

const KDEGLOBALS: &str = "\
[Colors:Window]
BackgroundNormal=1,2,3
Mine=4,5,6

[General]
ColorScheme=BreezeLight
XftAntialias=true

[KDE]
widgetStyle=Breeze
";

/// The user's settings, those that the switch changes among others.
fn settle(home: &Home) {
    for (name, text) in [
        ("kdeglobals", KDEGLOBALS),
        (
            "plasmarc",
            "[Theme]\nname=default\n\n[Wallpapers]\nusersWallpapers=a,b\n",
        ),
        ("kcminputrc", "[Mouse]\ncursorTheme=Mine\ncursorSize=36\n"),
        (
            "kwinrc",
            "[Plugins]\nblurEnabled=true\n\n[org.kde.kdecoration2]\nButtonsOnRight=HIAX\n",
        ),
        ("Kvantum/kvantum.kvconfig", "[General]\ntheme=Other\n"),
        ("darklyrc", "[Style]\nDolphinViewOpacity=50\nMine=1\n"),
        (
            "gtk-3.0/settings.ini",
            "[Settings]\ngtk-font-name=Mine 11\ngtk-enable-animations=1\n",
        ),
    ] {
        home.file(&format!("home/.config/{name}"), text);
    }
}

impl Desk {
    fn python(&self, arguments: &[&str]) -> Did {
        self.home
            .python_of("controlcenter", "theme_switcher.py", arguments)
    }

    fn agent(&self, arguments: &[&str]) -> Did {
        self.home.agent(&[&["theme"], arguments].concat())
    }

    /// Without what differs between two homes.
    fn tidy(&self, text: &str) -> String {
        text.replace(self.home.root(), "@")
    }

    fn answer(&self, did: &Did) -> Value {
        serde_json::from_str(&self.tidy(&did.answer.to_string())).unwrap()
    }

    fn log(&self) -> String {
        let log = fs::read_to_string(self.home.path("log")).unwrap_or_default();
        self.tidy(&log)
    }

    fn files(&self) -> Value {
        let dump = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fake/dump.py");
        let output = Command::new("/usr/bin/python3")
            .arg("-I")
            .args([&dump, &self.home.path("home")])
            .output()
            .unwrap();
        serde_json::from_str(&self.tidy(&String::from_utf8(output.stdout).unwrap())).unwrap()
    }

    fn config(&self, name: &str) -> String {
        fs::read_to_string(self.home.path("home/.config").join(name)).unwrap()
    }
}

/// The same in two homes, by Python and by the agent, and what differs then.
fn both(prepare: impl Fn(&Home), arguments: &[&str]) -> Desk {
    let (python, agent) = (desk(false), desk(false));
    for desk in [&python, &agent] {
        prepare(&desk.home);
    }
    let said = python.python(arguments);
    let did = agent.agent(arguments);
    assert_eq!(agent.answer(&did), python.answer(&said), "{arguments:?}");
    assert_eq!(did.code, said.code);
    // `qdbus` leaves the interface out there, which only Qt's programs accept:
    // Python's call does not reach the KWin of this test.
    let log = agent.log();
    assert_eq!(log.matches("KWin reconfigure\n").count(), 1);
    let log = log.replace("KWin reconfigure\n", "");
    assert_eq!(log, python.log(), "{arguments:?}");
    let (files, expected) = (agent.files(), python.files());
    for (name, content) in expected.as_object().unwrap() {
        assert_eq!(&files[name], content, "{arguments:?} {name}");
    }
    assert_eq!(files, expected, "{arguments:?}");
    agent
}

#[test]
fn status_and_dry_run_are_what_python_says() {
    let kdeglobals = |text: &str| ("kdeglobals", text.to_string());
    let window = |color: &str| kdeglobals(&format!("[Colors:Window]\nBackgroundNormal={color}\n"));
    let settings = [
        ("none", String::new()),
        kdeglobals("[General]\nColorScheme=MyLIGHTone\n"),
        kdeglobals("[General]\nColorScheme=BreezeDark\n"),
        window("239, 240,241"),
        window("10,10,10,255"),
        window("128,128,128"),
        window("127,128,128"),
        window("a,b,c"),
        ("plasmarc", "[Theme]\nname=Breeze-Light\n".to_string()),
        ("plasmarc", "[Theme]\nname=default\n".to_string()),
    ];
    std::thread::scope(|scope| {
        for installed in [false, true] {
            let settings = &settings;
            scope.spawn(move || {
                let desk = desk(true);
                if installed {
                    install(&desk.home);
                }
                let same = |arguments: &[&str], what: &str| {
                    let python = desk.python(arguments);
                    assert_eq!(python.answer["ok"], true);
                    assert_eq!(desk.agent(arguments), python, "{what} {arguments:?}");
                };
                for (name, text) in settings {
                    desk.home.file(&format!("home/.config/{name}"), text);
                    same(&["status"], text);
                    same(&["toggle", "--dry-run"], text);
                    fs::remove_file(desk.home.path("home/.config").join(name)).unwrap();
                }
                desk.home
                    .file("home/.config/kcminputrc", "[Mouse]\ncursorTheme=Mine\n");
                for style in ["keep", "darkly", "kvantum", "breeze"] {
                    same(&["dark", "--dry-run", "--style", style], "style");
                }
                for cursor in ["keep", "auto", "mactahoe", "whitesur"] {
                    same(&["light", "--cursor", cursor, "--dry-run"], "cursor");
                }
                desk.home.file("home/.icons/WhiteSur-cursors/x", "");
                same(&["status"], "WhiteSur");
                fs::remove_file(desk.home.path("home/.config/kcminputrc")).unwrap();
                same(&["status", "--cursor", "keep"], "no cursor");
                assert_eq!(desk.log(), "");
            });
        }
    });
}

#[test]
fn themes_of_the_system() {
    let dir = TempDir::new();
    let places = Places {
        config: dir.join("config"),
        data: dir.join("data"),
        icons: dir.join("icons"),
        themes: dir.join("themes"),
        system: dir.join("share"),
    };
    let put = |path: &str| {
        let path = dir.join(path);
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(path, "").unwrap();
    };
    let found = resolve(&places, true, "keep", "auto");
    assert_eq!(found["colorScheme"], "BreezeDark");
    assert_eq!(found["colorsFile"], "");
    put("share/color-schemes/BreezeDark.colors");
    let found = resolve(&places, true, "keep", "auto");
    let share = dir.join("share");
    let share = share.to_str().unwrap();
    assert_eq!(
        found["colorsFile"],
        format!("{share}/color-schemes/BreezeDark.colors")
    );
    for path in [
        "color-schemes/MacSequoiaDark.colors",
        "plasma/desktoptheme/MacSequoia-Dark/x",
        "plasma/look-and-feel/com.github.vinceliuice.MacSequoia-Dark/x",
        "icons/MacTahoe-dark/x",
        "aurorae/themes/MacSequoia-Dark/x",
        "themes/MacTahoe-Dark/x",
        "wallpapers/Plasma-Tahoe/contents/images_dark/3840x2160.jpg",
    ] {
        put(&format!("share/{path}"));
    }
    let found = resolve(&places, true, "keep", "auto");
    let expected = json!({
        "mode": "dark",
        "colorScheme": "MacSequoiaDark",
        "colorsFile": format!("{share}/color-schemes/MacSequoiaDark.colors"),
        "plasmaTheme": "MacSequoia-Dark",
        "plasmaThemeDir": format!("{share}/plasma/desktoptheme/MacSequoia-Dark"),
        "lookAndFeelPackage": "com.github.vinceliuice.MacSequoia-Dark",
        "iconTheme": "MacTahoe-dark",
        "cursorTheme": "breeze_cursors",
        "auroraeTheme": "__aurorae__svg__MacSequoia-Dark",
        "widgetStyle": "",
        "kvantumTheme": "MacSequoiaDark",
        "gtkTheme": "MacTahoe-Dark",
        "gtkDir": format!("{share}/themes/MacTahoe-Dark"),
        "wallpaper": format!(
            "{share}/wallpapers/Plasma-Tahoe/contents/images_dark/3840x2160.jpg"
        ),
    });
    assert_eq!(Value::from(found), expected);
    // The user's own come first.
    put("data/color-schemes/MacSequoiaDark.colors");
    let found = resolve(&places, true, "keep", "auto");
    let own = dir.join("data/color-schemes/MacSequoiaDark.colors");
    assert_eq!(found["colorsFile"], own.to_str().unwrap());
}

fn whole(home: &Home) {
    install(home);
    settle(home);
    for tool in TOOLS {
        home.program(tool, TOOL);
    }
}

#[test]
fn switches_as_python_does() {
    let desk = both(whole, &["dark"]);
    let log = desk.log();
    let first: Vec<&str> = log.lines().take(4).collect();
    assert_eq!(
        first,
        [
            "plasma-apply-colorscheme MacSequoiaDark",
            "plasma-apply-desktoptheme MacSequoia-Dark",
            "plasma-apply-cursortheme MacTahoe-dark",
            "KWin reconfigure",
        ]
    );
    // By a script that spares other pictures; that program changes them all.
    let wallpaper =
        "file://@/home/.local/share/wallpapers/Plasma-Tahoe/contents/images_dark/3840x2160.jpg";
    assert!(log.contains(&format!("\"{wallpaper}\"")));
    assert!(log.contains("__WALLPAPER__"));
    assert!(!log.contains("plasma-apply-wallpaperimage"));
    assert!(log.contains("__AUTO_TINT__"));
    // As KDE reads it.
    if Path::new("/usr/bin/kreadconfig6").exists() {
        for (groups, key, value) in [
            (&["General"][..], "ColorScheme", "MacSequoiaDark"),
            (
                &["Colors:Header", "Inactive"],
                "BackgroundNormal",
                "20,20,22",
            ),
            (&["Colors:Window"], "Mine", "4,5,6"),
        ] {
            let mut read = Command::new("/usr/bin/kreadconfig6");
            read.env_clear()
                .env("HOME", desk.home.path("home"))
                .env("QT_QPA_PLATFORM", "offscreen")
                .env("DBUS_SESSION_BUS_ADDRESS", "unix:path=/nowhere")
                .args(["--file", "kdeglobals"]);
            for group in groups {
                read.args(["--group", group]);
            }
            let output = read.args(["--key", key]).output().unwrap();
            assert_eq!(String::from_utf8(output.stdout).unwrap().trim(), value);
        }
    }
    // Once more changes nothing.
    let before = fs::metadata(desk.home.path("home/.config/kdeglobals")).unwrap();
    assert_eq!(desk.agent(&["dark"]).answer["previous"], "dark");
    let after = fs::metadata(desk.home.path("home/.config/kdeglobals")).unwrap();
    assert_eq!(before.modified().unwrap(), after.modified().unwrap());
    // And back.
    let light = desk.agent(&["toggle"]);
    assert_eq!(light.answer["mode"], "light");
    assert_eq!(light.answer["wallpaperApplied"], false);
    assert!(
        desk.config("kdeglobals")
            .contains("ColorScheme=MacSequoiaLight")
    );
}

#[test]
fn switches_with_every_option() {
    std::thread::scope(|scope| {
        for arguments in [
            &["light"][..],
            &["toggle", "--keep-wallpaper"],
            &["dark", "--no-glass-sync", "--style", "kvantum"],
            &["light", "--cursor", "keep", "--style", "darkly"],
        ] {
            scope.spawn(move || both(whole, arguments));
        }
    });
}

#[test]
fn switches_with_little_installed() {
    let bare = |home: &Home| {
        for tool in TOOLS {
            home.program(tool, TOOL);
        }
    };
    let no_tools = |home: &Home| {
        install(home);
        settle(home);
    };
    std::thread::scope(|scope| {
        scope.spawn(|| both(bare, &["dark"]));
        scope.spawn(|| both(no_tools, &["light"]));
    });
}

#[test]
fn without_a_desktop() {
    let desk = desk(true);
    whole(&desk.home);
    let did = desk.agent(&["dark"]);
    assert_eq!((did.code, &did.answer["ok"]), (Some(0), &true.into()));
    assert_eq!(did.answer["wallpaperApplied"], false);
    assert_eq!(did.answer["widgetsSynced"], 0);
    assert_eq!(desk.log().lines().count(), 3);
    assert!(
        desk.config("kwinrc")
            .contains("theme=__aurorae__svg__MacSequoia-Dark")
    );
}

#[test]
fn comments_and_unknown_lines_stay() {
    let desk = desk(true);
    whole(&desk.home);
    let text = format!("# Mine\n\n{KDEGLOBALS}\n# The end\nno key\n");
    desk.home.file("home/.config/kdeglobals", &text);
    assert_eq!(desk.agent(&["dark"]).answer["ok"], true);
    let changed = desk.config("kdeglobals");
    assert!(changed.contains("ColorScheme=MacSequoiaDark"));
    let mut missing = String::new();
    for line in text.lines() {
        let gone = ["BackgroundNormal=1,2,3", "ColorScheme=BreezeLight"];
        if !changed.lines().any(|other| other == line) && !gone.contains(&line) {
            writeln!(missing, "{line}").unwrap();
        }
    }
    assert_eq!(missing, "");
}

#[test]
fn files_of_the_user_are_kept() {
    let desk = desk(true);
    whole(&desk.home);
    let gtk = desk.home.path("home/.config/gtk-4.0");
    desk.home.file("home/.config/gtk-4.0/gtk.css", "mine");
    desk.home
        .file("home/.config/gtk-4.0/gtk.css.backup", "older");
    desk.home
        .file("home/.config/gtk-4.0/assets/mine.svg", "mine");
    desk.home.file("home/.config/gtk-4.0/other.css", "other");
    symlink("/nowhere", gtk.join("gtk-dark.css")).unwrap();
    desk.agent(&["dark"]);
    let theme = |tone: &str, name: &str| {
        let path = format!("home/.themes/MacTahoe-{tone}/gtk-4.0/{name}");
        desk.home.path(&path)
    };
    for name in ["gtk.css", "gtk-dark.css", "assets"] {
        assert_eq!(fs::read_link(gtk.join(name)).unwrap(), theme("Dark", name));
    }
    let read = |name: &str| fs::read_to_string(gtk.join(name)).unwrap();
    assert_eq!(read("gtk.css.backup"), "older");
    assert_eq!(read("gtk.css.backup-1"), "mine");
    assert_eq!(read("assets.backup/mine.svg"), "mine");
    assert_eq!(read("other.css"), "other");
    // A program that writes the same file again and again fills nothing up.
    for mode in ["light", "dark", "light"] {
        fs::remove_file(gtk.join("gtk.css")).unwrap();
        fs::write(gtk.join("gtk.css"), "mine").unwrap();
        desk.agent(&[mode]);
    }
    assert_eq!(
        fs::read_link(gtk.join("gtk.css")).unwrap(),
        theme("Light", "gtk.css")
    );
    let mut names: Vec<String> = fs::read_dir(&gtk)
        .unwrap()
        .map(|entry| entry.unwrap().file_name().into_string().unwrap())
        .collect();
    names.sort_unstable();
    let expected = [
        "assets",
        "assets.backup",
        "gtk-dark.css",
        "gtk.css",
        "gtk.css.backup",
        "gtk.css.backup-1",
        "other.css",
        "settings.ini",
    ];
    assert_eq!(names, expected);
}

/// `~/.config/gtk-4.0` as a link to the folder of a theme, which is one itself
/// if `elsewhere`.
fn linked_as_a_whole(elsewhere: bool) {
    let desk = desk(true);
    whole(&desk.home);
    if elsewhere {
        fs::create_dir(desk.home.path("home/src")).unwrap();
        for tone in ["Dark", "Light"] {
            let theme = desk.home.path(&format!("home/.themes/MacTahoe-{tone}"));
            let place = desk.home.path(&format!("home/src/{tone}"));
            fs::rename(&theme, &place).unwrap();
            symlink(&place, &theme).unwrap();
        }
    }
    let gtk = desk.home.path("home/.config/gtk-4.0");
    let theme = |tone: &str| {
        let path = format!("home/.themes/MacTahoe-{tone}/gtk-4.0");
        desk.home.path(&path)
    };
    let _ = fs::remove_dir_all(&gtk);
    symlink(theme("Dark").canonicalize().unwrap(), &gtk).unwrap();
    desk.home
        .file("home/.themes/MacTahoe-Dark/gtk-4.0/user.css", "mine");
    desk.home
        .file("home/.themes/MacTahoe-Dark/gtk-4.0/more/a.css", "more");
    let list = |folder: &Path| {
        let files = fs::read_dir(folder).unwrap();
        let mut names: Vec<_> = files.map(|file| file.unwrap().file_name()).collect();
        names.sort_unstable();
        names
    };
    let before = list(&theme("Dark"));
    for (mode, tone) in [("dark", "Dark"), ("light", "Light"), ("dark", "Dark")] {
        assert_eq!(desk.agent(&[mode]).answer["ok"], true);
        assert_eq!(list(&theme("Dark")), before);
        for name in ["gtk.css", "gtk-dark.css", "assets"] {
            let place = gtk.join(name).canonicalize().unwrap();
            assert_eq!(place, theme(tone).join(name).canonicalize().unwrap());
        }
    }
    let style = fs::read_to_string(theme("Dark").join("gtk.css"));
    assert_eq!(style.unwrap(), "x");
    // What else is there is still found.
    for (name, text) in [("user.css", "mine"), ("more/a.css", "more")] {
        assert_eq!(fs::read_to_string(gtk.join(name)).unwrap(), text);
    }
    let mut names = list(&gtk);
    names.retain(|name| name != "settings.ini");
    let expected = ["assets", "gtk-dark.css", "gtk.css", "more", "user.css"];
    assert_eq!(names, expected);
    let left = list(&desk.home.path("home/.config"));
    assert!(
        !left
            .iter()
            .any(|n| n.to_string_lossy().starts_with("gtk-4.0."))
    );
}

#[test]
fn a_theme_that_is_linked_as_a_whole_stays_whole() {
    linked_as_a_whole(false);
}

#[test]
fn a_theme_that_lies_elsewhere_stays_whole() {
    linked_as_a_whole(true);
}

#[test]
fn a_linked_theme_is_left_alone_when_the_link_must_stay() {
    let desk = desk(true);
    whole(&desk.home);
    let config = desk.home.path("home/.config");
    let theme = desk.home.path("home/.themes/MacTahoe-Dark/gtk-4.0");
    let _ = fs::remove_dir_all(config.join("gtk-4.0"));
    symlink(&theme, config.join("gtk-4.0")).unwrap();
    let mode = |mode| fs::set_permissions(&config, fs::Permissions::from_mode(mode));
    mode(0o555).unwrap();
    let did = desk.agent(&["light"]);
    mode(0o755).unwrap();
    assert_eq!(did.answer["ok"], false);
    assert!(did.answer["error"].as_str().unwrap().contains("gtk-4.0"));
    assert_eq!(fs::read_link(config.join("gtk-4.0")).unwrap(), theme);
    assert_eq!(fs::read_dir(&theme).unwrap().count(), 3);
    let own = fs::symlink_metadata(theme.join("gtk.css")).unwrap();
    assert!(own.is_file());
}

/// The other way round: what the theme has is a link to the user's own.
#[test]
fn a_file_is_never_linked_to_itself() {
    let desk = desk(true);
    whole(&desk.home);
    desk.home.file("home/.config/gtk-4.0/gtk.css", "mine");
    let own = desk.home.path("home/.config/gtk-4.0/gtk.css");
    let theirs = desk.home.path("home/.themes/MacTahoe-Dark/gtk-4.0/gtk.css");
    fs::remove_file(&theirs).unwrap();
    symlink(&own, &theirs).unwrap();
    assert_eq!(desk.agent(&["dark"]).answer["ok"], true);
    assert_eq!(fs::read_to_string(&own).unwrap(), "mine");
}

/// A Control Center that goes leaves its switch running; the one on the other
/// screen can start the next.
#[test]
fn changes_run_one_after_the_other() {
    let desk = desk(true);
    whole(&desk.home);
    desk.home.program(
        "plasma-apply-colorscheme",
        "#!/bin/sh\nlog=${0%/bin/*}/log\necho begin >> $log\n/usr/bin/sleep 1\necho end >> $log\n",
    );
    // As every session has it.
    fs::create_dir_all(desk.home.path("run")).unwrap();
    let log = || {
        let log = desk.log();
        let steps = log.lines().filter(|l| ["begin", "end"].contains(l));
        steps.collect::<Vec<_>>().join(" ")
    };
    let was = desk.agent(&["status"]).answer["mode"].clone();
    std::thread::scope(|scope| {
        let first = scope.spawn(|| desk.agent(&["toggle"]));
        let start = Instant::now();
        while log().is_empty() && start.elapsed() < Duration::from_secs(10) {
            std::thread::sleep(Duration::from_millis(5));
        }
        let second = scope.spawn(|| desk.agent(&["toggle"]));
        let glass = scope.spawn(|| {
            desk.home.agent(&["glass", "apply", "50"]);
            log()
        });
        // Who only asks does not wait.
        desk.agent(&["status"]);
        desk.agent(&["toggle", "--dry-run"]);
        desk.home.agent(&["glass", "apply", "50", "--dry-run"]);
        let meanwhile = log();
        let (first, second) = (first.join().unwrap(), second.join().unwrap());
        assert_eq!(first.answer["previous"], was);
        assert_eq!(second.answer["previous"], first.answer["mode"]);
        assert_eq!(second.answer["mode"], was);
        assert!(glass.join().unwrap().starts_with("begin end"));
        assert_eq!(meanwhile, "begin");
    });
    assert_eq!(log(), "begin end begin end");
}

#[test]
fn a_file_that_cannot_be_written_is_named() {
    let desk = desk(true);
    whole(&desk.home);
    let kwinrc = desk.home.path("home/.config/kwinrc");
    fs::set_permissions(&kwinrc, fs::Permissions::from_mode(0o444)).unwrap();
    let before = desk.config("kwinrc");
    let did = desk.agent(&["dark"]);
    assert_eq!((did.code, &did.answer["ok"]), (Some(1), &false.into()));
    assert!(did.answer["error"].as_str().unwrap().contains("kwinrc"));
    assert_eq!(did.answer["mode"], "dark");
    assert_eq!(desk.config("kwinrc"), before);
    // The others are done.
    for name in ["kdeglobals", "darklyrc", "gtk-4.0/settings.ini"] {
        assert!(
            desk.config(name).contains("Dark") || name == "darklyrc",
            "{name}"
        );
    }
    assert!(desk.config("darklyrc").contains("DolphinViewOpacity=100"));
}

#[test]
fn a_tool_that_hangs_is_stopped() {
    let desk = desk(true);
    whole(&desk.home);
    let mark = desk.home.path("pid");
    let script = format!(
        "#!/bin/sh\necho $$ > '{}'\nexec /usr/bin/sleep 60\n",
        mark.display()
    );
    desk.home.program(TOOLS[0], &script);
    let start = Instant::now();
    let did = desk.agent(&["dark"]);
    let took = start.elapsed();
    assert_eq!(did.answer["ok"], true);
    assert!(
        took > Duration::from_secs(5) && took < Duration::from_secs(7),
        "{took:?}"
    );
    assert!(desk.log().contains(TOOLS[1]));
    let pid = fs::read_to_string(mark).unwrap();
    assert!(!Path::new("/proc").join(pid.trim()).exists());
}

#[test]
fn the_glass_is_that_of_python() {
    let (python, agent) = (desk(false), desk(false));
    let compare = |arguments: &[&str]| {
        let said = python
            .home
            .python_of("controlcenter", "suite_glass_sync.py", arguments);
        let did = agent.home.agent(&[&["glass"], arguments].concat());
        assert_eq!(did.answer["ok"], said.answer["ok"], "{arguments:?}");
        if said.answer["ok"] == true {
            assert_eq!(did, said, "{arguments:?}");
        }
        assert_eq!(did.code, said.code);
        did.answer
    };
    for arguments in [
        &["apply", "0"][..],
        &["apply", "34", "-1"],
        &["apply", "35.5", "0"],
        &["apply", "36.5", "1", "--dry-run"],
        &["apply", " 74 ", "2"],
        &["apply", "75", "3"],
        &["apply", "250", "4"],
        &["apply", "-3", "x"],
    ] {
        assert_eq!(compare(arguments)["updated"], 2);
    }
    let failed = compare(&["apply", "13", "1"]);
    assert_eq!(failed["updated"], 0);
    assert!(failed["error"].as_str().unwrap().contains("no layout"));
    assert_eq!(agent.log(), python.log(), "the scripts");
}

/// Every level, in one go: Python's function against the subcommand's.
#[test]
fn every_glass_profile_is_that_of_python() {
    let code = "import json, runpy, sys\n\
        build = runpy.run_path(sys.argv[1])['build_profile']\n\
        print(json.dumps([build(l, t) for l in range(101) for t in range(-1, 4)]))\n";
    let helper = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../plasmoids/controlcenter/contents/code/suite_glass_sync.py");
    let output = Command::new("/usr/bin/python3")
        .args(["-B", "-c", code])
        .arg(helper)
        .output()
        .unwrap();
    let all: Vec<Value> = serde_json::from_slice(&output.stdout).unwrap();
    let mut expected = all.iter();
    for level in 0..=100 {
        for tint in -1..=3 {
            let profile = macosglass_agent::theme::glass::profile(level, tint);
            assert_eq!(Some(&profile), expected.next(), "{level} {tint}");
        }
    }
}

#[test]
fn the_glass_without_a_desktop() {
    let desk = desk(true);
    let did = desk.home.agent(&["glass", "apply", "50", "1", "--dry-run"]);
    assert_eq!((did.code, &did.answer["ok"]), (Some(0), &true.into()));
    assert_eq!(did.answer["plasmaReachable"], false);
    assert_ne!(did.answer["note"], "");
    assert_eq!(did.answer["profile"]["dock"]["glassOpacity"], 26);
    let did = desk.home.agent(&["glass", "apply", "50", "1"]);
    assert_eq!((did.code, &did.answer["ok"]), (Some(1), &false.into()));
    assert_ne!(did.answer["error"], "");
}

#[test]
fn wrong_arguments_end_with_2_and_do_nothing() {
    let desk = desk(false);
    whole(&desk.home);
    let before = desk.files();
    for arguments in [
        &["theme"][..],
        &["theme", "blue"],
        &["theme", "dark", "light"],
        &["theme", "dark", "--style"],
        &["theme", "dark", "--style", "x"],
        &["theme", "dark", "--cursor", "x"],
        &["theme", "dark", "--dry"],
        &["glass"],
        &["glass", "apply"],
        &["glass", "apply", "x"],
        &["glass", "apply", "nan"],
        &["glass", "apply", "1", "2", "3"],
        &["glass", "show", "1"],
    ] {
        let did = desk.home.agent(arguments);
        assert_eq!(
            (did.code, did.answer),
            (Some(2), Value::Null),
            "{arguments:?}"
        );
    }
    assert_eq!((desk.files(), desk.log()), (before, String::new()));
}
