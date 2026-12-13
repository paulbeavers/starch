#!/usr/bin/env bash
# mkarchiso runs this in the chroot after everything is installed, then deletes
# it. Only the aarch64 kernel's name may fail the build; the worst the rest can
# cause is a slower boot or NetworkManager started by hand.
set -u

# NetworkManager rather than releng's iwd and networkd, for nmtui. Through
# systemctl, not symlinks, because the unit has Alias= and Also= lines.
systemctl enable --no-reload NetworkManager.service \
    || echo "  could not enable NetworkManager"
systemctl disable --no-reload iwd.service systemd-networkd.service \
                              systemd-networkd.socket >/dev/null 2>&1 || true
# Enabling NetworkManager enables this too, and it holds the boot for a network
# the install does not need. So it comes after.
systemctl disable --no-reload NetworkManager-wait-online.service >/dev/null 2>&1 || true

# systemd's preset enables getty@tty1, which conflicts with kmsconvt@tty1.
rm -f /etc/systemd/system/getty.target.wants/getty@tty1.service

# resolv.conf is a symlink to resolved's stub, and NetworkManager will not
# write through it: without this there is an address and no name resolution.
install -d /etc/NetworkManager/conf.d
printf '[main]\ndns=systemd-resolved\n' \
    > /etc/NetworkManager/conf.d/dns-systemd-resolved.conf

# linux-aarch64 installs /boot/Image; releng's boot entries and mkarchiso both
# want vmlinuz-linux. Without this mkarchiso fails later and gives no reason.
if [ -f /boot/Image ] && [ ! -e /boot/vmlinuz-linux ]; then
    mv /boot/Image /boot/vmlinuz-linux || { echo "  could not rename /boot/Image"; exit 1; }
fi

# ldconfig.service runs at every boot of an image without these stamps, and
# takes most of a minute through the squashfs.
ldconfig || echo "  ldconfig failed; the first boot will rebuild the cache"
/usr/lib/systemd/systemd-update-done || echo "  could not write the .updated stamps"
exit 0
