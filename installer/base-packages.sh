# shellcheck shell=bash disable=SC2034
# The packages pacstrap installs before lucent's install.sh runs. Sourced by
# starch-backend, which installs them, and by build.sh, which puts all of them
# in the medium's offline repository.

# For some machines only.
BASE_INTEL=(intel-ucode)
BASE_AMD=(amd-ucode)
BASE_BTRFS=(btrfs-progs)
BASE_CONSOLE_FONT=(terminus-font)
BASE_APPLE=(broadcom-bt-firmware)      # AUR, from starch-local

# base_packages <arch>: what every machine gets.
base_packages() {
    local -a pkgs=(base linux-firmware sudo networkmanager dosfstools plymouth)
    case $1 in
        x86_64)  pkgs+=(linux) ;;
        # Nothing depends on archlinuxarm-keyring, and without it the target's
        # pacman cannot verify its own packages.
        aarch64) pkgs+=(linux-aarch64 archlinuxarm-keyring) ;;
        *)       echo "base_packages: no list for '$1'" >&2; return 1 ;;
    esac
    printf '%s\n' "${pkgs[@]}"
}

# base_packages_all <arch>: the same, plus what any machine could add.
base_packages_all() {
    base_packages "$1" || return 1
    printf '%s\n' "${BASE_BTRFS[@]}" "${BASE_CONSOLE_FONT[@]}"
    [[ $1 == x86_64 ]] || return 0
    printf '%s\n' "${BASE_INTEL[@]}" "${BASE_AMD[@]}" "${BASE_APPLE[@]}"
}
