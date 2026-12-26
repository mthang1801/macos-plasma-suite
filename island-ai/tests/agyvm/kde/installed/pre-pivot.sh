#!/bin/sh
# Added to the initrd of the interactive run: carries the fixture into the guest
# and writes the two units that start the trial.
if [ -e /etc/initrd-release ] && [ -d /fixture ] && [ -d /sysroot/etc/xdg ]; then
    cp -r /fixture /run/island
    mkdir -p /run/systemd/system/multi-user.target.wants /run/systemd/user/plasma-workspace.target.wants
    cat >/run/systemd/system/island-root.service <<'UNIT'
[Unit]
Description=Trial of the installed Island AI: what root prepares
ConditionVirtualization=kvm
ConditionKernelCommandLine=island.installed=1
Before=display-manager.service sddm.service
[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/bin/bash /run/island/root.sh
[Install]
WantedBy=multi-user.target
UNIT
    ln -s ../island-root.service /run/systemd/system/multi-user.target.wants/island-root.service
    cat >/run/systemd/system/island-console.service <<'UNIT'
[Unit]
Description=Trial of the installed Island AI: a login on a text console
ConditionVirtualization=kvm
ConditionKernelCommandLine=island.installed=1
[Service]
Type=oneshot
User=liveuser
PAMName=login
TTYPath=/dev/tty6
Environment=XDG_SESSION_TYPE=tty
ExecStart=/usr/bin/bash -l /run/island/console.sh
TimeoutStartSec=300
UNIT
    cat >/run/systemd/user/island-trial.service <<'UNIT'
[Unit]
Description=Trial of the installed Island AI: the steps
ConditionVirtualization=kvm
ConditionKernelCommandLine=island.installed=1
After=plasma-plasmashell.service
[Service]
ExecStart=/usr/bin/bash /run/island/session.sh
UNIT
    ln -s ../island-trial.service /run/systemd/user/plasma-workspace.target.wants/island-trial.service
    echo "ISLAND_NOTE hook: fixture in place" >/dev/ttyS0
fi
