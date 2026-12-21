#!/bin/sh
# Sourced only by the disposable KVM initramfs.
if [ -e /etc/initrd-release ] && [ -d /fixture ] && [ -d /sysroot/etc/xdg ]; then
    cp -r /fixture /run/island
    mkdir -p /run/systemd/user/plasma-workspace.target.wants /run/systemd/system/multi-user.target.wants
    cat >/run/systemd/system/island-net.service <<'UNIT'
[Unit]
ConditionVirtualization=kvm
ConditionKernelCommandLine=island.interactive=1
Before=NetworkManager.service display-manager.service
After=systemd-udev-trigger.service
[Service]
Type=oneshot
ExecStart=/usr/bin/bash /run/island/network.sh
UNIT
    ln -s ../island-net.service /run/systemd/system/multi-user.target.wants/island-net.service
    cat >/run/systemd/user/island-trial.service <<'UNIT'
[Unit]
ConditionVirtualization=kvm
ConditionKernelCommandLine=island.interactive=1
After=plasma-plasmashell.service
[Service]
ExecStart=/usr/bin/konsole --separate --hold -e /usr/bin/bash /run/island/session.sh
StandardOutput=null
StandardError=null
UNIT
    ln -s ../island-trial.service /run/systemd/user/plasma-workspace.target.wants/island-trial.service
    echo 'ISLAND_TRIAL hook' >/dev/ttyS0
fi
