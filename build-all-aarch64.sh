#!/usr/bin/env bash
# Build the ISO for Apple silicon virtual machines (UTM, VMware Fusion), from a
# fresh clone to a bootable image. On an Apple silicon Mac it builds in Docker,
# which has to be running; on an Arch Linux ARM machine, directly.
#
#     ./build-all-aarch64.sh               update from GitHub, then build
#     ./build-all-aarch64.sh --no-update   build what is here
#
# tools/build-in-docker-aarch64.sh has more options for the Mac.
# Runs on macOS's bash 3.2.
set -euo pipefail

cd -- "$(dirname -- "${BASH_SOURCE[0]}")"
source tools/lib.sh
source tools/build-all.sh

step "Checking prerequisites"
platform="$(uname -s)/$(uname -m)"
case $platform in
    Darwin/arm64|Linux/aarch64) ;;
    *) die "this builds the Apple silicon VM ISO and needs an Apple silicon Mac or an
    Arch Linux ARM machine; this is $platform. The PC ISO is ./build-all-x86_64.sh's." ;;
esac
command -v git >/dev/null || die "git is not installed"

update_first "$PWD/build-all-aarch64.sh" "$@"
if [[ $platform == Darwin/arm64 ]]; then
    exec ./tools/build-in-docker-aarch64.sh
fi

command -v pacman >/dev/null || die "this needs Arch Linux ARM; this Linux has no pacman"
[[ $EUID -ne 0 ]] || die "run this as yourself, not with sudo. It asks for your password when it needs it."
check_space
build_iso aarch64

cat <<'NOTE'

    Boot it in a new UTM or VMware Fusion virtual machine on an Apple silicon
    Mac: Linux, 64-bit Arm, UEFI, as the CD/DVD, with 4 GB of memory and a
    40 GB disk or more. The date in its name is UTC's.
NOTE
