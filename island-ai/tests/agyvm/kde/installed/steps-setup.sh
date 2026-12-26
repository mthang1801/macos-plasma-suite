# shellcheck shell=bash
# Group C, in two VMs: "setup" is setup, update and removal, "broken" what
# does not end as it should. Each step brings about what it needs.
# shellcheck disable=SC2034,SC2016

ISLAND=$DATA/plasma/plasmoids/com.macosglass.island
# The Island's files with their sums.
island_files() {
    (cd "$HOME" && find .local/share/plasma/plasmoids/com.macosglass.island -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum)
}
# The Island as it was before any setup, and none of its files empty.
plain_and_whole() {
    local empty differs
    [[ -s $T/before/sums ]] || { fail no-snapshot; return 1; }
    empty=$(find "$ISLAND" -type f -empty)
    [[ -z $empty ]] || { note "empty files: $(tr '\n' ' ' <<<"$empty")"; fail empty-files; return 1; }
    differs=$(diff "$T/before/sums" <(island_files) | grep '^[<>]' | awk '{print $1 $3}')
    [[ -z $differs ]] || { note "not as before the setup: $(head -n 5 <<<"$differs" | tr '\n' ' ')"; fail island-differs; return 1; }
}
# Whether setup is marked as half way through replacing the Island.
marked_incomplete() { compgen -G "$DATA/macos-plasma-suite/.island-ai-backup.*/replacing" >/dev/null; }

# What is here of the product and of the Island: processes aside, "type path sum".
snapshot() { # folder
    mkdir -p "$1"
    (
        cd "$HOME" || exit
        find .local/share/macos-plasma-suite .local/share/systemd .local/share/dbus-1 .local/share/plasma/plasmoids/com.macosglass.island \
            .local/state/island-ai .config/systemd -printf '%y %p\n' 2>/dev/null
        [[ ! -d $XDG_RUNTIME_DIR/island-ai ]] || find "$XDG_RUNTIME_DIR/island-ai" -printf '%y run/%P\n'
    ) | LC_ALL=C sort >"$1/files"
    island_files >"$1/sums"
    activatable && echo "$BUS" >"$1/bus" || : >"$1/bus"
    systemctl --user list-units --all --no-legend --plain '*island-ai*' | awk '{print $1}' >"$1/units"
    systemctl --user list-unit-files --no-legend '*island-ai*' | awk '{print $1}' >>"$1/units"
    { helper_processes; cli_pids; } >"$1/processes"
}

island_sum() { (cd "$DATA/plasma/plasmoids/com.macosglass.island" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum | sha256sum); }
backups() { find "$DATA/macos-plasma-suite" -maxdepth 1 -name '.island-ai-backup.*' 2>/dev/null | wc -l; }
has_tab() { grep -q 'id: aiTrialLoader' "$UI/IslandMorphWindow.qml" 2>/dev/null; }

remove_ai() {
    timeout 300 "$SETUP" --remove --yes >"$SETUP_OUT" 2>&1
    local code=$?
    cat "$SETUP_OUT"
    return $code
}
ensure_off() {
    [[ -f $STATE/installed ]] || has_tab || return 0
    remove_ai && shell_back
}

step_setup_install() {
    [[ -z ${PREPARE_FAILED:-} ]] || { fail "prepare:$PREPARE_FAILED"; return 1; }
    [[ -s $T/before/files ]] || { fail no-snapshot; return 1; }
    N=$(wc -l <"$T/before/files")
}

step_broken_install() { install_product; }
step_broken_qml_errors() { check_qml; }

step_setup_first() {
    local began=$SECONDS
    setup || { fail setup-exit; return 1; }
    N=$((SECONDS - began))
    said "Island AI is switched on" || { fail no-success-line; return 1; }
    works q-first || { fail "does-not-answer:$(state_of .phase):$(state_of .trouble)"; return 1; }
}

step_setup_again() {
    ensure_on || { fail not-installed; return 1; }
    local began=$SECONDS
    setup || { fail setup-exit; return 1; }
    N=$((SECONDS - began))
    said "Island AI is switched on" || { fail no-success-line; return 1; }
    works q-again || { fail does-not-answer; return 1; }
}

step_setup_running_answer() {
    ensure_on || { fail not-installed; return 1; }
    new_chat && send "q-run [slow=90]" && wait_for 30 begun q-run || { fail not-started; return 1; }
    local pid
    pid=$(helper_pid)
    setup || { fail setup-exit; return 1; }
    said "An answer in progress" || { fail no-warning; return 1; }
    shell_back || { fail no-panel; return 1; }
    [[ $(helper_pid) != "$pid" ]] || { fail old-helper-runs; return 1; }
    [[ -z $(cli_pids) ]] || { fail old-cli-runs; return 1; }
    open_ready || { fail "not-ready:$(state_of .phase)"; return 1; }
    ui_soon click name=aiHeaderHistory || { fail no-history; return 1; }
    wait_for 10 rows_match q-run || { fail question-lost; return 1; }
    N=$(ui rows | jq '.rows | length')
    close_history
    works q-run2 || { fail does-not-answer; return 1; }
}

step_setup_masked() {
    ensure_on || { fail not-installed; return 1; }
    systemctl --user mask --runtime "$UNIT"
    local shown ok=1
    shown=$(shown_unit)
    note "setup.masked: systemctl show: $shown"
    setup
    N=$?
    ((N == 1)) && said "systemctl --user unmask --runtime $UNIT" || ok=0
    systemctl --user unmask --runtime "$UNIT"
    [[ $shown == *"LoadState=masked "* && $shown == *"UnitFileState=masked-runtime "* ]] || { fail unexpected-show; return 1; }
    ((ok)) || { fail mask-not-reported; return 1; }
    # Refused setup already restarted Plasma: wait before replacing the package again.
    shell_back || { fail no-panel-after-mask; return 1; }
    setup || { fail setup-after-unmask; return 1; }
    works q-unmask || { fail does-not-answer; return 1; }
}

shown_unit() { systemctl --user show -p LoadState -p FragmentPath -p UnitFileState "$UNIT" | tr '\n' ' '; }

# The folders the two cases below make, if they were not there before the setup.
drop_config_units() {
    grep -qx 'd .config/systemd/user' "$T/before/files" || rmdir "$HOME/.config/systemd/user" 2>/dev/null
    grep -qx 'd .config/systemd' "$T/before/files" || rmdir "$HOME/.config/systemd" 2>/dev/null
}

# A unit that setup cannot use, masked for good or another file in ~/.config: what
# systemd really answers, and that doing what setup then says helps.
step_setup_unit_elsewhere() {
    ensure_on || { fail not-installed; return 1; }
    local other=$HOME/.config/systemd/user/$UNIT shown ok=1
    systemctl --user mask "$UNIT" || { fail cannot-mask; return 1; }
    shown=$(shown_unit)
    note "setup.unit-elsewhere: masked for good: $shown"
    setup
    N=$?
    ((N == 1)) && said "To lift the mask: systemctl --user unmask $UNIT" || ok=0
    systemctl --user unmask "$UNIT"
    ((ok)) || { drop_config_units; fail mask-not-reported; return 1; }
    # Refused setup already restarted Plasma: wait before the next package replace.
    shell_back || { drop_config_units; fail no-panel-after-mask; return 1; }
    mkdir -p "${other%/*}"
    printf '[Service]\nExecStart=/usr/bin/true\n' >"$other"
    systemctl --user daemon-reload
    shown=$(shown_unit)
    note "setup.unit-elsewhere: a file in ~/.config: $shown"
    setup
    N=$?
    ((N == 1)) && said "Another file is used for $UNIT: $other" || ok=0
    rm -f -- "$other"
    systemctl --user daemon-reload
    drop_config_units
    ((ok)) || { fail other-file-not-reported; return 1; }
    shell_back || { fail no-panel-after-other; return 1; }
    setup || { fail setup-after; return 1; }
    works q-unit || { fail does-not-answer; return 1; }
}

# systemd refuses a start of plasmashell after StartLimitBurst of them within a
# minute, and a refused restart leaves no Plasma. Plain restarts use up that count
# and the command switches once: its restart is refused unless it clears the
# count. No build is in the way, so the speed of the machine matters little.
step_setup_toggle() {
    ensure_on || { fail not-installed; return 1; }
    local burst interval first began try i counted
    burst=$(systemctl --user show -p StartLimitBurst --value "$SHELL_UNIT")
    interval=$(systemctl --user show -p StartLimitIntervalUSec --value "$SHELL_UNIT")
    [[ $burst =~ ^[1-9]$ && $interval == 1min ]] || { fail "start-limit:$burst:$interval"; return 1; }
    # A restart of a Plasma that has just started may take long to stop: again then.
    for try in 1 2 3; do
        systemctl --user reset-failed "$SHELL_UNIT"
        first=$SECONDS began=$(date +%s)
        for ((i = 1; i <= burst; i++)); do
            systemctl --user restart "$SHELL_UNIT" && shell_back || { fail "plain-restart-$i"; return 1; }
        done
        ((SECONDS - first > 35)) || break
        note "setup.toggle: the plain restarts took $((SECONDS - first)) s, try $try"
        ((try < 3)) || { fail too-slow-to-prove; return 1; }
    done
    counted=$(journalctl --user -b --since "@$began" -u "$SHELL_UNIT" -o cat --no-pager | grep -c '^Started ')
    ((counted >= burst)) || { fail "only-$counted-starts-counted"; return 1; }
    remove_ai || { fail remove-exit; return 1; }
    N=$((SECONDS - first)) # the command's restart came within this after the first counted
    ((N < 58)) || { fail too-slow-to-prove; return 1; }
    ! said "That failed." || { fail plasma-restart-refused; return 1; }
    said "Restarting Plasma..." || { fail plasma-not-restarted; return 1; }
    shell_back || { fail no-plasma-or-driver; return 1; }
    ! has_tab || { fail tab-still-there; return 1; }
}

step_setup_installer() {
    ensure_on || { fail not-installed; return 1; }
    "$REPO/scripts/install.sh" island >"$SETUP_OUT" 2>&1
    N=$?
    cat "$SETUP_OUT"
    ((N == 0)) || { fail installer-exit; return 1; }
    said "Installed the AI tab into the Island again" || { fail tab-not-put-back; return 1; }
    has_tab || { fail no-tab-in-the-island; return 1; }
    plasma restart
    works q-inst || { fail does-not-answer; return 1; }
}

# Starts setup in a process group of its own, with Ctrl-C not ignored.
setup_group() { # command...; sets SETUP_PID
    env --default-signal=INT,QUIT setsid "$@" &
    SETUP_PID=$!
}
group_gone() { ! kill -0 -- "-$1" 2>/dev/null; }

# Interrupts a run at its first change of the installed widgets: kpackagetool6 is
# replacing the Island then.
interrupted_setup() { # signal, command...
    local signal=$1 watcher
    shift
    setup_group "$@"
    "$TRIAL" watch --signal "$signal" --group "$SETUP_PID" --timeout 180 "$DATA/plasma/plasmoids" &
    watcher=$!
    wait "$watcher" || { kill -KILL -- "-$SETUP_PID" 2>/dev/null; return 1; }
    wait "$SETUP_PID"
    SETUP_CODE=$?
    wait_for 30 group_gone "$SETUP_PID"
}

step_broken_ctrl_c() {
    ensure_on || { fail not-installed; return 1; }
    local before
    before=$(island_sum)
    interrupted_setup int bash -c 'exec "$1" --yes --no-restart >"$2" 2>&1' _ "$SETUP" "$SETUP_OUT" || { fail never-reached; return 1; }
    cat "$SETUP_OUT"
    N=$SETUP_CODE
    said "Interrupted." || { fail not-interrupted; return 1; }
    said "The previous files are back." || { fail not-put-back; return 1; }
    [[ $(island_sum) == "$before" ]] || { fail island-differs; return 1; }
    setup_on || { fail status-not-on; return 1; }
    [[ $(backups) == 0 ]] || { fail backup-left; return 1; }
    plasma restart
    works q-ctrlc || { fail does-not-answer; return 1; }
}

step_broken_tee() {
    ensure_on || { fail not-installed; return 1; }
    setup_group bash -c '"$1" --yes --no-restart 2>&1 | tee "$2"' _ "$SETUP" "$SETUP_OUT"
    wait "$SETUP_PID" || { fail through-tee-exit; return 1; }
    said "Island AI is switched on" || { fail through-tee-no-success; return 1; }
    local before
    before=$(island_sum)
    interrupted_setup int bash -c '"$1" --yes --no-restart 2>&1 | tee "$2"' _ "$SETUP" "$SETUP_OUT" || { fail never-reached; return 1; }
    nap 2 # setup may outlive the pipe by a moment
    [[ $(island_sum) == "$before" ]] || { fail island-differs; return 1; }
    setup_on || { fail status-not-on; return 1; }
    N=$(backups)
    ((N == 0)) || { fail backup-left; return 1; }
    plasma restart
    works q-tee || { fail does-not-answer; return 1; }
}

step_broken_kill_9() {
    ensure_on || { fail not-installed; return 1; }
    interrupted_setup kill bash -c 'exec "$1" --yes --no-restart >"$2" 2>&1' _ "$SETUP" "$SETUP_OUT" || { fail never-reached; return 1; }
    "$SETUP" --status >"$T/status.out" 2>&1
    note "broken.kill-9: status after: $(head -n 1 "$T/status.out")"
    setup || { fail setup-after; return 1; }
    note "broken.kill-9: put back from a saved copy: $(said 'put back from the saved copy' && echo yes || echo no)"
    N=$(backups)
    ((N == 0)) || { fail backup-left; return 1; }
    has_tab || { fail no-tab; return 1; }
    works q-kill9 || { fail does-not-answer; return 1; }
}

# Killed inside kpackagetool6, then the suite's installer, then --remove: the Island
# the installer put there stays, not the copy the killed run had saved.
step_broken_kill_then_install() {
    ensure_on || { fail not-installed; return 1; }
    : >"$UI/trial-mark" # in the saved copy, and in no Island the installer puts there
    interrupted_setup kill bash -c 'exec "$1" --yes --no-restart >"$2" 2>&1' _ "$SETUP" "$SETUP_OUT" || { fail never-reached; return 1; }
    marked_incomplete || { fail killed-outside-the-replacing; return 1; }
    "$REPO/scripts/install.sh" island >"$SETUP_OUT" 2>&1
    N=$?
    cat "$SETUP_OUT"
    ((N == 0)) || { fail installer-exit; return 1; }
    note "broken.kill-then-install: install.sh says: $(grep 'Island AI' "$SETUP_OUT" | tr '\n' ' ')"
    [[ ! -e $UI/trial-mark ]] || { fail installer-kept-old-files; return 1; }
    remove_ai || { fail remove-exit; return 1; }
    ! said "may be incomplete" || { fail said-incomplete; return 1; }
    [[ ! -e $UI/trial-mark ]] || { fail saved-copy-put-back; return 1; }
    plain_and_whole || return 1
    shell_back || { fail no-panel; return 1; }
    setup || { fail setup-after; return 1; }
    works q-killinst || { fail does-not-answer; return 1; }
}

# The end of the first boot: setup is stopped half way and the host cuts the power.
power_cut() {
    tidy
    ensure_on || { note "broken.power-off: not installed before the cut"; return 1; }
    setup_on && island_sum >"$T/sum.before-cut"
    sync
    setup_group bash -c 'exec "$1" --yes --no-restart >"$2" 2>&1' _ "$SETUP" "$T/setup.cut"
    "$TRIAL" watch --signal stop --group "$SETUP_PID" --timeout 180 "$DATA/plasma/plasmoids" ||
        { note "broken.power-off: the change was not seen"; return 1; }
    nap 2
    check_qml || { emit "ISLAND_STEP broken.qml-errors FAIL n=$N why=$WHY"; return 1; }
    ship journal.log session.log || return 1
    emit ISLAND_POWEROFF
    nap 600
}

# The second cut, right after setup has the new Island in place: the first thing it
# then does is to write the plain files anew. Nothing is synced but by setup.
power_cut_replaced() {
    tidy
    expect_absent_package # run alone, this is the repair of the first cut
    ensure_on || { note "broken.power-off-replaced: not installed before the cut"; return 1; }
    sync
    setup_group bash -c 'exec "$1" --yes --no-restart >"$2" 2>&1' _ "$SETUP" "$SETUP_OUT"
    "$TRIAL" watch --signal stop --group "$SETUP_PID" --timeout 180 "$STATE/plain" ||
        { note "broken.power-off-replaced: the change was not seen"; return 1; }
    nap 2
    note "broken.power-off-replaced: at the cut the Island is $(marked_incomplete && echo 'still marked incomplete' || echo 'in place')"
    check_qml || { emit "ISLAND_STEP broken.qml-errors FAIL n=$N why=$WHY"; return 1; }
    ship journal.log session.log || return 1
    emit ISLAND_POWEROFF
    nap 600
}

# A cut in the middle of the replacing leaves no package of the Island, and the
# Plasma that starts then says so until the repair. Its process is handed to the
# journal check, as a planned kill is. Called before the repair; a file of this boot.
expect_absent_package() {
    marked_incomplete && [[ ! -e $ISLAND/metadata.json ]] || return 0
    local pid
    pid=$(systemctl --user show -p MainPID --value "$SHELL_UNIT") && [[ $pid =~ ^[1-9][0-9]*$ ]] &&
        echo "$pid" >"$XDG_RUNTIME_DIR/trial-absent"
}

step_broken_power_off() {
    [[ -f $T/sum.before-cut ]] || { fail no-cut-before; return 1; }
    marked_incomplete || { fail cut-outside-the-replacing; return 1; }
    nap 5
    N=$(driver_there && echo 1 || echo 0) # an Island in the panel at the next start
    picture "$T/pictures/after-power-cut.png" && ship pictures/after-power-cut.png ||
        { fail no-cut-picture; return 1; }
    rm -f -- "$T/pictures/after-power-cut.png"
    "$SETUP" --status >"$T/status.out" 2>&1
    cat "$T/status.out"
    note "broken.power-off: status at the next start: $(head -n 1 "$T/status.out")"
    ship status.out
    ((N)) || expect_absent_package
    # --remove puts the saved copy back: it was on the disk before anything was touched.
    remove_ai || { fail "remove-after:$(tail -n 1 "$SETUP_OUT")"; return 1; }
    plain_and_whole || return 1
    shell_back || { fail no-panel; return 1; }
    setup || { fail "setup-after:$(tail -n 1 "$SETUP_OUT")"; return 1; }
    said "Island AI is switched on" || { fail no-success-line; return 1; }
    works q-cut || { fail does-not-answer; return 1; }
    rm -f -- "$T/sum.before-cut"
    local island=$N
    check_qml || return 1
    N=$island
}

# After the second cut. Nothing is run before the look at the files.
step_broken_power_off_replaced() {
    local empty
    [[ -f $ISLAND/metadata.json ]] || { fail no-island; return 1; }
    empty=$(find "$ISLAND" "$DATA/macos-plasma-suite/bin" -type f -empty)
    N=$(grep -c . <<<"$empty")
    ((N == 0)) || { note "empty files: $(tr '\n' ' ' <<<"$empty")"; fail empty-files; return 1; }
    has_tab || { fail no-tab; return 1; }
    "$SETUP" --status >"$T/status.out" 2>&1
    note "broken.power-off-replaced: status at the next start: $(head -n 1 "$T/status.out")"
    # prepare only waits for the driver: wait for the Island before setup replaces it.
    shell_back || { fail no-panel; return 1; }
    setup || { fail "setup-after:$(tail -n 1 "$SETUP_OUT")"; return 1; }
    said "Island AI is switched on" || { fail no-success-line; return 1; }
    works q-cut2 || { fail does-not-answer; return 1; }
    check_qml || return 1
    N=0
}

step_broken_disk_full() {
    ensure_on || { fail not-installed; return 1; }
    local before leave codes=
    before=$(island_sum)
    for leave in 0 3072; do
        fill_disk "$leave" || { fail could-not-fill; return 1; }
        setup
        local code=$?
        rm -f -- "$FILLER" "$FILLER".*
        codes=$codes$code
        note "broken.disk-full: $leave KiB free: exit $code: $(tail -n 3 "$SETUP_OUT" | tr '\n' ' ')"
        has_tab || { fail "no-tab-after-$leave"; return 1; }
        setup_on || { fail "status-not-on-after-$leave"; return 1; }
        ((code == 0)) || [[ $(island_sum) == "$before" ]] || { fail "island-differs-after-$leave"; return 1; }
        # A setup that succeeded (or reached offer_restart) restarted Plasma: wait before the next one.
        shell_back || { fail "no-panel-after-$leave"; return 1; }
    done
    N=$codes
    setup || { fail setup-with-room; return 1; }
    works q-room || { fail does-not-answer; return 1; }
}

step_setup_remove_open() {
    ensure_on || { fail not-installed; return 1; }
    works q-rm || { fail does-not-answer; return 1; }
    open_tab || { fail not-open; return 1; }
    remove_ai || { fail remove-exit; return 1; }
    said "Island AI is switched off." || { fail no-success-line; return 1; }
    shell_back || { fail no-panel; return 1; }
    ui open >/dev/null
    nap 3
    state_is '.tab == false and .activeTab != "ai"' || { fail tab-still-there; return 1; }
    ui close >/dev/null
    N=$({ helper_processes; cli_pids; } | grep -c .)
    ((N == 0)) || { fail processes-left; return 1; }
}

# Against what there was before the setup: nothing but the conversations is new.
step_setup_after_remove() {
    ensure_off || { fail not-removed; return 1; }
    nap 3
    snapshot "$T/after" || { fail snapshot-failed; return 1; }
    [[ -s $T/before/files && -s $T/before/sums && -s $T/after/files && -s $T/after/sums ]] ||
        { fail no-snapshots; return 1; }
    local extra missing changed
    extra=$(LC_ALL=C comm -13 "$T/before/files" "$T/after/files" |
        grep -vE '^[df] \.local/state/island-ai(/history(/.*)?)?$|^d \.local/share/(macos-plasma-suite|systemd|systemd/user|dbus-1|dbus-1/services)$')
    missing=$(LC_ALL=C comm -23 "$T/before/files" "$T/after/files")
    changed=$(diff "$T/before/sums" "$T/after/sums" | grep -c '^>')
    printf '%s\n' "extra:" "$extra" "missing:" "$missing" "changed island files: $changed" >"$T/after/difference"
    ship before after
    N=$(grep -c . <<<"$extra")
    ((N == 0)) || { fail "left:${extra%%$'\n'*}"; return 1; }
    [[ -z $missing ]] || { fail "gone:${missing%%$'\n'*}"; return 1; }
    ((changed == 0)) && cmp -s "$T/before/sums" "$T/after/sums" || { fail island-files-differ; return 1; }
    [[ ! -s $T/after/bus ]] || { fail name-still-activatable; return 1; }
    [[ ! -s $T/after/units ]] || { fail unit-still-listed; return 1; }
    [[ ! -s $T/after/processes ]] || { fail processes-left; return 1; }
}

# The command from a text console: island-console.service is a login of its own
# (console.sh). Nothing of this session is handed to it.
step_setup_text_console() {
    ensure_on || { fail not-installed; return 1; }
    rm -f -- "$T"/console.{login,out,status}
    systemctl --user stop "$SHELL_UNIT" # the text console has no panel
    sudo systemctl start island-console.service
    plasma start
    if [[ ! -s $T/console.login ]]; then
        sudo journalctl -b -u island-console.service -n 40 -o cat --no-pager
        fail no-login
        return 1
    fi
    cat "$T/console.login"
    cp -- "$T/console.out" "$SETUP_OUT"
    cat "$SETUP_OUT"
    [[ -s $T/console.status ]] || { fail no-end; return 1; }
    N=$(<"$T/console.status")
    ((N == 0)) || { fail remove-exit; return 1; }
    said "Island AI is switched off." || { fail no-success-line; return 1; }
    shell_back || { fail no-panel; return 1; }
    ! has_tab || { fail tab-still-there; return 1; }
    [[ -z $(helper_processes) ]] || { fail helper-left; return 1; }
    ! activatable || { fail name-still-activatable; return 1; }
}

step_setup_reinstall() {
    ensure_off || { fail not-removed; return 1; }
    [[ -d $STATE/history ]] || { fail no-old-conversations; return 1; }
    setup || { fail setup-exit; return 1; }
    shell_back || { fail no-panel; return 1; }
    open_ready || { fail "not-ready:$(state_of .phase):$(state_of .trouble)"; return 1; }
    ui_soon click name=aiHeaderHistory || { fail no-history; return 1; }
    wait_for 10 rows_match q- || { fail old-conversations-not-listed; return 1; }
    N=$(ui rows | jq '.rows | length')
    close_history
    works q-back || { fail does-not-answer; return 1; }
}
step_setup_qml_errors() {
    # A new login selected alone still needs a product on the first boot.
    if [[ ${GROUP:-} == setup && ( -z ${STEPS:-} || " $STEPS " == *" new-login "* ) ]]; then
        ensure_on || { fail no-product-for-login; return 1; }
    fi
    check_qml
}

step_setup_new_login() {
    local journal
    journal=$(journalctl --user -b -o cat --no-pager) || { fail no-journal; return 1; }
    [[ -n $journal && -z $(helper_processes) ]] && run_gone &&
        ! grep -Eq 'Start(ing|ed) macos-island-ai\.service' <<<"$journal" ||
        { fail process-before-login-use; return 1; }
    new_chat && send q-login && answered q-login 45 && helper_runs || { fail first-use; return 1; }
    check_qml
}

old_question() { grep -Fq -- "$1" "$STATE"/history/*/chats/*.jsonl; }
removed() {
    [[ ! -e $STATE/installed && ! -e $STATE/cli && ! -e $DATA/systemd/user/$UNIT &&
        ! -e $DATA/dbus-1/services/$BUS.service && ! -e $DATA/macos-plasma-suite/bin/island-ai &&
        -z $(helper_processes) && -z $(cli_pids) ]] && ! has_tab && ! activatable
}

step_setup_delete_history() {
    ensure_on && works q-delete && old_question q-delete || { fail no-history; return 1; }
    timeout 300 "$SETUP" --remove --no-restart --delete-history <<<no >"$SETUP_OUT" 2>&1 &&
        said "Delete all conversations in $STATE/history? This cannot be undone. [y/N]" &&
        removed && old_question q-delete || { fail no-did-not-keep; return 1; }
    setup --no-restart && old_question q-delete || { fail no-history-after-setup; return 1; }
    setup --remove --delete-history --no-restart </dev/null && ! said "Delete all conversations" &&
        removed && [[ ! -e $STATE/history ]] || { fail yes-did-not-delete; return 1; }
}

step_setup_uninstall() {
    ensure_on && works q-uninstall && old_question q-uninstall || { fail no-history; return 1; }
    timeout 300 "$REPO/scripts/uninstall.sh" island && [[ ! -e $ISLAND ]] &&
        removed && old_question q-uninstall || { fail uninstall; return 1; }
    "$REPO/scripts/install.sh" island && setup && works q-restored || { fail restore; return 1; }
}
