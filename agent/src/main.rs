//! Arguments, runtime, signals and exit codes.

#![forbid(unsafe_code)]

use std::env;
use std::ffi::OsString;
use std::fs;
use std::io::Write;
use std::os::unix::fs::MetadataExt;
use std::path::PathBuf;
use std::process::ExitCode;
use std::time::Duration;

use macosglass_agent::audio;
use macosglass_agent::audio::bus::{AudioPublisher, Call as AudioCall};
use macosglass_agent::audio::tools::Tools;
use macosglass_agent::bus::{BUS_NAME, EXIT_NAME_TAKEN, Publisher};
use macosglass_agent::dock::{self, bus::DockPublisher};
use macosglass_agent::history::worker::Call;
use macosglass_agent::history::{self, HistoryConfig, HistoryPublisher};
use macosglass_agent::menu;
use macosglass_agent::services::camera::CameraConfig;
use macosglass_agent::services::notify::Notifier;
use macosglass_agent::services::pipewire::PipeWireConfig;
use macosglass_agent::services::{self, Config};
use macosglass_agent::theme;
use macosglass_agent::tools;
use macosglass_agent::vision;
use macosglass_agent::widgets;
use tokio::signal::unix::{SignalKind, signal};
use tokio::sync::{mpsc, oneshot, watch};
use tokio::task::JoinSet;
use tokio::time::timeout;
use zbus::Connection;
use zbus::connection::Builder;
use zbus::fdo::RequestNameFlags;

struct Options {
    bus_name: String,
    proc_root: PathBuf,
    dev_root: PathBuf,
    pw_dump: PathBuf,
    tool_dir: Option<PathBuf>,
    history_dir: Option<PathBuf>,
    plasma_config: Option<PathBuf>,
}

const HELP: &str = "\
macosglass-agent: the resident session service of the macOS Plasma suite

  --version          print the version
  --help             print this text

What the Dock runs, each with one line of JSON as its answer:
  apps list                 the applications of this user
  apps launch TARGET        start one: a path, an id or applications:ID
  dock status               the number of files in the trash
  dock open                 open the trash
  dock empty                empty the trash
  dock open-folder NAME     downloads, home or documents
  dock default-launchers    what a new Dock shows

What the Top Bar runs, likewise:
  menu recent [LIMIT]       the files that were used last (10, at most 25)
  menu actions APPLICATION  the actions of a desktop file: a path or an id
  menu launch FILE ACTION   start one of them
  menu open PATH            open a file or a folder

What the widgets of the Notification Center run, likewise:
  weather PLACE C|F [--force]
                            the weather of wttr.in, kept for 20 minutes; it
                            needs curl
  devices                   what KDE Connect is connected to
  zones LIST                minutes from UTC: Zone or Name=Zone, with commas

What the Control Center runs, likewise:
  theme status|dark|light|toggle [--keep-wallpaper] [--no-glass-sync]
        [--style keep|darkly|kvantum|breeze]
        [--cursor keep|auto|mactahoe|whitesur] [--dry-run]
                            light and dark for all of the desktop
  glass apply LEVEL [TINT] [--dry-run]
                            the glass of all widgets: 0 to 100, and -1 to keep
                            the tint, 0 as the theme, 1 clear, 2 dark, 3 light

What Visual Intelligence runs, likewise:
  vision capture [--mode monitor|fullscreen|window|region|clipboard]
                            a picture of the screen, with spectacle
  vision analyze --image FILE [--crop-norm X,Y,W,H] [--lang LANGUAGES]
                            the text, codes and addresses in a PNG picture
  vision ask --request-file FILE
                            ask an AI about it; needs curl. The file has the
                            question and the key, and is deleted
  vision copy-text --request-file FILE
  vision copy-image --image FILE
  vision save-image --image FILE
  vision langs              the languages that can be read

For tests:
  --bus-name NAME    the D-Bus name to own (org.macosglass.Agent)
  --proc-root DIR    where the processes are (/proc)
  --dev-root DIR     where the cameras are (/dev)
  --pw-dump PROGRAM  what follows PipeWire (pw-dump)
  --tool-dir DIR     where wpctl, pactl and kwriteconfig6 are (PATH)
  --history-dir DIR  where the notification history is stored
                     ($XDG_DATA_HOME/macos-plasma-suite/history)
  --plasma-config DIR
                     where Plasma's notification settings are
                     ($XDG_CONFIG_HOME)
";

enum Command {
    Run(Options),
    Version,
    Help,
}

/// The error is the message for a wrong argument.
fn parse(mut arguments: impl Iterator<Item = OsString>) -> Result<Command, String> {
    let mut options = Options {
        bus_name: BUS_NAME.to_string(),
        proc_root: "/proc".into(),
        dev_root: "/dev".into(),
        pw_dump: "pw-dump".into(),
        tool_dir: None,
        history_dir: None,
        plasma_config: None,
    };
    while let Some(argument) = arguments.next() {
        let name = argument.to_string_lossy().into_owned();
        let mut value = || {
            arguments
                .next()
                .ok_or_else(|| format!("{name} needs a value"))
        };
        match name.as_str() {
            "--version" => return Ok(Command::Version),
            "--help" => return Ok(Command::Help),
            "--bus-name" => {
                options.bus_name = value()?
                    .into_string()
                    .map_err(|_| format!("{name} needs a bus name"))?;
            }
            "--proc-root" => options.proc_root = value()?.into(),
            "--dev-root" => options.dev_root = value()?.into(),
            "--pw-dump" => options.pw_dump = value()?.into(),
            "--tool-dir" => options.tool_dir = Some(value()?.into()),
            "--history-dir" => options.history_dir = Some(value()?.into()),
            "--plasma-config" => options.plasma_config = Some(value()?.into()),
            _ => return Err(format!("unknown argument {name}")),
        }
    }
    Ok(Command::Run(options))
}

/// The socket to wait for, unless `PIPEWIRE_REMOTE` points elsewhere.
fn pipewire_socket() -> Option<PathBuf> {
    if env::var_os("PIPEWIRE_REMOTE").is_some() {
        return None;
    }
    Some(PathBuf::from(env::var_os("XDG_RUNTIME_DIR")?).join("pipewire-0"))
}

/// The directory of the XDG variable `name`, else `fallback` in the home.
fn xdg_dir(name: &str, fallback: &str) -> Option<PathBuf> {
    let absolute = |variable: &str| {
        env::var_os(variable)
            .map(PathBuf::from)
            .filter(|path| path.is_absolute())
    };
    absolute(name).or_else(|| Some(absolute("HOME")?.join(fallback)))
}

fn history_config(dir: Option<PathBuf>, plasma_config: Option<PathBuf>) -> HistoryConfig {
    // With neither the variable nor a home, nothing is stored: a relative path
    // would put messages wherever the agent happens to run.
    let nowhere = || PathBuf::from("/nonexistent");
    let data_home = xdg_dir("XDG_DATA_HOME", ".local/share");
    let system = env::var_os("XDG_DATA_DIRS")
        .filter(|dirs| !dirs.is_empty())
        .unwrap_or_else(|| "/usr/local/share:/usr/share".into());
    let own = || data_home.clone().unwrap_or_else(nowhere);
    HistoryConfig {
        dir: dir.unwrap_or_else(|| own().join("macos-plasma-suite/history")),
        config_dir: plasma_config
            .or_else(|| xdg_dir("XDG_CONFIG_HOME", ".config"))
            .unwrap_or_else(nowhere),
        data_dirs: data_home
            .clone()
            .into_iter()
            .chain(env::split_paths(&system).filter(|path| path.is_absolute()))
            .collect(),
    }
}

/// For each call on the session bus. It also ends the `RemoveMatch` zbus sends
/// from a task of its own: waiting for a lost reply, that one would block every
/// later match rule. Generous, because at login the bus may be slow.
const SESSION_CALL_LIMIT: Duration = Duration::from_secs(5);

type Refreshes = mpsc::Receiver<oneshot::Sender<()>>;

/// What is on the session bus under the name.
struct Owned {
    session: Connection,
    publisher: Publisher,
    refresh_calls: Refreshes,
    history: HistoryPublisher,
    history_calls: mpsc::Receiver<Call>,
    audio: AudioPublisher,
    audio_calls: mpsc::Receiver<AudioCall>,
    dock: DockPublisher,
    menu: JoinSet<()>,
}

/// Where this program is, for the subcommands of the Dock; empty if that cannot
/// be said in a string.
fn own_path() -> String {
    let path = env::current_exe().ok();
    path.and_then(|path| path.into_os_string().into_string().ok())
        .unwrap_or_default()
}

/// Puts the objects on the session bus and takes the name; `None`: it is taken.
async fn own_name(name: &str) -> Result<Option<Owned>, String> {
    let text = |e: zbus::Error| e.to_string();
    let session = Builder::session()
        .map_err(text)?
        .method_timeout(SESSION_CALL_LIMIT)
        .build()
        .await
        .map_err(text)?;
    let (refresh, refresh_calls) = mpsc::channel(16);
    let publisher = Publisher::serve(&session, refresh).await.map_err(text)?;
    let (history, history_calls) = history::bus::serve(&session).await.map_err(text)?;
    let (audio, audio_calls) = audio::bus::serve(&session).await.map_err(text)?;
    let dock = dock::bus::serve(&session, own_path()).await.map_err(text)?;
    let menu = menu::bus::serve(&session).await.map_err(text)?;
    tools::serve(&session, own_path()).await.map_err(text)?;
    match session
        .request_name_with_flags(name, RequestNameFlags::DoNotQueue.into())
        .await
    {
        Ok(_) => Ok(Some(Owned {
            session,
            publisher,
            refresh_calls,
            history,
            history_calls,
            audio,
            audio_calls,
            dock,
            menu,
        })),
        Err(zbus::Error::NameTaken) => Ok(None),
        Err(e) => Err(e.to_string()),
    }
}

/// Runs until a signal or until the session bus is gone.
async fn serve(options: Options) -> Result<ExitCode, String> {
    // Before the name is taken: whoever sees it may stop the agent.
    let mut terminate = signal(SignalKind::terminate()).map_err(|e| e.to_string())?;
    let mut interrupt = signal(SignalKind::interrupt()).map_err(|e| e.to_string())?;
    // Of this user, so not from `--proc-root`.
    let uid = fs::metadata("/proc/self")
        .map_err(|e| format!("/proc/self: {e}"))?
        .uid();

    // A session bus that stalls must not keep a signal waiting.
    let started = tokio::select! {
        started = own_name(&options.bus_name) => started?,
        _ = terminate.recv() => return Ok(ExitCode::SUCCESS),
        _ = interrupt.recv() => return Ok(ExitCode::SUCCESS),
    };
    let name = options.bus_name.as_str();
    let Some(owned) = started else {
        eprintln!("macosglass-agent: {name} is already running");
        return Ok(ExitCode::from(EXIT_NAME_TAKEN));
    };
    let Owned {
        session,
        publisher,
        refresh_calls,
        history,
        history_calls,
        audio,
        audio_calls,
        dock,
        mut menu,
    } = owned;
    let notifier = Notifier::from_env();
    notifier.send("READY=1");

    let config = Config {
        pipewire: PipeWireConfig {
            program: options.pw_dump,
            socket: pipewire_socket(),
        },
        camera: CameraConfig {
            proc_root: options.proc_root,
            dev_root: options.dev_root,
            uid,
        },
    };
    let (changes, changed) = watch::channel(0);
    let mut audio = audio::start(
        Tools {
            dir: options.tool_dir,
        },
        session.clone(),
        audio,
        audio_calls,
        changed,
    );
    let nowhere = || PathBuf::from("/nonexistent");
    let data_home = xdg_dir("XDG_DATA_HOME", ".local/share").unwrap_or_else(nowhere);
    let mut dock = dock::start(data_home, dock);
    let mut tasks = services::start(
        config,
        session.clone(),
        publisher,
        changes,
        refresh_calls,
        notifier,
    );
    let history = history::start(
        history_config(options.history_dir, options.plasma_config),
        history,
        history_calls,
    );
    tokio::select! {
        _ = terminate.recv() => {}
        _ = interrupt.recv() => {}
        () = session.closed() => {}
    }
    // Fails when the bus is gone, and then the name is gone too.
    let _ = timeout(Duration::from_millis(500), session.release_name(name)).await;
    history.stop().await;
    audio.shutdown().await;
    dock.shutdown().await;
    menu.shutdown().await;
    tasks.shutdown().await;
    Ok(ExitCode::SUCCESS)
}

/// Unlike `print!`, this does not panic when the reader is gone.
fn print(text: &str) -> ExitCode {
    match std::io::stdout().write_all(text.as_bytes()) {
        Ok(()) => ExitCode::SUCCESS,
        Err(_) => ExitCode::FAILURE,
    }
}

/// `apps …`, `dock …`, `menu …` and the like: one answer on the standard output, and no service.
/// `None`: the arguments are those of the service.
fn subcommand() -> Option<ExitCode> {
    let arguments: Vec<String> = env::args_os()
        .skip(1)
        .map(|argument| argument.to_string_lossy().into_owned())
        .collect();
    let (name, rest) = arguments.split_first()?;
    let answer = match name.as_str() {
        "apps" => dock::apps::run(rest),
        "dock" => dock::folders::run(rest),
        "menu" => menu::files::run(rest),
        "weather" => widgets::weather::run(rest),
        "devices" => widgets::devices::run(rest),
        "zones" => widgets::zones::run(rest),
        "theme" => theme::switch::run(rest),
        "glass" => theme::glass::run(rest),
        "vision" => vision::run(rest),
        _ => return None,
    };
    let Some((answer, well)) = answer else {
        eprintln!("macosglass-agent: wrong arguments for {name}, see --help");
        return Some(ExitCode::from(2));
    };
    let printed = print(&format!("{answer}\n"));
    Some(if well { printed } else { ExitCode::from(1) })
}

fn main() -> ExitCode {
    if let Some(code) = subcommand() {
        return code;
    }
    let options = match parse(env::args_os().skip(1)) {
        Ok(Command::Run(options)) => options,
        Ok(Command::Version) => {
            return print(concat!(
                "macosglass-agent ",
                env!("CARGO_PKG_VERSION"),
                "\n"
            ));
        }
        Ok(Command::Help) => return print(HELP),
        Err(message) => {
            eprintln!("macosglass-agent: {message}");
            return ExitCode::from(2);
        }
    };
    // One thread is enough; blocking work goes to a small pool.
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .max_blocking_threads(2)
        .build();
    let result = match runtime {
        Ok(runtime) => {
            let result = runtime.block_on(serve(options));
            // Drops what is left, which kills `pw-dump`.
            runtime.shutdown_timeout(Duration::from_millis(500));
            result
        }
        Err(e) => Err(e.to_string()),
    };
    result.unwrap_or_else(|message| {
        eprintln!("macosglass-agent: {message}");
        ExitCode::FAILURE
    })
}
