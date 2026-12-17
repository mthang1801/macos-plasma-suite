#!/bin/bash
# Only run by the temporary live guest's oneshot. No host disks are attached.
set -euo pipefail
[[ $EUID == 0 && $0 == /run/island-install.sh && $(systemd-detect-virt --vm) == kvm ]]
grep -qw 'island.prepare=43' /proc/cmdline
trap 'echo "ISLAND_BUILD failed $LINENO" || :; systemctl --no-block poweroff' ERR
echo 'ISLAND_BUILD mounting'
mkdir /run/packages
mount -o ro LABEL=ISLAND_RPMS /run/packages
mount LABEL=ISLAND43 /mnt
[[ -f /run/packages/manifest && ! -e /mnt/usr ]]
echo 'ISLAND_BUILD packages'
# LiveOS uses /run for its temporary overlay. Bound the guest scratch space.
mount -o remount,size=4G /run
df -h /run /
export COLUMNS=512
rpm --import /etc/pki/rpm-gpg/RPM-GPG-KEY-fedora-43-primary
dnf5 -y --releasever=43 --disable-repo='*' --setopt=install_weak_deps=False \
    --setopt=localpkg_gpgcheck=True install /run/packages/*.rpm > /run/island-dnf.log
rpm -q plasma-workspace plasma-desktop kwin qt6-qtdeclarative
if ! grep -q '^liveuser:' /etc/passwd; then
    useradd -m liveuser
fi
passwd -d liveuser
echo 'ISLAND_BUILD copying'
for tree in /*; do
    case $tree in
        /proc|/sys|/run|/dev|/mnt|/tmp) mkdir -p "/mnt$tree" ;;
        *) echo "ISLAND_BUILD copy ${tree#/}"; cp -ax "$tree" /mnt/ ;;
    esac
done
chmod 1777 /mnt/tmp
echo 'ISLAND_BUILD login'
rpm --root /mnt -q plasma-workspace plasma-desktop kwin qt6-qtdeclarative
printf '[Autologin]\nUser=liveuser\nSession=plasma.desktop\n' > /mnt/etc/sddm.conf
printf 'LABEL=ISLAND43 / ext4 defaults 0 1\n' > /mnt/etc/fstab
# Label the filesystem root as well as paths created after the copy.
setfiles -F -r /mnt /mnt/etc/selinux/targeted/contexts/files/file_contexts /mnt
sync
umount /mnt
echo 'ISLAND_BUILD ready'
systemctl --no-block poweroff
