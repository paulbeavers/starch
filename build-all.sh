#!/usr/bin/env bash
# Build everything, from a fresh clone to a bootable ISO.
#
#     git clone --recurse-submodules https://github.com/paulbeavers/starch.git
#     cd starch
#     ./build-all.sh
#
# There are two builds and the order between them matters. The AUR packages
# have to exist before build.sh can put them in the medium's offline
# repository, and it refuses to start without them.
#
# No options. The two scripts underneath have their own if you need them:
# ./tools/build-aur.sh --force rebuilds the AUR packages, ./build.sh --check
# and --assemble inspect without building.
#
# Run it as yourself. makepkg refuses to run as root, so this calls sudo for
# the ISO step alone and asks then.
#
# It builds for the machine it runs on: an x86_64 Arch machine makes the PC
# ISO, an aarch64 Arch Linux ARM machine (a VM on an Apple silicon Mac) makes
# the one for Apple silicon virtual machines.
set -euo pipefail

HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
cd "$HERE"

C_B=$'\e[1;34m'; C_G=$'\e[1;32m'; C_Y=$'\e[1;33m'; C_R=$'\e[1;31m'; C_0=$'\e[0m'
step() { printf '\n%s==>%s %s\n' "$C_B" "$C_0" "$*"; }
ok()   { printf '    %s✓%s %s\n' "$C_G" "$C_0" "$*"; }
warn() { printf '    %s!%s %s\n' "$C_Y" "$C_0" "$*"; }
die()  { printf '\n%sERROR:%s %s\n' "$C_R" "$C_0" "$*" >&2; exit 1; }

step "Checking prerequisites"

[[ $EUID -ne 0 ]] || die "run this as yourself, not with sudo — makepkg refuses to run as root. It asks for your password when it needs it."

ARCH="$(uname -m)"
missing=()
command -v git       >/dev/null || missing+=(git)
command -v makepkg   >/dev/null || missing+=(base-devel)
[[ ${#missing[@]} -eq 0 ]] || die "not installed: ${missing[*]}
    sudo pacman -S --needed ${missing[*]}"
if ! command -v mkarchiso >/dev/null; then
    [[ $ARCH == x86_64 ]] && die "not installed: archiso
    sudo pacman -S --needed archiso"
    # Arch Linux ARM has no archiso; build.sh says how to build Arch's.
    ./build.sh --check >/dev/null
fi
ok "git, base-devel and archiso are present, building for $ARCH"

# A plain `git clone` leaves the submodule empty, and the desktop half lives
# there. Fix it rather than complain about it.
if [[ -f lucent/install.sh ]]; then
    ok "lucent submodule is present"
else
    git submodule update --init --recursive \
        || die "could not fetch the lucent submodule"
    ok "lucent checked out"
fi

avail=$(df -BG --output=avail . 2>/dev/null | tail -1 | tr -dc '0-9')
if [[ ${avail:-0} -lt 25 ]]; then
    warn "only ${avail}GB free here; the two builds together want about 25GB"
else
    ok "${avail}GB free"
fi

# ── the AUR packages ──────────────────────────────────────────────────────────
# Skips whatever is already in localrepo, so this is seconds on a re-run and
# about twenty minutes on a cold one.
step "AUR packages (Broadcom bluetooth firmware, x86_64 only)"
./tools/build-aur.sh

# ── the ISO ───────────────────────────────────────────────────────────────────
step "The ISO"
warn "this needs root; sudo will ask for your password"
sudo ./build.sh

step "Done"
newest="$(ls -t out/*.iso 2>/dev/null | head -1 || true)"
[[ -n $newest ]] || die "the build reported success but no ISO is in out/"
ok "$newest ($(du -h "$newest" | cut -f1))"
if [[ $ARCH == aarch64 ]]; then
cat <<NOTE

    Boot it in a new UTM or VMware Fusion virtual machine on an Apple silicon
    Mac: Linux, 64-bit Arm, UEFI, as the CD/DVD. 4 GB of memory and a 40 GB
    disk are a comfortable minimum.

    The name carries today's date. Check the timestamp rather than the
    filename — two builds on the same day share a name.
NOTE
exit 0
fi
cat <<NOTE

    Try it without burning anything:  ./test-boot.sh
    Write it to a USB stick:          sudo dd if=$newest of=/dev/sdX bs=4M status=progress oflag=sync

    The name carries today's date. If you burn one, check the timestamp
    rather than the filename — two builds on the same day share a name,
    and burning yesterday's has cost an evening here before.
NOTE
