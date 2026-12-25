#!/usr/bin/env bash
# Tests of scripts/setup-island-ai.sh and of its calls from install.sh, uninstall.sh
# and install-suite.sh.
#
# Usage: island-ai/tests/setup_test.sh [test name ...]
#
# All tests in one go take more than 10 minutes. A part is run by naming its tests.
# The long ones are the sweeps, one run or more for every call; to run them alone:
#   island-ai/tests/setup_test.sh $(grep -oE '^test_(kill_sweep|fault_at_every_call)[a-z_]*' \
#       island-ai/tests/setup_test.sh | sed s/^test_//)
# and every other test:
#   island-ai/tests/setup_test.sh $(sed -n '/^TESTS=(/,/^)/{/^ /p}' island-ai/tests/setup_test.sh |
#       grep -vE 'sweep|every_call')
#
# Nothing reaches the session: every test gets a HOME, XDG folders and a copy of the
# repository of its own, and runs with an empty environment and a PATH of two folders:
# stand-ins (kpackagetool6, systemctl, busctl, go, agy, ...) and plain file tools.
# The harness refuses to run a script with the real HOME.
set -uo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$TEST_DIR/../.." && pwd)"
REAL_HOME="$(getent passwd "$(id -u)" | cut -d: -f6)"
# The toolchain that island-ai/go.mod asks for, as test-offline.sh finds it.
REAL_GOROOT="$(cd "$TEST_DIR/.." && GOWORK=off GOPROXY=off go env GOROOT 2>/dev/null || true)"

TESTS=(
    guard_refuses_real_home
    guard_no_real_tool_is_reachable
    missing_programs_are_all_named
    refuses_root
    relative_home_is_refused
    island_not_installed
    no_user_manager
    build_failure_changes_nothing
    patch_failure_changes_nothing
    untested_architecture_is_said
    installs
    installs_again
    updates
    update_keeps_edited_files
    custom_folders_with_spaces
    restart_is_only_asked_for
    four_switches_leave_plasma_running
    a_failed_restart_starts_plasma
    plasma_that_does_not_start_is_said
    a_refused_restart_leaves_the_command
    two_at_once
    status_changes_nothing
    fault_at_every_call_of_an_install
    fault_at_every_call_of_an_update
    ctrl_c_puts_the_old_files_back
    term_puts_the_old_files_back
    ctrl_c_during_the_build_changes_nothing
    killed_half_way
    service_that_does_not_stop
    removes
    removes_twice
    removes_without_plasma
    remove_keeps_changed_files
    remove_follows_no_link
    remove_and_history
    remove_after_a_plain_reinstall
    remove_stops_if_the_service_does_not
    fault_at_every_call_of_a_removal
    install_sh_puts_the_tab_back
    install_sh_leaves_five_tabs_for_another_version
    install_sh_without_island_ai
    uninstall_sh_removes_it
    uninstall_sh_goes_on_after_a_failure
    suite_dry_run_names_the_tab
    real_build_tells_its_version
    closed_output_does_not_stop_a_setup
    closed_output_does_not_stop_a_removal
    ctrl_c_with_the_output_in_a_pipe
    removes_after_a_kill_inside_kpackagetool
    setup_after_a_kill_inside_kpackagetool
    removal_without_a_usable_copy
    damaged_list
    missing_list_with_parts
    list_is_synced
    removal_claims_only_what_it_sees
    kill_sweep_of_an_install
    kill_sweep_of_an_update
    kill_sweep_of_a_removal
    fault_at_every_call_of_a_restore
    full_disk_removal
    plain_files_come_back_readable
    masked_service_is_said
    unit_elsewhere_is_said
    session_folders_differ
    edited_unit_and_install_sh
    trailing_slash
    bad_line_names_the_next_step
    says_what_is_replaced
    update_says_what_it_ends
    version_ignores_test_code
    status_without_systemd
    started_through_a_link
    home_unset
    install_sh_ends_a_repair
    no_marker_no_repair
    island_removed_by_the_owner
    repair_needs_no_space
    fault_at_every_call_of_a_repairing_removal
    fault_at_every_call_of_a_repairing_setup
    kill_sweep_of_a_repairing_removal
    kill_sweep_of_a_repairing_setup
    kill_while_the_old_files_come_back
    ctrl_c_while_old_copies_are_deleted
    copy_is_synced_before_it_counts
    island_is_synced_before_install_sh_ends_a_repair
    ctrl_c_after_the_change_is_made
    ctrl_c_while_the_history_is_deleted_without_a_list
    uninstall_sh_with_an_island_that_may_be_incomplete
)

# Plain tools are links. These ones can also be made to fail, see hook below.
TOOLS=(awk basename bash cat cmp cut date dirname env expr false find flock grep head id jq ls
    mktemp readlink realpath sed seq setsid sha256sum sleep sort stat tail tee test touch tr true
    uniq wc xargs)
FAULTY=(chmod cp install ln mkdir mv rm rmdir sync)

UNIT_NAME=macos-island-ai.service
BUS_NAME=com.macosglass.IslandAI1.service
PATCHED=(main.qml IslandPopup.qml IslandMorphWindow.qml)
MARKERS='id: aiTrialLoader|AiOpener \{|AiTabPill \{|tabs\.push\(\{id:"ai",|if \(tabId === "ai"\) return true;'

# ---- harness ----

guard_home() {
    local home real
    home="$(realpath -m -- "$1")" real="$(realpath -m -- "$REAL_HOME")"
    [[ -n $1 && $home != / && $home != "$real" && $real != "$home"/* ]]
}

FAILED=0
fail() {
    echo "    FAIL: $*" >&2
    [[ -n "${OUT:-}" ]] && printf '%s\n' "$OUT" | sed 's/^/      | /' | tail -25 >&2
    FAILED=1
}
says() { grep -qF -- "$1" <<<"$OUT" || fail "output does not say: $1"; }
says_not() { ! grep -qF -- "$1" <<<"$OUT" || fail "output says: $1"; }
status_is() { [[ $RC == "$1" ]] || fail "exit status $RC, not $1"; }
called() { grep -qE -- "$1" "$T/log/calls" || fail "not called: $1"; }
not_called() { ! grep -qE -- "$1" "$T/log/calls" || fail "called: $(grep -E -- "$1" "$T/log/calls" | head -3)"; }
times_called() { grep -cE -- "$1" "$T/log/calls" || true; }
gone() { [[ ! -e $1 && ! -L $1 ]] || fail "still there: $1"; }
there() { [[ -e $1 ]] || fail "not there: $1"; }
same_file() { cmp -s -- "$1" "$2" || fail "differs: $1 and $2"; }

write_stub() { # name, body on stdin
    { printf '#!/usr/bin/env bash\n. %q\n' "$T/hook"; cat; } >"$T/stubs/$1"
    /usr/bin/chmod +x "$T/stubs/$1"
}

set_paths() {
    DATA="$HOME_DIR/.local/share"
    STATE_HOME="$HOME_DIR/.local/state"
    paths_below
}
paths_below() {
    STATE="$STATE_HOME/island-ai"
    LIST="$STATE/installed"
    WIDGET="$DATA/plasma/plasmoids/com.macosglass.island"
    UI="$WIDGET/contents/ui"
    PROGRAM="$DATA/macos-plasma-suite/bin/island-ai"
    UNIT="$DATA/systemd/user/$UNIT_NAME"
    BUS_FILE="$DATA/dbus-1/services/$BUS_NAME"
    KEPT="$DATA/macos-plasma-suite/island-ai-kept"
    PLAIN_UI="$T/repo/plasmoids/island/contents/ui"
    TAB_UI="$T/repo/island-ai/ui"
}

new_sandbox() {
    T="$BASE/$1"
    HOME_DIR="$T/my home"
    mkdir -p "$HOME_DIR" "$T/run" "$T/stubs" "$T/tools" "$T/log" "$T/ctl/active" "$T/tmp" \
        "$T/repo/island-ai"
    local tool path
    for tool in "${TOOLS[@]}"; do
        path="$(type -P "$tool")" && ln -s "$path" "$T/tools/$tool"
    done
    cp -a "$REPO_ROOT/scripts" "$REPO_ROOT/shared" "$REPO_ROOT/plasmoids" "$T/repo/"
    cp -a "$REPO_ROOT"/island-ai/{go.mod,go.sum,cmd,internal,ui,dist} "$T/repo/island-ai/"
    set_paths
    : >"$T/log/calls"
    EXTRA_ENV=()
    OUT='' RC=0

    # Counts the calls of the tools that change something and of the stand-ins, and
    # makes one of them fail or kills the run's process group there. The same at a
    # call that matches the pattern in ctl/fail_on, ctl/kill_on (once) or
    # ctl/signal_on ("SIGNAL pattern", once). A tool named in ctl/always-fails fails
    # every time; rm "succeeds" without removing the file named in ctl/rm-keeps.
    cat >"$T/hook" <<EOF
hook() {
    local n at said="\${0##*/} \$*" signal pattern
    if [[ -e $(printf %q "$T/ctl/fail_on") && \$said == \$(<$(printf %q "$T/ctl/fail_on")) ]]; then
        echo "stand-in: made to fail: \$said" >&2
        exit 1
    fi
    if [[ -e $(printf %q "$T/ctl/kill_on") && \$said == \$(<$(printf %q "$T/ctl/kill_on")) ]]; then
        /usr/bin/rm -f -- $(printf %q "$T/ctl/kill_on")
        kill -KILL 0
        sleep 5
    fi
    if [[ -e $(printf %q "$T/ctl/signal_on") ]]; then
        read -r signal pattern <$(printf %q "$T/ctl/signal_on")
        if [[ \$said == \$pattern ]]; then
            /usr/bin/rm -f -- $(printf %q "$T/ctl/signal_on")
            kill -"\$signal" 0
            sleep 2
            exit 1
        fi
    fi
    if [[ -e $(printf %q "$T/ctl/always-fails") ]] && grep -qx "\${0##*/}" $(printf %q "$T/ctl/always-fails"); then
        echo "stand-in: \${0##*/} always fails" >&2
        exit 1
    fi
    if [[ \${0##*/} == rm && -e $(printf %q "$T/ctl/rm-keeps") && \${*: -1} == "\$(<$(printf %q "$T/ctl/rm-keeps"))" ]]; then
        exit 0
    fi
    [[ -e $(printf %q "$T/ctl/counting") ]] || return 0
    n=\$(<$(printf %q "$T/ctl/counting"))
    n=\$((n + 1))
    echo "\$n" >$(printf %q "$T/ctl/counting")
    if [[ -e $(printf %q "$T/ctl/fail_at") ]]; then
        at=\$(<$(printf %q "$T/ctl/fail_at"))
        if [[ \$n == "\$at" ]]; then
            echo "stand-in: made to fail: \${0##*/} \$*" >&2
            exit 1
        fi
    fi
    if [[ -e $(printf %q "$T/ctl/kill_at") && \$n == "\$(<$(printf %q "$T/ctl/kill_at"))" ]]; then
        kill -KILL 0
        sleep 5
    fi
}
hook "\$@"
EOF
    local real
    for tool in "${FAULTY[@]}"; do
        real="/usr/bin/$tool"
        # No test needs the disk, only the calls, and a whole file system is slow to sync.
        [[ $tool != sync ]] || real=/usr/bin/true
        printf '#!/usr/bin/env bash\n. %q\nexec %s "$@"\n' "$T/hook" "$real" >"$T/tools/$tool"
        /usr/bin/chmod +x "$T/tools/$tool"
    done

    local log ctl
    log=$(printf %q "$T/log/calls") ctl=$(printf %q "$T/ctl")
    write_stub kpackagetool6 <<EOF
echo "kpackagetool6 \$*" >>$log
data="\${XDG_DATA_HOME:-\$HOME/.local/share}/plasma/plasmoids"
if [[ \$3 == -r ]]; then /usr/bin/rm -rf -- "\$data/\$4"; exit 0; fi
id=\$(jq -r .KPlugin.Id "\$4/metadata.json") || exit 1
if [[ \$3 == -i && -e "\$data/\$id" ]]; then echo "already there" >&2; exit 1; fi
if [[ \$3 == -u && ! -e "\$data/\$id" ]]; then echo "not there" >&2; exit 1; fi
if [[ -e $ctl/hold ]]; then
    : >$ctl/holding
    for _ in {1..200}; do [[ -e $ctl/hold ]] || break; sleep 0.05; done # 10 s at most
fi
if [[ -e $ctl/kpackage-fails ]]; then echo "kpackagetool6: cannot" >&2; exit 1; fi
/usr/bin/rm -rf -- "\$data/\$id"
if [[ -e $ctl/signal ]]; then # Ctrl-C or a kill while the package is replaced
    sig=\$(<$ctl/signal)
    /usr/bin/rm -f -- $ctl/signal
    if [[ -e $ctl/half ]]; then # half copied: one file missing, one cut short
        /usr/bin/rm -f -- $ctl/half
        /usr/bin/cp -a -- "\$4" "\$data/\$id"
        /usr/bin/rm -- "\$data/\$id/contents/ui/main.qml"
        /usr/bin/truncate -s 100 "\$data/\$id/contents/ui/IslandPopup.qml"
    fi
    kill -"\$sig" 0
    sleep 2
    exit 1
fi
/usr/bin/mkdir -p "\$data"
/usr/bin/cp -a -- "\$4" "\$data/\$id"
EOF
    write_stub systemctl <<EOF
echo "systemctl \$*" >>$log
if [[ -e $ctl/no-manager ]]; then echo "Failed to connect to bus" >&2; exit 1; fi
[[ \$1 == --user ]] && shift
quoted() { if [[ \$1 == *' '* ]]; then printf "\\$'%s'" "\$1"; else printf %s "\$1"; fi; }
data="\${XDG_DATA_HOME:-\$HOME/.local/share}"
case \$1 in
    show-environment)
        if [[ -e $ctl/manager-env ]]; then cat $ctl/manager-env; exit 0; fi
        echo "HOME=\$(quoted "\$HOME")"
        for v in XDG_DATA_HOME XDG_STATE_HOME; do
            [[ -z \${!v:-} ]] || echo "\$v=\$(quoted "\${!v}")"
        done ;;
    show)
        unit="\${@: -1}" load=loaded state=static fragment=
        [[ -e "\$data/systemd/user/\$unit" ]] && fragment="\$data/systemd/user/\$unit" || load=not-found
        if [[ -e $ctl/shadow ]]; then fragment="\$HOME/.config/systemd/user/\$unit" load=loaded; fi
        if [[ -e $ctl/masked ]]; then fragment="\$XDG_RUNTIME_DIR/systemd/user/\$unit" load=masked state=masked-runtime; fi
        printf 'LoadState=%s\nFragmentPath=%s\nUnitFileState=%s\n' "\$load" "\$fragment" "\$state" ;;
    is-active) [[ -e $ctl/active/\${@: -1} ]] || exit 3 ;;
    stop)
        bus="\${XDG_DATA_HOME:-\$HOME/.local/share}/dbus-1/services/$BUS_NAME"
        if [[ -e \$bus ]]; then echo "stop: the bus file is there" >>$log; else echo "stop: the bus file is gone" >>$log; fi
        if [[ -e $ctl/stop-fails ]]; then echo "Job failed" >&2; exit 1; fi
        /usr/bin/rm -f -- "$T/ctl/active/\${@: -1}" ;;
    reset-failed)
        [[ ! -e $ctl/reset-fails ]] || exit 1
        [[ \${2%.service} != plasma-plasmashell ]] || /usr/bin/rm -f -- "$ctl/plasma-starts" ;;
    start | restart)
        # plasmashell as systemd has it here: StartLimitBurst=3. All calls of a test
        # count as made within the minute.
        [[ \${2%.service} == plasma-plasmashell ]] || exit 0
        running="$ctl/active/plasma-plasmashell.service"
        if [[ \$1 == start && -e \$running ]]; then exit 0; fi
        if [[ \$1 == restart && -e $ctl/restart-refused ]]; then echo "Refused" >&2; exit 1; fi
        /usr/bin/rm -f -- "\$running"
        if [[ -e $ctl/plasma-broken || (\$1 == restart && -e $ctl/restart-fails) ]]; then
            echo "Job failed" >&2; exit 1
        fi
        echo >>"$ctl/plasma-starts"
        mapfile -t starts <"$ctl/plasma-starts"
        if ((\${#starts[@]} > 3)); then echo "Start request repeated too quickly" >&2; exit 1; fi
        : >"\$running" ;;
esac
exit 0
EOF
    write_stub busctl <<EOF
echo "busctl \$*" >>$log
[[ ! -e $ctl/no-manager ]]
EOF
    write_stub go <<EOF
echo "go \$* GOWORK=\${GOWORK:-} GOPROXY=\${GOPROXY:-} CGO_ENABLED=\${CGO_ENABLED:-}" >>$log
if [[ -e $ctl/build-fails ]]; then echo "build failed" >&2; exit 1; fi
if [[ -e $ctl/signal-in-build ]]; then kill -"\$(<$ctl/signal-in-build)" 0; sleep 2; exit 1; fi
out= version=
while ((\$#)); do
    case \$1 in
        -o) out=\$2; shift ;;
        -ldflags) version=\${2##*main.version=}; shift ;;
    esac
    shift
done
printf '#!/bin/sh\n[ "\$1" = version ] && echo "island-ai %s"\n' "\$version" >"\$out"
/usr/bin/chmod +x "\$out"
EOF
    write_stub uname <<EOF
if [[ -e $ctl/arch ]]; then cat $ctl/arch; else echo x86_64; fi
EOF
    for tool in bwrap xdg-dbus-proxy konsole wl-paste pw-record; do
        printf 'echo "%s $*" >>%s\nexit 1\n' "$tool" "$log" | write_stub "$tool"
    done
    # agy is a link, as an installed one may be.
    mkdir -p "$HOME_DIR/agy versions/1.6.4"
    AGY="$HOME_DIR/agy versions/1.6.4/agy"
    printf '#!/bin/sh\necho "agy $*" >>%s\n' "$log" >"$AGY"
    /usr/bin/chmod +x "$AGY"
    ln -s "$AGY" "$T/stubs/agy"
}

# clean_env COMMAND...: with the sandbox's environment and nothing else.
clean_env() {
    guard_home "$HOME_DIR" || { echo "refusing to run with HOME=$HOME_DIR" >&2; exit 2; }
    env -i HOME="$HOME_DIR" PATH="$T/stubs:$T/tools" TMPDIR="$T/tmp" XDG_RUNTIME_DIR="$T/run" \
        LANG=C.UTF-8 "${EXTRA_ENV[@]}" "$@"
}
# in_env SCRIPT ARGS...: runs a script of the sandbox's repository, without a terminal.
in_env() {
    OUT="$(clean_env "$T/tools/bash" "$T/repo/scripts/$1" "${@:2}" </dev/null 2>&1)"
    RC=$?
}
setup() { in_env setup-island-ai.sh "$@"; }
# The same with an answer to the script's question on a terminal that is not there.
setup_answering() { # answer, args...
    OUT="$(printf '%s\n' "$1" | clean_env "$T/tools/bash" "$T/repo/scripts/setup-island-ai.sh" "${@:2}" 2>&1)"
    RC=$?
}

# The plain Island, as install.sh leaves it.
island() {
    in_env install.sh island
    [[ $RC == 0 ]] || fail "install.sh island: $OUT"
    : >"$T/log/calls"
}
switched_on() {
    island
    setup
    [[ $RC == 0 && -x $PROGRAM && -f $LIST ]] || fail "setup did not switch Island AI on: $OUT"
    : >"$T/log/calls"
}

# Every file and link below the sandbox's HOME, with its contents.
snapshot() {
    (cd "$HOME_DIR" && find . -type f -print0 | sort -z | xargs -0 -r sha256sum &&
        find . -type f -printf '%m %p\n' | sort -k2 &&
        find . -type l -printf '%p -> %l\n' | sort) | sed 's|island-ai-kept/[0-9-]*/|island-ai-kept/N/|'
}
save_home() { cp -a "$HOME_DIR" "$T/saved home"; }
restore_home() {
    [[ $HOME_DIR == "$T/my home" && -d "$T/saved home" ]] || exit 2
    /usr/bin/chmod -R u+rwx "$HOME_DIR"
    /usr/bin/rm -rf -- "$T/my home"
    cp -a "$T/saved home" "$HOME_DIR"
}

version_installed() { "$PROGRAM" version | cut -d' ' -f2; }

check_plain_island() {
    local f
    for f in "${PATCHED[@]}"; do same_file "$PLAIN_UI/$f" "$UI/$f"; done
    while read -r f; do gone "$UI/$f"; done <"$TAB_UI/files.txt"
}
check_tab() {
    local f
    while read -r f; do same_file "$TAB_UI/$f" "$UI/$f"; done <"$TAB_UI/files.txt"
    for f in "${PATCHED[@]}"; do
        grep -qE "$MARKERS" "$UI/$f" || fail "$f is not patched"
    done
    [[ $(grep -c 'AiOpener {' "$UI/main.qml") == 1 ]] || fail "main.qml: not one AiOpener"
    [[ $(grep -c 'AiTabPill {' "$UI/IslandPopup.qml") == 1 ]] || fail "IslandPopup: not one AiTabPill"
    there "$UI/shared"
}
# The list names every file of the tab with its checksum.
check_list() {
    local tag kind sum path f
    there "$LIST"
    grep -qx 'state installed' "$LIST" || fail "the list is not marked installed"
    declare -A listed=()
    while read -r tag kind sum path; do
        [[ $tag == file ]] || continue
        listed[$path]=$kind
        [[ $(sha256sum <"$path" 2>/dev/null) == "$sum  -" ]] || fail "listed checksum of $path"
    done <"$LIST"
    for path in "$PROGRAM" "$UNIT" "$BUS_FILE" "$STATE/agy.path"; do
        [[ -n ${listed[$path]:-} ]] || fail "not listed: $path"
    done
    for f in "${PATCHED[@]}"; do [[ ${listed[$UI/$f]:-} == patched ]] || fail "not listed as patched: $f"; done
    while read -r f; do [[ ${listed[$UI/$f]:-} == tab ]] || fail "not listed: $f"; done <"$TAB_UI/files.txt"
}
check_on() {
    check_tab
    check_list
    [[ -x $PROGRAM ]] || fail "no program"
    grep -qxF "ExecStart=:\"${PROGRAM//%/%%}\" serve" "$UNIT" || fail "unit: $(grep ExecStart "$UNIT")"
    same_file "$T/repo/island-ai/dist/$BUS_NAME" "$BUS_FILE"
    [[ $(<"$STATE/agy.path") == "$T/stubs/agy" ]] || fail "agy.path: $(<"$STATE/agy.path")"
}
# After a removal only the history is left of what was Island AI's.
check_off() {
    local path
    check_plain_island
    for path in "$PROGRAM" "$UNIT" "$BUS_FILE" "$LIST"; do gone "$path"; done
    if [[ -d $STATE ]]; then
        [[ -z $(find "$STATE" -mindepth 1 -maxdepth 1 ! -name history) ]] || fail "left in $STATE: $(ls -A "$STATE")"
    fi
}
no_work_folders() {
    [[ -z $(find "$T/tmp" -mindepth 1) ]] || fail "left in TMPDIR: $(ls -A "$T/tmp")"
    [[ -z $(find "$DATA" -name '.island-ai-*') ]] || fail "left: $(find "$DATA" -name '.island-ai-*')"
}

# systemd itself reads the unit and finds the program it names. Nothing of the session is
# asked: the analysis runs in a manager of its own, in the sandbox's environment.
unit_is_read() {
    local analyze said
    analyze="$(type -P systemd-analyze)" || { echo "    skipped: no systemd-analyze"; return; }
    said="$(clean_env "$analyze" --user verify --recursive-errors=no --man=no "$UNIT" 2>&1)" ||
        fail "systemd does not read the unit: $said"
    ! grep -F "$UNIT_NAME" <<<"$said" >&2 || fail "systemd complains about the unit"
}

# ---- tests ----

test_guard_refuses_real_home() {
    ! guard_home "$REAL_HOME" || fail "the real HOME passes"
    ! guard_home "$REAL_HOME/" || fail "the real HOME with a slash passes"
    ! guard_home "$(dirname "$REAL_HOME")" || fail "a folder above the real HOME passes"
    ! guard_home "" || fail "an empty HOME passes"
    ! guard_home / || fail "/ passes"
    guard_home "$HOME_DIR" || fail "the sandbox's HOME does not pass"
}

test_guard_no_real_tool_is_reachable() {
    local tool at
    # shellcheck disable=SC2016 # expanded by the inner shell
    for tool in kpackagetool6 systemctl busctl go agy konsole bwrap xdg-dbus-proxy wl-paste pw-record uname; do
        at="$(clean_env "$T/tools/bash" -c 'command -v "$1"' _ "$tool")"
        [[ $at == "$T/stubs/$tool" ]] || fail "$tool is $at"
    done
    # shellcheck disable=SC2016
    for tool in plasmashell kquitapp6 kstart qdbus qdbus6 dbus-send systemd-run kwalletd6; do
        at="$(clean_env "$T/tools/bash" -c 'command -v "$1" || :' _ "$tool")"
        [[ -z $at ]] || fail "$tool is $at"
    done
    # shellcheck disable=SC2016
    [[ -z $(clean_env "$T/tools/bash" -c 'echo "${DBUS_SESSION_BUS_ADDRESS:-}"') ]] || fail "a session bus"
    # The scripts name no tool by a full path and set no PATH of their own.
    local f
    for f in setup-island-ai.sh install.sh uninstall.sh install-suite.sh; do
        ! grep -nE '(^|[^A-Za-z0-9_}])(/usr)?/s?bin/(kpackagetool|systemctl|busctl|go|agy|qdbus|kquitapp)' \
            "$T/repo/scripts/$f" || fail "$f names a tool by its full path"
    done
    ! grep -nE '^\s*(export\s+)?PATH=' "$T/repo/scripts/setup-island-ai.sh" || fail "the script sets PATH"
}

test_missing_programs_are_all_named() {
    island
    rm "$T/stubs/go" "$T/stubs/agy" "$T/stubs/wl-paste" "$T/stubs/xdg-dbus-proxy" "$T/tools/flock"
    save_home
    local before; before="$(snapshot)"
    setup
    status_is 1
    says "go (Fedora package: golang)"
    says "agy"
    says "wl-paste (Fedora package: wl-clipboard)"
    says "xdg-dbus-proxy (Fedora package: xdg-dbus-proxy)"
    says "flock (Fedora package: util-linux-core)"
    says "Nothing was changed."
    [[ $(snapshot) == "$before" ]] || fail "something was changed"
    gone "$STATE"
}

test_refuses_root() {
    if ! unshare --user --map-root-user true 2>/dev/null; then
        echo "    skipped: no user namespaces"
        return
    fi
    island
    OUT="$(clean_env "$(type -P unshare)" --user --map-root-user "$T/tools/bash" \
        "$T/repo/scripts/setup-island-ai.sh" </dev/null 2>&1)"
    RC=$?
    status_is 1
    says "not as root"
    gone "$STATE"
}

test_relative_home_is_refused() {
    EXTRA_ENV=(HOME=somewhere)
    setup
    status_is 1
    says "HOME"
    setup --remove
    status_is 1
}

test_island_not_installed() {
    setup
    status_is 1
    says "scripts/install.sh island"
    gone "$STATE"
    gone "$PROGRAM"
    not_called '^go '
}

test_no_user_manager() {
    island
    touch "$T/ctl/no-manager"
    setup
    status_is 1
    says "systemd"
    gone "$STATE"
    gone "$PROGRAM"
}

test_build_failure_changes_nothing() {
    island
    touch "$T/ctl/build-fails"
    local before; before="$(snapshot)"
    setup
    status_is 1
    says "Nothing was changed."
    [[ $(snapshot) == "$before" ]] || fail "something was changed"
    gone "$STATE"
    not_called '^systemctl .* stop'
    not_called '^kpackagetool6'
    no_work_folders
}

test_patch_failure_changes_nothing() {
    island
    sed -i 's/function isTabEnabled(tabId) {/function isTabEnabled(id) {/' "$PLAIN_UI/main.qml"
    local before; before="$(snapshot)"
    setup
    status_is 1
    says "isTabEnabled"
    says "Nothing was changed."
    [[ $(snapshot) == "$before" ]] || fail "something was changed"
    not_called '^kpackagetool6'
    no_work_folders
}

test_untested_architecture_is_said() {
    island
    echo aarch64 >"$T/ctl/arch"
    setup
    status_is 0
    says "aarch64"
    says "not been tested"
}

test_installs() {
    island
    setup
    status_is 0
    check_on
    local v; v="$(version_installed)"
    [[ $v =~ ^[0-9a-f]{16}$ ]] || fail "version '$v'"
    says "$v"
    called '^go -C .*/island-ai build .*-trimpath .*GOWORK=off GOPROXY=off CGO_ENABLED=0'
    called '^systemctl --user daemon-reload'
    called '^busctl --user call org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus ReloadConfig'
    not_called '^systemctl .*restart'
    not_called '^agy'
    not_called '^systemctl .*(enable|start )'
    says "systemctl --user restart plasma-plasmashell"
    [[ $(stat -c %a "$STATE") == 700 ]] || fail "rights of $STATE"
    [[ $(stat -c %a "$PROGRAM") == 755 ]] || fail "rights of the program"
    # The repository is not written to.
    diff -r "$REPO_ROOT/plasmoids/island" "$T/repo/plasmoids/island" -x shared >/dev/null || fail "the Island of the repository changed"
    no_work_folders
}

test_installs_again() {
    switched_on
    local first; first="$(snapshot)"
    setup
    status_is 0
    check_on
    [[ $(snapshot) == "$first" ]] || fail "the second run made something else"
    gone "$KEPT"
    no_work_folders
}

test_updates() {
    switched_on
    local old; old="$(version_installed)"
    echo "// changed" >>"$TAB_UI/AiGlyph.qml"
    printf 'import QtQuick\nItem {}\n' >"$TAB_UI/AiNew.qml"
    echo AiNew.qml >>"$TAB_UI/files.txt"
    sed -i '/^AiStrip.qml$/d' "$TAB_UI/files.txt"
    # Plasma's running helper is stopped before its files are replaced.
    touch "$T/ctl/active/$UNIT_NAME"
    setup
    status_is 0
    check_on
    gone "$UI/AiStrip.qml" # a fresh Island each time
    there "$UI/AiNew.qml"
    [[ $(version_installed) != "$old" ]] || fail "the version did not change"
    called "^systemctl --user stop $UNIT_NAME"
    # D-Bus cannot start the helper again between the stop and the new files.
    called '^stop: the bus file is gone'
    gone "$KEPT"
    no_work_folders
}

test_update_keeps_edited_files() {
    switched_on
    echo "// mine" >>"$UI/main.qml"
    echo "// mine too" >>"$UI/AgentPanel.qml"
    echo "# mine" >>"$UNIT"
    setup
    status_is 0
    check_on
    says "main.qml"
    says "AgentPanel.qml"
    says "$UNIT_NAME"
    local kept
    kept="$(find "$KEPT" -name main.qml)"
    grep -qx '// mine' "${kept:-/dev/null}" || fail "the edited main.qml is not kept"
    grep -qrx '// mine too' "$KEPT" || fail "the edited AgentPanel.qml is not kept"
    grep -qrx '# mine' "$KEPT" || fail "the edited unit is not kept"
}

test_custom_folders_with_spaces() {
    DATA="$HOME_DIR/own data 5% & more" STATE_HOME="$HOME_DIR/own state"
    paths_below
    EXTRA_ENV=(XDG_DATA_HOME="$DATA" XDG_STATE_HOME="$STATE_HOME")
    switched_on
    check_on
    gone "$HOME_DIR/.local"
    unit_is_read
    setup --remove
    status_is 0
    check_off
}

test_restart_is_only_asked_for() {
    # Runs a command on a terminal of its own and types the answer at the question.
    cat >"$T/terminal.py" <<'EOF'
import os, pty, select, sys, time
question, answer, command = sys.argv[1].encode(), sys.argv[2], sys.argv[3:]
pid, fd = pty.fork()
if pid == 0:
    os.execv(command[0], command)
seen, sent, end = b"", False, time.time() + 60
while time.time() < end:
    if not select.select([fd], [], [], 1)[0]:
        continue
    try:
        data = os.read(fd, 4096)
    except OSError:
        break
    if not data:
        break
    seen += data
    if not sent and question in seen:
        os.write(fd, (answer + "\n").encode())
        sent = True
sys.stdout.write(seen.decode(errors="replace"))
sys.exit(os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1]))
EOF
    island
    touch "$T/ctl/active/plasma-plasmashell.service"
    setup # no terminal: not asked, not done
    status_is 0
    not_called '^systemctl .*restart'
    says "systemctl --user restart plasma-plasmashell"
    setup --yes --no-restart
    status_is 0
    not_called '^systemctl .*restart'
    says "systemctl --user restart plasma-plasmashell"
    setup --yes
    status_is 0
    called '^systemctl --user restart plasma-plasmashell'

    # On a terminal it asks, and only "y" restarts.
    local answer
    for answer in n y; do
        : >"$T/log/calls"
        OUT="$(clean_env "$(type -P python3)" -I "$T/terminal.py" "Restart Plasma now?" "$answer" \
            "$T/tools/bash" "$T/repo/scripts/setup-island-ai.sh" 2>&1)"
        RC=$?
        status_is 0
        says "Restart Plasma now?"
        if [[ $answer == y ]]; then called '^systemctl --user restart plasma-plasmashell'; else not_called '^systemctl .*restart'; fi
    done
}

test_four_switches_leave_plasma_running() {
    island
    local running="$T/ctl/active/plasma-plasmashell.service" round
    touch "$running"
    for round in 1 2; do
        setup --yes
        status_is 0
        [[ -e $running ]] || fail "no Plasma after switching on, round $round"
        setup --remove --yes
        status_is 0
        [[ -e $running ]] || fail "no Plasma after switching off, round $round"
        says_not "That failed."
    done
}

test_a_failed_restart_starts_plasma() {
    island
    local running="$T/ctl/active/plasma-plasmashell.service"
    touch "$running" "$T/ctl/restart-fails" "$T/ctl/reset-fails"
    setup --yes
    status_is 0
    called '^systemctl --user start plasma-plasmashell'
    [[ -e $running ]] || fail "no Plasma"
    says_not "Plasma is not running"
    says_not "Restart Plasma to load it"
}

test_plasma_that_does_not_start_is_said() {
    island
    local running="$T/ctl/active/plasma-plasmashell.service" change
    touch "$T/ctl/plasma-broken"
    for change in "" --remove; do
        touch "$running" # as if the owner had started it again
        setup $change --yes
        status_is 1
        says "Plasma is not running"
        grep -qxF -- "  systemctl --user reset-failed plasma-plasmashell" <<<"$OUT" || fail "no reset-failed line"
        grep -qxF -- "  systemctl --user start plasma-plasmashell" <<<"$OUT" || fail "no start line"
        says_not "Restart Plasma to load it"
        says_not "The change itself"
        says_not "stopped while"
        if [[ -z $change ]]; then check_on; else check_off; fi
    done
}

test_a_refused_restart_leaves_the_command() {
    island
    touch "$T/ctl/active/plasma-plasmashell.service" "$T/ctl/restart-refused"
    setup --yes
    status_is 0
    says "Restart Plasma to load it:"
    says "  systemctl --user restart plasma-plasmashell"
    says_not "Plasma is not running"
    not_called '^systemctl --user start '
}

test_two_at_once() {
    island
    touch "$T/ctl/hold"
    clean_env "$T/tools/bash" "$T/repo/scripts/setup-island-ai.sh" </dev/null >"$T/first" 2>&1 &
    local first=$!
    for _ in {1..200}; do [[ -e $T/ctl/holding ]] && break; sleep 0.05; done
    [[ -e $T/ctl/holding ]] || fail "the first run did not get there"
    setup
    status_is 1
    says "Another run"
    setup --remove
    status_is 1
    says "Another run"
    rm "$T/ctl/hold"
    wait "$first" || fail "the first run failed: $(cat "$T/first")"
    check_on
}

test_status_changes_nothing() {
    island
    setup --status
    status_is 0
    says "Island AI: off"
    gone "$STATE"
    setup
    local before; before="$(snapshot)"
    : >"$T/log/calls"
    setup --status
    status_is 0
    says "Island AI: on"
    says "$(version_installed)"
    says_not "changed"
    [[ $(snapshot) == "$before" ]] || fail "--status changed something"
    not_called '^systemctl .*(stop|reload|restart)|^busctl|^kpackagetool6|^go '
    echo "// mine" >>"$UI/main.qml"
    setup --status
    says "changed"
}

# sweep ARGS...: a run for every call in turn that is made to fail. A run
# that fails leaves every file as it was; one that succeeds in spite of it has
# done all of its work.
sweep() {
    local before after n total
    before="$(snapshot)"
    save_home
    echo 0 >"$T/ctl/counting"
    setup "$@"
    status_is 0
    total=$(<"$T/ctl/counting")
    after="$(snapshot)"
    ((total > 20)) || fail "only $total calls counted"
    for ((n = 1; n <= total; n++)); do
        restore_home
        echo 0 >"$T/ctl/counting"
        echo "$n" >"$T/ctl/fail_at"
        setup "$@"
        rm -f "$T/ctl/counting" "$T/ctl/fail_at"
        if [[ $RC == 0 ]]; then
            if [[ $OUT == *"Could not remove"* ]]; then /usr/bin/rm -rf -- "$DATA"/macos-plasma-suite/.island-ai-backup.*; fi
            [[ $(snapshot) == "$after" ]] || { fail "call $n failed, the run did not, and the result differs: $(diff <(echo "$after") <(snapshot))"; return; }
        else
            [[ $(snapshot) == "$before" ]] || { fail "call $n failed and left a change: $(diff <(echo "$before") <(snapshot))"; return; }
        fi
    done
    echo "    $total calls, one made to fail at a time"
}

test_fault_at_every_call_of_an_install() {
    island
    sweep
}

test_fault_at_every_call_of_an_update() {
    switched_on
    echo "// changed" >>"$TAB_UI/AiGlyph.qml"
    echo "// mine" >>"$UI/main.qml"
    touch "$T/ctl/active/$UNIT_NAME"
    sweep
}

# A run in a process group of its own, so that a signal to the group is like Ctrl-C.
setup_in_its_own_group() { # args of the script
    guard_home "$HOME_DIR" || exit 2
    OUT="$(clean_env "$(type -P env)" --default-signal=INT,TERM "$T/tools/setsid" --wait \
        "$T/tools/bash" "$T/repo/scripts/setup-island-ai.sh" "$@" </dev/null 2>&1)"
    RC=$?
}
test_ctrl_c_during_the_build_changes_nothing() {
    island
    local before; before="$(snapshot)"
    echo INT >"$T/ctl/signal-in-build"
    setup_in_its_own_group
    status_is 130
    says "Nothing was changed."
    [[ $(snapshot) == "$before" ]] || fail "something was changed"
    no_work_folders
}

# Nothing can tidy up after this. The next run, or --remove, still can.
test_killed_half_way() {
    switched_on
    echo "// changed" >>"$TAB_UI/AiGlyph.qml"
    save_home
    echo KILL >"$T/ctl/signal"
    setup_in_its_own_group
    status_is 137
    grep -qx 'state pending' "$LIST" || fail "the list does not say that the run was cut short"
    setup --status
    says "interrupted"
    island # install.sh may say that the tab is not back
    setup
    status_is 0
    check_on
    gone "$KEPT"

    restore_home
    echo KILL >"$T/ctl/signal"
    setup_in_its_own_group
    status_is 137
    setup --remove
    status_is 0
    for f in "$PROGRAM" "$UNIT" "$BUS_FILE" "$LIST"; do gone "$f"; done
    [[ -z $(find "$DATA" -name '.island-ai-*') ]] || fail "a saved copy is left"
}

interrupted_by() { # signal, status
    switched_on
    echo "// changed" >>"$TAB_UI/AiGlyph.qml"
    local before; before="$(snapshot)"
    echo "$1" >"$T/ctl/signal"
    setup_in_its_own_group
    status_is "$2"
    called '^kpackagetool6'
    says "previous files are back"
    [[ $(snapshot) == "$before" ]] || fail "not as before: $(diff <(echo "$before") <(snapshot))"
    no_work_folders
}
test_ctrl_c_puts_the_old_files_back() { interrupted_by INT 130; }
test_term_puts_the_old_files_back() { interrupted_by TERM 143; }

test_service_that_does_not_stop() {
    switched_on
    echo "// changed" >>"$TAB_UI/AiGlyph.qml"
    touch "$T/ctl/active/$UNIT_NAME" "$T/ctl/stop-fails"
    local before; before="$(snapshot)"
    setup
    status_is 1
    says "stop"
    [[ $(snapshot) == "$before" ]] || fail "something was changed"
}

test_removes() {
    island
    local plain; plain="$(snapshot)"
    switched_on
    mkdir -p "$STATE/history" "$T/run/island-ai/egress"
    echo talk >"$STATE/history/one"
    touch "$T/ctl/active/$UNIT_NAME"
    setup --remove
    status_is 0
    check_off
    says "$STATE/history"
    says "sign-in"
    [[ $(<"$STATE/history/one") == talk ]] || fail "the history is gone"
    called "^systemctl --user stop $UNIT_NAME"
    called '^stop: the bus file is gone'
    called '^systemctl --user daemon-reload'
    called 'ReloadConfig'
    not_called '^agy|^go |^kpackagetool6'
    not_called '^systemctl .*restart'
    gone "$T/run/island-ai"
    # Nothing but the history differs from the Island without it.
    rm -r "$STATE/history"
    [[ $(snapshot) == "$plain" ]] || fail "left: $(diff <(echo "$plain") <(snapshot))"
}

test_removes_twice() {
    switched_on
    setup --remove
    status_is 0
    local once; once="$(snapshot)"
    : >"$T/log/calls"
    setup --remove
    status_is 0
    says "nothing to remove"
    [[ $(snapshot) == "$once" ]] || fail "the second removal changed something"
    not_called '^systemctl .*(stop|reload)|^busctl'
}

test_removes_without_plasma() {
    switched_on
    rm "$T/stubs/kpackagetool6" "$T/stubs/go" "$T/stubs/agy" "$T/stubs/konsole"
    touch "$T/ctl/no-manager"
    setup --remove
    status_is 0
    check_off
    says_not "restart plasma-plasmashell"
}

test_remove_keeps_changed_files() {
    switched_on
    echo "// mine" >>"$UI/main.qml"
    echo "// mine too" >>"$UI/AgentPanel.qml"
    echo "# unit of mine" >>"$UNIT"
    echo "# program of mine" >>"$PROGRAM"
    echo notes >"$UI/notes.txt"
    echo "// my copy of the plain one" >>"$STATE/plain/main.qml"
    # A patched file that was made plain again by hand is left alone.
    echo "// plain, and mine" >"$UI/IslandPopup.qml"
    setup --remove
    status_is 0
    for f in main.qml AgentPanel.qml "$UNIT_NAME" island-ai; do says "$f"; done
    says "$KEPT"
    same_file "$PLAIN_UI/main.qml" "$UI/main.qml"
    gone "$UI/AgentPanel.qml"
    gone "$UNIT"
    gone "$PROGRAM"
    gone "$LIST"
    grep -qrx '// mine' "$KEPT" || fail "main.qml not kept"
    grep -qrx '// mine too' "$KEPT" || fail "AgentPanel.qml not kept"
    grep -qrx '# unit of mine' "$KEPT" || fail "the unit not kept"
    grep -qrx '# program of mine' "$KEPT" || fail "the program not kept"
    grep -qrx '// my copy of the plain one' "$KEPT" || fail "the edited plain copy not kept"
    [[ $(<"$UI/notes.txt") == notes ]] || fail "a file that is not listed was touched"
    [[ $(<"$UI/IslandPopup.qml") == "// plain, and mine" ]] || fail "the plain IslandPopup was replaced"

    # A list that names a file elsewhere is not followed.
    setup
    status_is 0
    echo precious >"$HOME_DIR/precious"
    printf 'file tab %s %s\n' "$(sha256sum <"$HOME_DIR/precious" | cut -d' ' -f1)" "$HOME_DIR/precious" >>"$LIST"
    setup --remove
    status_is 1
    says "precious"
    there "$HOME_DIR/precious"
    sed -i '/precious/d' "$LIST"
    printf 'file tab %s %s\n' "$(sha256sum <"$HOME_DIR/precious" | cut -d' ' -f1)" "$UI/../../../../../../../precious" >>"$LIST"
    setup --remove
    status_is 1
    there "$HOME_DIR/precious"
}

test_remove_follows_no_link() {
    switched_on
    mkdir -p "$T/outside/dir" "$STATE/history" "$STATE/cli/.gemini/closed"
    echo mine >"$T/outside/dir/keep"
    chmod 500 "$T/outside/dir"
    ln -s "$T/outside/dir" "$STATE/cli/out"
    ln -s "$T/outside/dir/keep" "$STATE/cli/.gemini/file"
    echo x >"$STATE/cli/.gemini/closed/x"
    chmod 000 "$STATE/cli/.gemini/closed"
    touch "$STATE/cli.id" "$STATE/.cli.id-1" "$STATE/agy.check" "$STATE/agy.check-2" "$STATE/trial.json" \
        "$STATE/.trial-3.tmp" "$STATE/clean.json" "$STATE/.clean.json-4" "$STATE/disconnected"
    setup --remove
    status_is 0
    check_off
    [[ $(<"$T/outside/dir/keep") == mine ]] || fail "a link was followed"
    [[ $(stat -c %a "$T/outside/dir") == 500 ]] || fail "rights changed through a link"

    # The home itself as a link: the link goes, not what it names.
    setup
    ln -s "$T/outside/dir" "$STATE/cli"
    setup --remove
    status_is 0
    gone "$STATE/cli"
    [[ $(<"$T/outside/dir/keep") == mine ]] || fail "the linked home was emptied"
    chmod 700 "$T/outside/dir"
}

history() {
    mkdir -p "$STATE/history"
    echo talk >"$STATE/history/one"
}

test_remove_and_history() {
    switched_on
    history
    setup --remove --delete-history # nobody to answer
    status_is 0
    there "$STATE/history/one"
    says "kept"
    setup_answering n --remove --delete-history
    status_is 0
    says "cannot be undone"
    there "$STATE/history/one"
    setup_answering y --remove --delete-history
    status_is 0
    says "cannot be undone"
    gone "$STATE"

    setup
    history
    setup --remove --delete-history --yes
    status_is 0
    gone "$STATE"

    # A history that is a link elsewhere: only the link goes.
    mkdir -p "$STATE" "$T/elsewhere"
    echo talk >"$T/elsewhere/one"
    ln -s "$T/elsewhere" "$STATE/history"
    setup --remove --delete-history --yes
    status_is 0
    gone "$STATE/history"
    there "$T/elsewhere/one"
    says "$T/elsewhere"

    setup --delete-history
    status_is 2
}

test_remove_after_a_plain_reinstall() {
    switched_on
    echo "// newer" >>"$T/repo/island-ai/internal/broker/broker.go"
    echo "// newer Island" >>"$PLAIN_UI/main.qml"
    in_env install.sh island
    status_is 0
    setup --remove
    status_is 0
    check_off # the newer plain main.qml stays
    gone "$KEPT"
}

test_remove_stops_if_the_service_does_not() {
    switched_on
    mkdir -p "$STATE/cli"
    echo x >"$STATE/cli/x"
    touch "$T/ctl/active/$UNIT_NAME" "$T/ctl/stop-fails"
    setup --remove
    status_is 1
    says "again"
    there "$STATE/cli/x" # not while the helper runs
    there "$LIST"
    rm "$T/ctl/stop-fails"
    setup --remove
    status_is 0
    check_off
}

test_fault_at_every_call_of_a_removal() {
    switched_on
    mkdir -p "$STATE/cli/a" "$STATE/history"
    echo talk >"$STATE/history/one"
    echo x >"$STATE/cli/a/x"
    echo "// mine" >>"$UI/main.qml"
    touch "$STATE/cli.id" "$STATE/trial.json" "$T/ctl/active/$UNIT_NAME"
    local after n total
    save_home
    echo 0 >"$T/ctl/counting"
    setup --remove
    status_is 0
    total=$(<"$T/ctl/counting")
    after="$(snapshot)"
    ((total > 10)) || fail "only $total calls counted"
    for ((n = 1; n <= total; n++)); do
        restore_home
        touch "$T/ctl/active/$UNIT_NAME"
        echo 0 >"$T/ctl/counting"
        echo "$n" >"$T/ctl/fail_at"
        setup --remove
        rm -f "$T/ctl/counting" "$T/ctl/fail_at"
        if [[ $RC != 0 ]]; then
            says "again"
            setup --remove
            status_is 0
        fi
        # A run that stopped just after keeping an edited file keeps it once more: two
        # copies with one content count as one.
        [[ $(snapshot | sort -u) == "$(sort -u <<<"$after")" ]] || { fail "call $n: $(diff <(echo "$after") <(snapshot))"; return; }
    done
    echo "    $total calls, one made to fail at a time"
}

test_install_sh_puts_the_tab_back() {
    switched_on
    local target
    for target in island all; do
        : >"$T/log/calls"
        in_env install.sh "$target"
        status_is 0
        check_on
        says "Installed the AI tab"
        says "Done!"
        not_called '^go |^systemctl .*(stop|reload|restart)|^busctl'
        # The Island once by install.sh and once for the tab: neither calls the other again.
        [[ $(times_called '^kpackagetool6 .*/island$') == 2 ]] ||
            fail "the Island: $(times_called '^kpackagetool6 .*/island$') calls"
    done
    : >"$T/log/calls"
    in_env install.sh dock
    status_is 0
    says_not "AI tab"
    check_on
    no_work_folders
}

test_install_sh_leaves_five_tabs_for_another_version() {
    switched_on
    echo "// newer" >>"$T/repo/island-ai/internal/broker/broker.go"
    local out err
    out="$(clean_env "$T/tools/bash" "$T/repo/scripts/install.sh" island 2>"$T/err" </dev/null)"
    RC=$?
    err="$(<"$T/err")"
    OUT="$out"
    status_is 0
    says "Done!"
    OUT="$err"
    says "another version"
    says "scripts/setup-island-ai.sh"
    check_plain_island
    not_called '^go '

    # Also when the patches no longer fit: a newer Island.
    setup
    status_is 0
    sed -i 's/function isTabEnabled(tabId) {/function isTabEnabled(id) {/' "$PLAIN_UI/main.qml"
    in_env install.sh island
    status_is 0
    says "isTabEnabled"
    says "restoring the AI tab did not end cleanly; see above, or run scripts/setup-island-ai.sh --status."
    says_not "the AI tab is not back"
    says "Done!"
    check_plain_island
    no_work_folders
}

test_install_sh_without_island_ai() {
    island
    in_env install.sh island
    status_is 0
    says_not "AI"
    check_plain_island
    gone "$STATE"
    # Removed again, it is as if it had never been there.
    setup
    setup --remove
    in_env install.sh island
    status_is 0
    says_not "AI"
    check_plain_island
}

test_uninstall_sh_removes_it() {
    local target
    for target in island all; do
        switched_on
        history
        in_env uninstall.sh "$target"
        status_is 0
        says "$STATE/history"
        for f in "$PROGRAM" "$UNIT" "$BUS_FILE" "$LIST" "$WIDGET"; do gone "$f"; done
        there "$STATE/history/one"
        not_called '^systemctl .*restart|^agy'
    done
    switched_on
    in_env uninstall.sh dock
    status_is 0
    check_on
}

test_uninstall_sh_goes_on_after_a_failure() {
    switched_on
    touch "$T/ctl/active/$UNIT_NAME" "$T/ctl/stop-fails"
    in_env uninstall.sh island
    status_is 0
    says "setup-island-ai.sh --remove"
    says "what it said above"
    says "If anything of it is left, run scripts/setup-island-ai.sh --remove."
    says_not "not removed completely"
    says "Removed com.macosglass.island"
    gone "$WIDGET"
}

test_suite_dry_run_names_the_tab() {
    local before; before="$(snapshot)"
    in_env install-suite.sh --uninstall --dry-run
    status_is 0
    says "Would remove the AI tab"
    [[ $(snapshot) == "$before" ]] || fail "a dry run changed something"
    not_called '^kpackagetool6|^systemctl|^busctl'
}

test_real_build_tells_its_version() {
    local modules="${GOMODCACHE:-$REAL_HOME/go/pkg/mod}"
    if [[ ! -x $REAL_GOROOT/bin/go || ! -d $modules/github.com/godbus ]]; then
        echo "    skipped: no Go or no modules"
        return
    fi
    island
    rm "$T/stubs/go"
    ln -s "$REAL_GOROOT/bin/go" "$T/stubs/go"
    EXTRA_ENV=(GOMODCACHE="$modules" GOCACHE="$T/go-cache" GOPATH="$T/gopath" GOTOOLCHAIN=local GOFLAGS=-p=4 GOMAXPROCS=4)
    setup
    status_is 0
    [[ $("$PROGRAM" version) =~ ^island-ai\ [0-9a-f]{16}$ ]] || fail "version: $("$PROGRAM" version)"
    check_on
    in_env install.sh island
    status_is 0
    check_on
}

# ---- a closed output (I1) ----

# Runs a script of the sandbox with a pipe nobody reads as stdout and stderr.
setup_unheard() {
    clean_env "$(type -P python3)" -I -c '
import os, signal, sys
r, w = os.pipe()
os.close(r)
os.dup2(w, 1)
os.dup2(w, 2)
signal.signal(signal.SIGPIPE, signal.SIG_DFL)
os.execv(sys.argv[1], sys.argv[1:])
' "$T/tools/bash" "$T/repo/scripts/setup-island-ai.sh" "$@" </dev/null
    RC=$?
    OUT=
}

test_closed_output_does_not_stop_a_setup() {
    island
    setup_unheard
    status_is 0
    check_on
    no_work_folders
    # A fault with nobody listening: the old files still come back.
    echo "// changed" >>"$TAB_UI/AiGlyph.qml"
    echo "// mine" >>"$UI/main.qml"
    touch "$T/ctl/kpackage-fails"
    local before; before="$(snapshot)"
    setup_unheard
    status_is 1
    [[ $(snapshot) == "$before" ]] || fail "not as before: $(diff <(echo "$before") <(snapshot))"
    no_work_folders
}

test_closed_output_does_not_stop_a_removal() {
    switched_on
    echo "// mine" >>"$UI/main.qml"
    setup_unheard --remove
    status_is 0
    check_off
    grep -qrx '// mine' "$KEPT" || fail "main.qml not kept"
}

# "setup 2>&1 | tee log" and Ctrl-C: tee dies first, and every message after it fails.
test_ctrl_c_with_the_output_in_a_pipe() {
    switched_on
    echo "// changed" >>"$TAB_UI/AiGlyph.qml"
    local before; before="$(snapshot)"
    echo INT >"$T/ctl/signal"
    guard_home "$HOME_DIR" || exit 2
    # shellcheck disable=SC2016
    OUT="$(clean_env "$(type -P env)" --default-signal=INT,TERM,PIPE "$T/tools/setsid" --wait \
        "$T/tools/bash" -c 'trap : INT; "$1" "$2" 2>&1 | "$3" "$4" >/dev/null' _ \
        "$T/tools/bash" "$T/repo/scripts/setup-island-ai.sh" "$T/tools/tee" "$T/log/output" </dev/null 2>&1)"
    called '^kpackagetool6'
    [[ $(snapshot) == "$before" ]] || fail "not as before: $(diff <(echo "$before") <(snapshot))"
    no_work_folders
}

# ---- killed with the Island half replaced (I2) ----

# The Island as install.sh leaves it from the repository: every file, and no other.
check_whole_plain() { # repository folder, the sandbox's by default
    local repo=${1:-$T/repo}
    diff -r -x shared "$repo/plasmoids/island" "$WIDGET" >/dev/null 2>&1 ||
        fail "not the plain Island: $(diff -rq -x shared "$repo/plasmoids/island" "$WIDGET" 2>&1 | head -5)"
    diff -r "$repo/shared" "$UI/shared" >/dev/null 2>&1 || fail "shared/ is not whole"
}
no_leftovers() {
    local left
    left="$(find "$DATA" "$STATE_HOME" \( -name '*.new' -o -name '.island-ai-*' \) 2>/dev/null)"
    [[ -z $left ]] || fail "left: $left"
}
check_removed() {
    local path
    for path in "$PROGRAM" "$UNIT" "$BUS_FILE" "$LIST"; do gone "$path"; done
    if [[ -d $STATE ]]; then
        [[ -z $(find "$STATE" -mindepth 1 -maxdepth 1 ! -name history) ]] || fail "left in $STATE: $(ls -A "$STATE")"
    fi
    no_leftovers
}
# A run that is killed while kpackagetool6 replaces the Island: "gone" or "half".
killed_in_kpackagetool() { # gone|half
    echo KILL >"$T/ctl/signal"
    if [[ $1 == half ]]; then touch "$T/ctl/half"; fi
    setup_in_its_own_group
    status_is 137
    if [[ $1 == half ]]; then there "$UI"; gone "$UI/main.qml"; else gone "$WIDGET"; fi
}

test_removes_after_a_kill_inside_kpackagetool() {
    local how before
    for before in island switched_on; do
        for how in gone half; do
            /usr/bin/rm -rf -- "$T/my home/.local"
            "$before"
            echo "// changed" >>"$TAB_UI/AiGlyph.qml"
            killed_in_kpackagetool "$how"
            setup --remove
            status_is 0
            says "put back from the saved copy"
            says "installed again since"
            says "scripts/install.sh island"
            says "back as it was before the setup"
            says_not "five tabs"
            check_whole_plain
            check_removed
        done
    done
}

test_setup_after_a_kill_inside_kpackagetool() {
    local how before
    for before in island switched_on; do
        for how in gone half; do
            /usr/bin/rm -rf -- "$T/my home/.local"
            "$before"
            echo "// changed" >>"$TAB_UI/AiGlyph.qml"
            killed_in_kpackagetool "$how"
            setup
            status_is 0
            says_not "installed again since"
            check_on
            no_leftovers
        done
    done
}

test_removal_without_a_usable_copy() {
    local copy
    for copy in none unfinished; do
        /usr/bin/rm -rf -- "$T/my home/.local"
        switched_on
        killed_in_kpackagetool half
        if [[ $copy == none ]]; then
            /usr/bin/rm -rf -- "$DATA"/macos-plasma-suite/.island-ai-backup.*
        else
            /usr/bin/rm -- "$DATA"/macos-plasma-suite/.island-ai-backup.*/complete
        fi
        setup --remove
        status_is 1
        says "may be incomplete"
        says "scripts/install.sh island"
        says_not "five tabs"
        says_not "The change itself"
        for f in "$PROGRAM" "$UNIT" "$BUS_FILE" "$LIST"; do gone "$f"; done
        if [[ $copy == unfinished ]]; then
            says "island-ai-kept"
        fi
        setup --remove # it says so once
        status_is 0
        says_not "may be incomplete"
        if [[ $copy == unfinished ]]; then
            [[ -n $(find "$DATA" -path '*/island-ai-kept/*' -name metadata.json) ]] || fail "the copy is not kept"
        fi
        island
        check_whole_plain
        setup --remove
        status_is 0
        says "nothing to remove"
        no_leftovers
    done
}

# ---- a list that is cut off, empty or gone (I3) ----

test_damaged_list() {
    local damage before
    for damage in cut empty no_end; do
        /usr/bin/rm -rf -- "$T/my home/.local"
        switched_on
        case $damage in
            cut) head -n 5 "$LIST" >"$T/list" ;;
            empty) : >"$T/list" ;;
            no_end) sed '$d' "$LIST" >"$T/list" ;;
        esac
        /usr/bin/cp -- "$T/list" "$LIST"
        before="$(snapshot)"
        setup --remove
        status_is 1
        says "damaged"
        says "once"
        says "setup-island-ai.sh --remove"
        says_not "switched off"
        [[ $(snapshot) == "$before" ]] || fail "$damage: something was changed"
        setup --status
        says "damaged"
        setup
        status_is 0
        check_on
        setup --remove
        status_is 0
        check_off
    done
    # install.sh cannot tell what to put back: five tabs.
    /usr/bin/rm -rf -- "$T/my home/.local"
    switched_on
    : >"$LIST"
    in_env install.sh island
    status_is 0
    says "damaged"
    check_whole_plain
}

test_missing_list_with_parts() {
    switched_on
    echo "// mine" >>"$UI/AgentPanel.qml"
    rm "$LIST"
    local before; before="$(snapshot)"
    setup --remove
    status_is 1
    says "once"
    says_not "nothing to remove"
    [[ $(snapshot) == "$before" ]] || fail "something was changed"
    # Also when only the patched Island is left of it.
    rm "$PROGRAM" "$UNIT" "$BUS_FILE"
    setup --remove
    status_is 1
    says "once"
    setup
    status_is 0
    check_on
    grep -qrx '// mine' "$KEPT" || fail "the edited file of an unlisted install is not kept"
    setup --remove
    status_is 0
    check_off
}

test_list_is_synced() {
    island
    printf '#!/usr/bin/env bash\necho "sync $*" >>%q\nexec /usr/bin/sync "$@"\n' "$T/log/calls" >"$T/tools/sync"
    printf '#!/usr/bin/env bash\necho "mv $*" >>%q\nexec /usr/bin/mv "$@"\n' "$T/log/calls" >"$T/tools/mv"
    setup
    status_is 0
    [[ $(tail -n 1 "$LIST") == end ]] || fail "the list does not end with 'end'"
    local order
    order="$(grep -E "^(sync|mv) .*$(printf '%s' "installed")" "$T/log/calls" | tail -n 3 | sed "s|$STATE|S|g")"
    [[ $order == *"sync -- S/installed.new S"$'\n'"mv -f -- S/installed.new S/installed"$'\n'"sync -- S/installed S" ]] ||
        fail "the list is not synced around its rename: $order"
}

# Nothing is claimed that is not seen: here rm says it worked and did nothing.
test_removal_claims_only_what_it_sees() {
    switched_on
    echo "$PROGRAM" >"$T/ctl/rm-keeps"
    setup --remove
    status_is 1
    says_not "switched off"
    says "$PROGRAM"
    there "$LIST"
    rm "$T/ctl/rm-keeps"
    setup --remove
    status_is 0
    check_off
}

# ---- killed without warning, at every call (I4) ----

# kill_sweep: for every call of a setup in turn, the run is killed there. Then a setup
# puts it right, and so does --remove.
kill_sweep() {
    local n total
    save_home
    echo 0 >"$T/ctl/counting"
    setup
    status_is 0
    total=$(<"$T/ctl/counting")
    ((total > 20)) || fail "only $total calls counted"
    for ((n = 1; n <= total; n++)); do
        restore_home
        echo 0 >"$T/ctl/counting"
        echo "$n" >"$T/ctl/kill_at"
        setup_in_its_own_group
        rm -f "$T/ctl/counting" "$T/ctl/kill_at"
        [[ $RC == 137 ]] || fail "call $n: not killed (status $RC)"
        /usr/bin/rm -rf -- "$T/killed home"
        /usr/bin/cp -a "$HOME_DIR" "$T/killed home"

        setup
        [[ $RC == 0 ]] || fail "call $n: the setup after it failed"
        check_on
        no_leftovers

        /usr/bin/rm -rf -- "$T/my home"
        /usr/bin/cp -a "$T/killed home" "$HOME_DIR"
        setup --remove
        [[ $RC == 0 ]] || fail "call $n: --remove after it failed"
        check_removed
        check_plain_of_either
        ((FAILED == 0)) || { fail "(at call $n of $total)"; return; }
    done
    echo "    killed at each of $total calls, then set up or removed"
}
# Whole, and all of one repository: the old one or the new one.
check_plain_of_either() {
    local old="$T/old repo"
    if [[ -d $old ]] && diff -r -x shared "$old/plasmoids/island" "$WIDGET" >/dev/null 2>&1; then
        check_whole_plain "$old"
    else
        check_whole_plain
    fi
}

test_kill_sweep_of_an_install() {
    island
    kill_sweep
}

test_kill_sweep_of_an_update() {
    switched_on
    mkdir "$T/old repo"
    /usr/bin/cp -a "$T/repo/plasmoids" "$T/repo/shared" "$T/old repo/"
    echo "// changed" >>"$TAB_UI/AiGlyph.qml"
    # A newer Island too: a file that the tab patches and one that it does not.
    echo "// newer" >>"$PLAIN_UI/main.qml"
    echo "// newer" >>"$PLAIN_UI/TimerModule.qml"
    echo "# mine" >>"$UNIT"
    touch "$T/ctl/active/$UNIT_NAME"
    kill_sweep
}

test_kill_sweep_of_a_removal() {
    switched_on
    mkdir -p "$STATE/cli/a"
    echo x >"$STATE/cli/a/x"
    echo "// mine" >>"$UI/main.qml"
    touch "$STATE/cli.id" "$STATE/clean.json" "$STATE/trial.json"
    local n total
    save_home
    echo 0 >"$T/ctl/counting"
    setup --remove
    status_is 0
    total=$(<"$T/ctl/counting")
    for ((n = 1; n <= total; n++)); do
        restore_home
        echo 0 >"$T/ctl/counting"
        echo "$n" >"$T/ctl/kill_at"
        guard_home "$HOME_DIR" || exit 2
        OUT="$(clean_env "$T/tools/setsid" --wait "$T/tools/bash" "$T/repo/scripts/setup-island-ai.sh" --remove </dev/null 2>&1)"
        rm -f "$T/ctl/counting" "$T/ctl/kill_at"
        setup --remove
        [[ $RC == 0 ]] || fail "call $n: the second --remove failed"
        check_removed
        check_whole_plain
        ((FAILED == 0)) || { fail "(at call $n of $total)"; return; }
    done
    echo "    killed at each of $total calls, then removed"
}

test_fault_at_every_call_of_a_restore() {
    switched_on
    # The Island as install.sh has just replaced it.
    /usr/bin/rm -rf -- "$WIDGET"
    /usr/bin/cp -a "$T/repo/plasmoids/island" "$WIDGET"
    sweep --restore-tab
}

# ---- a full disk (I5) ----

test_full_disk_removal() {
    switched_on
    echo "// mine" >>"$UI/main.qml"
    save_home
    echo cp >"$T/ctl/always-fails"
    setup --remove
    status_is 0
    check_off
    grep -qrx '// mine' "$KEPT" || fail "main.qml not kept"

    # Where nothing can be written at all, the removal stops and no file is missing.
    restore_home
    printf 'cp\nln\n' >"$T/ctl/always-fails"
    setup --remove
    status_is 1
    says "again"
    local f
    for f in "${PATCHED[@]}"; do
        grep -qE "$MARKERS" "$UI/$f" || same_file "$PLAIN_UI/$f" "$UI/$f"
    done
    grep -qx '// mine' "$UI/main.qml" || fail "the edited main.qml was taken away before there was another"
    rm "$T/ctl/always-fails"
    setup --remove
    status_is 0
    check_off
}

test_plain_files_come_back_readable() {
    switched_on
    setup --remove
    local f
    for f in "${PATCHED[@]}"; do [[ $(stat -c %a "$UI/$f") == 644 ]] || fail "$f: mode $(stat -c %a "$UI/$f")"; done
}

# ---- what systemd makes of it (I6) ----

test_masked_service_is_said() {
    island
    touch "$T/ctl/masked"
    setup
    status_is 1
    says "masked"
    says "systemctl --user unmask --runtime $UNIT_NAME"
    says_not "Island AI is switched on"
    says_not "The change itself"
    check_on # installed, it starts once it is unmasked
    setup --status
    says "masked"
    says "unmask --runtime"
    rm "$T/ctl/masked"
    setup
    status_is 0
    says "Island AI is switched on"
    called "^systemctl --user reset-failed $UNIT_NAME"
}

test_unit_elsewhere_is_said() {
    island
    touch "$T/ctl/shadow"
    setup
    status_is 1
    says "$HOME_DIR/.config/systemd/user/$UNIT_NAME"
    says "daemon-reload"
    says_not "Island AI is switched on"
    setup --status
    says "$HOME_DIR/.config/systemd/user/$UNIT_NAME"
}

test_session_folders_differ() {
    island
    local before name
    before="$(snapshot)"
    for name in XDG_DATA_HOME XDG_STATE_HOME; do
        printf '%s=$%s\n' "$name" "'/somewhere else'" >"$T/ctl/manager-env"
        setup
        status_is 1
        says "$name"
        says "/somewhere else"
        says "Nothing was changed."
        [[ $(snapshot) == "$before" ]] || fail "$name: something was changed"
    done
    # Set in the shell only.
    rm "$T/ctl/manager-env"
    DATA="$HOME_DIR/own data"
    paths_below
    EXTRA_ENV=(XDG_DATA_HOME="$DATA")
    island
    printf 'HOME=%s\n' "$HOME_DIR" >"$T/ctl/manager-env"
    setup
    status_is 1
    says "XDG_DATA_HOME"
    gone "$PROGRAM"
    # Written another way in the session, it is the same folder.
    printf 'XDG_DATA_HOME=$%s\n' "'$DATA/'" >"$T/ctl/manager-env"
    setup
    status_is 0
}

# ---- the smaller points ----

test_edited_unit_and_install_sh() {
    switched_on
    echo "# mine" >>"$UNIT"
    local _
    for _ in 1 2; do
        in_env install.sh island
        status_is 0
        says "Installed the AI tab"
        says_not "not deleted"
        gone "$KEPT"
    done
    grep -qx '# mine' "$UNIT" || fail "the unit was touched"
    # At an update the unit is replaced: a copy is kept, and said so, on stderr.
    OUT="$(clean_env "$T/tools/bash" "$T/repo/scripts/setup-island-ai.sh" 2>"$T/err" </dev/null)"
    says_not "Changed since setup"
    OUT="$(<"$T/err")"
    says "Changed since setup"
    says "a copy is at"
}

test_trailing_slash() {
    EXTRA_ENV=(XDG_DATA_HOME="$DATA/" XDG_STATE_HOME="$STATE_HOME//")
    switched_on
    grep -q '//' "$LIST" && fail "the list has doubled slashes"
    EXTRA_ENV=()
    setup --remove
    status_is 0
    check_off
}

test_bad_line_names_the_next_step() {
    switched_on
    sed -i "/^end$/i file tab $(printf '0%.0s' {1..64}) /etc/hostname" "$LIST"
    setup --remove
    status_is 1
    says "/etc/hostname"
    says "once"
    setup
    status_is 0
    check_on
    ! grep -q '/etc/hostname' "$LIST" || fail "the bad line stays"
}

test_says_what_is_replaced() {
    island
    setup --help
    says "as a whole"
    setup
    says "as a whole"
    says "edits"
    says_not "answer in progress"
}

test_update_says_what_it_ends() {
    switched_on
    touch "$T/ctl/active/plasma-plasmashell.service"
    setup
    status_is 0
    says "answer in progress"
    says "Until Plasma restarts, the AI tab may not work"
    setup --yes
    says_not "Until Plasma restarts"
}

test_version_ignores_test_code() {
    switched_on
    local f
    for f in internal/broker/x_test.go internal/sandboxtest/sandboxtest.go 'internal/broker/.#broker.go' \
        'internal/broker/broker.go~' 'internal/broker/#broker.go#' cmd/island-ai/.main.go.swp ui/tst_Desktop.qml; do
        echo "// only for tests" >>"$T/repo/island-ai/$f"
    done
    setup --status
    says "This repository: the same version"
    # The unit as the script writes it is part of the version.
    # shellcheck disable=SC2016 # the script's text, not ours
    sed -i 's/line="ExecStart=:\\"${PROGRAM\/\/%\/%%}\\" serve"/line="ExecStart=:\\"${PROGRAM\/\/%\/%%}\\" serve --more"/' \
        "$T/repo/scripts/setup-island-ai.sh"
    grep -q 'serve --more' "$T/repo/scripts/setup-island-ai.sh" || fail "the test did not change the script"
    setup --status
    says_not "This repository: the same version"
}

test_status_without_systemd() {
    switched_on
    touch "$T/ctl/no-manager"
    setup --status
    status_is 0
    says "helper: unknown"
}

test_started_through_a_link() {
    island
    mkdir "$T/bin dir"
    ln -s "$T/repo/scripts/setup-island-ai.sh" "$T/bin dir/island-ai"
    OUT="$(clean_env "$T/tools/bash" "$T/bin dir/island-ai" </dev/null 2>&1)"
    RC=$?
    status_is 0
    check_on
    grep -qF "$(printf %q "$T/repo/scripts/setup-island-ai.sh")" "$LIST" || fail "the list names $(head -n 1 "$LIST")"
}

test_home_unset() {
    OUT="$(clean_env "$(type -P env)" -u HOME "$T/tools/bash" "$T/repo/scripts/setup-island-ai.sh" </dev/null 2>&1)"
    RC=$?
    status_is 1
    says "HOME is not set"
    says_not "unbound variable"
}

# ---- the repair after a kill: only where the marker says so ----

# install.sh has put a whole Island there: the saved copy must not come back over it,
# also when the tab was not put back and the repository goes on.
test_install_sh_ends_a_repair() {
    local next
    for next in --remove again; do
        /usr/bin/rm -rf -- "$T/my home/.local" "$T/old repo"
        switched_on
        echo "// changed" >>"$TAB_UI/AiGlyph.qml"
        killed_in_kpackagetool half
        echo "// newer" >>"$T/repo/island-ai/internal/broker/broker.go" # no tab for this helper
        island
        mkdir "$T/old repo"
        /usr/bin/cp -a "$T/repo/plasmoids" "$T/repo/shared" "$T/old repo/"
        echo "// newer Island" >>"$PLAIN_UI/TimerModule.qml"
        if [[ $next == --remove ]]; then
            setup --remove
            status_is 0
            says_not "saved copy"
            check_whole_plain "$T/old repo"
            check_removed
        else
            setup
            status_is 0
            says_not "saved copy"
            check_on
            no_leftovers
        fi
    done
}

test_no_marker_no_repair() {
    island
    echo "mv -f -- */installed.new */installed" >"$T/ctl/kill_on" # before there is a list
    setup_in_its_own_group
    status_is 137
    gone "$LIST"
    in_env uninstall.sh island
    status_is 0
    gone "$WIDGET"
    setup --remove
    status_is 0
    says "nothing to remove"
    gone "$WIDGET"
    no_leftovers
}

test_island_removed_by_the_owner() {
    local copy
    for copy in none old; do
        /usr/bin/rm -rf -- "$T/my home/.local"
        switched_on
        if [[ $copy == old ]]; then
            echo "// changed" >>"$TAB_UI/AiGlyph.qml"
            echo "mv -f -- */installed.new */installed" >"$T/ctl/kill_on"
            setup_in_its_own_group
            status_is 137
            [[ -n $(find "$DATA" -path '*/.island-ai-backup.*' -name complete) ]] || fail "no old backup"
        fi
        /usr/bin/rm -rf -- "$WIDGET"
        setup --remove
        status_is 0
        says "switched off"
        says_not "may be incomplete"
        says_not "five tabs"
        gone "$WIDGET"
        check_removed
    done
    /usr/bin/rm -rf -- "$T/my home/.local"
    switched_on
    /usr/bin/rm -rf -- "$WIDGET"
    in_env uninstall.sh island
    status_is 0
    says_not "not removed completely"
    check_removed
}

test_repair_needs_no_space() {
    local how
    for how in gone half; do
        /usr/bin/rm -rf -- "$T/my home/.local"
        switched_on
        echo "// changed" >>"$TAB_UI/AiGlyph.qml"
        killed_in_kpackagetool "$how"
        echo cp >"$T/ctl/always-fails"
        setup --remove
        status_is 0
        check_whole_plain
        check_removed
        rm "$T/ctl/always-fails"
    done
}

# What holds after a run with these arguments has dealt with a half Island.
check_repaired() {
    gone "$WIDGET/widget" # a copy is never put into what was left
    if [[ ${1:-} == --remove ]]; then
        check_removed
        check_whole_plain
    else
        check_on
        no_leftovers
    fi
}
half_killed() {
    switched_on
    echo "// changed" >>"$TAB_UI/AiGlyph.qml"
    killed_in_kpackagetool half
}

# repair_fault_sweep ARGS...: every call of the run that repairs fails in turn.
repair_fault_sweep() {
    local n total
    half_killed
    save_home
    echo 0 >"$T/ctl/counting"
    setup "$@"
    status_is 0
    total=$(<"$T/ctl/counting")
    check_repaired "$@"
    for ((n = 1; n <= total; n++)); do
        restore_home
        echo 0 >"$T/ctl/counting"
        echo "$n" >"$T/ctl/fail_at"
        setup "$@"
        rm -f "$T/ctl/counting" "$T/ctl/fail_at"
        if [[ $RC != 0 ]]; then
            says_not "five tabs"
            gone "$WIDGET/widget"
            setup "$@"
            [[ $RC == 0 ]] || fail "call $n: the run after it failed"
        elif [[ $OUT == *"Could not remove"* ]]; then
            /usr/bin/rm -rf -- "$DATA"/macos-plasma-suite/.island-ai-backup.*
        fi
        check_repaired "$@"
        ((FAILED == 0)) || { fail "(at call $n of $total)"; return; }
    done
    echo "    $total calls of a repairing run, one made to fail at a time"
}
test_fault_at_every_call_of_a_repairing_removal() { repair_fault_sweep --remove; }
test_fault_at_every_call_of_a_repairing_setup() { repair_fault_sweep; }

# repair_kill_sweep ARGS...: the run that repairs is killed at every call. Then the
# next setup and the next --remove both find their way.
repair_kill_sweep() {
    local n total next
    half_killed
    save_home
    echo 0 >"$T/ctl/counting"
    setup "$@"
    status_is 0
    total=$(<"$T/ctl/counting")
    for ((n = 1; n <= total; n++)); do
        restore_home
        echo 0 >"$T/ctl/counting"
        echo "$n" >"$T/ctl/kill_at"
        setup_in_its_own_group "$@"
        rm -f "$T/ctl/counting" "$T/ctl/kill_at"
        [[ $RC == 137 ]] || fail "call $n: not killed (status $RC)"
        /usr/bin/rm -rf -- "$T/killed home"
        /usr/bin/cp -a "$HOME_DIR" "$T/killed home"
        for next in --remove again; do
            /usr/bin/rm -rf -- "$T/my home"
            /usr/bin/cp -a "$T/killed home" "$HOME_DIR"
            if [[ $next == --remove ]]; then
                setup --remove
                [[ $RC == 0 ]] || fail "call $n: --remove after it failed"
                check_repaired --remove
            else
                setup
                [[ $RC == 0 ]] || fail "call $n: the setup after it failed"
                check_repaired
            fi
        done
        ((FAILED == 0)) || { fail "(at call $n of $total)"; return; }
    done
    echo "    a repairing run killed at each of $total calls, then removed and set up"
}
test_kill_sweep_of_a_repairing_removal() { repair_kill_sweep --remove; }
test_kill_sweep_of_a_repairing_setup() { repair_kill_sweep; }

# After a fault the old files are moved back; a kill in the middle of that.
test_kill_while_the_old_files_come_back() {
    local next
    for next in --remove again; do
        /usr/bin/rm -rf -- "$T/my home/.local"
        switched_on
        echo "// changed" >>"$TAB_UI/AiGlyph.qml"
        echo "install -m 600 -- */agy.path */agy.path.new" >"$T/ctl/fail_on"
        echo "mv -T -- */widget */com.macosglass.island" >"$T/ctl/kill_on"
        setup_in_its_own_group
        status_is 137
        gone "$WIDGET"
        rm "$T/ctl/fail_on"
        if [[ $next == --remove ]]; then
            setup --remove
            status_is 0
            check_whole_plain
            check_removed
        else
            setup
            status_is 0
            check_on
            no_leftovers
        fi
    done
}

# Ctrl-C while the old copies are deleted: the setup is done and has said so, and a
# half deleted copy is never used.
test_ctrl_c_while_old_copies_are_deleted() {
    switched_on
    echo "// changed" >>"$TAB_UI/AiGlyph.qml"
    echo "INT chmod -R u+rwX -- */.island-ai-backup.*" >"$T/ctl/signal_on"
    setup_in_its_own_group
    gone "$T/ctl/signal_on"
    says "Island AI is switched on"
    grep -qx 'state installed' "$LIST" || fail "the list is not marked installed"
    [[ -z $(find "$DATA" -path '*/.island-ai-backup.*' \( -name complete -o -name replacing \)) ]] ||
        fail "the copy still counts"
    setup
    status_is 0
    check_on
    no_leftovers
}

# A sync that writes down what it puts on the disk, and what the copy says then.
log_syncs() {
    {
        echo '#!/usr/bin/env bash'
        printf 'suite=%q island=%q state=%q log=%q\n' "$DATA/macos-plasma-suite" "$WIDGET" "$STATE" "$T/log/calls"
        cat <<'STUB'
[[ $1 == -f ]] || exit 0
what=
for path in "${@:2}"; do
    case $path in
        "$suite"/.island-ai-backup.*) what+=" copy" ;;
        "$island") what+=" island" ;;
        "$state") what+=" state" ;;
    esac
done
for dir in "$suite"/.island-ai-backup.*; do
    complete=n replacing=n
    [[ ! -e $dir/complete ]] || complete=y
    [[ ! -e $dir/replacing ]] || replacing=y
    echo "sync -f [${what# }] complete=$complete replacing=$replacing $(grep '^state' "$state/installed")" >>"$log"
done
STUB
    } >"$T/tools/sync"
}
synced() { grep -E '^sync -f|^kpackagetool6 .* -u ' "$T/log/calls" | sed 's/^kpackagetool6.*/kpackagetool6/'; }

# A saved copy counts only once it is on the disk, and so does the marker. The marker
# goes only once the new Island is there too.
test_copy_is_synced_before_it_counts() {
    switched_on
    echo "// changed" >>"$TAB_UI/AiGlyph.qml"
    log_syncs
    setup
    status_is 0
    local order
    order="$(synced)"
    [[ $order == "sync -f [copy] complete=n replacing=n state installed
sync -f [copy] complete=y replacing=y state pending
kpackagetool6
sync -f [island] complete=y replacing=y state pending
sync -f [island state] complete=y replacing=n state pending" ]] || fail "synced in another order: $order"
}

# The same where install.sh has put the Island and --restore-tab takes the marker away.
test_island_is_synced_before_install_sh_ends_a_repair() {
    half_killed
    log_syncs
    in_env install.sh island
    status_is 0
    local first
    first="$(synced | grep -m 1 '^sync')"
    [[ $first == "sync -f [island] complete=y replacing=y state pending" ]] || fail "first sync: $first"
}

# Ctrl-C when the change is made and only words and tidying up are left.
test_ctrl_c_after_the_change_is_made() {
    island
    echo "INT systemctl --user show -p *" >"$T/ctl/signal_on" # the look at the service
    setup_in_its_own_group
    status_is 130
    gone "$T/ctl/signal_on"
    says "Interrupted."
    says "Island AI is installed."
    check_on
    # At the question about Plasma, after a removal.
    echo "INT systemctl --user is-active --quiet plasma-plasmashell.service" >"$T/ctl/signal_on"
    setup_in_its_own_group --remove
    status_is 130
    gone "$T/ctl/signal_on"
    says "Island AI is removed."
    check_off
    # A service that is masked: what is said before must not be contradicted.
    touch "$T/ctl/masked" "$T/ctl/active/plasma-plasmashell.service"
    echo "INT systemctl --user is-active --quiet plasma-plasmashell.service" >"$T/ctl/signal_on"
    setup_in_its_own_group
    status_is 130
    says "cannot work yet"
    says "Island AI is installed."
    says_not "Island AI is on"
}

# 2: without a list there is still the history to delete.
test_ctrl_c_while_the_history_is_deleted_without_a_list() {
    island
    mkdir -p "$STATE/history"
    echo talk >"$STATE/history/one"
    echo "INT rm -rf --one-file-system -- */island-ai/history" >"$T/ctl/signal_on"
    setup_in_its_own_group --remove --delete-history --yes
    status_is 130
    gone "$T/ctl/signal_on"
    says "The removal stopped while removing the conversations."
    says_not "Nothing was changed."
    setup --remove --delete-history --yes
    status_is 0
    gone "$STATE/history"
}

test_uninstall_sh_with_an_island_that_may_be_incomplete() {
    half_killed
    /usr/bin/rm -- "$DATA"/macos-plasma-suite/.island-ai-backup.*/complete
    in_env uninstall.sh island
    status_is 0
    says "may be incomplete"
    says "what it said above"
    says "If anything of it is left, run scripts/setup-island-ai.sh --remove."
    says_not "not removed completely"
    says "Removed com.macosglass.island"
    check_removed
}

# ---- runner ----

selected=("$@")
((${#selected[@]})) || selected=("${TESTS[@]}")

BASE="$(mktemp -d /var/tmp/island-ai-setup-test.XXXXXXXX)" || exit 1
remove_base() {
    [[ $BASE == /var/tmp/island-ai-setup-test.???????? ]] || return
    /usr/bin/chmod -R u+rwX "$BASE"
    /usr/bin/rm -rf -- "$BASE"
}
trap remove_base EXIT

passed=0 failed=()
for name in "${selected[@]}"; do
    echo "== $name"
    if (
        declare -F "test_$name" >/dev/null || { echo "    FAIL: there is no such test" >&2; exit 1; }
        new_sandbox "$name"
        "test_$name"
        exit "$FAILED"
    ); then
        passed=$((passed + 1))
    else
        failed+=("$name")
    fi
done

echo
echo "setup_test: $passed passed, ${#failed[@]} failed"
if ((${#failed[@]})); then
    printf '  %s\n' "${failed[@]}"
    exit 1
fi
