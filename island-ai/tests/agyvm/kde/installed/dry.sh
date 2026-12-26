#!/usr/bin/env bash
# Runs inside bwrap (selftest.sh): every step of one group with stand-ins for all
# tools, which fail. Each step must still print exactly one line and no step may
# end the run or call something that is not there.
set -o pipefail
here=$1 group=$2 stage=$3
[[ $HOME == /home/dry && ! -e /run/user ]] || { echo "not in the dry sandbox" >&2; exit 1; }

mkdir -p "$HOME/bin" "$HOME/island-trial" "$HOME/macos-plasma-suite/scripts" "$HOME/macos-plasma-suite/island-ai/ui" /run/island
cp "$here/steps.list" "$here/journal.awk" /run/island/
printf 'AgentPanel.qml\nTrialChat.qml\n' >"$HOME/macos-plasma-suite/island-ai/ui/files.txt"
stub() { printf '#!/bin/bash\n%s\n' "$2" >"$1"; chmod +x "$1"; }
for tool in systemctl busctl journalctl sudo pgrep pkill kpackagetool6 spectacle kscreen-doctor kwriteconfig6 kreadconfig6 \
    fallocate dd rtcwake systemd-run; do
    stub "$HOME/bin/$tool" 'exit 1'
done
stub "$HOME/bin/df" 'printf "Avail\n999999\n"'
stub "$HOME/bin/setsid" 'exit 1'
stub "$HOME/bin/trial" 'exit 1'
stub "$HOME/macos-plasma-suite/scripts/setup-island-ai.sh" 'exit 1'
stub "$HOME/macos-plasma-suite/scripts/install.sh" 'exit 1'
export PATH=$HOME/bin:$PATH USER=dry XDG_RUNTIME_DIR=/run/dry

export CONSOLE=$HOME/console ART=/dev/null TRIAL=$HOME/bin/trial WAIT_LIMIT=0 NAP=0
export R=/run/island
for part in lib steps-life steps-desktop steps-setup steps-numbers; do
    # shellcheck source=/dev/null
    . "$here/$part.sh"
done
: >"$CONSOLE"
CYCLES=3 run_group "$group" "$stage"
cat "$CONSOLE"
grep -E 'command not found|unbound variable|syntax error' "$T/session.log" | sort -u | sed 's/^/DRY_TROUBLE /'
echo DRY_END
