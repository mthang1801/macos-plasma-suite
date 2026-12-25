#!/usr/bin/env bash
# Switch the AI tab of the Dynamic Island on for this computer, and off again.
# The suite installer gives everybody the Island with five tabs; this adds the sixth
# and its helper, a user service that D-Bus starts when the tab is opened.
set -euo pipefail

# Nobody may be listening (a closed pipe, "| tee" after Ctrl-C): a message that cannot be
# written must end nothing, least of all the putting back of files.
trap '' PIPE
say() { printf '%s\n' "$@" 2>/dev/null || true; }
warn() { printf '%s\n' "$@" >&2 2>/dev/null || true; }
die() {
    warn "$@"
    exit 1
}

[[ $EUID -ne 0 ]] || die "Run this as yourself, not as root: it installs into your own folders."
[[ -n ${HOME:-} ]] || die "HOME is not set. Run this in your own session."
[[ $HOME == /?* ]] || die "HOME is not a full path: '$HOME'"

SCRIPT="$(readlink -f -- "${BASH_SOURCE[0]}")" # also when started through a link
SCRIPT_DIR="$(dirname -- "$SCRIPT")"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
AI="$REPO_ROOT/island-ai"
ISLAND_SRC="$REPO_ROOT/plasmoids/island"
UNIT_NAME="macos-island-ai.service"
BUS_NAME="com.macosglass.IslandAI1"
SELF="$(printf %q "$SCRIPT")" # as it is typed again, from anywhere
INSTALL_ISLAND="$(printf %q "$SCRIPT_DIR/install.sh") island"
RESTART="systemctl --user restart plasma-plasmashell"
# What only the patches of overlay-ui.sh put into the Island, and into which files.
MARKERS='id: aiTrialLoader|AiOpener \{|AiTabPill \{|tabs\.push\(\{id:"ai",|if \(tabId === "ai"\) return true;'
PATCHED=(main.qml IslandPopup.qml IslandMorphWindow.qml)

# A relative XDG folder counts as unset, as for the helper. No slash at the end.
xdg() {
    local path=$1
    [[ $path == /* ]] || path=$2
    while [[ $path == ?*/ ]]; do path=${path%/}; done
    echo "$path"
}
DATA="$(xdg "${XDG_DATA_HOME:-}" "$(xdg "$HOME" /)/.local/share")"
STATE="$(xdg "${XDG_STATE_HOME:-}" "$(xdg "$HOME" /)/.local/state")/island-ai"
LIST="$STATE/installed" # what was put where
WIDGET="$DATA/plasma/plasmoids/com.macosglass.island"
UI="$WIDGET/contents/ui"
SUITE="$DATA/macos-plasma-suite"
PROGRAM="$SUITE/bin/island-ai"
# Not ~/.config: there a unit would be stronger than "systemctl --user mask --runtime".
UNIT="$DATA/systemd/user/$UNIT_NAME"
BUS_FILE="$DATA/dbus-1/services/$BUS_NAME.service"

usage() {
    cat <<EOF
Usage: $SELF [--yes] [--no-restart]
       $SELF --remove [--delete-history] [--yes] [--no-restart]
       $SELF --status
Switches the AI tab of the Dynamic Island on for this computer (again: updates it).
Setup replaces the installed Island as a whole with the one of this repository: edits
made in it are lost, except those in files of the AI tab, which are kept aside.

  --remove          Switch it off: five tabs, no helper. The conversations stay.
  --delete-history  With --remove: delete the stored conversations too (asks first)
  --status          Show what is installed; changes nothing
  --yes             Answer every question with yes, the restart of Plasma too
  --no-restart      Do not restart Plasma, only print the command
EOF
}

ACTION="install"
YES=0 NO_RESTART=0 DELETE_HISTORY=0
for arg in "$@"; do
    case "$arg" in
        --remove) ACTION="remove" ;;
        --status) ACTION="status" ;;
        # For scripts/install.sh, which has just replaced the Island: no build.
        --restore-tab) ACTION="restore" ;;
        --delete-history) DELETE_HISTORY=1 ;;
        --yes) YES=1 ;;
        --no-restart) NO_RESTART=1 ;;
        -h | --help) usage; exit 0 ;;
        *) warn "Unknown option: $arg"; usage >&2; exit 2 ;;
    esac
done
if ((DELETE_HISTORY)) && [[ $ACTION != remove ]]; then
    warn "--delete-history goes with --remove."
    exit 2
fi

# ---- the end of a run ----

# checking: nothing is changed yet. placing: the old files are saved and come back
# after any fault. removing: a removal can be run again. done: the change is made and
# nothing is to be undone. told: the last word about how it ended has been said.
PHASE="checking"
STEP="checking"
TMP="" BACKUP="" KEPT=""
WIDGET_TOUCHED=0
REPAIRED=0
declare -a SAVED=()

# By the phase, not by the status: bash may end a script with status 0 half way.
on_exit() {
    local status=$?
    trap '' INT TERM HUP # nothing interrupts the tidying up
    set +e
    case "$PHASE" in
        checking)
            if ((status != 0)); then
                if [[ -n $BACKUP && -d $BACKUP ]]; then rm -rf -- "$BACKUP"; fi
                if ((REPAIRED)); then
                    warn "Nothing else was changed."
                elif [[ $ACTION != status ]]; then
                    warn "Nothing was changed."
                fi
            fi
            ;;
        placing)
            warn "Setup did not finish (while $STEP)."
            put_back
            ((status)) || status=1
            ;;
        removing)
            warn "The removal stopped while $STEP. Run $SELF --remove again."
            ((status)) || status=1
            ;;
        done)
            # Ctrl-C while only words and tidying up were left.
            ((status == 0)) ||
                warn "The change itself is finished: Island AI is $([[ $ACTION == remove ]] && echo removed || echo installed)."
            ;;
    esac
    if [[ -n $TMP && -d $TMP ]]; then rm -rf -- "$TMP"; fi
    exit "$status"
}
trap on_exit EXIT
trap 'warn "Interrupted."; exit 130' INT
trap 'warn "Interrupted."; exit 143' TERM
trap 'exit 129' HUP

ask() {
    local answer=""
    printf '%s [y/N] ' "$1" >&2 2>/dev/null || true
    read -r answer || answer=""
    [[ $answer == [yY] || $answer == [yY][eE][sS] ]]
}

# ---- what is here ----

# The programs that are not there, all at once. This script installs nothing.
require() {
    local program missing=() package
    for program in "$@"; do
        if [[ $program == agy ]]; then
            find_agy || missing+=("agy (not a Fedora package: install Google's Antigravity CLI)")
            continue
        fi
        command -v "$program" >/dev/null 2>&1 && continue
        case "$program" in
            go) package=golang ;;
            bwrap) package=bubblewrap ;;
            wl-paste) package=wl-clipboard ;;
            pw-record) package=pipewire-utils ;;
            kpackagetool6) package=kf6-kpackage ;;
            systemctl | busctl) package=systemd ;;
            flock) package=util-linux-core ;;
            *) package=$program ;;
        esac
        missing+=("$program (Fedora package: $package)")
    done
    ((${#missing[@]} == 0)) || die "Missing programs:" "${missing[@]/#/  }"
}

# The CLI that the helper is to run, as PATH has it: the helper follows a link
# itself, and so goes on with the next version of an agy that updates one.
AGY=""
find_agy() {
    AGY="$(command -v agy 2>/dev/null)" || AGY="$HOME/.local/bin/agy"
    [[ $AGY == /* ]] || AGY="$PWD/$AGY"
    [[ -f $AGY && -x $AGY ]]
}

# One run at a time. The lock is on the home folder, so that it leaves no file.
lock() {
    exec 9<"$HOME"
    flock -n 9 || die "Another run of $SELF is going on. Wait for it to end."
}

# Long commands get no copy of the lock: what they start may live on.
ctl() { systemctl --user "$@" 9>&-; }
reload_bus() {
    busctl --user call org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus ReloadConfig \
        >/dev/null 9>&-
}

# The unit of island-ai/dist with the program's path, as systemd reads it: ":" keeps
# "$" as it is, "%" starts a specifier.
unit_text() {
    local text line
    line="ExecStart=:\"${PROGRAM//%/%%}\" serve"
    text="$(<"$AI/dist/$UNIT_NAME")"
    [[ $text == *$'\nExecStart=@ISLAND_AI@ serve'* ]] || die "island-ai/dist/$UNIT_NAME is not as expected."
    printf '%s\n' "${text//ExecStart=@ISLAND_AI@ serve/"$line"}"
}

# The helper and the tab are of one version: what both are made of. Code that only
# tests use and what an editor leaves behind are no part of it.
tab_version() {
    local sum file unit
    unit="$(unit_text)"
    sum="$({
        cd "$AI" && {
            printf '%s\n' go.mod go.sum ui/files.txt ui/copy.sh ui/overlay-ui.sh "dist/$BUS_NAME.service"
            sed 's|^|ui/|' ui/files.txt
            find cmd internal -type f -name '*.go' ! -name '*_test.go' ! -name '.*' ! -path 'internal/sandboxtest/*'
        } | LC_ALL=C sort -u | while IFS= read -r file; do
            printf '%s ' "$file"
            sha256sum <"$file"
        done
        printf '%s\n' "$unit"
    } | sha256sum)"
    echo "${sum:0:16}"
}

sum_of() {
    local sum
    sum="$(sha256sum <"$1")"
    echo "${sum%% *}"
}

# ---- the list of what was put where ----

LIST_VERSION="" LIST_STATE="" LIST_DAMAGE=""
declare -a KINDS=() SUMS=() PATHS=()

# Only these places are ever touched, whatever the list says.
allowed() { # kind, path
    [[ $2 != */../* && $2 != */.. ]] || return 1
    case "$1" in
        program) [[ $2 == "$PROGRAM" ]] ;;
        unit) [[ $2 == "$UNIT" ]] ;;
        bus) [[ $2 == "$BUS_FILE" ]] ;;
        agy-path) [[ $2 == "$STATE/agy.path" ]] ;;
        tab | patched) [[ $2 == "$UI"/?* ]] ;;
        plain) [[ $2 == "$STATE/plain"/?* ]] ;;
        *) return 1 ;;
    esac
}

# The list ends with "end". One without it, or with a line that is not ours, is damaged:
# what can be read of it is still read.
read_list() {
    local tag kind sum path bad="" ended=0
    [[ -f $LIST ]] || return 0
    while read -r tag kind sum path || [[ -n $tag ]]; do
        ((ended == 0)) || ended=2
        case "$tag" in
            '' | '#'*) ;;
            version) LIST_VERSION=$kind ;;
            state) LIST_STATE=$kind ;;
            end) ((ended)) || ended=1 ;;
            file)
                if allowed "$kind" "$path"; then
                    KINDS+=("$kind") SUMS+=("$sum") PATHS+=("$path")
                else
                    bad="it names a file outside Island AI's places: $path (was XDG_DATA_HOME different at setup?)"
                fi
                ;;
            *) bad="a line is not understood: $tag" ;;
        esac
    done <"$LIST"
    if [[ -n $bad ]]; then
        LIST_DAMAGE=$bad
    elif ((ended != 1)); then
        LIST_DAMAGE="its last line is not \"end\""
    fi
}

# Whether the file at path is as one of the list's lines has it. A list of an
# interrupted run has the old line and the new one.
as_listed() { # path
    local i sum
    sum="$(sum_of "$1")"
    for i in "${!PATHS[@]}"; do
        [[ ${PATHS[i]} == "$1" && ${SUMS[i]} == "$sum" ]] && return 0
    done
    return 1
}

has_tab() { [[ -f $1 ]] && grep -qE "$MARKERS" "$1"; }

# A file that was changed since setup put it there is never just deleted: it is moved
# away (mv), or gets a second name (ln) or a copy (cp) before another takes its place.
keep() { # cp|ln|mv, path
    local name to
    if [[ -z $KEPT ]]; then
        KEPT="$SUITE/island-ai-kept/$(date +%Y%m%d-%H%M%S)-$$"
    fi
    case "$2" in
        "$DATA"/*) name="${2#"$DATA"/}" ;;
        *) name="state/${2##*/}" ;;
    esac
    to="$KEPT/$name"
    mkdir -p -- "$(dirname -- "$to")"
    case "$1" in
        mv) mv -- "$2" "$to" ;;
        ln) ln -- "$2" "$to" 2>/dev/null || cp -p -- "$2" "$to" ;;
        cp)
            cp -p -- "$2" "$to"
            warn "Changed since setup, and replaced now: $2" "  a copy is at: $to"
            return
            ;;
    esac
    warn "Changed since setup, so not deleted: $2" "  is now at: $to"
}

put() { # mode, source, destination
    mkdir -p -- "$(dirname -- "$3")"
    install -m "$1" -- "$2" "$3.new"
    mv -f -- "$3.new" "$3"
}

# ---- an Island that a killed run left half replaced ----

# A saved copy that was finished.
usable() { [[ -f $1/complete && -f $1/widget/metadata.json && -f $1/widget/contents/ui/main.qml ]]; }

# The marker "replacing" in a saved copy says that the Island may be half: a run was
# killed between the first and the last change to it. Nothing else is taken as a sign.
replacing() {
    local dir
    for dir in "$SUITE"/.island-ai-backup.*; do
        [[ -f $dir/replacing && -d $dir/widget ]] && return 0
    done
    return 1
}

mark_replacing() {
    : >"$BACKUP/replacing"
    sync -f -- "$BACKUP"
}

# Puts the marked copy back, by a rename, which needs no space; what was there is set
# aside. It may be called where "set -e" is off.
repair_island() {
    local dir best="" aside
    for dir in "$SUITE"/.island-ai-backup.*; do
        { [[ -f $dir/replacing ]] && usable "$dir"; } || continue
        if [[ -z $best || $dir -nt $best ]]; then best=$dir; fi
    done
    [[ -n $best && ! -L $WIDGET ]] || return 1
    REPAIRED=1
    if [[ -e $WIDGET ]]; then
        aside="$SUITE/island-ai-kept/$(date +%Y%m%d-%H%M%S)-$$-incomplete-island"
        { mkdir -p -- "$(dirname -- "$aside")" && mv -T -- "$WIDGET" "$aside"; } ||
            die "The incomplete Island could not be set aside. The saved copy stays in $best/widget."
        warn "What was left of the Island is set aside in: $aside"
    fi
    { mkdir -p -- "$(dirname -- "$WIDGET")" && mv -T -- "$best/widget" "$WIDGET"; } ||
        die "The saved copy could not be put back; it stays in $best/widget. Run the same command again."
    say "The Island was incomplete after an interrupted run; it is put back from the saved copy."
    [[ $ACTION == install ]] || # which replaces the Island anyway
        say "If the Island has been installed again since that run, run $INSTALL_ISLAND"
}

# Saved copies are only of use until the Island and the list agree again.
remove_backups() {
    local dir
    for dir in "$SUITE"/.island-ai-backup.*; do
        [[ -d $dir ]] || continue
        # First what makes it count: a partly deleted copy is never used.
        { rm -f -- "$dir/replacing" "$dir/complete" && remove_tree "$dir"; } || warn "Could not remove $dir"
    done
}

# ---- putting in place ----

# The repository's Island with the tab, in $TMP/island; the same without the tab in
# $TMP/plain; what the tab added or patched in $TMP/changes.
stage_tab() {
    local ui="$TMP/island/contents/ui" file name
    mkdir -- "$TMP/island"
    cp -a -- "$ISLAND_SRC/." "$TMP/island/"
    rm -rf -- "$ui/shared" # whatever the last sync left there
    mkdir -- "$ui/shared"
    cp -a -- "$REPO_ROOT/shared/." "$ui/shared/"
    cp -a -- "$ui" "$TMP/plain"
    "$AI/ui/copy.sh" "$ui"
    "$AI/ui/overlay-ui.sh" "$ui" || die "The AI tab does not fit the Island of this repository."
    find "$ui" -type f | LC_ALL=C sort >"$TMP/found"
    while IFS= read -r file; do
        name="${file#"$ui/"}"
        if [[ ! -e $TMP/plain/$name ]]; then
            echo "tab $name"
        elif ! cmp -s -- "$file" "$TMP/plain/$name"; then
            echo "patched $name"
        fi
    done <"$TMP/found" >"$TMP/changes"
    [[ -s $TMP/changes ]] || die "The AI tab does not fit the Island of this repository."
}

# The new list: the tab's files, then the helper's, which are given as "kind source path".
new_list() {
    local kind name source path
    while read -r kind name; do
        echo "file $kind $(sum_of "$TMP/island/contents/ui/$name") $UI/$name"
        if [[ $kind == patched ]]; then
            echo "file plain $(sum_of "$TMP/plain/$name") $STATE/plain/$name"
        fi
    done <"$TMP/changes" >"$TMP/new"
    while (($#)); do
        kind=$1 source=$2 path=$3
        shift 3
        echo "file $kind $(sum_of "$source") $path" >>"$TMP/new"
    done
}

write_list() { # state, files of lines
    {
        echo "# What $SELF put where. --remove takes it away again."
        echo "version $VERSION"
        echo "state $1"
        cat -- "${@:2}"
        echo "end"
    } >"$LIST.new"
    sync -- "$LIST.new" "$STATE" # on the disk before and after it takes the old one's place
    mv -f -- "$LIST.new" "$LIST"
    sync -- "$LIST" "$STATE"
}

# Before the first change: a copy of everything that is about to be replaced.
save_old() {
    local path i=0
    mkdir -p -- "$SUITE"
    BACKUP="$(mktemp -d "$SUITE/.island-ai-backup.XXXXXX")"
    cp -a -- "$WIDGET" "$BACKUP/widget"
    for path in "$PROGRAM" "$UNIT" "$BUS_FILE" "$STATE/agy.path" "$LIST"; do
        if [[ -e $path || -L $path ]]; then cp -a -- "$path" "$BACKUP/$i"; fi
        SAVED+=("$path")
        i=$((i + 1))
    done
    if [[ -d $STATE/plain ]]; then cp -a -- "$STATE/plain" "$BACKUP/plain"; fi
    if [[ ! -d $STATE ]]; then : >"$BACKUP/no-state"; fi
    sync -f -- "$BACKUP" # after a power cut too, a finished copy has its contents
    : >"$BACKUP/complete"
    PHASE="placing"
    if [[ ! -d $STATE ]]; then
        mkdir -p -- "$STATE"
        chmod 700 -- "$STATE"
    fi
}

put_back() {
    local i path failed=0
    if ((WIDGET_TOUCHED)); then
        mark_replacing
        rm -rf -- "$WIDGET"
        if mv -T -- "$BACKUP/widget" "$WIDGET"; then
            rm -f -- "$BACKUP/replacing"
        else
            failed=1
        fi
    fi
    for i in "${!SAVED[@]}"; do
        path="${SAVED[i]}"
        rm -f -- "$path.new"
        if [[ -e $BACKUP/$i || -L $BACKUP/$i ]]; then
            mv -f -- "$BACKUP/$i" "$path" || failed=1
        else
            rm -f -- "$path" || failed=1
        fi
    done
    rm -rf -- "$STATE/plain"
    if [[ -d $BACKUP/plain ]]; then mv -T -- "$BACKUP/plain" "$STATE/plain" || failed=1; fi
    if [[ -e $BACKUP/no-state ]]; then rmdir -- "$STATE" 2>/dev/null; fi
    if [[ -n $KEPT && -d $KEPT ]]; then rm -rf -- "$KEPT"; fi
    if [[ $ACTION == install ]]; then
        ctl daemon-reload
        reload_bus
    fi
    if ((failed)); then
        warn "Not everything could be put back. The old files are in $BACKUP"
    else
        rm -rf -- "$BACKUP"
        warn "The previous files are back."
    fi
}

old_lines() {
    local i
    for i in "${!PATHS[@]}"; do
        echo "file ${KINDS[i]} ${SUMS[i]} ${PATHS[i]}"
    done
}

# Files of the given kinds that were edited and are about to be replaced. Those the
# new list names are looked at too, in case the old list is damaged or gone.
keep_edited() { # kinds
    local kind path
    declare -A seen=()
    while read -r _ kind _ path; do
        [[ " $* " == *" $kind "* && -f $path && -z ${seen[$path]:-} ]] || continue
        seen[$path]=1
        as_listed "$path" && continue
        # Without the patches it is the plain Island again, as install.sh leaves it.
        [[ $kind != patched ]] || has_tab "$path" || continue
        # Not when it is as the new one will be.
        grep -qF -- " $(sum_of "$path") $path" "$TMP/new" || keep cp "$path"
    done < <(old_lines; cat -- "$TMP/new")
}

# The list that holds while files are replaced: old and new lines.
write_pending() {
    old_lines >"$TMP/old"
    write_list pending "$TMP/old" "$TMP/new"
}

place_island() {
    local kind sum path name
    WIDGET_TOUCHED=1
    mark_replacing
    kpackagetool6 --type Plasma/Applet -u "$TMP/island" >/dev/null 9>&-
    while read -r _ kind sum path; do
        [[ $kind != tab && $kind != patched ]] || [[ -f $path && $(sum_of "$path") == "$sum" ]] ||
            die "kpackagetool6 did not put the Island in place: $path"
    done <"$TMP/new"
    sync -f -- "$WIDGET" # on the disk before the marker goes: a power cut leaves no empty files
    rm -f -- "$BACKUP/replacing"
    rm -rf -- "$STATE/plain"
    mkdir -- "$STATE/plain"
    while read -r kind name; do
        if [[ $kind == patched ]]; then put 600 "$TMP/plain/$name" "$STATE/plain/$name"; fi
    done <"$TMP/changes"
}

placed() {
    sync -f -- "$WIDGET" "$STATE" # the list must not be on the disk before the files
    write_list installed "$TMP/new"
    PHASE="done"
}

stop_helper() {
    ctl stop "$UNIT_NAME" >/dev/null 2>&1 || true
    if ctl is-active --quiet "$UNIT_NAME"; then
        die "Could not stop $UNIT_NAME."
    fi
}

# systemd counts the starts of plasmashell: the fourth within a minute is refused and
# leaves it stopped. reset-failed clears the count.
forget_starts() { ctl reset-failed plasma-plasmashell.service >/dev/null 2>&1 || true; }

restart_plasma() { # 1 when the old Plasma still runs; ends the run when none does
    forget_starts
    if ctl restart plasma-plasmashell; then return 0; fi
    warn "That failed."
    if ctl is-active --quiet plasma-plasmashell.service; then return 1; fi
    forget_starts
    if ctl start plasma-plasmashell; then return 0; fi
    warn "Plasma is not running. Start it with:" \
        "  systemctl --user reset-failed plasma-plasmashell" \
        "  systemctl --user start plasma-plasmashell"
    PHASE="told"
    exit 1
}

offer_restart() { # 1 when the tab was there before
    local later=()
    if ((${1:-0})); then later=("Until Plasma restarts, the AI tab may not work."); fi
    if ! ctl show-environment >/dev/null 2>&1; then
        say "Plasma loads this at its next start." "${later[@]}"
        return
    fi
    if ctl is-active --quiet plasma-plasmashell.service && ((NO_RESTART == 0)); then
        if ((YES)) || { [[ -t 0 ]] && ask "Restart Plasma now? The panels disappear for a moment."; }; then
            say "Restarting Plasma..."
            if restart_plasma; then return; fi
        fi
    fi
    say "Restart Plasma to load it:" "  $RESTART" "${later[@]}"
}

require_island() {
    [[ ! -L $WIDGET ]] || die "$WIDGET is a link; this script replaces only an installed copy."
    [[ -f $WIDGET/metadata.json && -d $UI ]] ||
        die "The Dynamic Island is not installed here. Run scripts/install.sh island first."
}

# ---- what systemd makes of it ----

# A variable of "systemctl --user show-environment", which writes a value with a space
# or the like as $'...'.
manager_value() { # name, environment
    local line value="" quote="'"
    while IFS= read -r line; do
        [[ $line != "$1="* ]] || value=${line#*=}
    done <<<"$2"
    if [[ $value == "\$'"*"'" ]]; then
        value=${value:2:${#value}-3}
        value=${value//\\\\/\\x5c} # first, so that no other escape starts at its second half
        value=${value//"\\$quote"/$quote}
        value=${value//'\"'/'"'}
        printf -v value '%b' "$value"
    fi
    printf '%s\n' "$value"
}

# The helper is started by the session: it has to look for its files where they are put.
same_folders() { # the manager's environment
    local pair name fallback here there
    for pair in XDG_DATA_HOME:.local/share XDG_STATE_HOME:.local/state; do
        name=${pair%:*} fallback="$(xdg "$HOME" /)/${pair#*:}"
        here="$(xdg "${!name:-}" "$fallback")"
        there="$(xdg "$(manager_value "$name" "$1")" "$fallback")"
        [[ $here == "$there" ]] ||
            die "$name: this shell uses $here, your systemd session, which runs the helper, uses $there." \
                "Run: env $name=$(printf %q "$there") $SELF"
    done
}

# Why systemd would not start the service that was just written, if anything.
TROUBLE=()
check_unit() {
    local shown key value load="" fragment="" state="" lift=""
    TROUBLE=()
    if ! shown="$(ctl show -p LoadState -p FragmentPath -p UnitFileState "$UNIT_NAME" 2>/dev/null)"; then
        warn "Could not ask systemd about $UNIT_NAME."
        return
    fi
    while IFS='=' read -r key value; do
        case "$key" in
            LoadState) load=$value ;;
            FragmentPath) fragment=$value ;;
            UnitFileState) state=$value ;;
        esac
    done <<<"$shown"
    if [[ $load == masked ]]; then
        [[ $state != masked-runtime ]] || lift="--runtime "
        TROUBLE=("$UNIT_NAME is masked, so it cannot start. To lift the mask: systemctl --user unmask $lift$UNIT_NAME")
    elif [[ -n $fragment && ! $fragment -ef $UNIT ]]; then
        TROUBLE=("Another file is used for $UNIT_NAME: $fragment"
            "Remove it: rm $(printf %q "$fragment") && systemctl --user daemon-reload")
    elif [[ $load != loaded ]]; then
        TROUBLE=("systemd did not load $UNIT (LoadState=$load). Run: systemctl --user daemon-reload")
    fi
}

# ---- the actions ----

do_install() {
    local arch environment update=0
    require go bwrap xdg-dbus-proxy agy konsole wl-paste pw-record kpackagetool6 systemctl busctl flock
    lock
    read_list
    if replacing; then repair_island || true; fi
    require_island
    case "$PROGRAM$STATE" in
        *[\"\'\\]* | *$'\n'*) die "A quote, a backslash or a line break in the folders' names is not supported: $PROGRAM" ;;
    esac
    environment="$(ctl show-environment 2>/dev/null)" ||
        die "Cannot reach your systemd user manager. Run this in your own session."
    same_folders "$environment"
    arch="$(uname -m)"
    [[ $arch == x86_64 ]] || warn "Note: Island AI has not been tested on $arch, only on x86_64."
    [[ -z $LIST_DAMAGE ]] || warn "The list of the last run is damaged ($LIST_DAMAGE); it is written anew."
    if [[ -f $LIST ]]; then update=1; fi
    VERSION="$(tab_version)"

    TMP="$(mktemp -d "${TMPDIR:-/tmp}/island-ai-setup.XXXXXX")"
    say "==> Building island-ai $VERSION"
    GOWORK=off GOPROXY=off CGO_ENABLED=0 go -C "$AI" build -trimpath -buildvcs=false \
        -ldflags "-X main.version=$VERSION" -o "$TMP/island-ai" ./cmd/island-ai 9>&- ||
        die "The build failed. (Nothing is downloaded here: for a missing module or Go toolchain run go -C $AI mod download)"
    [[ $("$TMP/island-ai" version) == "island-ai $VERSION" ]] || die "The program that was built does not run."
    stage_tab
    unit_text >"$TMP/$UNIT_NAME"
    printf '%s\n' "$AGY" >"$TMP/agy.path"
    new_list program "$TMP/island-ai" "$PROGRAM" unit "$TMP/$UNIT_NAME" "$UNIT" \
        bus "$AI/dist/$BUS_NAME.service" "$BUS_FILE" agy-path "$TMP/agy.path" "$STATE/agy.path"

    say "==> Putting it in place. The installed Island is replaced as a whole with the one of this" \
        "    repository: edits made in it are lost, except those in files of the AI tab, which are kept aside."
    if ((update)); then say "    An answer in progress in the AI tab ends now."; fi
    STEP="saving the current files"
    save_old
    STEP="keeping what was edited"
    keep_edited tab patched program unit bus agy-path
    STEP="writing the list"
    write_pending
    # The bus file goes first and comes back last: the open tab must not start
    # the helper while its files are replaced.
    STEP="switching the D-Bus activation off"
    if [[ -e $BUS_FILE ]]; then
        rm -f -- "$BUS_FILE"
        reload_bus
    fi
    STEP="stopping the running helper"
    stop_helper
    STEP="installing the program"
    put 755 "$TMP/island-ai" "$PROGRAM"
    STEP="installing the service"
    put 644 "$TMP/$UNIT_NAME" "$UNIT"
    ctl daemon-reload
    ctl reset-failed "$UNIT_NAME" >/dev/null 2>&1 || true # a repaired helper starts at once
    STEP="installing the Island with the AI tab"
    place_island
    STEP="storing where agy is"
    put 600 "$TMP/agy.path" "$STATE/agy.path"
    STEP="switching the D-Bus activation on"
    put 644 "$AI/dist/$BUS_NAME.service" "$BUS_FILE"
    reload_bus
    STEP="writing the list"
    placed

    check_unit
    if ((${#TROUBLE[@]})); then
        warn "Island AI is installed, but it cannot work yet:" "${TROUBLE[@]}"
    else
        say "Island AI is switched on (version $VERSION). Open the Island and choose AI." \
            "The installed Island is now the one of this repository, with the AI tab." \
            "It uses the sign-in that agy already has: $AGY"
    fi
    remove_backups # after the word that it is done: Ctrl-C from here on undoes nothing
    offer_restart "$update"
    ((${#TROUBLE[@]} == 0)) || { PHASE="told"; exit 1; }
}

do_restore() {
    local i kind sum path
    declare -A ours=()
    [[ -f $LIST ]] || { say "Island AI is not switched on."; return 0; }
    require kpackagetool6 flock
    lock
    require_island
    sync -f -- "$WIDGET" # install.sh has just put a whole Island there: first it is on the disk
    rm -f -- "$SUITE"/.island-ai-backup.*/replacing
    read_list
    [[ -z $LIST_DAMAGE ]] || die "Island AI: $LIST is damaged ($LIST_DAMAGE). Run $SELF once."
    VERSION="$(tab_version)"
    [[ -x $PROGRAM && -f $UNIT && -f $BUS_FILE ]] ||
        die "Island AI: its program or service is missing. Run $SELF to install them again."
    [[ $("$PROGRAM" version) == "island-ai $VERSION" ]] ||
        die "Island AI: the installed helper is of another version than the AI tab of this repository. Run $SELF to build both again."

    TMP="$(mktemp -d "${TMPDIR:-/tmp}/island-ai-setup.XXXXXX")"
    stage_tab
    new_list
    # The helper's files stay: one line each, with what is there if the list knows it.
    for i in "${!PATHS[@]}"; do
        case "${KINDS[i]}" in
            program | unit | bus | agy-path) ours[${PATHS[i]}]="${KINDS[i]} ${SUMS[i]}" ;;
        esac
    done
    for path in "${!ours[@]}"; do
        read -r kind sum <<<"${ours[$path]}"
        if [[ -f $path ]] && as_listed "$path"; then sum="$(sum_of "$path")"; fi
        echo "file $kind $sum $path" >>"$TMP/new"
    done
    STEP="saving the current files"
    save_old
    STEP="keeping what was edited"
    keep_edited tab patched
    STEP="writing the list"
    write_pending
    STEP="installing the Island with the AI tab"
    place_island
    STEP="writing the list"
    placed
    say "Installed the AI tab into the Island again (Island AI)."
    remove_backups
}

# The plain file behind a patched one. The list has the plain file's line after the
# patched one's, so the copy that belongs to what is installed can be told: the one
# setup kept, a saved one, or the repository's.
plain_of() { # name below the ui folder
    local name=$1 want="" now i file
    if [[ -f $UI/$name ]]; then
        now="$(sum_of "$UI/$name")"
        for i in "${!PATHS[@]}"; do
            [[ ${KINDS[i]} == patched && ${PATHS[i]} == "$UI/$name" && ${SUMS[i]} == "$now" ]] || continue
            [[ ${PATHS[i + 1]:-} != "$STATE/plain/$name" ]] || want=${SUMS[i + 1]}
        done
    fi
    if [[ -n $want ]]; then
        for file in "$STATE/plain/$name" "$SUITE"/.island-ai-backup.*/plain/"$name" "$ISLAND_SRC/contents/ui/$name"; do
            if [[ -f $file && $(sum_of "$file") == "$want" ]]; then
                echo "$file"
                return
            fi
        done
    fi
    if [[ -f $STATE/plain/$name ]] && as_listed "$STATE/plain/$name"; then
        echo "$STATE/plain/$name"
    else
        echo "$ISLAND_SRC/contents/ui/$name"
    fi
}

# First the patched files, which name the tab's, then the tab's. The plain file is made
# ready before the patched one is touched and takes its place in one step, so that a
# full disk or a killed run leaves no file of the Island missing.
plain_island() {
    local i path source
    [[ -d $UI ]] || return 0
    for i in "${!PATHS[@]}"; do
        [[ ${KINDS[i]} == patched ]] || continue
        path="${PATHS[i]}"
        rm -f -- "$path.new"
        # A changed file without the patches is plain already.
        if [[ -f $path ]] && ! as_listed "$path"; then
            has_tab "$path" || continue
        fi
        source="$(plain_of "${path#"$UI/"}")"
        [[ ! $source -ef $path ]] || continue
        # A kept copy takes no new space: a second name for it is enough.
        if [[ $source == "$ISLAND_SRC"/* ]] || ! ln -f -- "$source" "$path.new" 2>/dev/null; then
            cp -- "$source" "$path.new"
        fi
        chmod 644 -- "$path.new"
        if [[ -f $path ]] && ! as_listed "$path"; then keep ln "$path"; fi
        mv -f -- "$path.new" "$path"
    done
    for i in "${!PATHS[@]}"; do
        [[ ${KINDS[i]} == tab ]] || continue
        remove_file "${PATHS[i]}"
    done
}

remove_file() { # listed path
    [[ -e $1 || -L $1 ]] || return 0
    if as_listed "$1"; then rm -f -- "$1"; else keep mv "$1"; fi
}

remove_kind() {
    local i
    for i in "${!PATHS[@]}"; do
        if [[ ${KINDS[i]} == "$1" ]]; then remove_file "${PATHS[i]}"; fi
    done
}

# A folder and what is in it, without following any link. What was closed to its
# owner is opened first; a link in place of the folder goes alone.
remove_tree() {
    if [[ -L $1 || ! -d $1 ]]; then
        rm -f -- "$1"
        return
    fi
    chmod -R u+rwX -- "$1" || true
    rm -rf --one-file-system -- "$1"
}

history_is_to_go() {
    ((DELETE_HISTORY)) && [[ -e $STATE/history || -L $STATE/history ]] || return 1
    ((YES)) || ask "Delete all conversations in $STATE/history? This cannot be undone."
}

finish_history() { # 1 to delete
    local target
    if (($1 == 0)); then
        if [[ -e $STATE/history ]]; then say "Your conversations are kept in: $STATE/history"; fi
        return
    fi
    if [[ -L $STATE/history ]]; then
        target="$(readlink -f -- "$STATE/history")"
        rm -f -- "$STATE/history"
        say "history was a link: only the link is removed. The conversations are still in: $target"
    else
        remove_tree "$STATE/history"
        say "The stored conversations are deleted."
    fi
}

# What is here of Island AI, as far as it can be told without the list.
parts_here() {
    local path name
    for path in "$PROGRAM" "$UNIT" "$BUS_FILE"; do
        [[ ! -e $path && ! -L $path ]] || echo "$path"
    done
    while IFS= read -r name; do
        [[ -e $UI/$name ]] || continue
        echo "the AI tab's files in $UI"
        return
    done <"$AI/ui/files.txt"
    for name in "${PATCHED[@]}"; do
        has_tab "$UI/$name" || continue
        echo "the AI tab's patches in $UI"
        return
    done
}

# The Island is not as it should be and no copy can help. What was saved is moved to
# where no later run deletes it or reads its marker.
say_incomplete() {
    local dir to
    warn "The Island may be incomplete. Run $INSTALL_ISLAND"
    for dir in "$SUITE"/.island-ai-backup.*; do
        [[ -d $dir ]] || continue
        to="$SUITE/island-ai-kept/saved-copy-${dir##*.}"
        mkdir -p -- "$SUITE/island-ai-kept" && mv -T -- "$dir" "$to" || to=$dir
        warn "What was saved before the interrupted run is kept in: $to"
    done
}

remove_leftovers() {
    rm -f -- "$PROGRAM.new" "$UNIT.new" "$BUS_FILE.new" "$LIST.new" "$STATE/agy.path.new"
}

nothing_listed() { # 1 to delete the history
    local parts
    parts="$(parts_here)"
    [[ -z $parts ]] ||
        die "Island AI: there is no list of what was installed, but parts of it are here:" "$parts" \
            "Run $SELF once, then $SELF --remove."
    if replacing && ! repair_island; then
        say_incomplete
        PHASE="told"
        exit 1
    fi
    PHASE="removing"
    STEP="removing what was left over"
    remove_leftovers
    remove_backups
    say "Island AI is not switched on; there is nothing to remove."
    STEP="removing the conversations"
    finish_history "$1"
    rmdir -- "$STATE" 2>/dev/null || true
    PHASE="done"
}

do_remove() {
    local delete=0 incomplete=0 i path name left=() saved
    require flock
    lock
    read_list
    [[ -z $LIST_DAMAGE ]] ||
        die "$LIST is damaged: $LIST_DAMAGE." "Run $SELF once, then $SELF --remove."
    if history_is_to_go; then delete=1; fi
    if [[ ! -f $LIST ]]; then
        nothing_listed "$delete"
        return
    fi
    saved=("$SUITE"/.island-ai-backup.*)
    PHASE="removing"
    STEP="looking at the Island"
    if replacing; then
        repair_island || incomplete=1
    elif [[ $LIST_STATE == pending && ! -d ${saved[0]} ]]; then
        incomplete=1 # a run was cut short and its copy is gone: nothing can tell
    fi
    STEP="putting the plain Island back"
    plain_island
    STEP="switching the D-Bus activation off"
    remove_kind bus
    reload_bus 2>/dev/null || true
    STEP="stopping the helper"
    stop_helper
    ctl show-environment >/dev/null 2>&1 ||
        warn "Your systemd could not be reached. If the helper still runs, log out to end it."
    STEP="removing the service"
    remove_kind unit
    ctl daemon-reload 2>/dev/null || true
    ctl reset-failed "$UNIT_NAME" >/dev/null 2>&1 || true
    STEP="removing the program"
    remove_kind program
    STEP="removing what the CLI and the helper kept"
    remove_tree "$STATE/cli"
    remove_kind agy-path
    rm -f -- "$STATE"/{cli.id,agy.check,trial.json,clean.json,disconnected} \
        "$STATE"/.cli.id-* "$STATE"/agy.check-* "$STATE"/.trial-*.tmp "$STATE"/.clean.json-*
    remove_leftovers
    remove_kind plain
    remove_tree "$STATE/plain"
    if [[ ${XDG_RUNTIME_DIR:-} == /* && -d $XDG_RUNTIME_DIR/island-ai && -O $XDG_RUNTIME_DIR/island-ai ]]; then
        remove_tree "$XDG_RUNTIME_DIR/island-ai"
    fi

    # Nothing is claimed that is not seen.
    STEP="checking what is left"
    for path in "$PROGRAM" "$UNIT" "$BUS_FILE"; do
        [[ ! -e $path && ! -L $path ]] || left+=("$path")
    done
    for name in "${PATCHED[@]}"; do
        ! has_tab "$UI/$name" || left+=("$UI/$name")
    done
    for i in "${!PATHS[@]}"; do
        [[ ${KINDS[i]} != tab || ! -e ${PATHS[i]} ]] || left+=("${PATHS[i]}")
    done
    ((${#left[@]} == 0)) || die "Island AI is not removed completely; still there:" "${left[@]}"

    STEP="removing the conversations"
    finish_history "$delete"
    STEP="removing the list"
    rm -f -- "$LIST"
    PHASE="done"
    rmdir -- "$STATE" "$SUITE/bin" 2>/dev/null || true

    say "Island AI is switched off." "The sign-in of agy is not touched."
    if ((incomplete)); then
        say_incomplete
        PHASE="told"
        exit 1
    fi
    remove_backups # after the list: a list of a cut short run without a copy says "incomplete"
    if ((REPAIRED)); then
        say "The Island is back as it was before the setup, without the AI tab."
    elif [[ -f $WIDGET/metadata.json && -d $UI ]]; then
        say "The Island has its five tabs again."
    fi
    offer_restart
}

do_status() {
    local i path tab=0 version service="not running"
    read_list
    if [[ ! -f $LIST ]]; then
        say "Island AI: off"
    elif [[ -n $LIST_DAMAGE ]]; then
        say "Island AI: the list of what was installed is damaged: $LIST_DAMAGE. Run $SELF once."
    else
        if [[ $LIST_STATE == installed ]]; then
            say "Island AI: on (version $LIST_VERSION)"
        else
            say "Island AI: a setup was interrupted. Run $SELF or $SELF --remove."
        fi
        version="$(tab_version)"
        if [[ $version == "$LIST_VERSION" ]]; then
            say "  This repository: the same version"
        else
            say "  This repository: version $version. Run $SELF to update."
        fi
        for i in "${!PATHS[@]}"; do
            path="${PATHS[i]}"
            case "${KINDS[i]}" in
                tab | patched)
                    if [[ ! -f $path ]]; then
                        say "  missing: $path"
                    elif ! as_listed "$path"; then
                        say "  changed: $path"
                    else
                        tab=$((tab + 1))
                    fi
                    ;;
                plain) ;;
                *)
                    if [[ ! -f $path ]]; then
                        say "  missing: $path"
                    elif ! as_listed "$path"; then
                        say "  changed: $path"
                    else
                        say "  ok: $path"
                    fi
                    ;;
            esac
        done
        say "  files of the AI tab in the Island: $tab as installed"
        if ! ctl show-environment >/dev/null 2>&1; then
            service="unknown (systemd cannot be reached)"
        else
            if ctl is-active --quiet "$UNIT_NAME" 2>/dev/null; then service="running"; fi
            check_unit
            for i in "${!TROUBLE[@]}"; do say "  ${TROUBLE[i]}"; done
        fi
        say "  helper: $service"
    fi
    if [[ -e $STATE/history ]]; then say "Conversations: $STATE/history"; fi
}

case "$ACTION" in
    install) do_install ;;
    restore) do_restore ;;
    remove) do_remove ;;
    status) do_status ;;
esac
