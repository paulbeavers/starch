#!/usr/bin/env bash
# Build the ISO for Apple silicon virtual machines (UTM, VMware Fusion), from
# a fresh clone to a bootable image.
#
#     git clone --recurse-submodules https://github.com/paulbeavers/starch.git
#     cd starch
#     ./build-all-aarch64.sh
#
# It runs in one of two places:
#
#   an Apple silicon Mac   in Docker, through tools/build-in-docker-aarch64.sh:
#                          a container made from Arch Linux ARM's root
#                          filesystem, which is an aarch64 Arch machine as far
#                          as build.sh is concerned. Needs Docker Desktop (or
#                          OrbStack), running.
#   an Arch Linux ARM machine
#                          directly, as build-all-x86_64.sh does on a PC.
#
# Anywhere else it says so and stops: archiso builds for the machine it runs
# on and does not cross-build. The PC ISO is ./build-all-x86_64.sh's.
#
# It updates this checkout and lucent/ from GitHub first, and stops if it
# cannot. --no-update builds what is here instead.
#
# The scripts underneath have options of their own (build.sh --check and
# --assemble, build-in-docker-aarch64.sh --shell and --rebuild).
#
# Runs on macOS's bash 3.2: nothing newer is used before the hand-off.
set -euo pipefail

HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
cd "$HERE"

C_B=$'\e[1;34m'; C_G=$'\e[1;32m'; C_R=$'\e[1;31m'; C_0=$'\e[0m'
step() { printf '\n%s==>%s %s\n' "$C_B" "$C_0" "$*"; }
ok()   { printf '    %s✓%s %s\n' "$C_G" "$C_0" "$*"; }
die()  { printf '\n%sERROR:%s %s\n' "$C_R" "$C_0" "$*" >&2; exit 1; }

OS="$(uname -s)"
ARCH="$(uname -m)"

step "Checking prerequisites"

case "$OS/$ARCH" in
    Darwin/arm64)        WHERE=docker ;;
    Darwin/*)            die "this builds in Docker on an Apple silicon Mac; this Mac is $ARCH" ;;
    Linux/aarch64)       WHERE=native ;;
    Linux/x86_64)        die "this builds the Apple silicon VM ISO and needs an Apple silicon Mac or an
    Arch Linux ARM machine. On this PC, ./build-all-x86_64.sh builds the PC ISO." ;;
    *)                   die "this needs an Apple silicon Mac or an Arch Linux ARM machine; this is $OS on $ARCH" ;;
esac

command -v git >/dev/null || die "git is not installed"

# ── the newest version ────────────────────────────────────────────────────────
# Then start again, because the update may have replaced this very script and
# bash reads a script as it goes.
case "${1-}" in
    ""|--no-update) ;;
    *) die "unknown option: $1 (the only one is --no-update)" ;;
esac
if [[ ${1-} == --no-update ]]; then
    step "Not updating (--no-update): building what is here"
elif [[ -z ${STARCH_UPDATED:-} ]]; then
    step "Updating starch and lucent"
    ./tools/update-checkout.sh
    STARCH_UPDATED=1 exec "$HERE/build-all-aarch64.sh"
fi

# A plain `git clone` leaves the submodule empty, and the desktop half lives
# there. Fix it rather than complain about it.
if [[ -f lucent/install.sh ]]; then
    ok "lucent submodule is present"
else
    git submodule update --init --recursive \
        || die "could not fetch the lucent submodule"
    ok "lucent checked out"
fi

# ── on a Mac: in Docker ───────────────────────────────────────────────────────
# The Docker script checks Docker itself (installed, running, aarch64) and
# says what is wrong.
if [[ $WHERE == docker ]]; then
    ok "Apple silicon Mac: building in Docker"
    exec ./tools/build-in-docker-aarch64.sh
fi

# ── on Arch Linux ARM: directly ───────────────────────────────────────────────
command -v pacman >/dev/null \
    || die "this needs Arch Linux ARM (pacman and archiso); this Linux has no pacman"
[[ $EUID -ne 0 ]] || die "run this as yourself, not with sudo. It asks for your password when it needs it."
command -v makepkg >/dev/null || die "not installed: base-devel
    sudo pacman -S --needed base-devel"
# Arch Linux ARM does not package archiso; build.sh says how to build Arch's.
command -v mkarchiso >/dev/null || ./build.sh --check
ok "git, base-devel and archiso are present"

avail=$(df -BG --output=avail . 2>/dev/null | tail -1 | tr -dc '0-9')
if [[ ${avail:-0} -lt 25 ]]; then
    printf '    ! only %sGB free here; the build wants about 25GB\n' "${avail:-?}"
else
    ok "${avail}GB free"
fi

step "The ISO"
printf '    this needs root; sudo will ask for your password\n'
sudo ./build.sh

step "Done"
newest="$(ls -t out/*-aarch64.iso 2>/dev/null | head -1 || true)"
[[ -n $newest ]] || die "the build reported success but no ISO is in out/"
ok "$newest ($(du -h "$newest" | cut -f1))"
cat <<NOTE

    Boot it in a new UTM or VMware Fusion virtual machine on an Apple silicon
    Mac: Linux, 64-bit Arm, UEFI, as the CD/DVD. 4 GB of memory and a 40 GB
    disk are a comfortable minimum.

    The name carries the build's date, in UTC. Check the timestamp rather
    than the filename — two builds on the same day share a name.
NOTE
