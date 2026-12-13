# The aarch64 build machine, as a container: Arch Linux ARM with archiso.
# tools/build-in-docker-aarch64.sh makes the base image from ALARM's signed root
# filesystem and builds this on top. See that script.
FROM starch-alarm-base

# Set by the script to the current month, to have the packages below fetched
# again when it changes.
ARG MONTH

# ALARM's root filesystem ships with an empty keyring. Everything archiso
# depends on is installed here, so that makepkg below needs no root.
#
# --disable-sandbox: Docker's default seccomp profile does not allow pacman's
# download sandbox. Only for this image; the ISO build runs privileged.
RUN echo "packages as of $MONTH" \
 && pacman-key --init \
 && pacman-key --populate archlinuxarm \
 && pacman -Syu --disable-sandbox --noconfirm --needed \
        base-devel git python python-docutils sudo \
        arch-install-scripts dosfstools e2fsprogs erofs-utils libarchive \
        libisoburn mtools squashfs-tools \
 && pacman -Scc --noconfirm

# Arch Linux ARM does not package archiso. It is arch=any, so Arch's own
# PKGBUILD builds here, from its maintainers' signed tag. makepkg will not run
# as root, hence the user.
ARG ARCHISO_KEYS="991F6E3F0765CF6295888586139B09DA5BF0D338 BB8E6F1B81CF0BB301D74D1CBF425A01E68B38EF"
RUN useradd -m builder \
 && su builder -c "cd ~ \
      && git clone https://gitlab.archlinux.org/archlinux/packaging/packages/archiso.git \
      && gpg --keyserver hkps://keyserver.ubuntu.com --recv-keys $ARCHISO_KEYS \
      && cd archiso && makepkg --nocheck --noconfirm" \
 && pacman -U --disable-sandbox --noconfirm /home/builder/archiso/archiso-*.pkg.tar.* \
 && rm -rf /home/builder/archiso \
 && git config --system --add safe.directory '*'

WORKDIR /starch
