#!/usr/bin/env bash
# Sandboxed verification tests for scripts/setup-all.sh and install-suite.sh --full / --with-island-ai.
set -uo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$TEST_DIR/.." && pwd)"

BASE="$(mktemp -d "${TMPDIR:-/tmp}/test-setup-all.XXXXXX")" || exit 1
trap 'rm -rf "$BASE"' EXIT

passed=0
failed=0

run_test() {
    local name="$1"
    if ( "$name" ); then
        echo "PASS  $name"
        passed=$((passed + 1))
    else
        echo "FAIL  $name" >&2
        failed=$((failed + 1))
    fi
}

make_env() {
    local t="$BASE/$1"
    mkdir -p "$t/home" "$t/tools" "$t/log" "$t/repo/island-ai" "$t/repo/public"
    local tools=(awk basename bash cat chmod cmp cp cut date dirname env expr false find grep head id install
        ln ls mkdir mktemp mv printf readlink realpath rm rmdir sed seq sh sha256sum sleep sort stat tail
        tee test touch tr true uname uniq wc xargs python3)
    local tool p
    for tool in "${tools[@]}"; do
        p="$(type -P "$tool" 2>/dev/null)" && ln -sf "$p" "$t/tools/$tool"
    done
    cp -a "$REPO_ROOT/scripts" "$t/repo/scripts"
    printf 'module example.com/island-ai\n' > "$t/repo/island-ai/go.mod"

    # Minimal stubs so nothing touches the host system or Plasma.
    for stub in unzip kwriteconfig6 kpackagetool6 jq qdbus cargo go agy spectacle wl-copy notify-send; do
        cat > "$t/tools/$stub" <<EOF
#!/usr/bin/env bash
printf '%s %s\n' "$stub" "\$*" >> "$t/log/calls"
exit 0
EOF
        chmod +x "$t/tools/$stub"
    done
    # qdbus returns non-zero on Peer.Ping so Plasma is treated as headless in sandbox
    cat > "$t/tools/qdbus" <<EOF
#!/usr/bin/env bash
printf 'qdbus %s\n' "\$*" >> "$t/log/calls"
exit 1
EOF
    chmod +x "$t/tools/qdbus"
    # systemctl stub reports active user env
    cat > "$t/tools/systemctl" <<EOF
#!/usr/bin/env bash
printf 'systemctl %s\n' "\$*" >> "$t/log/calls"
exit 0
EOF
    chmod +x "$t/tools/systemctl"
    # Stub setup-island-ai.sh to record invocations without building real Go binaries
    cat > "$t/repo/scripts/setup-island-ai.sh" <<EOF
#!/usr/bin/env bash
printf 'setup-island-ai.sh %s\n' "\$*" >> "$t/log/calls"
exit 0
EOF
    chmod +x "$t/repo/scripts/setup-island-ai.sh"
    # Stub install.sh and setup-macos-theme.sh for fast isolated dry/apply tests
    cat > "$t/repo/scripts/install.sh" <<EOF
#!/usr/bin/env bash
printf 'install.sh %s\n' "\$*" >> "$t/log/calls"
echo "Done!"
EOF
    chmod +x "$t/repo/scripts/install.sh"
    cat > "$t/repo/scripts/setup-macos-theme.sh" <<EOF
#!/usr/bin/env bash
printf 'setup-macos-theme.sh %s\n' "\$*" >> "$t/log/calls"
exit 0
EOF
    chmod +x "$t/repo/scripts/setup-macos-theme.sh"

    echo "$t"
}

test_help_output() {
    local out
    out="$("$REPO_ROOT/scripts/setup-all.sh" --help 2>&1)" || return 1
    grep -q 'One-command full installation' <<< "$out" || return 1
    grep -q 'Vietnamese Lunar Calendar' <<< "$out" || return 1
    grep -q 'Island AI' <<< "$out" || return 1
    out="$("$REPO_ROOT/scripts/install-suite.sh" --help 2>&1)" || return 1
    grep -q -- '--full, --all' <<< "$out" || return 1
    grep -q -- '--with-island-ai' <<< "$out" || return 1
}

test_setup_all_dry_run_no_mutations() {
    local t out
    t="$(make_env dry)"
    out="$(env -i HOME="$t/home" PATH="$t/tools" XDG_RUNTIME_DIR="$t/home" "$t/repo/scripts/setup-all.sh" --dry-run 2>&1)" || {
        echo "$out" >&2
        return 1
    }
    grep -q '\[DRY-RUN\] Would enable 6th Island AI tab' <<< "$out" || { echo "$out" >&2; return 1; }
    grep -q '\[DRY-RUN\] Would download Go modules' <<< "$out" || { echo "$out" >&2; return 1; }
    grep -q 'Vietnamese Lunar Calendar' <<< "$out" || { echo "$out" >&2; return 1; }
    grep -qi 'warn' <<< "$out" && { echo "Unexpected warn in dry-run: $out" >&2; return 1; }
    # Nothing created in HOME during dry-run
    [[ -z "$(find "$t/home" -mindepth 1)" ]] || { echo "Dry-run modified HOME" >&2; return 1; }
}

test_full_runs_island_ai_with_no_restart() {
    local t out
    t="$(make_env full)"
    out="$(env -i HOME="$t/home" PATH="$t/tools" XDG_RUNTIME_DIR="$t/home" \
        "$t/repo/scripts/install-suite.sh" --full --skip-packages --skip-topbar --skip-dock --skip-glass-sync --skip-continuity --skip-agent --no-restart 2>&1)" || {
        echo "$out" >&2
        return 1
    }
    grep -q '^go -C .*/island-ai mod download$' "$t/log/calls" || { cat "$t/log/calls" >&2; return 1; }
    grep -q '^setup-island-ai.sh --yes --no-restart$' "$t/log/calls" || { cat "$t/log/calls" >&2; return 1; }
    ! grep -q 'systemctl --user restart plasma-plasmashell' "$t/log/calls" || { cat "$t/log/calls" >&2; return 1; }
}

test_skip_island_ai_override() {
    local t out
    t="$(make_env skip_ai)"
    out="$(env -i HOME="$t/home" PATH="$t/tools" XDG_RUNTIME_DIR="$t/home" \
        "$t/repo/scripts/setup-all.sh" --skip-packages --skip-island-ai --skip-topbar --skip-dock --skip-glass-sync --skip-continuity --skip-agent --no-restart 2>&1)" || {
        echo "$out" >&2
        return 1
    }
    ! grep -q 'setup-island-ai.sh' "$t/log/calls" || { cat "$t/log/calls" >&2; return 1; }
}

test_missing_agy_graceful_skip() {
    local t out
    t="$(make_env no_agy)"
    rm -f "$t/tools/agy"
    out="$(env -i HOME="$t/home" PATH="$t/tools" XDG_RUNTIME_DIR="$t/home" \
        "$t/repo/scripts/setup-all.sh" --skip-packages --skip-topbar --skip-dock --skip-glass-sync --skip-continuity --skip-agent --no-restart 2>&1)" || {
        echo "$out" >&2
        return 1
    }
    grep -q 'Skipped Island AI: Antigravity CLI' <<< "$out" || { echo "$out" >&2; return 1; }
    ! grep -q 'setup-island-ai.sh' "$t/log/calls" || { cat "$t/log/calls" >&2; return 1; }
}

test_fedora_42_to_45_compat() {
    local ver t out
    for ver in 42 43 44 45; do
        t="$(make_env "fc${ver}")"
        rm -f "$t/tools/qdbus"
        # Simulate clean Fedora KDE 42-45 where only qdbus-qt6 (not Qt4 qdbus) is present
        cat > "$t/tools/qdbus-qt6" <<EOF
#!/usr/bin/env bash
exit 1
EOF
        chmod +x "$t/tools/qdbus-qt6"
        # Simulate dnf + rpm reporting Fedora $ver with darkly and qt6-qttools not yet installed
        cat > "$t/tools/dnf" <<EOF
#!/usr/bin/env bash
exit 0
EOF
        chmod +x "$t/tools/dnf"
        cat > "$t/tools/rpm" <<EOF
#!/usr/bin/env bash
if [[ "\${1:-}" == "-E" ]]; then
    echo "$ver"
    exit 0
fi
exit 1
EOF
        chmod +x "$t/tools/rpm"
        touch "$t/repo/public/darkly-0.5.21.fc42.x86_64.rpm"
        out="$(env -i HOME="$t/home" PATH="$t/tools" XDG_RUNTIME_DIR="$t/home" \
            "$t/repo/scripts/setup-all.sh" --dry-run 2>&1)" || {
            echo "Fedora $ver failed: $out" >&2
            return 1
        }
        grep -q "dnf · Fedora $ver " <<< "$out" || { echo "Missing Fedora $ver label: $out" >&2; return 1; }
        grep -q 'qt6-qttools' <<< "$out" || { echo "Fedora $ver missing qt6-qttools: $out" >&2; return 1; }
        ! grep -q 'qt5-qttools' <<< "$out" || { echo "Fedora $ver unexpectedly requested qt5-qttools: $out" >&2; return 1; }
        if [[ "$ver" == "42" && "$(uname -m)" == "x86_64" ]]; then
            grep -q 'darkly-0.5.21.fc42.x86_64.rpm' <<< "$out" || { echo "Fedora 42 should use bundled fc42 RPM: $out" >&2; return 1; }
        else
            grep -q "COPR deltacopy/darkly" <<< "$out" || { echo "Fedora $ver should use COPR deltacopy/darkly: $out" >&2; return 1; }
            ! grep -q 'darkly-0.5.21.fc42.x86_64.rpm' <<< "$out" || { echo "Fedora $ver must not install cross-ABI fc42 RPM: $out" >&2; return 1; }
        fi
        if grep -qi 'warn' <<< "$out"; then
            echo "Fedora $ver dry-run warned: $out" >&2
            return 1
        fi
    done
    return 0
}

run_test test_help_output
run_test test_setup_all_dry_run_no_mutations
run_test test_full_runs_island_ai_with_no_restart
run_test test_skip_island_ai_override
run_test test_missing_agy_graceful_skip
run_test test_fedora_42_to_45_compat

echo "Result: $passed passed, $failed failed"
[[ "$failed" -eq 0 ]]
