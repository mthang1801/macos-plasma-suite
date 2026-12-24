# R3: Top bar menus, notification widgets, theme and glass in the Rust agent · Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:executing-plans. Steps use checkbox (`- [x]`) syntax.
>
> - Claude Opus 5.6 writes tests and code in this session (owner's choice while Sonnet's quota is used up).
> - GPT-6.3 Astra (high) reviews this plan before Task 1, and the finished branch before acceptance. If its quota is used up, a Claude Opus 5.6 agent (high) does it (owner, 2026-12-24).
> - Nothing is committed, merged, installed or pushed without the owner's yes.

**Goal:** With the agent running, no Python process of the suite stays resident outside continuity and the Island, and the Top Bar, the Notification Center's widgets and the Control Center's theme and glass actions no longer start Python.

**Architecture:** Two parts, each for the kind of work it does.
(1) *Application menus* go to the resident agent as D-Bus methods: they are asked for on every window change and every hover, and need a session bus connection that stays. The agent also owns `org.kde.kappmenuview`, the name that tells KDE a menu bar exists, once for all bars. This replaces one Python process with a loopback HTTP server per bar.
(2) *Everything that reads files, asks the network or starts programs* is a one-shot subcommand of the same program, as `apps` and `dock` in R2: recent files, desktop actions, opening, weather, KDE Connect, time zones, theme, glass. A hanging network folder or a slow web server then holds up nothing in the agent, started programs do not live in its control group, and its memory does not grow.

**Tech Stack:** as R1, R5a and R2. Two new crates, both used only by subcommands: `jiff` (time zone files with their rules for later years; only `TimeZone::tzif`, so without its own database) and `quick-xml` (`recently-used.xbel`). Weather uses the system's `curl` instead of a TLS library in the agent.

**Spec:** [`../specs/2026-12-21-suite-performance-design.md`](../specs/2026-12-21-suite-performance-design.md) (§4 modules, §7 budgets, §8 gates, §9 order and entry points). Its module `widgets` becomes a subcommand; Task 8 says so in §4.

**Honest expectation:** two resident Python processes go: about 45 MB (22 MB each, measured 2026-12-24). A menu opens about as fast as today, since most of its time is the application's own answer. What is started once (recent files 110 ms, theme, time zones, devices 40-50 ms of Python) starts in a few milliseconds.

## Global Constraints

- **TDD for every task (owner's rule):** the test first, seen failing for the stated reason, then the code.
- **Benchmark (owner's rule):** Task 8 measures; both READMEs get the numbers in the same push as the feature.
- Hard rule: features stay the same or better, no crash, no hidden bug, no memory leak.
- Branch `feat/rust-r3` from `main`. Nothing under `plasmoids/island`, `island-ai/` or `continuity/` changes.
- The agent is optional. Without it, or with it stopped, killed, older or broken, the widgets behave as today through the Python helpers, which stay unchanged until R8. `scripts/switch-theme.sh` and `scripts/sync-glass.sh` stay as they are until then too: they run once, by hand.
- Rust lints of the crate stay: no `unsafe`, no `unwrap`, `expect` or indexing outside tests.
- Everything is bounded: at most 16 menu calls at a time and 16 holds, each menu call ≤ 3.5 s in total; a menu answer ≤ 4 MiB and ≤ 20,000 items, one decoded at a time and off the runtime's thread when it is larger than 64 KiB, by a decoder of its own that walks the bytes and skips every property it does not need (as values of `zvariant`, one icon of 1 MiB would take some 70 MB); each tool with a limit, web answer ≤ 1 MiB, desktop files ≤ 1 MiB, `recently-used.xbel` ≤ 32 MiB.
- Budgets: agent and `pw-dump` together ≤ 30 MB, idle CPU ≤ 0.5 % of a core.
- Tests never touch the owner's session: private buses, temporary `HOME` and XDG directories, stub programs in `PATH`, no network. Reading the live session (Task 8) is read-only; theme and glass run there only with `--dry-run`, and a second agent always gets a temporary `--history-dir`: without it, it would open the owner's history and apply its retention rules.
- Temporary files are deleted right after use.

## Review Focus

1. **The window changes while its menu is on the way:** a late answer never shows the menu of another application, and a click on an old entry never reaches the new one. Task 5 `test_late_menu_of_another_window_is_dropped`, `test_an_old_entry_does_nothing`.
2. **A menu item is clicked and the agent dies or is slow:** the item is triggered at most once, also through Python. Task 5 `test_a_click_is_never_repeated`.
3. **A bar is removed, or `plasmashell` crashes or restarts:** the agent lets go of `org.kde.kappmenuview`, else applications keep hiding their own menus. Task 1 `a_caller_that_goes_releases_its_hold`, Task 5 `test_removed_bar_releases_the_view`.
4. **The configuration file has comments, unusual keys or is a link:** the theme switch changes only its own keys. Task 4 `keeps_every_other_line`, `follows_a_link`.
5. **The agent is older than the widgets, or restarts:** menus work throughout, and no second Python stays behind. Task 5 `test_older_agent`, `test_restart_of_the_agent`, `test_a_broken_agent_is_left_alone`.

## Contract

Bus name `org.macosglass.Agent`, as before.

**`/org/macosglass/Agent/Menu`, `org.macosglass.Agent.Menu1`**

| Member | Type | Meaning |
|---|---|---|
| `Ready` | `b`, constant `true` | |
| `LastError` | `s`, emits change | why the last taking of the name or loading of KDE's registrar failed, else `""` |
| `TopLevel(s service, s path) → s` | method | the document of `appmenu_bridge.py toplevel` |
| `SubMenu(s service, s path, s id) → s` | method | that of `submenu` |
| `Trigger(s service, s path, s id) → s` | method | that of `trigger`; sends one `clicked`, never two |
| `Search(s service, s path, s query, u limit) → s` | method | that of `search` |
| `FindSettings(s service, s path) → s` | method | that of `find-settings` |
| `HoldView(s token)` | method | the caller has a menu bar. The first hold requests `org.kde.kappmenuview` without flags. Answers when the bus has said that the agent owns the name or waits behind another owner; otherwise the hold is dropped and the call gets `Failed` |
| `ReleaseView(s token)` | method | ends that hold of this caller, for good; the last one gives the name back |

A hold belongs to the caller's unique bus name and ends with it. The same token twice is one hold. **A token serves one hold only:** zbus runs calls in tasks of their own, so a `ReleaseView` can overtake its `HoldView`. The agent therefore remembers the last 64 tokens a caller has released, and a `HoldView` with one of them answers and holds nothing. A bar makes a new token for each hold. A token is 1-64 of `[A-Za-z0-9._-]`, else `InvalidArgs`.

When the name is really acquired (`NameAcquired`, followed since before the request), and not while it waits, the agent looks for `com.canonical.AppMenu.Registrar`, asks `kded6` for the module `appmenu` if it is missing, waits up to 2 s for it, and calls `reconfigure`. All this in a worker of its own, 500 ms for each call. A release in between ends it. More than 16 holds or more than 16 menu calls at a time: `LimitsExceeded`, nothing was done.

An application that does not answer, answers with an error or with something else than a menu: `{"ok": false, "error": …}`, as Python. Limits per call as in Python (`AboutToShow` 500 ms, `GetLayout` 700, 600 or 900 ms, `opened` 400 ms, `clicked` 700 ms, 40 ms pauses). `id` is a text because the shared QML call knows only `u` and `s`; one that is no `i32` gets `InvalidArgs`.

**`/org/macosglass/Agent/Tools`, `org.macosglass.Agent.Tools1`**

| Member | Type | Meaning |
|---|---|---|
| `Ready` | `b`, constant `true` | |
| `LastError` | `s`, constant `""` | |
| `Program` | `s`, constant | path of the agent's program, `""` if unknown |

`Dock1.Program` stays for the Dock.

**Exit code 2 means: nothing was done.** The program of R2 already ends so for a subcommand it does not know, and so does the new one for wrong arguments and for `weather` without `curl`. A widget's command is therefore `if [ -x PROGRAM ]; then PROGRAM …; s=$?; [ $s -eq 2 ] || exit $s; fi; exec python3 -B …`. This holds whichever version lies at that path while an older or newer agent runs, and nothing runs twice.

**Subcommands.** Same JSON and exit code as the Python call on the right:

| `macosglass-agent …` | Python |
|---|---|
| `menu recent [LIMIT]` | `appmenu_bridge.py recent-items [LIMIT]` |
| `menu actions REF` | `… desktop-actions REF` |
| `menu launch FILE ID` | `… launch-action FILE ID` |
| `menu open PATH` | `… open-path PATH` |
| `weather LOCATION UNIT [--force]` | `widgets_helper.py weather …` |
| `devices` | `… kdeconnect` |
| `zones LIST` | `… tzoffsets LIST` |
| `theme status\|dark\|light\|toggle [--keep-wallpaper] [--no-glass-sync] [--style S] [--cursor C] [--dry-run]` | `theme_switcher.py …` |
| `glass apply LEVEL [TINT] [--dry-run]` | `suite_glass_sync.py …` |

**Intended differences, and nothing else:**
- Texts of errors differ, and so does the order of keys in JSON.
- `menu recent` always reads the file (Python's resident process kept the last answer and showed files deleted since).
- A desktop file with a line that is neither a key nor a group is read without that line; Python gives up on the file.
- Started programs: process group instead of session, and descriptors above 2, as decided in R2.
- Weather: `curl -q --silent --fail --location --proto =https --proto-redir =https --connect-timeout 3.5 --max-time 10 --max-filesize 1048576 --write-out '\n%{http_code}' --user-agent macos-plasma-suite/1.0 --header 'Accept: application/json' --url …`, so 3.5 s to connect and 10 s in all instead of 3.5 s for each step.
  An answer counts only with a final code 200-299 and at most 1 MiB, checked here too.
- Time zones: `PYTHONTZPATH` is not read. Zones are looked up in the directories Python looks in without it; other names of a zone are files there.
- KDE Connect: up to 16 devices are asked at the same time, 1.5 s for each call; the first six with a name in the order of KDE Connect.
- KDE Connect, KWin and `plasmashell` are called on D-Bus, not through `qdbus`. A machine without `qdbus` works too.
- Configuration files: only the lines that change are written, and nothing when none does. Comments, blank lines and order stay. Python wrote the whole file again and dropped comments. The new file replaces the old one in one step, with its permissions, behind a link if the file is one. While it is read and written, the lock file of KDE's own writer (`FILE.lock`, `QLockFile`) is held, waiting up to 5 s; KDE's own programs hold it for milliseconds. If it does not come free, that file is not written and the answer says so, as KDE's writer does. A lock whose process is gone is taken over. A repeated key is changed at its last place. `key[$i]` (locked by the administrator) is left alone, `key[$e]` and `key[$d]` are replaced by the plain key, `key[vi]` is another key.
- GTK: a link is replaced in one step. A real file or folder of the user in its place is kept as `NAME.backup`, or `NAME.backup-1` and so on when that exists (Python deleted it). The new link is made first beside it; if it cannot take the place, the user's file goes back.
- Usage errors of `theme` and `glass` print `macosglass-agent: wrong arguments …` and exit with 2.

## File Structure

| File | Responsibility |
|---|---|
| `agent/src/menu/mod.rs` (new) | the five menu calls: which D-Bus calls in which order, limits |
| `agent/src/menu/wire.rs` (new) | pure: the bytes of a `GetLayout` answer → `Node` |
| `agent/src/menu/layout.rs` (new) | pure: `Node` → top level, submenu, search, settings |
| `agent/src/menu/view.rs` (new) | who holds `org.kde.kappmenuview`; KDE's registrar |
| `agent/src/menu/bus.rs` (new) | `Menu1` |
| `agent/src/tools.rs` (new) | `Tools1` |
| `agent/src/menu/files.rs` (new) | `menu recent`, `actions`, `launch`, `open` |
| `agent/src/desktop.rs` (new, out of `dock/apps.rs`, `dock/run.rs`) | what both need: starting programs, `which`, `Exec` words, groups and keys of a desktop file |
| `agent/src/widgets/{weather,devices,zones}.rs` (new) | one subcommand each |
| `agent/src/theme/ini.rs` (new) | pure: change keys in a configuration text; write it in one step |
| `agent/src/theme/{assets,switch,glass}.rs` (new) | which themes exist; the switch; the glass profile and its script |
| `agent/src/main.rs` (change) | the two objects, the subcommands, `--help` |
| `shared/AgentCommand.js` (new, was `plasmoids/dock/contents/ui/DockCommand.js`) | the command line for a subcommand or its Python helper |
| `plasmoids/topbar/contents/ui/MenuBridge.qml` (new) | one place that asks the agent, or the Python bridge, and holds the view |
| `plasmoids/topbar/contents/ui/AppMenuController.qml` (change) | what a menu is; no longer how it is fetched |
| `plasmoids/notifications/contents/ui/NotificationsController.qml`, `plasmoids/controlcenter/contents/ui/main.qml` (change) | their commands |
| `tests/agent/menu_golden.py` (new), `menu_golden/` | the Python bridge's answers about menus, for the Rust tests. The tests of the subcommands run the Python helper and the agent in the same home instead, as those of R2 |
| `tests/agent/r3_parity.py` (new) | both sides against each other on the live session, read-only |
| `tests/bench/test_r3.sh` (new), `tests/qml/fake_agent.py`, `stage.sh` (change) | benchmark; `Menu1` and `Tools1` for the QML tests |

---

### Task 1: Menus on D-Bus

**Files:** `agent/src/menu/{mod,layout,view,bus}.rs`, `agent/src/tools.rs`, `main.rs`. Tests: in `layout.rs`; `agent/tests/menu.rs` with a menu server on a private bus that answers from `tests/agent/fixtures/menus/*.json` and writes down each call.

**Produces:** the contract of `Menu1` and `Tools1`; `wire::read(&zbus::message::Body) -> Result<(u32, Node), String>` with `Node { id: i32, hidden: bool, separator: bool, off: bool, enabled: bool, label: String, icon: String, shortcut: String, checkable: bool, checked: bool, submenu: bool, children: Vec<Node> }`. The answer is `u(ia{sv}av)`: the root is a structure, each child a variant with one. Python tells two things apart that `enabled` alone does not: `off` is exactly the boolean `false` (search leaves it out with all below it, settings only below a top menu), `enabled` is Python's truth of any value (what a submenu shows); `hidden` is exactly `false` too.

`menu_golden.py` serves the same fixtures through Gio, runs `appmenu_bridge.py`, and stores its answers and the calls that arrived.

- [x] RED `layout.rs` against the golden answers: `__` and `_`, shortcuts (every key of `SHORTCUT_KEY_MAP`, several combinations, an odd type), separators at the ends and in a row, invisible, disabled, no label, `children-display`, checkmark and radio, properties of a wrong type; search scores, order, breadcrumbs, 500 visited nodes, depth 4, limits 0, 1 and 99, Vietnamese; settings with every bonus, `Configure Toolbars…`, `Cài đặt`.
- [x] RED `wire.rs`: what `zvariant` writes in both byte orders is read back; every type of property is skipped; a body cut at every length and with every single byte changed never panics or reads outside.
- [x] RED `limits`: a body above 4 MiB, 20,001 items, 60 levels: an error, never a menu without some of its entries. A label above 1,000 characters is cut: a search repeats it for every entry below it, and one of 1 MB took the agent to 471 MB.
- [x] RED `the_calls_are_those_of_python`: for an ordinary menu, `need_update`, an empty one, one that fills itself only after `opened`, one that refuses depth −1.
- [x] RED `an_application_that_hangs_ends_at_its_limit`, `an_application_that_goes_is_an_error`, `a_wrong_answer_is_an_error`, `a_slow_application_holds_up_no_other`, `large_menus_hold_up_no_other_module` (16 searches of 2 MiB, `Audio1.State` answers within 100 ms, memory stays below the unit's limit), `too_many_calls_are_refused`, `triggers_exactly_once`.
- [x] RED view: `the_first_hold_takes_the_name`, `the_last_release_gives_it_back`, `the_same_token_is_one_hold`, `a_caller_that_goes_releases_its_hold`, `a_caller_that_is_already_gone_leaves_none`, `a_release_that_comes_first_wins`, `answers_while_another_owns_the_name`, `waits_behind_another_owner_and_follows`, `a_release_while_it_waits`, `loads_the_registrar_only_when_missing` (and only once it owns the name), `a_module_that_does_not_load_is_said`, `reconfigures`, `a_kded_that_hangs_does_not_hold_up_a_menu`, `odd_tokens_are_refused`, `too_many_holds_are_refused`.
- [x] RED `tools_says_its_program`.
- [x] GREEN; `cargo test`, `clippy -D warnings`, `fmt`.

The caller's end is followed before it is checked that the caller still exists. Holds, releases and callers that go change one list behind a lock that is never held across a D-Bus call; one worker brings the name in line with that list.

### Task 2: `menu …`

**Files:** `agent/src/desktop.rs`, `menu/files.rs`, `dock/apps.rs`, `main.rs`. Tests: `agent/tests/menu_files.rs`; `agent/tests/apps.rs` stays green unchanged.

Shared with the Dock are only the tokenizer, starting a program, `which` and reading groups and keys. The Dock's rules for finding an application and for field codes stay the Dock's: the Top Bar splits first and removes field codes from each word then, refuses an open quote, has its own list of directories, and starts actions of hidden applications too.

- [x] RED `recent_is_what_python_says` (golden): order by `visited`, `modified`, `added`; percent codes; the same file twice; deleted files; a folder; each icon; the home folder; `&amp;` in an address; `<mime:mime-type …/>` closed in itself; equal times; a file that ends in the middle; 30 entries and limits 0, 10, 99; other schemes; a broken file, none at all.
- [x] RED `actions_are_what_python_says`: by path, `file://`, `applications:`, id, another letter case, with `?iconData=…`; `GenericName` without `Comment`; actions without name or `Exec`, without their group; the same id in two directories; a hidden application; unknown id.
- [x] RED `launch_starts_the_action` (field codes alone and inside a word, `%%f`, quotes), `launch_refuses_an_open_quote`, `launch_errors`, `open_expands_the_home`, `open_refuses_what_is_not_there`, `both_leave_the_program_running`.
- [x] GREEN, all checks.

### Task 3: `weather`, `devices`, `zones`

**Files:** `agent/src/widgets/*`, `Cargo.toml` (`jiff` with `alloc` only), `main.rs`. Tests: `agent/tests/widgets.rs`; a stub `curl` that logs its arguments and answers from a file; the real `curl` against a server on `127.0.0.1` for what a stub cannot show (`--fail`, sizes; `--proto` is a parameter of the inner function for that); a fake KDE Connect on a private bus, with `name`, `type`, `charge` and `isCharging` as properties, as the real one has them.

- [x] RED `weather_is_what_python_says` (golden): °C and °F, a missing part each, an unknown code, `humidity` 140, numbers instead of texts, no area, halves (`.5`), broken JSON.
- [x] RED `an_error_page_is_no_weather` (404, 500, and 302 without an address, each with valid JSON), `a_page_that_is_too_large_is_no_weather`, `without_curl_it_ends_with_2`.
- [x] RED `the_address_is_escaped` as `urllib.parse.quote` (`/` stays; space, `?`, `&`, `#`, Vietnamese, one that begins with `-`), `reads_no_curlrc`, `only_https`.
- [x] RED `the_cache_is_that_of_python`: fresh for 20 minutes (`cached`), `--force`, an old one offline (`stale`), nothing offline, a broken cache file, a cache written by Python; the sandbox answer.
- [x] RED `devices_are_what_python_says`: none, six of eight, no name, no type, no battery, 0 %, 101 %, charging, KDE Connect missing or hanging; `a_slow_device_does_not_hide_the_others`; the sandbox answer.
- [x] RED `zones_are_what_python_says`: `Name=Zone`, half hours, unknown, `Europe`, twice, empty; `a_zone_stays_below_its_directory` with a valid zone file outside of it (`../x`, an absolute path, `Europe/../Asia/Tokyo`: Python refuses all three); `zones_know_their_summer_time` with a fixed time before and after a change, and in 2045.
- [x] GREEN, all checks.

### Task 4: `theme` and `glass`

**Files:** `agent/src/theme/*`, `main.rs`. Tests: in `ini.rs`; `agent/tests/theme.rs`: a temporary home, stub `plasma-apply-*` that log their arguments, fake `KWin` and `plasmashell` on a private bus.

Order of the steps as in Python. A step that fails does not stop the later ones; only a configuration file that cannot be read or written ends with `ok: false`, exit code 1, and names it (Python ends with a stack trace and no JSON there).

- [x] RED `ini.rs`: `keeps_every_other_line`, `changes_the_last_of_repeated_keys`, `adds_a_key_to_its_group`, `adds_a_group`, `nested_groups` (`[Colors:Header][Inactive]`), `keys_with_a_colon`, `no_newline_at_the_end`, `nothing_to_change_writes_nothing`, `marked_keys`, `localized_keys`, `follows_a_link`, `keeps_permissions`, `waits_for_the_lock_of_kde`, `a_lock_that_stays_is_an_error`, `a_stale_lock_does_not_stop_it`, `leaves_no_file_behind_when_it_fails`.
- [x] RED `status_and_dry_run_are_what_python_says` (golden) for each `--style`, `--cursor`, theme installed or not, in the user's or the system's directory (read below a root for tests), and mode by scheme, by colour, by `plasmarc`.
- [x] RED `switches_to_dark`, `switches_to_light`: every file read back with `configparser` equals what Python leaves, and with `kreadconfig6` where it is installed; colours merged; GTK links replaced, `a_real_folder_is_kept`, `other_files_beside_the_links_stay`, broken links; `gtk-font-name` kept; `cursorSize` kept or 24; `darklyrc` and Kvantum only when they exist; the tools' arguments and order; wallpaper by tool, by script, not at all; `--keep-wallpaper`, `--no-glass-sync`; `widgetsSynced`.
- [x] RED `a_tool_that_hangs_is_stopped` (5 s each).
- [x] RED `the_glass_profile_is_that_of_python` for every level 0-100 and tint −1 to 3 (golden); `glass_errors`; `glass_dry_run_without_plasma`; `the_script_says_what_it_changed`.
- [x] GREEN, all checks.

### Task 5: Top Bar

**Files:** `shared/AgentCommand.js`, `plasmoids/dock/contents/ui/{TrashController,AppGridController}.qml` (its import), `MenuBridge.qml`, `AppMenuController.qml`, `tests/qml/fake_agent.py`, `stage.sh`. Tests: `tests/qml/tst_MenuBridge.qml`, `tst_AppMenuController.qml` with a stub window tracker and a stub bridge script.

`MenuBridge` has `ask(kind, args, done)` and `property bool hold`. `done(document)` comes exactly once, `null` when nobody answered. Rules:
- *Questions* (`toplevel`, `submenu`, `search`, `find-settings`) go to `Menu1` while it is there and not doubted, with 4 s, else to Python as today: its HTTP server when its address is known, else one call of the script. At the start up to 500 ms are waited for the agent, as in R2. A question the agent did not answer goes to Python once.
- *A click* is sent once, whoever serves. Only an answer that says that nothing was done (`LimitsExceeded`, `ServiceUnknown`, `UnknownObject`, `UnknownMethod`) lets Python do it. In Python a click goes straight to the script, not to the HTTP server: today a connection that breaks after the click makes the script click again.
- *Doubt:* the agent answers every question within 3.5 s, however slow the application is. No answer in 4 s, an answer that cannot be read, or a hold that failed therefore mean that the agent itself is ill: for 30 s, or until its name has a new owner, everything goes to Python; then the hold and the next question try the agent again.
- *The view:* with `hold` and `Menu1`, `HoldView` with a new token, again for each new owner of the agent's name. The hold counts from its answer; only then a Python holder is ended. Ending it means disconnecting its command (Plasma kills the process) and `release-view`; this also works before the holder has written its data. Without the agent the Python holder is started; after an agent that went away only 6 s later (systemd starts it again after 2 s). `hold` off, or the bar removed: `ReleaseView`.
- *Files and programs* (`recent`, `actions`, `launch`, `open`) run through `AgentCommand.build` with `Tools1.Program`, once; without it the Python script does it, for `launch` and `open` also not over HTTP.

What is shown belongs to one window: `AppMenuController` keeps the service and path that its native entries came from, for the top level, each submenu, the search and the settings item. An answer for another pair, or to another request than the last of its kind, is dropped, and an entry of another pair than the current one opens and clicks nothing. When the window changes from one application with a menu to another, the old top level stays visible until the new one is there, as today, but does nothing.

`AppMenuController` keeps its properties, functions and signals.

- [x] RED characterization first, green before and after the change, on Python alone: top level with overflow, retry, fallback menus, submenu, cascading, back, search, settings item, recent files, desktop actions, click, shortcut style.
- [x] RED `fake_agent.py`: methods with several arguments and without an answer, checked by `test_fake_agent.py`; the QML tests use the real `AgentObject.qml` against it.
- [x] RED `test_no_python_with_agent` (cold start too), `test_menus_come_from_the_agent`, `test_late_menu_of_another_window_is_dropped` (A, B, A; another path of the same service; submenus too), `test_an_old_entry_does_nothing`, `test_a_click_is_never_repeated` (agent dies, agent hangs, Python's connection breaks after the click: one click arrives), `test_a_broken_agent_is_left_alone`, `test_a_refused_call_goes_to_python_once`, `test_agent_goes_during_a_question`, `test_holds_the_view`, `test_removed_bar_releases_the_view`, `test_two_bars_two_holds`, `test_agent_comes_later_and_python_ends` (the real bridge on a private bus, also one that is still starting, with two bars: no process is left), `test_restart_of_the_agent` (one hold, no Python), `test_agent_stays_away_and_python_holds`, `test_older_agent` (no warning), `test_without_dbus_module`, `test_files_use_the_program`, `test_program_is_gone`.
- [x] GREEN, all of `tests/qml`.

### Task 6: Notification Center widgets

**Files:** `NotificationsController.qml`. Tests: `tests/qml/tst_NotificationWidgets.qml`.

Each command through `AgentCommand.build`. At the start nothing runs until `Tools1` has answered, is absent, or 500 ms are over; until then one request for each widget waits, the newest. Answers are told apart by which request they answer, not by words in the command: today a zone list with ` weather ` in it is taken for the weather.

- [x] RED `test_no_python_with_agent` (its first answer comes 300 ms late), `test_python_without_agent`, `test_older_program_uses_python` (one that ends with 2), `test_answers_go_to_their_widget`, `test_place_with_quotes_and_spaces`, `test_a_late_answer_for_another_place_is_dropped`, `test_no_warning`.
- [x] GREEN, all of `tests/qml`.

### Task 7: Control Center

**Files:** `plasmoids/controlcenter/contents/ui/main.qml`, `AppearanceController.qml` (new: the two commands, so that they can be tested without the applet). Tests: `tests/qml/tst_AppearanceController.qml`.

Equal commands merge in Plasma today, but the agent's and Python's differ, and so do two glass levels. A guard shared by all Control Centers (`.pragma library`, freed when its owner goes) therefore allows one change at a time, theme or glass, since both write the tint: a click during a switch does nothing, as today; of the glass levels that come during any change the newest runs after it.

- [x] RED `test_toggle_uses_the_program`, `test_glass_uses_the_program`, `test_python_without_agent`, `test_older_program_uses_python`, `test_level_and_tint_are_cleaned`, `test_two_clicks_during_a_switch_run_it_once` (two widgets, the agent comes in between), `test_the_newest_glass_level_wins`, `test_a_removed_widget_frees_the_guard`.
- [x] GREEN, all of `tests/qml`.

### Task 8: Parity, benchmark, documents

- [x] `tests/agent/r3_parity.py` on the owner's session, read-only: `Search` and `FindSettings` of the menus that are registered now (both only read; `TopLevel` and `SubMenu` tell the application that a menu opens, so they are compared on the bench), `menu recent`, `menu actions` of every installed application, `devices`, `zones` of every zone of the system, `theme status` and `--dry-run`, `glass --dry-run`. The agent runs under another bus name with a temporary `--history-dir` and holds no view; the script refuses to run without either.
- [x] `tests/bench/test_r3.sh`: Top Bar, Notification Center and Control Center on two screens on a private bus with KDE's `kded6` and its module `appmenu`, and an application with a menu. It fails when a part is missing: a widget, the registrar, the menu. First with the old widgets, where it must find two resident Python holders; then with the new ones: none, no Python start in 60 s, the application's menu is shown, one item clicked arrives once; one bar is removed and the name stays, the other is removed and the name is free.
- [x] Memory: the two holders before, growth of the agent after. Time from call to answer, Python against Rust, 20 runs, median and slowest: top level, submenu, search, recent files, zones, devices, theme status.
- [x] Soak: 20,000 menu calls over menus of 500 items, 1,000 holds and releases by callers that go: agent memory after warm-up grows ≤ 1 MB, no hold is left. Old widgets with the new agent, new widgets with the agent of R2: both benches of R2 pass. The gates of spec §8, each named with its result: Rust (tests, `clippy`, `fmt`, broken input), QML, leaks and crashes, for the three widgets.
- [x] README.md, README.vi.md, CHANGELOG, `setup-agent.sh` help, spec §4 and §9; Astra reviews the branch.
