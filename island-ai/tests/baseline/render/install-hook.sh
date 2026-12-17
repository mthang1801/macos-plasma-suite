#!/bin/sh
if [ -e /etc/initrd-release ] && [ -e /island-install.sh ]; then
    cp /island-install.sh /run/
    mkdir -p /run/systemd/system/multi-user.target.wants
    cat > /run/systemd/system/island-install.service <<'UNIT'
[Unit]
ConditionVirtualization=kvm
ConditionKernelCommandLine=island.prepare=43
Wants=livesys.service livesys-late.service
After=livesys.service livesys-late.service
[Service]
Type=oneshot
TimeoutStartSec=600
ExecStart=/usr/bin/bash /run/island-install.sh
StandardOutput=append:/dev/ttyS0
StandardError=inherit
UNIT
    ln -s ../island-install.service /run/systemd/system/multi-user.target.wants/island-install.service
fi
