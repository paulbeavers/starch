#!/usr/bin/env bash
# Build the starch install ISO.
#
# starch is install media and nothing else. It boots to a text installer that
# runs pacstrap and then lucent's install.sh, exactly as someone installing Arch
# by hand would, and then has no further existence — the installed system is
# plain Arch, updated with pacman, with no custom repo left behind.
#
# Offline: the medium carries every package the install can ask for, as pacman
# repositories under /usr/share/starch. See "the offline repository" below.
#
#     ./build.sh              build (needs root for mkarchiso)
#     ./build.sh --check      verify prerequisites and print the plan, build nothing
#     ./build.sh --assemble    assemble the profile but do not run mkarchiso.
#                              Needs no root, so the overlay can be inspected
#                              and diffed before committing to a 20GB build.
#                              Skips the offline repository, which needs root
#                              to download.
#     ./build.sh --clean      remove the work directory and exit
#     ./build.sh --reuse      keep the existing work directory. Faster, but
#                             mkarchiso skips steps it has already done, so the
#                             packages will be the ones downloaded last time.
#
# The profile is assembled on top of archiso's stock `releng` profile rather
# than vendored into this repo. releng carries the bootloader configs for
# syslinux, GRUB and systemd-boot, and those change between archiso releases —
# a vendored copy goes stale silently and fails at boot, which is the worst
# place to find out. We copy it at build time and layer on top.
set -euo pipefail

HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# The desktop half lives in its own repository, pinned here as a submodule, so
# an ISO is reproducible from this repo's history: the commit recorded here is
# exactly the config that goes on the medium.
REPO="$HERE/lucent"
RELENG="${RELENG:-/usr/share/archiso/configs/releng}"
WORK="${WORK:-$HERE/work}"
PROFILE="$WORK/profile"
OUT="${OUT:-$HERE/out}"
# Where tools/build-aur-x86_64.sh leaves the packages that are not in the official
# repositories.
LOCALREPO="${LOCALREPO:-$HERE/localrepo}"
LOCALDB=starch-local

# The medium is for the architecture it is built on. Two are supported:
#
#   x86_64   Arch Linux, for PCs and Intel Macs
#   aarch64  Arch Linux ARM, for virtual machines on Apple silicon (UTM and
#            VMware Fusion). Built on an Arch Linux ARM machine — in practice
#            a VM on the same Mac — since archiso does not cross-build.
#
# mkarchiso names the ISO after it (starch-2026.12.07-aarch64.iso), so the two
# never share a filename.
ARCH="$(uname -m)"
case $ARCH in
    x86_64|aarch64) ;;
    *) printf 'ERROR: starch builds for x86_64 and aarch64, not %s\n' "$ARCH" >&2; exit 1 ;;
esac

ISO_NAME="starch"
# The release this checkout builds: 2027.01, or 2026.12.1 for a patch to one
# already out. The ISO's filename keeps the build date, so test builds can be
# told apart; deploy-web.sh publishes it under the release.
RELEASE="$(cat "$HERE/RELEASE" 2>/dev/null || true)"
[[ $RELEASE =~ ^[0-9]{4}\.[0-9]{2}(\.[1-9][0-9]*)?$ ]] \
    || { printf 'ERROR: RELEASE should hold a release such as 2027.01, not "%s"\n' "$RELEASE" >&2; exit 1; }
ISO_LABEL="STARCH_${RELEASE//./}"
ISO_PUBLISHER="starch <https://github.com/paulbeavers/lucent>"
ISO_APPLICATION="starch — Arch + Hyprland install medium"

C_B=$'\e[34m'; C_G=$'\e[32m'; C_Y=$'\e[33m'; C_R=$'\e[31m'; C_0=$'\e[0m'
step() { printf '\n%s==>%s %s\n' "$C_B" "$C_0" "$1"; }
ok()   { printf '    %s✓%s %s\n' "$C_G" "$C_0" "$1"; }
warn() { printf '    %s!%s %s\n' "$C_Y" "$C_0" "$1"; }
info() { printf '      %s\n' "$1"; }
die()  { printf '\n%sERROR:%s %s\n' "$C_R" "$C_0" "$1" >&2; exit 1; }

CHECK_ONLY=0
ASSEMBLE_ONLY=0
REUSE_WORK=0
# Remove the work directory, which a build that stopped part way can leave
# with filesystems still mounted inside it: mkarchiso's pacstrap mounts proc,
# sys and dev in the airootfs, and an interrupted run does not unmount them.
# rm cannot remove a mountpoint, and recursing into a live /proc is the last
# thing anyone wants, so unmount everything under it first, deepest first,
# and never let rm cross into a filesystem that is still there.
remove_work() {
    [[ -e $WORK ]] || return 0
    local m err
    if [[ $EUID -eq 0 ]]; then
        while read -r m; do
            umount -l "$m" 2>/dev/null || true
        done < <(awk -v w="$WORK/" 'index($2, w) == 1 { print $2 }' /proc/mounts | sort -r)
    fi
    if ! err="$(rm -rf --one-file-system "$WORK" 2>&1)"; then
        if [[ $EUID -ne 0 ]]; then
            die "cannot remove $WORK (root-owned from a previous build) — sudo $0 --clean"
        fi
        die "cannot remove $WORK: $(head -1 <<<"$err")"
    fi
}

for a in "$@"; do
    case "$a" in
        --check)    CHECK_ONLY=1 ;;
        --assemble) ASSEMBLE_ONLY=1 ;;
        --reuse)    REUSE_WORK=1 ;;
        --clean)
            rm -rf "$HERE/work-assemble" 2>/dev/null || true
            remove_work
            ok "removed the work directories"; exit 0 ;;
        *) die "unknown option: $a" ;;
    esac
done

# A real build runs under sudo and leaves a root-owned work directory behind.
# --assemble runs as your user and must not trip over it, so it gets its own.
if [[ $ASSEMBLE_ONLY -eq 1 && $EUID -ne 0 ]]; then
    WORK="$HERE/work-assemble"
    PROFILE="$WORK/profile"
fi
# The live system's package list, releng's for this architecture.
PKGLIST="$PROFILE/packages.$ARCH"

# Which commits this ISO is, in its own volume label, where it survives being
# renamed and copied between machines. deploy-web.sh reads it back and will not
# publish an old one. The field is 128 characters and comes out in capitals.
# safe.directory: this runs as root, on a checkout that may be someone else's.
_git() { git -c safe.directory='*' "$@" 2>/dev/null; }
if _s="$(_git -C "$HERE" rev-parse --short=12 HEAD)" \
   && _l="$(_git -C "$REPO" rev-parse --short=12 HEAD)"; then
    ISO_APPLICATION+=" starch $_s lucent $_l release $RELEASE"
    [[ -z $(_git -C "$HERE" status --porcelain --untracked-files=no --ignore-submodules=all) \
       && -z $(_git -C "$REPO" status --porcelain) ]] || ISO_APPLICATION+=" modified"
fi

# ── prerequisites ─────────────────────────────────────────────────────────────
step "Checking prerequisites"
if ! command -v mkarchiso >/dev/null; then
    # Arch Linux ARM does not package archiso. It is arch=any, so Arch's own
    # package builds there unchanged.
    [[ $ARCH == x86_64 ]] && die "archiso is not installed:  sudo pacman -S archiso"
    die "archiso is not installed, and Arch Linux ARM does not package it. Build Arch's:
      sudo pacman -S --needed base-devel git python-docutils
      git clone https://gitlab.archlinux.org/archlinux/packaging/packages/archiso.git
      cd archiso && gpg --recv-keys 991F6E3F0765CF6295888586139B09DA5BF0D338 BB8E6F1B81CF0BB301D74D1CBF425A01E68B38EF
      makepkg -si --nocheck"
fi
ok "building for $ARCH"
[[ -f $REPO/install.sh ]] || die "the lucent submodule is empty — run: git submodule update --init"
# The two repos are released together. A lucent commit that moves its RELEASE
# reaches here through the hook, which does not move this one.
_lr="$(cat "$REPO/RELEASE" 2>/dev/null || true)"
[[ $_lr == "$RELEASE" ]] \
    || die "starch's RELEASE is $RELEASE and lucent's is ${_lr:-missing}; they are released together, so make them the same"

# The desktop half is a submodule, and three things can disagree about which
# version that is:
#
#   1. the commit recorded in starch's history
#   2. the files actually checked out in lucent/
#   3. what is on the branch at origin
#
# `git pull` updates 1 and never 2, and knows nothing about a second clone of
# the same repo somewhere else. This build reads 2 — the files on disk. So a
# pull can leave everything looking current while the ISO is built from a
# checkout that is weeks old, which has happened, silently, and cost a build.
#
# Refuse when 2 disagrees with 1: that combination is never deliberate, and the
# result would be an ISO that no commit describes. Only mention it when origin
# has moved on, because building an older pin on purpose is a reasonable thing
# to do.
if [[ -d $REPO/.git || -f $REPO/.git ]] && command -v git >/dev/null; then
    pinned="$(git -C "$HERE" rev-parse HEAD:lucent 2>/dev/null || true)"
    actual="$(git -C "$REPO" rev-parse HEAD 2>/dev/null || true)"

    if [[ -n $pinned && -n $actual && $pinned != "$actual" ]]; then
        die "lucent is checked out at ${actual:0:7}, but this commit records ${pinned:0:7}.
    The ISO would be built from files no commit describes. Pick one:
      git submodule update lucent                 # use the recorded ${pinned:0:7}
      git submodule update --remote lucent && git add lucent && git commit
                                                           # take the newest and record it"
    fi

    if [[ -n ${STARCH_SKIP_REMOTE_CHECK:-} ]]; then
        :
    elif timeout 20 git -C "$REPO" fetch -q origin 2>/dev/null; then
        remote="$(git -C "$REPO" rev-parse origin/HEAD 2>/dev/null \
                  || git -C "$REPO" rev-parse origin/main 2>/dev/null || true)"
        if [[ -n $remote && -n $actual && $remote != "$actual" ]] \
           && git -C "$REPO" merge-base --is-ancestor "$actual" "$remote" 2>/dev/null; then
            behind="$(git -C "$REPO" rev-list --count "$actual".."$remote" 2>/dev/null || echo '?')"
            warn "lucent is $behind commit(s) behind origin — building ${actual:0:7}"
            git -C "$REPO" log --oneline "$actual".."$remote" 2>/dev/null | sed 's/^/      /'
            info "to take them:  git submodule update --remote lucent && git add lucent && git commit"
        fi
    fi

    if [[ -n "$(git -C "$REPO" status --porcelain 2>/dev/null)" ]]; then
        warn "lucent has uncommitted changes — the ISO will contain them"
    fi
    ok "lucent at ${actual:0:7}$(git -C "$REPO" log -1 --format=' (%s)' 2>/dev/null)"
fi
[[ -d $RELENG ]] || die "stock releng profile not found at $RELENG"
# releng gained an aarch64 package list, and mkarchiso AA64 UEFI boot, in
# archiso 91.
[[ -f $RELENG/packages.$ARCH ]] \
    || die "this archiso has no $ARCH profile (releng/packages.$ARCH); aarch64 needs archiso 91 or newer"
ok "archiso $(pacman -Q archiso 2>/dev/null | awk '{print $2}')"

avail=$(df -BG --output=avail "$HERE" | tail -1 | tr -dc '0-9')
[[ ${avail:-0} -ge 20 ]] || warn "only ${avail}GB free; a build wants ~20GB"
ok "${avail}GB free at $HERE"

pkgcount=$("$HERE/extract-packages.sh" | wc -l)
ok "$pkgcount packages from install.sh"

if [[ $CHECK_ONLY -eq 1 ]]; then
    step "Plan"
    echo "    base profile : $RELENG"
    echo "    work dir     : $WORK"
    echo "    output       : $OUT/${ISO_NAME}-*.iso"
    echo "    tty1         : root autologin, straight into the installer"
    echo "    release      : $RELEASE"
    echo "    label        : $ISO_LABEL"
    echo "    architecture : $ARCH"
    printf '\n    Build with:  sudo %s\n\n' "$0"
    exit 0
fi

# ── assemble the profile ──────────────────────────────────────────────────────
step "Assembling profile"
# mkarchiso marks completed steps with files in the work directory and skips
# them on a rerun (see _run_once in /usr/bin/mkarchiso). Reusing a work dir
# therefore repackages the packages downloaded last time and silently produces
# a stale ISO, so start clean unless explicitly told not to.
if [[ -d $WORK && $REUSE_WORK -eq 0 ]]; then
    warn "removing the previous work directory (--reuse to keep it)"
    remove_work
fi
rm -rf "$PROFILE"; mkdir -p "$PROFILE" "$OUT"
cp -r "$RELENG/." "$PROFILE/"
ok "copied stock releng profile"


# ── what the medium itself runs ───────────────────────────────────────────────
# The live system is releng plus the installer's tools. The desktop does not
# run here and its packages are not installed here; they travel as package
# files in the offline repository and are installed onto the target by
# pacstrap and install.sh, the way they would be from a mirror.
#
#   python-textual         the installer's front end
#   kmscon, ttf-jetbrains-mono
#                          the console it draws on: real fonts, full colour,
#                          sized to the panel. Not the Nerd Font build, which
#                          is 230MB; the UI uses only glyphs the plain one has.
#   arch-install-scripts   pacstrap, genfstab, arch-chroot
#   cryptsetup, btrfs-progs, gptfdisk, dosfstools, e2fsprogs
#                          the disk work
#   plymouth               the live boot's splash, and the theme the installer
#                          copies onto the target
#   terminus-font          a console font a retina panel can be read at
#   networkmanager         so the live console can join a network with nmtui
#                          when someone wants one; the install never needs it
#   broadcom-wl-dkms, dkms, linux-headers
#                          the wl driver for the live session, which
#                          broadcom-live picks at boot. Without it a 2013
#                          retina MacBook Pro has no wireless on the medium.
#                          x86_64 only: no Apple silicon VM has the card.
printf '%s\n' \
    python-textual \
    kmscon ttf-jetbrains-mono \
    arch-install-scripts \
    cryptsetup btrfs-progs gptfdisk dosfstools e2fsprogs parted \
    plymouth terminus-font \
    networkmanager \
    >> "$PKGLIST"
[[ $ARCH == x86_64 ]] && printf '%s\n' broadcom-wl-dkms dkms linux-headers >> "$PKGLIST"

# releng's aarch64 list is written for Arch's own aarch64 port, which has no
# public repository. The medium is built from Arch Linux ARM instead, which
# names a few things differently and lacks a few more:
#
#   linux                 ALARM's generic kernel is linux-aarch64. Several
#                         ALARM kernels provide "linux", so it is named.
#   linux-dtbs, stubble   device trees merged into the kernel, for ARM
#                         laptops. linux-aarch64 carries its own in /boot,
#                         and a virtual machine needs none.
#   edk2-shell, ghostty-terminfo
#                         not in ALARM; the UEFI shell is optional to mkarchiso.
#   archlinuxarm-keyring  nothing depends on it, so releng would leave the live
#                         keyring without the keys every ALARM package is
#                         signed with, and pacstrap could verify nothing.
#
# Anything else releng adds that ALARM lacks is caught against the synced
# databases before the download, below.
if [[ $ARCH == aarch64 ]]; then
    sed -i -E -e 's/^linux$/linux-aarch64/' \
        -e '/^(linux-dtbs|stubble|edk2-shell|ghostty-terminfo)$/d' "$PKGLIST"
    echo archlinuxarm-keyring >> "$PKGLIST"
fi
LC_ALL=C sort -u -o "$PKGLIST" "$PKGLIST"
ok "live package list ($(wc -l < "$PKGLIST") packages)"

# ── the local repo, for what the AUR has and Arch does not ────────────────────
# One package: the Broadcom bluetooth firmware for Intel MacBooks.
# tools/build-aur-x86_64.sh builds it into localrepo/. The medium does not install it;
# it rides along as a repository the installer offers to pacstrap on Apple
# hardware.
#
# Check for each one by name. "the directory is not empty" was enough when
# there was a single package in it; with more than one, a half-built repo would
# otherwise get past this and fail much later as an unresolvable target.
#
# x86_64 only. The aarch64 medium is for virtual machines, which have no
# Broadcom hardware, so it has no local repository at all, and the installer
# only offers starch-local when its database is on the medium.
USE_LOCALREPO=0
[[ $ARCH == x86_64 ]] && USE_LOCALREPO=1
aur_missing=()
(( USE_LOCALREPO )) && for _p in $(sed -n '/^AUR_PACKAGES=(/,/^)/p' "$HERE/tools/build-aur-x86_64.sh" \
            | sed '1d;$d' | awk '{print $1}'); do
    compgen -G "$LOCALREPO/$_p-*.pkg.tar.*" >/dev/null || aur_missing+=("$_p")
done
if [[ ${#aur_missing[@]} -gt 0 ]]; then
    if [[ $ASSEMBLE_ONLY -eq 1 ]]; then
        warn "not built: ${aur_missing[*]} — run ./tools/build-aur-x86_64.sh before the real build"
    else
        die "not built: ${aur_missing[*]}. Run:  ./tools/build-aur-x86_64.sh"
    fi
fi

# ── branding ──────────────────────────────────────────────────────────────────
sed -i \
    -e "s|^iso_name=.*|iso_name=\"$ISO_NAME\"|" \
    -e "s|^iso_label=.*|iso_label=\"$ISO_LABEL\"|" \
    -e "s|^iso_publisher=.*|iso_publisher=\"$ISO_PUBLISHER\"|" \
    -e "s|^iso_application=.*|iso_application=\"$ISO_APPLICATION\"|" \
    "$PROFILE/profiledef.sh"
ok "branded as $ISO_NAME ($ISO_LABEL)"

# The boot menu. Left alone it says "Arch Linux install medium" for fifteen
# seconds before anything of ours appears — which is the first thing anyone
# sees, and not what they booted. The entries are renamed and the wait cut to
# three seconds; holding a key still stops it, and the speech entry is still
# there for anyone who needs it.
sed -i -E 's|^title(\s+)Arch Linux install medium|title\1starch install medium|' \
    "$PROFILE"/efiboot/loader/entries/*.conf
sed -i -E 's|^MENU LABEL Arch Linux install medium|MENU LABEL starch install medium|' \
    "$PROFILE"/syslinux/*.cfg
sed -i -E 's|^timeout[[:space:]]+[0-9]+|timeout 3|' "$PROFILE/efiboot/loader/loader.conf"
sed -i -E 's|^TIMEOUT[[:space:]]+[0-9]+|TIMEOUT 30|' "$PROFILE"/syslinux/archiso_head.cfg
ok "boot menu says starch, and waits 3 seconds instead of 15"

# aarch64 boots by UEFI alone, so the medium does not ask for syslinux, which
# mkarchiso would only skip with a warning. Nor does it offer Memtest86+:
# releng has an AA64 entry for it, but ALARM has no memtest86+-efi, and the
# entry would name a file that is not on the medium.
if [[ $ARCH == aarch64 ]]; then
    python3 - "$PROFILE/profiledef.sh" <<'PY'
import re, sys
p = sys.argv[1]
s = open(p).read()
s = re.sub(r"^bootmodes=\([^)]*\)", "bootmodes=('uefi.systemd-boot')", s, count=1, flags=re.M)
s = s.replace("'-Xbcj' 'x86,arm64'", "'-Xbcj' 'arm64'")
open(p, "w").write(s)
PY
    grep -qx "bootmodes=('uefi.systemd-boot')" "$PROFILE/profiledef.sh" \
        || die "could not set the boot modes in profiledef.sh"
    # releng compresses the squashfs with -Xbcj x86,arm64: mksquashfs tries
    # both branch filters on every block and keeps the smaller. ALARM's kernel
    # is built without the x86 decoder (CONFIG_XZ_DEC_X86 is not set), so any
    # block that came out smaller with it cannot be read on the medium — the
    # same blocks every time, "xz decompression failed, data probably
    # corrupt", while the image itself checks out. The first aarch64 ISO lost
    # one of lucent's wallpapers to it and the install stopped there.
    if grep -q -- "-Xbcj" "$PROFILE/profiledef.sh" \
       && ! grep -q -- "'-Xbcj' 'arm64'" "$PROFILE/profiledef.sh"; then
        die "releng's squashfs options changed; check -Xbcj names only arm64"
    fi
    rm -f "$PROFILE"/efiboot/loader/entries/*memtest86+*.conf
    ok "UEFI only, no Memtest86+ entry"
fi

# ── the desktop setup, which the installer runs in the target ─────────────────
AIR="$PROFILE/airootfs"
# An allowlist, not an exclude list. An earlier version excluded build output by
# name and the pattern silently did not match, so a 2.5GB ISO from the previous
# build was copied into the next one. Naming what goes in cannot fail that way.
#
# Only the desktop repo ships. starch's own build tooling has no use on the
# installed machine, and the point of starch is that nothing of it remains.
DEST="$AIR/usr/local/share/lucent"
install -d "$DEST"
#
# Adding a top-level directory to lucent means adding it here too.
# wallpapers/ was missed on its first outing: install.sh copies the images out
# of its own directory, the guard around that is a compgen test, so a missing
# wallpapers/ failed silently and every installed machine came up with no
# wallpaper at all.
# defaults/ was missed the same way and shipped in 26.12: no hypridle.conf, so
# an installed machine never locked its screen.
for item in install.sh README.md RELEASE config defaults lucent-config wallpapers sddm; do
    [[ -e $REPO/$item ]] || die "lucent has no $item — the embedded payload would be incomplete"
    cp -r "$REPO/$item" "$DEST/"
done

# Python bytecode from running the settings app out of a checkout. It is
# regenerated on first run and it names paths that will not exist here, so it
# is dead weight in the squashfs at best.
find "$DEST" -name __pycache__ -type d -exec rm -rf {} + 2>/dev/null || true

# The payload is source and the wallpapers, so anything much past their size
# means something large got swept in — exactly the failure this replaced. The
# wallpapers are most of it: about 9MB since Starch Orbit came in three renders
# (2026-12-11), so the line is 20MB, far under a swept-in build.
size_kb=$(du -sk "$DEST" | cut -f1)
[[ $size_kb -lt 20480 ]] || die "embedded payload is ${size_kb}KB — something large was included"
ok "embedded the repo at /usr/local/share/lucent (${size_kb}KB)"

# ── boot splash ───────────────────────────────────────────────────────────────
# The splash is starch's, not the desktop's: lucent also runs on
# machines starch never installed, and has no business rebuilding their boot.
# It goes into the airootfs for the live boot, and the installer copies the
# theme from here onto the target, so both boots wear the same one.
PLY="$AIR/usr/share/plymouth/themes/starch"
install -d "$PLY"
cp "$HERE/splash/theme/"* "$PLY/"
install -d "$AIR/etc/plymouth"
cat > "$AIR/etc/plymouth/plymouthd.conf" <<'PLYCONF'
# Generated by build.sh.
[Daemon]
Theme=starch
ShowDelay=0
PLYCONF

# The hook has to load before anything draws, so it goes straight after udev.
# Without it plymouthd never starts and the boot is `quiet` with no splash —
# the worst of both, and silent about why.
ARCHISO_MKINITCPIO="$PROFILE/airootfs/etc/mkinitcpio.conf.d/archiso.conf"
if grep -qE '^HOOKS=.*\bplymouth\b' "$ARCHISO_MKINITCPIO"; then
    :
else
    sed -i -E 's/^(HOOKS=\([^)]*\budev\b)/\1 plymouth/' "$ARCHISO_MKINITCPIO"
fi
grep -qE '^HOOKS=.*\bplymouth\b' "$ARCHISO_MKINITCPIO" \
    || die "could not add the plymouth hook to archiso.conf"

# And the kernel has to be told to be quiet and to splash. Both boot paths get
# it: systemd-boot for UEFI, syslinux for BIOS. Escape still shows the text, so
# nothing is actually hidden from anyone who wants it.
#
# loglevel=3 silences the kernel; rd.udev.log_level=3 silences udev inside the
# initramfs, which otherwise prints over the splash before it has faded in.
SPLASH_ARGS="quiet splash loglevel=3 rd.udev.log_level=3 vt.global_cursor_default=0"
#
# Not the accessibility entry. Someone booting that has chosen a screen reader
# over a screen, and `quiet splash` would take away the console output it is
# there to read aloud — a splash is worth nothing to them and the output is
# worth everything. Matching on the line rather than the filename, since the
# BIOS entries share one file.
splash_n=0
for entry in "$PROFILE"/efiboot/loader/entries/*.conf; do
    [[ -f $entry ]] || continue
    grep -q ' splash' "$entry" && continue
    grep -q 'accessibility=on' "$entry" && continue
    sed -i -E "s|^(options .*archisosearchuuid=%ARCHISO_UUID%)|\1 $SPLASH_ARGS|" "$entry"
    splash_n=$((splash_n + 1))
done
for cfg in "$PROFILE"/syslinux/archiso_sys*.cfg "$PROFILE"/syslinux/archiso_pxe*.cfg; do
    [[ -f $cfg ]] || continue
    # Per line, because one file holds both the ordinary and the speech entry.
    before=$(grep -c ' splash' "$cfg" || true)
    sed -i -E "/accessibility=on/!s|^(APPEND .*archisosearchuuid=%ARCHISO_UUID%)|\1 $SPLASH_ARGS|" "$cfg"
    after=$(grep -c ' splash' "$cfg" || true)
    splash_n=$((splash_n + after - before))
done
[[ $splash_n -gt 0 ]] || die "no boot entries picked up the splash arguments"
ok "boot splash: theme, initramfs hook and $splash_n boot entries"

# ── a boot with nothing to wait for ───────────────────────────────────────────
# The releng profile is a general-purpose Arch medium and enables things an
# installer for a laptop has no use for. Two of them can stop the boot dead
# while a progress line counts down, which is precisely the "A start job is
# running for..." screen that made an earlier build look broken:
#
#   cloud-init          five services that exist to configure a cloud instance
#                       from metadata, and which pull in network-online.target
#                       to go looking for it. There is no metadata server.
#   networkd-wait-online  blocks network-online.target until a link is up, for
#                       up to two minutes, on a medium that installs offline.
#   time-wait-sync      blocks until the clock is synchronised with NTP, which
#                       needs the network that is not there.
#
# Networking still comes up; nothing waits for it. The install reads its
# packages from the medium and never needs it.
for unit in \
    cloud-init.target.wants/cloud-config.service \
    cloud-init.target.wants/cloud-final.service \
    cloud-init.target.wants/cloud-init-local.service \
    cloud-init.target.wants/cloud-init-main.service \
    cloud-init.target.wants/cloud-init-network.service \
    network-online.target.wants/systemd-networkd-wait-online.service \
    sysinit.target.wants/systemd-time-wait-sync.service
do
    rm -f "$AIR/etc/systemd/system/$unit"
done
ok "cloud-init and the wait-for-network units are off"

# Plymouth hands over rather than blinking out. Without --retain-splash the
# splash is torn down at multi-user.target and the screen is bare until the
# installer paints, which on a slow machine is a second of black. With it the
# last frame stays in the framebuffer until something draws over it.
install -d "$AIR/etc/systemd/system/plymouth-quit.service.d"
cat > "$AIR/etc/systemd/system/plymouth-quit.service.d/10-retain-splash.conf" <<'DROPIN'
# Generated by build.sh.
[Service]
ExecStart=
ExecStart=-/usr/bin/plymouth quit --retain-splash
DROPIN
ok "the splash stays up until something draws over it"

# ── tty1 is the installer, on kmscon ──────────────────────────────────────────
# kmscon replaces the Linux console on tty1: TrueType fonts at a size worked
# out from the panel, full colour, and the mouse. The raw console has a bitmap
# font, sixteen CGA colours and no scaling, which is what made the first text
# installer unreadable on a retina MacBook. starch-session runs in place of a
# login prompt: the installer, then a root shell.
#
# kmsconvt@.service has OnFailure=getty@%i.service. If kmscon cannot start on
# some machine, tty1 falls back to releng's root autologin, and .zlogin below
# starts the installer on the plain console, where starch-install sets a
# readable font and palette itself. Only tty1: the other VTs stay ordinary
# root consoles, because enabling kmsconvt@ as autovt@ would take them all.
install -d "$AIR/etc/kmscon"
cat > "$AIR/etc/kmscon/kmscon.conf" <<'KMSCON'
# Written by starch's build.sh.
font-name=JetBrains Mono
term=xterm-256color
no-issue
mouse
# Catppuccin Mocha, as everywhere else in starch.
palette=custom
palette-black=30,30,46
palette-red=243,139,168
palette-green=166,227,161
palette-yellow=249,226,175
palette-blue=137,180,250
palette-magenta=180,190,254
palette-cyan=148,226,213
palette-light-grey=186,194,222
palette-dark-grey=88,91,112
palette-light-red=243,139,168
palette-light-green=166,227,161
palette-light-yellow=249,226,175
palette-light-blue=137,180,250
palette-light-magenta=180,190,254
palette-light-cyan=148,226,213
palette-white=205,214,244
palette-foreground=205,214,244
palette-background=30,30,46
# The installer rewrites these when a layout other than US is chosen, and
# restarts kmscon so the keys typed into it match the keyboard.
xkb-layout=us
KMSCON
install -d "$AIR/etc/systemd/system/kmsconvt@tty1.service.d" \
           "$AIR/etc/systemd/system/getty.target.wants"
cat > "$AIR/etc/systemd/system/kmsconvt@tty1.service.d/starch.conf" <<'DROPIN'
# Generated by build.sh: the installer instead of a login prompt.
[Service]
ExecStart=
ExecStart=/usr/bin/kmscon --vt=%I --no-switchvt --login -- /usr/local/bin/starch-session
DROPIN
ln -sf /usr/lib/systemd/system/kmsconvt@.service \
    "$AIR/etc/systemd/system/getty.target.wants/kmsconvt@tty1.service"

# The fallback: releng's root autologin on the plain console. Not exec, so
# quitting the installer leaves the shell. STARCH_SHELL guards against
# re-entry from a nested login shell, and from starch-session's own shell.
cat >> "$AIR/root/.zlogin" <<'ZLOGIN'

# starch: tty1 opens the installer when kmscon could not. Quitting leaves this shell.
if [[ $(tty) == /dev/tty1 && -z ${STARCH_SHELL:-} ]]; then
    export STARCH_SHELL=1
    starch-install
    print "\n  starch-install  runs the installer again.\n"
fi
ZLOGIN
ok "tty1 runs the installer on kmscon, the plain console behind it"

# ── live wireless ─────────────────────────────────────────────────────────────
# The install needs no network, but the live console is still a working Arch
# medium, and a MacBook whose card wants wl has no wireless on it unless the
# driver is chosen before the network comes up. broadcom-live does that from
# the same list install.sh uses for the installed system.
#
# x86_64 only, like the driver itself: no Apple silicon VM has the card.
install -d "$AIR/usr/local/lib/starch"
install -d "$AIR/etc/systemd/system/multi-user.target.wants"
if [[ $ARCH == x86_64 ]]; then
install -m 755 "$HERE/installer/broadcom-live" "$AIR/usr/local/lib/starch/broadcom-live"
cat > "$AIR/etc/systemd/system/starch-broadcom.service" <<'EOF'
[Unit]
Description=Select the Broadcom wireless driver for this machine
DefaultDependencies=no
After=systemd-udevd.service
Before=iwd.service systemd-networkd.service NetworkManager.service network-pre.target
Wants=network-pre.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/lib/starch/broadcom-live

[Install]
WantedBy=multi-user.target
EOF
ln -sf ../starch-broadcom.service \
    "$AIR/etc/systemd/system/multi-user.target.wants/starch-broadcom.service"
ok "live session picks its own wireless driver"
fi

# ── stop the image rebuilding the linker cache on every boot ──────────────────
# ldconfig.service is "Rebuild Dynamic Linker Cache", and it is conditioned on
#
#   ConditionNeedsUpdate=|/etc
#
# which is true whenever /usr is newer than the .updated stamp in /etc. A fresh
# airootfs has no such stamp, so the condition holds on every boot of every
# copy of the medium — and ldconfig walking every library through a compressed
# squashfs takes upwards of forty seconds, shown on the details screen as
#
#   [ * ] A start job is running for Rebuild Dynamic Linker Cache (40s / no limit)
#
# systemd-update-done writes the stamps with /usr's own timestamp, which is
# exactly what the condition compares against. ldconfig runs first so the cache
# being stamped as current is also correct.
#
# customize_airootfs.sh is the only hook that runs inside the chroot, after
# everything else has finished touching /etc. mkarchiso warns that it is
# deprecated and deletes it after running, so nothing of it reaches the image.
install -d "$AIR/root"
cat > "$AIR/root/customize_airootfs.sh" <<'CUSTOMIZE'
#!/usr/bin/env bash
# Run by mkarchiso inside the airootfs, then deleted. See build.sh.
#
# Deliberately cannot fail the build, but for the aarch64 kernel's name. The
# worst case without the rest is a slower boot or a console that has to start
# NetworkManager by hand.
set -u

# ── networking: NetworkManager, so nmtui works ───────────────────────────────
# archiso ships iwd + systemd-networkd. nmtui is the friendliest way onto a
# network from a console, and it is NetworkManager's.
#
# systemctl rather than hand-made .wants symlinks: NetworkManager carries
# Alias= and Also= units for D-Bus activation, and symlinks miss them.
systemctl enable  --no-reload NetworkManager.service \
    || echo "  could not enable NetworkManager"
systemctl disable --no-reload iwd.service systemd-networkd.service \
                              systemd-networkd.socket >/dev/null 2>&1 || true

# Not optional, and not redundant: `systemctl enable NetworkManager.service`
# carries Also=NetworkManager-wait-online.service, so the line above *creates*
# network-online.target.wants/NetworkManager-wait-online.service as a side
# effect. That is the family of unit that put a ninety second countdown on the
# screen. It has to be taken back off, and it has to happen after the enable.
systemctl disable --no-reload NetworkManager-wait-online.service >/dev/null 2>&1 || true

# getty@tty1 is enabled by systemd's preset, and kmsconvt@tty1 conflicts with
# it. Both wanted by getty.target is a transaction that can go either way, so
# getty@tty1 goes; kmscon's OnFailure= still starts it when kmscon cannot run.
rm -f /etc/systemd/system/getty.target.wants/getty@tty1.service

# /etc/resolv.conf is a symlink to resolved's stub. NetworkManager's default
# backend wants to write that file itself, will not overwrite a symlink, and
# the result is an address and a route and no name resolution at all — which
# is exactly what the first medium to ship with NetworkManager did.
install -d /etc/NetworkManager/conf.d
cat > /etc/NetworkManager/conf.d/dns-systemd-resolved.conf <<'NMDNS'
# Written by the starch build. resolv.conf is resolved's stub, so DNS has to
# go to resolved over D-Bus rather than into a file NetworkManager cannot
# write.
[main]
dns=systemd-resolved
NMDNS

# ── aarch64: the kernel under the name the boot entries use ──────────────────
# Arch Linux ARM's linux-aarch64 installs /boot/Image, an uncompressed kernel
# with an EFI stub (systemd-boot cannot load the Image.gz beside it). releng's
# entries, and mkarchiso's copy onto the ISO, name /boot/vmlinuz-linux, as
# Arch's kernel package provides. The initramfs already has the right name:
# linux-aarch64's preset writes /boot/initramfs-linux.img, built with releng's
# archiso hooks from mkinitcpio.conf.d. Nothing here is the installed system,
# which boots /Image directly. This one cannot be skipped quietly: without it
# the build fails later, at the copy, with no reason given.
if [ -f /boot/Image ] && [ ! -e /boot/vmlinuz-linux ]; then
    mv /boot/Image /boot/vmlinuz-linux || { echo "  could not rename /boot/Image"; exit 1; }
    echo "  /boot/Image is /boot/vmlinuz-linux on the medium"
fi

ldconfig || echo "  ldconfig failed; the first boot will rebuild the cache"
if [ -x /usr/lib/systemd/systemd-update-done ]; then
    /usr/lib/systemd/systemd-update-done || echo "  could not write the .updated stamps"
else
    echo "  systemd-update-done is missing; ldconfig.service will run at boot"
fi
exit 0
CUSTOMIZE
chmod 755 "$AIR/root/customize_airootfs.sh"
ok "linker cache stamped at build time, NetworkManager for the console"

# ── the installer ─────────────────────────────────────────────────────────────
# The launcher on PATH; the front end, back end and kmscon session beside
# broadcom-live, where nobody runs them by hand.
install -d "$AIR/usr/local/bin" "$AIR/usr/local/lib/starch/starch_installer"
install -m 755 "$HERE/installer/starch-install" "$AIR/usr/local/bin/starch-install"
install -m 755 "$HERE/installer/starch-session" "$AIR/usr/local/bin/starch-session"
install -m 755 "$HERE/installer/starch-backend" "$AIR/usr/local/lib/starch/starch-backend"
for f in __init__.py __main__.py app.py system.py app.tcss; do
    install -m 644 "$HERE/installer/starch_installer/$f" "$AIR/usr/local/lib/starch/starch_installer/$f"
done
ok "installer: Textual front end, back end, kmscon session"

# archiso needs every airootfs file's mode declared in profiledef.sh: it copies
# the airootfs with --no-preserve=mode, so anything undeclared arrives as 644
# and a script silently does nothing.
python3 - "$PROFILE" "$ARCH" <<'PY'
import re, sys, pathlib
pd = pathlib.Path(sys.argv[1]) / "profiledef.sh"
s = pd.read_text()
extra = '''  ["/usr/local/bin/starch-install"]="0:0:755"
  ["/usr/local/bin/starch-session"]="0:0:755"
  ["/usr/local/lib/starch/starch-backend"]="0:0:755"
'''
if sys.argv[2] == "x86_64":
    extra += '''  ["/usr/local/lib/starch/broadcom-live"]="0:0:755"
'''
extra += '''\
  ["/usr/local/share/lucent/install.sh"]="0:0:755"
  ["/usr/local/share/lucent/lucent-config/lucent-config"]="0:0:755"
  ["/usr/local/share/lucent/config/hypr/scripts/"]="0:0:755"
'''
s = re.sub(r'(file_permissions=\(\n)', r'\1' + extra, s, count=1)
pd.write_text(s)
print("    ✓ file permissions declared")
PY

if [[ $ASSEMBLE_ONLY -eq 1 ]]; then
    step "Assembled (not built)"
    echo "    profile: $PROFILE"
    echo "    packages: $(wc -l < "$PKGLIST") on the live system"
    echo "    offline repository: not assembled (needs root to download)"
    printf '\n    Build it with:  sudo %s\n\n' "$0"
    exit 0
fi

[[ $EUID -eq 0 ]] || die "mkarchiso needs root:  sudo $0"

# ── the offline repository ────────────────────────────────────────────────────
# Every package the installer can ask for, with everything they depend on,
# downloaded into the airootfs beside the official databases they were resolved
# against. On the medium, pacstrap and install.sh read them through file://
# servers and check every signature against those databases, exactly as they
# would from a mirror: the packages are the same files, frozen at build time.
#
# What can be asked for:
#   - what the installer pacstraps, for every machine it might meet: both
#     microcode packages, btrfs-progs, the splash and the console font
#   - everything install.sh can install, read out of it by
#     extract-packages.sh — every GPU vendor's drivers, the Broadcom driver
#     and its headers, because which of them a machine needs is install.sh's
#     decision on that machine, not this build's
#
# A fresh database directory, so pacman sees nothing as installed and
# downloads the whole dependency tree. The packages from localrepo/ resolve
# too, and are kept in their own repository on the medium rather than mixed
# into the official one.
#
# The repositories are the ones the installed system's pacman.conf lists, as
# its pacman package ships it, because install.sh syncs every one of them
# through the medium: a repository whose database is missing fails the whole
# sync. Arch Linux ARM has two more than Arch. Nothing the install asks for
# comes from alarm or aur today, so for those it is the database that matters.
case $ARCH in
    x86_64)  REPOS=(core extra) ;;
    aarch64) REPOS=(core extra alarm aur) ;;
esac
step "Downloading the offline repository"
REPO_DIR="$AIR/usr/share/starch/repo"
LOCAL_DIR="$AIR/usr/share/starch/local"
DBPATH="$WORK/offline-db"
CONF="$WORK/offline-pacman.conf"
rm -rf "$REPO_DIR" "$LOCAL_DIR" "$DBPATH"
install -d "$REPO_DIR" "$LOCAL_DIR" "$DBPATH"
# The host's mirrors, but as Server lines this script owns rather than an
# Include, so a broken mirror can be dropped and the sync tried again.
mapfile -t MIRRORS < <(sed -n 's/^[[:space:]]*Server[[:space:]]*=[[:space:]]*//p' \
                       /etc/pacman.d/mirrorlist)
(( ${#MIRRORS[@]} )) || die "no Server lines in /etc/pacman.d/mirrorlist"

write_offline_conf() {  # write_offline_conf <first mirror index>
    local m
    {
        # Not the build host's [options]: an IgnorePkg or CacheDir there would
        # quietly change what lands on the medium.
        printf '[options]\nArchitecture = auto\nSigLevel = Required DatabaseOptional\n'
        printf 'ParallelDownloads = 5\n'
        for repo in "${REPOS[@]}"; do
            printf '\n[%s]\n' "$repo"
            for m in "${MIRRORS[@]:$1}"; do printf 'Server = %s\n' "$m"; done
        done
        if (( USE_LOCALREPO )); then
            printf '\n[%s]\nSigLevel = Optional TrustAll\nServer = file://%s\n' "$LOCALDB" "$LOCALREPO"
        fi
    } > "$CONF"
}

# How many packages a sync database lists; 0 for a missing or empty one.
db_entries() {
    bsdtar -tf "$1" 2>/dev/null | grep -c '/desc$' || true
}

# The installer's pacstrap list, for every machine it might meet. It is
# install_base in installer/starch-backend too: change both. On aarch64 the
# kernel is ALARM's, there is no microcode, and the keyring is named because
# nothing depends on it (see the live package list above).
case $ARCH in
    x86_64)  offline_pkgs=(base linux linux-firmware sudo networkmanager dosfstools
                           intel-ucode amd-ucode btrfs-progs plymouth terminus-font) ;;
    aarch64) offline_pkgs=(base linux-aarch64 archlinuxarm-keyring linux-firmware sudo
                           networkmanager dosfstools btrfs-progs plymouth terminus-font) ;;
esac
mapfile -t -O "${#offline_pkgs[@]}" offline_pkgs < <("$HERE/extract-packages.sh")

# A mirror part way through its own sync can answer 200 with an empty
# database. pacman takes the first mirror that answers and stores what it
# got, the databases are not signed, so nothing complains — every package
# in that repository is then "target not found", which is how it showed up
# on 2026-10-31 (us.mirrors.cicku.me, a 0-byte extra.db). So each database
# is checked, and a sync that gets an empty one drops the mirror that served
# it and tries again from the next.
first=0
while :; do
    (( first < ${#MIRRORS[@]} )) || die "every mirror in /etc/pacman.d/mirrorlist served an empty database"
    write_offline_conf "$first"
    rm -rf "$DBPATH/sync"
    pacman --config "$CONF" --dbpath "$DBPATH" -Sy >/dev/null \
        || die "could not sync package databases for the offline repository"
    bad=""
    for repo in "${REPOS[@]}"; do
        (( $(db_entries "$DBPATH/sync/$repo.db") > 0 )) || bad+=" $repo"
    done
    [[ -z $bad ]] && break
    warn "${MIRRORS[first]} served an empty${bad} database; trying the next mirror"
    (( first++ )) || true
done
(( first == 0 )) || ok "databases from ${MIRRORS[first]}"

# Everything both halves will ask for has to exist, before two gigabytes are
# downloaded rather than after: the live system's list, which releng can grow
# with a package this repository lacks (on aarch64 especially, where releng is
# written for a port that is not Arch Linux ARM), and the offline list.
for _list in live offline; do
    if [[ $_list == live ]]; then mapfile -t _want < <(grep -vE '^[[:space:]]*(#|$)' "$PKGLIST"); else _want=("${offline_pkgs[@]}"); fi
    if ! _err="$(pacman --config "$CONF" --dbpath "$DBPATH" -Sp --noconfirm --print-format '%n' \
                 "${_want[@]}" 2>&1 >/dev/null </dev/null)"; then
        die "the $_list package list does not resolve against ${REPOS[*]}:
$(grep -E 'target not found|unable to satisfy|conflict' <<<"$_err" | sed 's/^/      /')"
    fi
done
ok "the live and offline package lists resolve"

# mkarchiso installs the live system with the profile's pacman.conf, which
# reads the same mirrorlist; left alone, it went back to the mirror just
# dropped and failed on the same empty database, after the offline repository
# had downloaded fine. So it gets the list that passed, as Server lines.
# Build time only: the medium's own /etc/pacman.conf is the pacman package's.
servers="$(printf 'Server = %s\n' "${MIRRORS[@]:$first}")"
awk -v servers="$servers" '
    /^[[:space:]]*Include[[:space:]]*=[[:space:]]*\/etc\/pacman\.d\/mirrorlist/ { print servers; next }
    { print }
' "$PROFILE/pacman.conf" > "$PROFILE/pacman.conf.new" && mv "$PROFILE/pacman.conf.new" "$PROFILE/pacman.conf"
pacman --config "$CONF" --dbpath "$DBPATH" --cachedir "$REPO_DIR" \
       -Sw --noconfirm "${offline_pkgs[@]}" \
    || die "could not download the offline repository"
for repo in "${REPOS[@]}"; do cp "$DBPATH/sync/$repo.db" "$REPO_DIR/"; done

# The AUR packages go to their own repository, with their own database.
if (( USE_LOCALREPO )); then
for f in "$LOCALREPO"/*.pkg.tar.*; do
    [[ $f == *.sig ]] && continue
    rm -f "$REPO_DIR/$(basename "$f")"
done
cp "$LOCALREPO"/*.pkg.tar.* "$LOCAL_DIR/"
# repo-add writes starch-local.db as a symlink to the .db.tar.zst; cp follows
# it, so the medium gets a plain file under the name pacman asks for.
cp "$LOCALREPO/$LOCALDB".db "$LOCALREPO/$LOCALDB".files "$LOCAL_DIR/" \
    || die "localrepo/ has no $LOCALDB database — run ./tools/build-aur-x86_64.sh"
fi
rm -f "$REPO_DIR"/*.part

n=$(ls "$REPO_DIR"/*.pkg.tar.* 2>/dev/null | grep -vc '\.sig$')
size=$(du -sh "$REPO_DIR" | cut -f1)
ok "offline repository: $n packages, $size"
(( USE_LOCALREPO )) && ok "starch-local: $(ls "$LOCAL_DIR"/*.pkg.tar.* | grep -vc '\.sig$') package(s)"

step "Building"
echo "    This downloads ~2GB and takes 10-30 minutes."
mkarchiso -v -w "$WORK" -o "$OUT" "$PROFILE"

step "Done"
ls -lh "$OUT"/*.iso
