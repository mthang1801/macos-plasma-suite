#!/bin/sh
# Sourced by dracut. Keep everything in the live guest's volatile /run.
if [ -e /etc/initrd-release ] && [ -d /fixture ] && [ -d /sysroot/etc/xdg ]; then
    echo 'ISLAND_STAGE pre-pivot' >/dev/ttyS0
    cp -r /fixture /run/island
    if [ -e /fixture/swap ]; then
        mkdir -p /run/systemd/system/swap.target.wants
        cat > /run/systemd/system/dev-vda.swap <<'SWAP'
[Unit]
ConditionVirtualization=kvm
ConditionKernelCommandLine=island.test=1
[Swap]
What=/dev/vda
Priority=150
SWAP
        ln -s ../dev-vda.swap /run/systemd/system/swap.target.wants/dev-vda.swap
    fi
    units=/run/systemd/user
    mkdir -p "$units/plasma-workspace.target.wants" "$units/plasma-plasmashell.service.d"
    printf '[Service]\nEnvironment=MACOS_GLASS_SANDBOX=1\n' > "$units/plasma-plasmashell.service.d/island.conf"
    if [ -d /fixture/Island/Probe ]; then
        echo 'Environment=QML_IMPORT_PATH=/run/island' >> "$units/plasma-plasmashell.service.d/island.conf"
    fi
    if [ -e /fixture/software ]; then
        echo 'Environment=QT_QUICK_BACKEND=software' >> "$units/plasma-plasmashell.service.d/island.conf"
    fi
    cat > "$units/island-test.service" <<'UNIT'
[Unit]
After=plasma-plasmashell.service
[Service]
Environment=MACOS_GLASS_SANDBOX=1
ExecStart=/usr/bin/bash /run/island/session.sh
UNIT
    ln -s ../island-test.service "$units/plasma-workspace.target.wants/island-test.service"
    unset units
fi
