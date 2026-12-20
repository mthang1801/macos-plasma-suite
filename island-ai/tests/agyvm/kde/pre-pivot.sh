#!/bin/sh
# Sourced only by dracut inside the disposable Live VM.
if [ -e /etc/initrd-release ] && [ -d /fixture ] && [ -d /sysroot/etc/xdg ]; then
    cp -r /fixture /run/island
    mkdir -p /run/systemd/user/plasma-workspace.target.wants
    cat >/run/systemd/user/island-auth.service <<'UNIT'
[Unit]
After=plasma-plasmashell.service
ConditionVirtualization=kvm
[Service]
ExecStart=/usr/bin/konsole --separate --hold --fullscreen -e /usr/bin/bash /run/island/session.sh
StandardOutput=null
StandardError=null
UNIT
    ln -s ../island-auth.service /run/systemd/user/plasma-workspace.target.wants/island-auth.service
    mkdir -p /run/systemd/system/multi-user.target.wants
    cat >/run/systemd/system/island-ports.service <<'UNIT'
[Unit]
ConditionVirtualization=kvm
Before=display-manager.service
After=systemd-udev-trigger.service
[Service]
Type=oneshot
ExecStart=/usr/bin/bash /run/island/ports.sh
UNIT
    ln -s ../island-ports.service /run/systemd/system/multi-user.target.wants/island-ports.service
    echo 'ISLAND_ACP kde=hook' >/dev/ttyS0
fi
