#!/usr/bin/env bash
# Build the packages starch needs from the AUR into localrepo/, the pacman
# repository build.sh copies onto the medium.
#
#     ./tools/build-aur-x86_64.sh              build what is missing
#     ./tools/build-aur-x86_64.sh --force      rebuild everything
#
# Run it as yourself: makepkg refuses to run as root, and calls sudo itself for
# the dependencies it needs.
set -euo pipefail

# Package and AUR commit. The result is installed as root without a signature,
# so only a commit someone has read gets built. To move a pin: read
# `git diff <old> <new>` in .build-aur/<package>, then put the new hash here.
AUR_PACKAGES=(
    "broadcom-bt-firmware ebb3a1cd68bc9034bb25a00b8ba85b9e1b69590b"
)

HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tools/lib.sh
source "$HERE/tools/lib.sh"
REPO="$HERE/localrepo"
WORK="$HERE/.build-aur"
DB=starch-local

# The only AUR package is for Intel MacBooks, and aarch64 is virtual machines.
if [[ $(uname -m) != x86_64 ]]; then
    ok "no AUR packages on $(uname -m); nothing to build"
    exit 0
fi

[[ $EUID -ne 0 ]] || die "run this as yourself; makepkg will not run as root."
command -v makepkg >/dev/null || die "base-devel is not installed:  sudo pacman -S base-devel"
command -v git >/dev/null || die "git is not installed."

FORCE=0
[[ ${1:-} == --force ]] && FORCE=1

mkdir -p "$WORK" "$REPO"
keep=()
for entry in "${AUR_PACKAGES[@]}"; do
    read -r pkg commit <<<"$entry"
    step "$pkg"
    src="$WORK/$pkg"
    # Which commit the package in the repository came from, so that moving the
    # pin rebuilds it.
    stamp="$REPO/$pkg.commit"

    if [[ $FORCE -eq 1 || $(cat "$stamp" 2>/dev/null) != "$commit" ]]; then
        if [[ -d $src/.git ]]; then
            git -C "$src" fetch --quiet origin
        else
            git clone --quiet "https://aur.archlinux.org/$pkg.git" "$src" \
                || die "could not clone $pkg from the AUR"
        fi
        git -C "$src" checkout --quiet --force --detach "$commit" \
            || die "the AUR no longer has $pkg at $commit"
        [[ $(git -C "$src" rev-parse HEAD) == "$commit" ]] \
            || die "$pkg is not at the pinned commit $commit"

        rm -f "$src"/*.pkg.tar.* "$REPO/$pkg"-[0-9]*.pkg.tar.* "$stamp"
        ( cd "$src" && makepkg --syncdeps --cleanbuild --force --noconfirm ) \
            || die "$pkg failed to build; its PKGBUILD is in $src"
        rm -f "$src"/*-debug-*.pkg.tar.*
        mv "$src"/*.pkg.tar.* "$REPO"/
        echo "$commit" > "$stamp"
    fi
    built="$(compgen -G "$REPO/$pkg-[0-9]*.pkg.tar.*")" || die "$pkg is not in $REPO"
    keep+=("$built")
    ok "$(basename "$built"), from ${commit:0:12}"
done

# The medium copies this directory whole, so anything off the list goes.
step "Indexing $REPO"
for file in "$REPO"/*.pkg.tar.*; do
    [[ " ${keep[*]} " == *" $file "* ]] || { rm -f "$file"; ok "removed $(basename "$file")"; }
done
rm -f "$REPO/$DB.db"* "$REPO/$DB.files"*
repo-add --quiet "$REPO/$DB.db.tar.zst" "${keep[@]}"
ok "${#keep[@]} package(s)"
