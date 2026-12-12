#!/usr/bin/env bash
# Build the aarch64 ISO on an Apple silicon Mac, in Docker.
#
#     ./tools/build-in-docker-aarch64.sh            build out/starch-*-aarch64.iso
#     ./tools/build-in-docker-aarch64.sh --check    any build.sh option is passed on
#     ./tools/build-in-docker-aarch64.sh --shell    a root shell in the build container
#     ./tools/build-in-docker-aarch64.sh --rebuild  remake both images first
#
# ./build-all-aarch64.sh runs this on a Mac; call it directly for the options.
#
# archiso needs Linux, and builds for the machine it runs on. Docker Desktop on
# Apple silicon runs an aarch64 Linux, so a privileged Arch Linux ARM container
# there is an aarch64 Arch machine as far as build.sh is concerned, and it runs
# unchanged. No VM to install, no console.
#
#   starch-alarm-base   ALARM's own root filesystem, imported as it is, after
#                       its signature is checked against the ALARM build key.
#   starch-builder      that, with archiso and build.sh's tools; Dockerfile in
#                       tools/docker-aarch64/.
#
# The checkout is mounted at /starch and the ISO lands in out/ as usual. The
# work directory is a Docker volume, starch-work, not the checkout: macOS
# filesystems are case-insensitive, and packages that ship two files differing
# only in case (linux-api-headers has xt_CONNMARK.h and xt_connmark.h) cannot
# be unpacked onto one. It holds 10-15GB; `docker volume rm starch-work`
# reclaims it.
#
# Runs on macOS's bash 3.2: nothing newer is used.
set -euo pipefail

HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
ROOTFS_URL=http://os.archlinuxarm.org/os/ArchLinuxARM-aarch64-latest.tar.gz
# Arch Linux ARM Build System <builder@archlinuxarm.org>, the one key in the
# archlinuxarm-trusted list of the archlinuxarm-keyring package.
ALARM_KEY=68B3537F39A313B3E574D06777193F152BDBE6A6
BASE=starch-alarm-base
IMAGE=starch-builder
VOLUME=starch-work

C_B=$'\e[1;34m'; C_G=$'\e[1;32m'; C_R=$'\e[1;31m'; C_0=$'\e[0m'
step() { printf '\n%s==>%s %s\n' "$C_B" "$C_0" "$*"; }
ok()   { printf '    %s✓%s %s\n' "$C_G" "$C_0" "$*"; }
die()  { printf '\n%sERROR:%s %s\n' "$C_R" "$C_0" "$*" >&2; exit 1; }

REBUILD=0
SHELL_ONLY=0
ARGS=()
for a in "$@"; do
    case $a in
        --rebuild) REBUILD=1 ;;
        --shell)   SHELL_ONLY=1 ;;
        *)         ARGS+=("$a") ;;
    esac
done

# Docker Desktop puts its CLI here and not always on PATH.
[[ -x $HOME/.docker/bin/docker ]] && PATH="$HOME/.docker/bin:$PATH"
command -v docker >/dev/null || die "docker is not installed (Docker Desktop, or OrbStack)"
docker info >/dev/null 2>&1 || die "Docker is not running — start Docker Desktop"
arch="$(docker info --format '{{.Architecture}}')"
[[ $arch == aarch64 || $arch == arm64 ]] \
    || die "Docker runs $arch here; this builds the aarch64 ISO, on Apple silicon"

# ── the base: ALARM's root filesystem ─────────────────────────────────────────
if [[ $REBUILD -eq 1 ]] || ! docker image inspect "$BASE" >/dev/null 2>&1; then
    step "Arch Linux ARM root filesystem"
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' EXIT
    curl -fL --progress-bar -o "$tmp/rootfs.tar.gz" "$ROOTFS_URL" \
        || die "could not download $ROOTFS_URL"
    curl -fsSL -o "$tmp/rootfs.tar.gz.sig" "$ROOTFS_URL.sig" \
        || die "could not download the signature"
    # macOS has no gpg, so the check runs in Docker's official Debian image.
    # The public key comes out of the tarball itself, which would prove
    # nothing on its own — but the signature has to be valid under the
    # fingerprint pinned above, and no substituted key can make that true.
    docker run --rm -v "$tmp":/v debian:stable-slim bash -c "
        set -e
        apt-get -qq update >/dev/null
        apt-get -qq install -y gpg >/dev/null 2>&1
        export GNUPGHOME=\$(mktemp -d)
        mkdir /x && cd /x && tar -xzf /v/rootfs.tar.gz ./usr/share/pacman/keyrings/
        gpg -q --import usr/share/pacman/keyrings/archlinuxarm.gpg 2>/dev/null
        gpg --status-fd 1 --verify /v/rootfs.tar.gz.sig /v/rootfs.tar.gz 2>/dev/null \
            | grep -q '^\[GNUPG:\] VALIDSIG $ALARM_KEY '
    " || die "the root filesystem's signature is not ALARM's build key ($ALARM_KEY)"
    ok "signed by the Arch Linux ARM build key"
    docker import "$tmp/rootfs.tar.gz" "$BASE" >/dev/null
    rm -rf "$tmp"; trap - EXIT
    ok "imported as $BASE"
    REBUILD=1
fi

# ── the build machine ─────────────────────────────────────────────────────────
if [[ $REBUILD -eq 1 ]] || ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
    step "Build container (archiso, built from Arch's PKGBUILD)"
    docker build -t "$IMAGE" "$HERE/tools/docker-aarch64" || die "the build image failed"
    ok "$IMAGE"
fi

# ── the build ─────────────────────────────────────────────────────────────────
# Privileged, because mkarchiso's pacstrap mounts proc, sys and dev in the
# image it builds, and runs pacman's hooks in a chroot there.
#
# The submodule check in build.sh compares the pin and the checkout, both
# here; the fetch from origin is skipped, because the container has no SSH
# key for GitHub.
run=(docker run --rm --privileged
     -v "$HERE":/starch
     -v "$VOLUME":/work
     -e WORK=/work/build
     -e OUT=/starch/out
     -e STARCH_SKIP_REMOTE_CHECK=1)
if [[ $SHELL_ONLY -eq 1 ]]; then
    exec "${run[@]}" -it "$IMAGE" bash
fi
step "Building"
"${run[@]}" "$IMAGE" ./build.sh ${ARGS[@]+"${ARGS[@]}"}
