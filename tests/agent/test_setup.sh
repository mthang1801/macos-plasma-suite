#!/usr/bin/env bash
# Tests of scripts/setup-agent.sh and its call from scripts/install-suite.sh.
#
# Usage: tests/agent/test_setup.sh [test name ...]
#
# Nothing reaches the session: each test gets a temporary HOME and XDG directories, a copy of
# scripts/, no session or system bus, and a PATH of plain file tools and stubs. There is no cargo,
# systemctl or qdbus on it except the stubs.
set -uo pipefail

TEST_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$TEST_SCRIPT_DIR/../.." && pwd)"

TESTS=(
    installs
    no_cargo_changes_nothing
    build_fails_keeps_old_binary
    dry_run_changes_nothing
    uninstall_removes_only_its_files
    reinstall_restarts_new_binary
    dry_run_uninstall_changes_nothing
    respects_xdg_data_home
    suite_installs_when_agent_fails
    suite_skip_agent
    suite_dry_run
    suite_uninstall_calls_agent
    paths_with_spaces
    no_user_session
    status_changes_nothing
    start_limit_can_trip
    restart_clears_start_limit
    dollar_in_home
    quotes_and_backslashes_in_home
    help_names_history
    uninstall_names_history
    texts_name_both_jobs
)

TOOLS=(awk basename bash cat chmod cmp cp cut date dirname env expr false find grep head id install
    ln ls mkdir mktemp mv printf readlink realpath rm rmdir sed seq sh sha256sum sleep sort stat tail
    tee test touch tr true uniq wc xargs)

SERVICE="macosglass-agent.service"

# ---- sandbox ----

# new_sandbox: T and its directories; XDG_* stay unset unless a test sets them.
new_sandbox() {
    T="$BASE/$1"
    mkdir -p "$T/home" "$T/run" "$T/stubs" "$T/tools" "$T/repo/agent" "$T/log" "$T/xdg"
    local tool path
    for tool in "${TOOLS[@]}"; do
        path="$(type -P "$tool")" && ln -s "$path" "$T/tools/$tool"
    done
    cp -a "$REPO_ROOT/scripts" "$T/repo/scripts"
    printf '[package]\nname = "macosglass-agent"\n' > "$T/repo/agent/Cargo.toml"
    : > "$T/repo/agent/Cargo.lock"
    HOME_DIR="$T/home"
    REPO_DIR="$T/repo"
    DATA="$HOME_DIR/.local/share"
    CONFIG="$HOME_DIR/.config"
    CACHE="$HOME_DIR/.cache"
    EXTRA_ENV=()
    payload v1
    echo ok > "$T/cargo_mode"
    : > "$T/log/cargo"
    : > "$T/log/systemctl"
    : > "$T/log/calls"
    set_paths
    stub_cargo
    stub_systemctl
}

set_paths() {
    BIN="$DATA/macos-plasma-suite/bin/macosglass-agent"
    UNIT="$CONFIG/systemd/user/$SERVICE"
}

use_xdg() {
    DATA="$T/xdg/data"
    CONFIG="$T/xdg/config"
    CACHE="$T/xdg/cache"
    EXTRA_ENV=("XDG_DATA_HOME=$DATA" "XDG_CONFIG_HOME=$CONFIG" "XDG_CACHE_HOME=$CACHE")
    set_paths
}

# What the next cargo build produces.
payload() {
    printf '#!/bin/sh\necho %s\n' "$1" > "$T/payload"
}

stub() {
    cat > "$T/stubs/$1"
    chmod +x "$T/stubs/$1"
}

stub_cargo() {
    stub cargo <<'STUB'
#!/usr/bin/env bash
printf '%s|target_env=%s\n' "$*" "${CARGO_TARGET_DIR:-}" >> "$STUB_ROOT/log/cargo"
[[ " $* " == *" build "* ]] || exit 0
target="${CARGO_TARGET_DIR:-}"
previous=""
for arg in "$@"; do
    [[ "$previous" == "--target-dir" ]] && target="$arg"
    [[ "$arg" == --target-dir=* ]] && target="${arg#--target-dir=}"
    previous="$arg"
done
target="${target:-$PWD/target}"
mkdir -p "$target/release"
if [[ "$(cat "$STUB_ROOT/cargo_mode")" == fail ]]; then
    echo partial > "$target/release/macosglass-agent"
    echo "error: could not compile macosglass-agent" >&2
    exit 101
fi
cp "$STUB_ROOT/payload" "$target/release/macosglass-agent"
chmod +x "$target/release/macosglass-agent"
STUB
}

# Records each call together with what was installed at that moment.
stub_systemctl() {
    stub systemctl <<'STUB'
#!/usr/bin/env bash
unit=no
[[ -f "$STUB_UNIT" ]] && unit=yes
binary=none
[[ -f "$STUB_BIN" ]] && binary="$(tail -n 1 "$STUB_BIN")" && binary="${binary#echo }"
mode=""
[[ "${SYSTEMD_OFFLINE:-0}" == 1 ]] && mode="OFFLINE "
printf '%s%s|unit=%s|bin=%s\n' "$mode" "$*" "$unit" "$binary" >> "$STUB_ROOT/log/systemctl"
# reset-failed fails for a unit that is not loaded.
[[ -e "$STUB_ROOT/reset_fails" && " $* " == *" reset-failed "* ]] && exit 1
# Without a user session only work on the unit files succeeds.
[[ -e "$STUB_ROOT/no_session" && -z "$mode" ]] && exit 1
exit 0
STUB
}

# run SCRIPT ARGS...: runs a script of the copied repository; sets OUT and RC.
run() {
    local script="$1"
    shift
    OUT="$(cd "$T" && "$T/tools/env" -i \
        PATH="$T/stubs:$T/tools" HOME="$HOME_DIR" LANG=C.UTF-8 TMPDIR="$T/run" \
        XDG_RUNTIME_DIR="$T/run" \
        DBUS_SESSION_BUS_ADDRESS="unix:path=$T/run/no-bus" \
        DBUS_SYSTEM_BUS_ADDRESS="unix:path=$T/run/no-bus" \
        STUB_ROOT="$T" STUB_UNIT="$UNIT" STUB_BIN="$BIN" \
        "${EXTRA_ENV[@]}" \
        "$T/tools/bash" "$REPO_DIR/scripts/$script" "$@" 2>&1)"
    RC=$?
}

# ---- checks ----

fail() {
    echo "    $*" >&2
    if [[ -n "${OUT:-}" ]]; then
        echo "    output of the last run (exit ${RC:-?}):" >&2
        printf '%s\n' "$OUT" | sed 's/^/      /' >&2
    fi
    exit 1
}

require_script() {
    [[ -f "$REPO_ROOT/scripts/setup-agent.sh" ]] || fail "scripts/setup-agent.sh does not exist yet"
}

expect_rc() {
    [[ "$RC" -eq "$1" ]] || fail "exit code $RC, expected $1"
}

# Every file, link and directory below home and the XDG directories, with contents.
snapshot() {
    local root
    for root in "$T/home" "$T/xdg"; do
        find "$root" -printf '%p %y %m %l\n' | sort
        find "$root" -type f -exec sha256sum {} + | sort -k 2
    done
}

expect_unchanged() {
    local now
    now="$(snapshot)"
    [[ "$now" == "$1" ]] || fail "files changed: $(diff_of "$1" "$now")"
}

diff_of() {
    printf '%s\n' "$1" > "$T/before"
    printf '%s\n' "$2" > "$T/after"
    awk 'NR == FNR { old[$0] = 1; next } !($0 in old) { print "new " $0; next } { delete old[$0] }
        END { for (line in old) print "gone " line }' "$T/before" "$T/after"
}

systemctl_calls() {
    cut -d '|' -f 1 "$T/log/systemctl"
}

# No call that changes what systemd runs.
expect_no_service_changes() {
    local found
    found="$(systemctl_calls | grep -E '(^| )(daemon-reload|enable|disable|start|stop|restart|try-restart|reload-or-restart|mask|unmask|kill|reset-failed)( |$)')"
    [[ -z "$found" ]] || fail "systemctl was asked to change something: $found"
}

# line_of VERB: number of the first systemctl call with this verb.
line_of() {
    systemctl_calls | grep -nE "(^| )$1( |\$)" | head -n 1 | cut -d : -f 1
}

call_with() {
    grep -E "(^| )$1 [^|]*macosglass-agent|(^| )$1 [^|]*macosglass-agent\.service" "$T/log/systemctl" | head -n 1
}

expect_payload() {
    [[ -f "$BIN" ]] || fail "no binary at $BIN"
    [[ -x "$BIN" ]] || fail "$BIN is not executable"
    [[ "$(tail -n 1 "$BIN")" == "echo $1" ]] || fail "$BIN is not build $1"
    local others
    others="$(find "$(dirname "$BIN")" -mindepth 1 ! -name macosglass-agent ! -name other-tool)"
    [[ -z "$others" ]] || fail "temporary files left next to the binary: $others"
}

# Every line of the unit, with the section it must be in.
UNIT_LINES=(
    "Unit|PartOf=graphical-session.target"
    "Unit|After=graphical-session.target"
    "Unit|StartLimitBurst=5"
    "Unit|StartLimitIntervalSec=180"
    "Service|Type=notify"
    "Service|TimeoutStartSec=15"
    "Service|WatchdogSec=10"
    "Service|Restart=on-failure"
    "Service|RestartSec=2"
    "Service|MemoryMax=128M"
    "Service|NoNewPrivileges=yes"
    "Install|WantedBy=graphical-session.target"
)

expect_unit() {
    [[ -f "$UNIT" ]] || fail "no unit at $UNIT"
    local actual expected exec_start
    # "Section|line", without blank lines, comments, the free description and ExecStart.
    actual="$(awk '/^\[.*\]$/ { section = substr($0, 2, length($0) - 2); next }
        /^$|^#|^;|^Description=|^ExecStart=/ { next }
        { print section "|" $0 }' "$UNIT" | sort)"
    expected="$(printf '%s\n' "${UNIT_LINES[@]}" | sort)"
    [[ "$actual" == "$expected" ]] || fail "unit lines differ: $(diff_of "$expected" "$actual")"
    [[ "$(awk '/^\[/ { section = $0 } /^Description=/ { print section }' "$UNIT")" == "[Unit]" ]] \
        || fail "no Description in [Unit]"
    [[ "$(awk '/^\[/ { section = $0 } /^ExecStart=/ { print section }' "$UNIT")" == "[Service]" ]] \
        || fail "ExecStart is not once in [Service]"
    exec_start="$(sed -n 's/^ExecStart=//p' "$UNIT")"
    exec_start="${exec_start#:}"
    if [[ "$exec_start" == *" "* ]]; then
        [[ "$exec_start" == \"*\" ]] || fail "a path with spaces must be quoted: $exec_start"
    fi
    exec_start="${exec_start//\"/}"
    exec_start="${exec_start//%h/$HOME_DIR}"
    exec_start="${exec_start//%%/%}"
    [[ "$exec_start" == "$BIN" ]] || fail "ExecStart is '$exec_start', expected $BIN"
}

expect_built_in_cache() {
    local build target
    build="$(grep -E '(^| )build ' "$T/log/cargo" | tail -n 1)"
    [[ -n "$build" ]] || fail "cargo build was not called"
    [[ " ${build%%|*} " == *" --release "* ]] || fail "cargo build without --release: $build"
    [[ " ${build%%|*} " == *" --locked "* ]] || fail "cargo build without --locked: $build"
    target="${build##*|target_env=}"
    if [[ "$build" == *--target-dir* ]]; then
        target="${build#*--target-dir}"
        target="${target# }"
        target="${target#=}"
    fi
    [[ "$target" == "$CACHE/macos-plasma-suite"* ]] \
        || fail "cargo target directory is not below $CACHE/macos-plasma-suite: $build"
}

expect_enabled_and_restarted() {
    local reload enable restart
    grep -vE '(^| )--user( |$)' <(systemctl_calls) | grep -q . \
        && fail "systemctl without --user: $(systemctl_calls)"
    reload="$(line_of daemon-reload)"
    enable="$(line_of enable)"
    restart="$(line_of restart)"
    [[ -n "$reload" ]] || fail "no daemon-reload: $(cat "$T/log/systemctl")"
    [[ -n "$enable" ]] || fail "no enable: $(cat "$T/log/systemctl")"
    [[ -n "$restart" ]] || fail "no restart: $(cat "$T/log/systemctl")"
    ((reload < enable && reload < restart)) || fail "daemon-reload must come first: $(systemctl_calls)"
    [[ "$(call_with enable)" == *"|unit=yes|bin=$1" ]] || fail "enable before the files were there: $(call_with enable)"
    [[ "$(call_with restart)" == *"|unit=yes|bin=$1" ]] || fail "restart does not run build $1: $(call_with restart)"
}

install_ok() {
    run setup-agent.sh --install
    expect_rc 0
}

# ---- setup-agent.sh ----

test_installs() {
    install_ok
    expect_payload v1
    expect_unit
    expect_built_in_cache
    expect_enabled_and_restarted v1
}

test_no_cargo_changes_nothing() {
    rm "$T/stubs/cargo"
    local before
    before="$(snapshot)"
    run setup-agent.sh --install
    expect_rc 0
    expect_unchanged "$before"
    [[ "$(printf '%s\n' "$OUT" | grep -c .)" -eq 1 ]] || fail "expected one clear line"
    grep -qiE 'cargo|rust' <<< "$OUT" || fail "the line does not say that cargo is missing"
    expect_no_service_changes
}

test_build_fails_keeps_old_binary() {
    install_ok
    echo fail > "$T/cargo_mode"
    payload v2
    : > "$T/log/systemctl"
    local unit_before
    unit_before="$(cat "$UNIT")"
    run setup-agent.sh --install
    [[ "$RC" -ne 0 ]] || fail "a failed build must not report success"
    expect_payload v1
    [[ "$(cat "$UNIT")" == "$unit_before" ]] || fail "the unit changed"
    if systemctl_calls | grep -qE '(^| )(enable|disable|start|stop|restart|try-restart)( |$)'; then
        fail "the running agent was touched: $(systemctl_calls)"
    fi
}

test_dry_run_changes_nothing() {
    local before
    before="$(snapshot)"
    run setup-agent.sh --install --dry-run
    expect_rc 0
    expect_unchanged "$before"
    [[ -n "$OUT" ]] || fail "a dry run says what it would do"
    grep -qE '(^| )build ' "$T/log/cargo" && fail "a dry run built the agent"
    expect_no_service_changes

    install_ok
    : > "$T/log/cargo"
    : > "$T/log/systemctl"
    payload v2
    before="$(snapshot)"
    run setup-agent.sh --install --dry-run
    expect_rc 0
    expect_unchanged "$before"
    grep -qE '(^| )build ' "$T/log/cargo" && fail "a dry run built the agent"
    expect_no_service_changes
}

test_uninstall_removes_only_its_files() {
    install_ok
    local others=("$DATA/macos-plasma-suite/bin/other-tool"
        "$DATA/macos-plasma-suite/continuity/daemon.py"
        "$CONFIG/systemd/user/macos-continuity.service"
        "$CONFIG/macos-plasma-suite/continuity.json")
    local file
    for file in "${others[@]}"; do
        mkdir -p "$(dirname "$file")"
        echo keep > "$file"
    done
    # Left by an installation that was stopped half way.
    : > "$BIN.new"
    : > "$T/log/systemctl"
    run setup-agent.sh --uninstall
    expect_rc 0
    [[ ! -e "$BIN" ]] || fail "the binary is still there"
    [[ ! -e "$BIN.new" ]] || fail "a half installed binary is still there"
    [[ ! -e "$UNIT" ]] || fail "the unit is still there"
    for file in "${others[@]}"; do
        [[ "$(cat "$file" 2>/dev/null)" == keep ]] || fail "removed or changed: $file"
    done
    local disable stop
    disable="$(call_with disable)"
    stop="$(call_with stop)"
    [[ -n "$disable" ]] || disable="$(grep -E '(^| )disable .*--now .*macosglass-agent' "$T/log/systemctl" | head -n 1)"
    [[ -n "$disable" ]] || fail "not disabled: $(cat "$T/log/systemctl")"
    [[ "$disable" == *"|unit=yes|"* ]] || fail "disabled after the unit was removed: $disable"
    [[ "$disable" == *--now* || "$stop" == *"|unit=yes|"* ]] || fail "not stopped before removal: $(cat "$T/log/systemctl")"
    systemctl_calls | grep -q continuity && fail "another unit was touched: $(systemctl_calls)"
    return 0
}

test_reinstall_restarts_new_binary() {
    install_ok
    # A second name for the old file: writing over it in place would change this too.
    ln "$BIN" "$T/old-binary"
    payload v2
    : > "$T/log/systemctl"
    install_ok
    expect_payload v2
    [[ "$(tail -n 1 "$T/old-binary")" == "echo v1" ]] \
        || fail "the old binary was overwritten in place instead of replaced by a rename"
    expect_enabled_and_restarted v2
}

test_dry_run_uninstall_changes_nothing() {
    install_ok
    : > "$T/log/systemctl"
    local before
    before="$(snapshot)"
    run setup-agent.sh --uninstall --dry-run
    expect_rc 0
    expect_unchanged "$before"
    [[ -n "$OUT" ]] || fail "a dry run says what it would do"
    expect_no_service_changes
}

test_respects_xdg_data_home() {
    use_xdg
    install_ok
    expect_payload v1
    expect_unit
    expect_built_in_cache
    [[ ! -e "$T/home/.local" && ! -e "$T/home/.config" && ! -e "$T/home/.cache" ]] \
        || fail "files under HOME although XDG_*_HOME are set: $(find "$T/home")"
    run setup-agent.sh --uninstall
    expect_rc 0
    [[ ! -e "$BIN" && ! -e "$UNIT" ]] || fail "uninstall did not follow the XDG directories"
}

test_paths_with_spaces() {
    HOME_DIR="$T/home/a b"
    REPO_DIR="$T/my repo"
    mkdir -p "$HOME_DIR"
    mv "$T/repo" "$REPO_DIR"
    DATA="$HOME_DIR/.local/share"
    CONFIG="$HOME_DIR/.config"
    CACHE="$HOME_DIR/.cache"
    set_paths
    install_ok
    expect_payload v1
    expect_unit
    expect_built_in_cache
    expect_enabled_and_restarted v1
    run setup-agent.sh --uninstall
    expect_rc 0
    [[ ! -e "$BIN" && ! -e "$UNIT" ]] || fail "uninstall left files"
}

test_no_user_session() {
    : > "$T/no_session"
    EXTRA_ENV=("XDG_RUNTIME_DIR=")
    install_ok
    expect_payload v1
    expect_unit
    [[ "$(grep -c 'next login' <<< "$OUT")" -eq 1 ]] || fail "expected one line saying it starts at the next login"
    grep -qE '^OFFLINE [^|]*enable [^|]*macosglass-agent' "$T/log/systemctl" \
        || fail "not enabled for the next login: $(cat "$T/log/systemctl")"
    systemctl_calls | grep -qE '(^| )(restart|start|daemon-reload)( |$)' && fail "asked a manager that is not there"
    : > "$T/log/systemctl"
    run setup-agent.sh --uninstall
    expect_rc 0
    [[ ! -e "$BIN" && ! -e "$UNIT" ]] || fail "uninstall without a session left files"
    grep -qE '^OFFLINE [^|]*disable [^|]*macosglass-agent[^|]*\|unit=yes' "$T/log/systemctl" \
        || fail "the unit stays enabled: $(cat "$T/log/systemctl")"
}

test_status_changes_nothing() {
    local before
    before="$(snapshot)"
    run setup-agent.sh --status
    expect_rc 0
    expect_unchanged "$before"
    grep -qi 'not installed' <<< "$OUT" || fail "does not say that nothing is installed"
    expect_no_service_changes

    install_ok
    : > "$T/log/systemctl"
    before="$(snapshot)"
    run setup-agent.sh --status
    expect_rc 0
    expect_unchanged "$before"
    grep -qF "$BIN" <<< "$OUT" || fail "does not name the binary"
    systemctl_calls | grep -qE '(^| )status [^|]*macosglass-agent' || fail "the unit's state was not asked"
    expect_no_service_changes

    : > "$T/no_session"
    run setup-agent.sh --status
    expect_rc 0
    expect_unchanged "$before"
    grep -qE '(^| )build ' <(tail -n +2 "$T/log/cargo") && fail "--status built the agent"
    return 0
}

unit_value() {
    sed -n "s/^$1=//p" "$UNIT"
}

# A hanging agent is stopped by the watchdog and started again. That ends only if so many of those
# rounds fit into the start limit's interval.
test_start_limit_can_trip() {
    install_ok
    local burst interval watchdog pause
    burst="$(unit_value StartLimitBurst)"
    interval="$(unit_value StartLimitIntervalSec)"
    watchdog="$(unit_value WatchdogSec)"
    pause="$(unit_value RestartSec)"
    ((interval > burst * (watchdog + pause))) \
        || fail "$burst rounds of over $((watchdog + pause)) s never fit into $interval s"
}

# systemd refuses to restart a unit that hit its start limit until it is reset.
test_restart_clears_start_limit() {
    : > "$T/reset_fails"
    install_ok
    local reset restart
    reset="$(line_of reset-failed)"
    restart="$(line_of restart)"
    [[ -n "$reset" ]] || fail "no reset-failed: $(systemctl_calls)"
    ((reset < restart)) || fail "reset-failed must come before restart: $(systemctl_calls)"
    [[ -n "$(call_with reset-failed)" ]] || fail "reset-failed is not for the agent: $(systemctl_calls)"
}

# use_home DIR: HOME and what hangs below it.
use_home() {
    HOME_DIR="$1"
    mkdir -p "$HOME_DIR"
    DATA="$HOME_DIR/.local/share"
    CONFIG="$HOME_DIR/.config"
    CACHE="$HOME_DIR/.cache"
    set_paths
}

expect_exec_line() {
    local line
    line="$(grep '^ExecStart=' "$UNIT")"
    [[ "$line" == "$1" ]] || fail "the unit has $line, expected $1"
}

# systemd does not expand variables in a program path, and takes "$$" there as two characters.
# ":" keeps it from expanding the "$" of the same path in argv[0].
test_dollar_in_home() {
    use_home "$T/home/a\$b\${c}"
    install_ok
    expect_payload v1
    expect_exec_line "ExecStart=:\"$BIN\""
}

# systemd refuses these in a program path however they are escaped, but takes them in an argument:
# the shell is the program and the path its argument.
# shellcheck disable=SC2016 # a literal "$" in the names
test_quotes_and_backslashes_in_home() {
    local names=('a\b' 'a"b' "a'b" 'a b\c"d$e'\''f%g')
    local written=('a\\b' 'a\"b' "a'b" 'a b\\c\"d$e'\''f%%g')
    local i
    for i in "${!names[@]}"; do
        use_home "$T/home/${names[i]}"
        install_ok
        expect_payload v1
        expect_exec_line "ExecStart=:/bin/sh -c 'exec \"\$0\"' \"$T/home/${written[i]}/.local/share/macos-plasma-suite/bin/macosglass-agent\""
    done
}

# ---- the notification history ----

# The folder is named on a line of its own, so that it can be copied as it is.
expect_names_folder() {
    grep -qxF "  $1" <<< "$OUT" || fail "does not name the history folder $1"
}

test_help_names_history() {
    local before
    before="$(snapshot)"
    run setup-agent.sh --help
    expect_rc 0
    grep -qi 'notification' <<< "$OUT" || fail "does not say that notifications are kept"
    grep -qF '7 days' <<< "$OUT" || fail "does not say for how long"
    grep -qi 'unencrypted' <<< "$OUT" || fail "does not say that they are stored unencrypted"
    expect_names_folder "$DATA/macos-plasma-suite/history"
    expect_unchanged "$before"

    use_xdg
    run setup-agent.sh --help
    expect_names_folder "$DATA/macos-plasma-suite/history"

    # The agent ignores a relative XDG_DATA_HOME.
    EXTRA_ENV=("XDG_DATA_HOME=relative")
    run setup-agent.sh --help
    expect_names_folder "$HOME_DIR/.local/share/macos-plasma-suite/history"
}

test_uninstall_names_history() {
    use_xdg
    install_ok
    local history="$DATA/macos-plasma-suite/history"
    mkdir -p "$history"
    echo stored > "$history/history.db"
    local before
    before="$(snapshot)"
    run setup-agent.sh --uninstall --dry-run
    expect_rc 0
    expect_names_folder "$history"
    expect_unchanged "$before"
    run setup-agent.sh --uninstall
    expect_rc 0
    expect_names_folder "$history"
    [[ "$(cat "$history/history.db" 2>/dev/null)" == stored ]] || fail "the history was removed or changed"
}

# The service does two things: no text may speak of one only.
test_texts_name_both_jobs() {
    install_ok
    local description
    description="$(unit_value Description)"
    [[ "$description" == *"System Services"* ]] || fail "Description without System Services: $description"
    [[ "${description,,}" == *"notification history"* ]] || fail "Description without the history: $description"

    rm "$T/stubs/cargo"
    run setup-agent.sh --install
    expect_rc 0
    [[ "$(printf '%s\n' "$OUT" | grep -c .)" -eq 1 ]] || fail "expected one clear line"
    grep -qF 'System Services' <<< "$OUT" || fail "does not say what the Control Center does without the agent"
    grep -qi 'notification' <<< "$OUT" || fail "does not say what the Notification Center does without the agent"
}

# ---- install-suite.sh ----

# Only install-suite.sh and setup-agent.sh stay real in the copy: every other script and every
# command that could reach Plasma is a stub. Plasma is "not running" (qdbus fails).
sandbox_suite() {
    local name
    for name in "$T/repo/scripts/"*.sh; do
        case "${name##*/}" in
            install-suite.sh | setup-agent.sh) continue ;;
        esac
        # shellcheck disable=SC2016 # expanded by the stub, not here
        printf '#!/usr/bin/env bash\necho "%s $*" >> "$STUB_ROOT/log/calls"\n' "${name##*/}" > "$name"
        chmod +x "$name"
    done
    for name in qdbus qdbus-qt6; do
        printf '#!/usr/bin/env bash\nexit 1\n' | stub "$name"
    done
    for name in kpackagetool6 kwriteconfig6 jq python3 ldconfig spectacle wl-copy notify-send unzip sudo dnf; do
        printf '#!/usr/bin/env bash\nexit 0\n' | stub "$name"
    done
}

# shellcheck disable=SC2034 # both are used by name, through "local -n"
SKIP_ALL=(--skip-theme --skip-install --skip-topbar --skip-dock --skip-glass-sync --skip-continuity)
# Without a Plasma session install-suite.sh ends right after the packages.
NO_PLASMA=(--skip-theme --skip-continuity)

test_suite_installs_when_agent_fails() {
    sandbox_suite
    echo fail > "$T/cargo_mode"
    local flags
    for flags in SKIP_ALL NO_PLASMA; do
        local -n args="$flags"
        : > "$T/log/cargo"
        run install-suite.sh "${args[@]}"
        expect_rc 0
        grep -qE '(^| )build ' "$T/log/cargo" || fail "$flags: the agent was not built"
        grep -qiE 'warn.*agent|agent.*warn' <<< "$OUT" || fail "$flags: no warning about the agent"
        [[ ! -e "$BIN" ]] || fail "$flags: a failed build left a binary"
        unset -n args
    done
    grep -q '^install.sh ' "$T/log/calls" || fail "the no-Plasma path did not install the packages"

    # The same early end with a good build does install it.
    echo ok > "$T/cargo_mode"
    run install-suite.sh "${NO_PLASMA[@]}"
    expect_rc 0
    expect_payload v1
    expect_unit
}

test_suite_skip_agent() {
    sandbox_suite
    local flags
    for flags in SKIP_ALL NO_PLASMA; do
        local -n args="$flags"
        run install-suite.sh "${args[@]}" --skip-agent
        expect_rc 0
        unset -n args
    done
    grep -qE '(^| )build ' "$T/log/cargo" && fail "--skip-agent built the agent"
    [[ ! -e "$BIN" && ! -e "$UNIT" ]] || fail "--skip-agent installed the agent"
    expect_no_service_changes
    run install-suite.sh --help
    grep -q -- '--skip-agent' <<< "$OUT" || fail "--help does not name --skip-agent"
}

test_suite_dry_run() {
    sandbox_suite
    local before flags
    before="$(snapshot)"
    for flags in SKIP_ALL NO_PLASMA; do
        local -n args="$flags"
        run install-suite.sh "${args[@]}" --dry-run
        expect_rc 0
        grep -qE '^\[DRY-RUN\] .*macosglass-agent' <<< "$OUT" || fail "$flags: no dry-run line for the agent"
        grep -qi 'warn' <<< "$OUT" && fail "$flags: the dry run warns"
        unset -n args
    done
    expect_unchanged "$before"
    grep -qE '(^| )build ' "$T/log/cargo" && fail "a dry run built the agent"
    expect_no_service_changes
}

test_suite_uninstall_calls_agent() {
    sandbox_suite
    install_ok
    local before
    before="$(snapshot)"
    run install-suite.sh --uninstall --dry-run
    expect_rc 0
    expect_unchanged "$before"
    run install-suite.sh --uninstall
    expect_rc 0
    [[ ! -e "$BIN" && ! -e "$UNIT" ]] || fail "--uninstall left the agent installed"
}

# ---- runner ----

BASE="$(mktemp -d "${TMPDIR:-/tmp}/test-setup-agent.XXXXXX")" || exit 1
trap 'find "$BASE" -depth -delete' EXIT

selected=("$@")
[[ ${#selected[@]} -gt 0 ]] || selected=("${TESTS[@]}")

passed=0
failed=0
for name in "${selected[@]}"; do
    if ( require_script; new_sandbox "$name"; "test_$name" ); then
        echo "PASS  $name"
        passed=$((passed + 1))
    else
        echo "FAIL  $name"
        failed=$((failed + 1))
    fi
done
echo "$passed passed, $failed failed"
[[ $failed -eq 0 ]]
