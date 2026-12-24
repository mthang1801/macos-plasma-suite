#!/usr/bin/env bash
# Tests of scripts/setup-iphone-le.sh and its call from scripts/setup-continuity.sh.
# A pretended sudo and systemctl note what they are asked: nothing outside a temporary folder changes.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SETUP="$ROOT/scripts/setup-iphone-le.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin"
fails=0

cat > "$TMP/bin/sudo" <<'F'
#!/usr/bin/env bash
[[ -n "${FAKE_NO_SUDO:-}" ]] && exit 1
[[ "$*" == "-n true" ]] && exit 0
echo "$*" >> "$FAKE_SUDO"
[[ "$1" == "install" ]] && cp "${@: -2:1}" "$FAKE_ROOT/$(basename "${@: -1}")"
exit 0
F
cat > "$TMP/bin/systemctl" <<'F'
#!/usr/bin/env bash
[[ "$*" == "is-enabled --quiet macos-iphone-le.service" && -n "${FAKE_ENABLED:-}" ]] && exit 0
exit 1
F
chmod +x "$TMP/bin/"*

check() { local name="$1"; shift; if "$@"; then echo "PASS $name"; else echo "FAIL $name"; fails=$((fails + 1)); fi; }
fresh() { export FAKE_SUDO="$TMP/sudo" FAKE_ROOT="$TMP/root"; rm -rf "$FAKE_ROOT"; mkdir -p "$FAKE_ROOT"; : > "$FAKE_SUDO"; unset FAKE_NO_SUDO FAKE_ENABLED; }
setup() { PATH="$TMP/bin:$PATH" SUITE_HELPER_FILE="$TMP/root/iphone-le-only" SUITE_UNIT_FILE="$TMP/root/macos-iphone-le.service" "$SETUP" "$@" > "$TMP/out" 2>&1 < /dev/null; rc=$?; }
asked() { grep -qE -- "$1" "$FAKE_SUDO"; }
says() { grep -q -- "$1" "$TMP/out"; }
unit() { grep -qx -- "$1" "$FAKE_ROOT/macos-iphone-le.service"; }

fresh; setup --install --dry-run
check "a dry run succeeds" [ "$rc" -eq 0 ]
check "a dry run asks root for nothing" [ ! -s "$FAKE_SUDO" ]

fresh; setup --install
check "installs" [ "$rc" -eq 0 ]
check "the helper belongs to root" asked "^install .*-o root -g root -m 755 .*iphone-le-only$"
check "the unit follows each start of Bluetooth" unit "PartOf=bluetooth.service"
check "the unit is started with Bluetooth" unit "WantedBy=bluetooth.service"
check "the unit does not hold up the start of the machine" unit "Type=exec"
check "the unit is enabled and run now" asked "^systemctl enable macos-iphone-le.service$"
check "it is run now" asked "^systemctl restart macos-iphone-le.service$"
check "it tells what is given up" says "sound"

export FAKE_ENABLED=1; : > "$FAKE_SUDO"; setup --install
check "a second install needs no root" [ "$rc $(wc -c < "$FAKE_SUDO")" = "0 0" ]

fresh; export FAKE_NO_SUDO=1; setup --install
check "without root it fails" [ "$rc" -eq 1 ]
check "and gives the command to run" says "setup-iphone-le.sh --install"

fresh; setup --install; : > "$FAKE_SUDO"; setup --uninstall
check "uninstall lets the iPhone call in again" asked "iphone-le-only --undo$"
check "uninstall takes the unit away" asked "^rm -f .*macos-iphone-le.service"

fresh; setup --uninstall
check "nothing installed: uninstall needs no root" [ "$rc $(wc -c < "$FAKE_SUDO")" = "0 0" ]

"$ROOT/scripts/setup-continuity.sh" --install --dry-run > "$TMP/out" 2>&1
check "the phone setup includes it" says "macos-iphone-le.service"
"$ROOT/scripts/setup-continuity.sh" --install --dry-run --no-iphone-le > "$TMP/out" 2>&1
check "--no-iphone-le leaves it out" bash -c "! grep -q 'macos-iphone-le.service' '$TMP/out' && grep -q 'macos-continuity.service' '$TMP/out'"

echo; [ "$fails" -eq 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }
