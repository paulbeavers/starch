#!/usr/bin/env bash
# Print every package lucent's install.sh can ask for on Arch, one per line.
# build.sh puts them all in the medium's offline repository; install.sh picks
# from them on the machine it runs on.
#
#     ./extract-packages.sh                       for this architecture
#     STARCH_ARCH=aarch64 ./extract-packages.sh   for another
set -euo pipefail

HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
LISTS="$HERE/lucent/lib/packages-arch.sh"
[[ -f $LISTS ]] || {
    echo "$LISTS not found — run: git submodule update --init" >&2
    exit 1
}
# shellcheck source=/dev/null
source "$LISTS"

ARCH="${STARCH_ARCH:-$(uname -m)}"
case $ARCH in
    # Which driver a machine needs is install.sh's decision on that machine, so
    # the medium has every vendor's, and the headers DKMS builds with.
    x86_64)  pkgs=(dkms linux-headers) ;;
    # Virtual machines only.
    aarch64) pkgs=("${PKGS_GPU_VIRTUAL[@]}") ;;
    *)       echo "no package list for $ARCH" >&2; exit 1 ;;
esac

for name in "${!PKGS_@}"; do
    case $name in
        # --gaming only, and from multilib, which the medium does not carry.
        PKGS_GAMING|PKGS_GPU32*) continue ;;
        PKGS_GPU_*|PKGS_BROADCOM) [[ $ARCH == x86_64 ]] || continue ;;
    esac
    declare -n list="$name"
    pkgs+=("${list[@]}")
done

printf '%s\n' "${pkgs[@]}" | LC_ALL=C sort -u
