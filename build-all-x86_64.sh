#!/usr/bin/env bash
# Build the PC ISO, from a fresh clone to a bootable image, on an x86_64 Arch
# Linux machine.
#
#     ./build-all-x86_64.sh               update from GitHub, then build
#     ./build-all-x86_64.sh --no-update   build what is here
#
# Run it as yourself: makepkg refuses to run as root, so this calls sudo for
# the ISO step alone.
set -euo pipefail

cd -- "$(dirname -- "${BASH_SOURCE[0]}")"
source tools/lib.sh
source tools/build-all.sh

step "Checking prerequisites"
[[ $(uname -s)/$(uname -m) == Linux/x86_64 ]] \
    || die "this builds the PC ISO and needs an x86_64 Arch Linux machine; this is $(uname -s) on $(uname -m).
    For the Apple silicon VM ISO, run ./build-all-aarch64.sh"
command -v pacman >/dev/null || die "this needs Arch Linux; this Linux has no pacman"
[[ $EUID -ne 0 ]] || die "run this as yourself, not with sudo. It asks for your password when it needs it."
missing=()
command -v git       >/dev/null || missing+=(git)
command -v makepkg   >/dev/null || missing+=(base-devel)
command -v mkarchiso >/dev/null || missing+=(archiso)
[[ ${#missing[@]} -eq 0 ]] || die "not installed: ${missing[*]}
    sudo pacman -S --needed ${missing[*]}"
ok "git, base-devel and archiso are present"

update_first "$PWD/build-all-x86_64.sh" "$@"
check_space
# build.sh needs these on the medium, and refuses to start without them.
./tools/build-aur-x86_64.sh
build_iso x86_64

cat <<'NOTE'

    Try it without burning anything:  ./test-boot.sh
    Write it to a USB stick:          sudo dd if=<the ISO> of=/dev/sdX bs=4M status=progress oflag=sync
NOTE
