#!/usr/bin/env bash
# What the user types on a text console, for the step setup.text-console: run by
# island-console.service (pre-pivot.sh) in a login of its own on tty6, with no
# display and no session bus address. It leaves console.login when the login is
# one (the user's systemd answers), then what setup said and its exit.
[[ $EUID == 1000 && $0 == /run/island/console.sh ]] || exit 1
grep -qw island.installed=1 /proc/cmdline || exit 1

unset DISPLAY WAYLAND_DISPLAY DBUS_SESSION_BUS_ADDRESS
T=$HOME/island-trial
systemctl --user show-environment >/dev/null || exit 1
echo "XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-} XDG_SESSION_TYPE=${XDG_SESSION_TYPE:-}" >"$T/console.login"
timeout 240 "$HOME/macos-plasma-suite/scripts/setup-island-ai.sh" --remove --yes >"$T/console.out" 2>&1
echo $? >"$T/console.status"
