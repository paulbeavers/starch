# Working on starch

Install media that produces an Arch + Hyprland desktop and then leaves nothing
of itself behind. `README.md` explains the idea; this file is the things that
are not visible from the code and that cost real time to learn.

## The principle: an install is native Arch

**What starch installs must be the system you would get by installing Arch by
hand, following the install guide, and then running lucent's `install.sh`.**
Same packages, same install reasons, same enabled units, same files in `/etc`.
This is the design principle everything else serves, and it is the test for
any change: if a hand-installed machine would not have it, a starch machine
must not either, and the other way round.

starch adds exactly five things a hand install would not, each on purpose and
each listed here. Anything not on this list is drift:

- the boot splash (plymouth, its theme, the hook, `quiet splash`)
- `SYSTEMD_SULOGIN_FORCE=1` for emergency and rescue mode, because root is locked
- `FONT=` in vconsole.conf on high-density panels
- `broadcom-bt-firmware` from the AUR, on Apple hardware only
- `/var/log/starch-install.log`, the installer's own log

On aarch64 (Apple silicon VMs, below) the reference is a hand install of
Arch Linux ARM by its own guide, then `install.sh`, and the same five apply —
two of them can never fire there.

`tools/install-manifest` prints what the principle compares. Run it on a
starch install and on a hand install of the same hardware and diff the two;
everything in the diff should be on this list.

Speed, offline installs and nicer installers are all worth having, and none of
them is worth breaking this. The install drifted from it once, for six weeks:
on 2026-09-06 Calamares replaced pacstrap with a copy of the live medium, for a
graphical installer that needed no network, and every fix after that was
removing one more thing the copy brought along. It should never have diverged;
the principle was the reason starch existed, and nothing checked it. Prove a
change against it rather than arguing it, with `tools/install-manifest`.

## Two repos

`lucent/` is a submodule: the desktop half — `install.sh`, the Hyprland
config, and `lucent-config`. Almost all desktop changes belong there. After
committing in the submodule, bump the pointer here:

    git -C lucent fetch origin
    git submodule update --remote lucent
    git add lucent && git commit

**The submodule is its own checkout.** Editing `~/lucent` does not
change `starch/lucent`; the build reads the latter. Three things can
disagree — the commit recorded in starch's history, the files checked out in
`lucent/`, and what is on origin. `git pull` updates the first and
never the second. A stale checkout is silent: the build looks perfect and
ships a desktop from weeks ago. So nobody has to keep them in step by hand:

- `build-all-*.sh` run `tools/update-checkout.sh` first, which fast-forwards
  starch, checks out the lucent it records, and stops if it cannot or if
  lucent's `main` has commits starch does not record. Then they re-exec
  themselves, since the update can replace them. `--no-update` skips it.
- `build.sh` run directly only warns that origin has moved on.
- `build.sh` writes both commits into the ISO's volume label (the application
  field, upper-cased, 128 characters), plus "modified" for uncommitted changes.
  `deploy-web.sh` reads it and refuses an ISO when anything that goes into one
  has changed since. `ISO_INPUTS` in `tools/lib.sh` is that list: everything
  `build.sh` reads has to be in it.

## Build

`./build-all-x86_64.sh` from a clean clone builds the PC ISO: it checks out
the submodule and updates both repos, builds the AUR packages and then the
ISO, in that order.
`./build-all-aarch64.sh` builds the Apple silicon VM ISO, in Docker on a Mac.
Each refuses on a machine that cannot build its ISO. Scripts in `tools/` that
serve one architecture carry its name too; `build.sh` serves both and branches
on `uname -m`, so a fix lands in both ISOs. `./build.sh --assemble` builds the
profile with no root in seconds, which is the cheap way to check what would go
on the medium: diff `work-assemble/profile` against
`/usr/share/archiso/configs/releng`. It skips the offline repository, which
needs root to download.

`extract-packages.sh` sources lucent's `lib/packages-arch.sh`, which holds the
Arch `PKGS_*` arrays and nothing else, so a package added there lands in the
medium's offline repository too. Never maintain a second list. What pacstrap
installs is in `installer/base-packages.sh`, which `starch-backend` and
`build.sh` both source. After touching either, look at what moved:

    diff <(./extract-packages.sh) <previous output>

`airootfs/` goes on the medium as it is, and `airootfs.x86_64/` on the PC one
only. `build.sh` stops on a top-level entry in lucent, or a file in `installer/`,
that it does not say to ship or to leave: `wallpapers/` and `defaults/` were both
missing from a published ISO before it did.

To check the repository resolves without a root build — every package, every
dependency, no conflicts — sync a scratch database under fakeroot and ask for
the plan, as `checkupdates` does:

    fakeroot -- pacman --config C --dbpath D -Sy
    pacman --config C --dbpath D -Sp --print-format '%n' <packages>

**Do not edit `build.sh` while a build is running.** Bash reads a script
incrementally; an edit mid-run makes it resume at a byte offset into different
text and die with a syntax error a hundred lines from anything you touched. If
you must, write the whole file atomically and preserve the mode.

## The installer is pacstrap, on purpose

Until October 2026 the install was Calamares cloning the live squashfs and
then removing the live parts. Every removal it missed shipped: the kernel
lived where pacman never updated it, so the first `pacman -Syu` with a kernel
left machines unbootable; logind ignored the lid; the journal lived in RAM;
`sshd_config.d` allowed root password login; ~110 rescue-disk packages stayed
installed as explicit. Nothing about a clone is native by construction, so it
was replaced. **Do not reintroduce copying the medium** to save install time.

`installer/starch-backend` runs what the Arch install guide runs, then
`install.sh --for-user` in a chroot. It asks nothing: `installer/starch_installer`,
a Textual app, asks the questions, writes the answers to `/run/starch/answers.sh`
and drives the back end through a line protocol (`::step`, `::ok`, `::fail`,
`::partial`, `::done`; anything else is log, pacman's own `:: ` lines included). `installer/starch-install` launches it.
Things that are not visible from the code:

- **Offline, through file:// servers.** `build.sh` resolves every package the
  install can ask for against a fresh database and downloads the closure into
  `/usr/share/starch/repo`, beside copies of the `core.db` and `extra.db` it
  resolved against. Signatures are checked against those databases, as from a
  mirror. The AUR packages are a second repository, `starch-local`.
- **During `install.sh` only the target's mirrorlist is swapped**, not
  pacman.conf. `install.sh` edits pacman.conf (ParallelDownloads, multilib),
  and those edits have to survive into the installed system. The real
  mirrorlist is written last.
- **The splash is starch's, so the installer adds it.** lucent's CLAUDE.md
  says `install.sh` does not touch the boot. pacstrap's mkinitcpio.conf uses
  the `systemd` hook, not `udev`; a sed that only knows `udev` drops the splash
  silently. `plymouth` has to come before `sd-encrypt` for a graphical
  passphrase prompt.
- **Boot entries name `/vmlinuz-linux`**, which mkinitcpio's pacman hooks keep
  current. Anything that runs `kernel-install` (Calamares did) writes a copy
  under `/boot/<machine-id>/` that no upgrade touches.
- **Root is locked, so emergency mode needs `SYSTEMD_SULOGIN_FORCE=1`** on
  `emergency.service` and `rescue.service`, or it answers every failed boot
  with "the root account is locked".
- **The front end draws on kmscon, not the Linux console.** The raw console
  has sixteen CGA colours, a bitmap font and no scaling; a gum installer on it
  was unreadable on a retina MacBook (dark blue on black, tiny text, pushed to
  one side). kmscon sizes its font from the panel. Its unit falls back to
  getty@tty1 on failure, where `.zlogin` starts the installer on the plain
  console and `starch-install` sets a doubled Terminus and the palette.
- **kmscon only has the glyphs JetBrains Mono has** — the freetype engine does
  no fallback. ◐◓◑◒, braille spinners, ⬤ ✔ ✘ are all missing and draw as boxes.
  Check a new symbol with `fc-query` before using it. Block elements (▊▌▀)
  are in the font but drawn shorter than the cell, so Textual's default
  `tall` and `thick` borders break into stubs; `app.tcss` gives every
  bordered widget a box-drawing border (`round`, `heavy`) instead. The
  headless screenshots do not show this — only a screendump of kmscon does.
- **kmscon reads the keyboard layout at start, through xkb.** Choosing a
  non-US layout rewrites `xkb-layout` in `/etc/kmscon/kmscon.conf`, saves the
  answers, exits 12 and restarts kmscon; the session resumes at the disk step.
  Without that, passwords would be typed in US layout and not work after boot.
  Only console keymaps with an xkb layout are offered, for the same reason:
  systemd's `kbd-model-map` plus `EXTRA_XKB` in `system.py`.
- **"Free space only" shares the ESP but not always `/boot`.** With no room on it,
  or another system's kernels or `loader/`, `/boot` is a separate XBOOTLDR
  partition: two Arch installs use the same kernel names. systemd-boot reads one
  XBOOTLDR per disk, so a disk that has one is refused before anything changes.
  The other system's `loader.conf` is kept.
- **`bootctl` in a chroot leaves the firmware's boot entries alone**, and
  `--variables=yes` there writes one with an all-zero partition ID. A disk of
  our own boots by the fallback path; beside another system `starch-backend`
  adds the entry with `efibootmgr`.
- **A failure before the boot loader is in removes the partitions it added**;
  after it, the event is `::partial` and the machine boots to plain Arch.
- **Test the front end without a VM:** `STARCH_FAKE=1` gives fake disks and a
  fake back end (`fake-backend.sh`, `FAKE_FAIL=<step>` to fail one), and
  Textual's `App.run_test()` drives it and saves screenshots. **Test the
  install itself in a VM before calling it done** — the first pacstrap
  installer shipped untested and failed on every machine (arch-chroot hides
  `/run`).

## MacBooks: where the support lives now

Intel MacBooks — the 2013 13" and 15" retina Pros above all — are the hardware
this was made on. Each piece below cost real time, and the move off Calamares
moved several of them. Before removing any, read why it is there.

| What | Where | Why |
|---|---|---|
| wl driver choice and blacklist | lucent `install.sh` (`detect_broadcom_wifi`) and `lib/broadcom-ids.sh`, which `installer/broadcom-live` reads too | BCM4360 in the 13" needs `wl`. BCM43602 in the 15" is brcmfmac's; listing it left the 15" with no wireless |
| Kernel headers with `broadcom-wl-dkms` | lucent `install.sh` | dkms lists headers as optional; without them no module builds. The clone carried headers and hid it |
| Bluetooth firmware | `starch-backend` pacstraps `broadcom-bt-firmware` from `starch-local` when DMI says Apple | AUR-only; reached installs only through the clone before |
| Live wireless | `installer/broadcom-live`, plus `broadcom-wl-dkms dkms linux-headers` in the live package list | the medium has to pick the driver at boot, before NetworkManager |
| Retina console | kmscon on the medium; `starch-install` doubles Terminus on the plain-console fallback; `FONT=ter-v32b` in the target's vconsole.conf | 8x16 on 2560/2880-wide panels is unreadable — including the LUKS prompt |
| Mac keyboard, notch, Parallels | lucent | see lucent's CLAUDE.md |

**Open and parked: a MacBookPro11,5 never wakes from suspend.** This is the
mid-2015 15" (Iris Pro plus AMD Cape Verde), not the 2013 model. It hangs hard
on a starch install, with no Caps Lock light. What tests on the machine showed:

- Forcing s2idle still hangs, and so does unloading brcmfmac.
- `pm_test=devices` hangs, so it is a driver's resume, not firmware.
- `module_blacklist=radeon,amdgpu` makes the devices test come back, so **radeon
  is the cause**. `radeon.si_support=0 amdgpu.si_support=1` still hangs.
- pm_trace is useless here: Apple firmware clobbers the RTC, so its "hash matches"
  is a false match. apple-gmux has no module parameters on kernel 7.2.

The next step was given and never run. Set the EFI variable
`gpu-power-prefs-fa4ce28d-b62f-4c99-9cc3-6815686e30f9` to
`\x07\x00\x00\x00\x01\x00\x00\x00` (`chattr -i` first) so firmware boots on the
Intel GPU, power off fully, then test `pm_test` devices and a real suspend. If it
still hangs, add `module_blacklist=radeon,amdgpu`. A black screen is recovered by
an NVRAM reset (Option+Cmd+P+R). The fix belongs in lucent's `install.sh`, gated
on the DMI product or the dGPU's PCI ID, as `/etc` files plus the NVRAM write,
with nothing on the kernel command line. The owner cannot paste output from that
machine, so ask for a few readable lines or a photo.

**The ISO has no live desktop now.** It boots the text installer; Hyprland, the
bar and the theming first run at the first login of an installed machine. When
listing what to check after a build, say that, never "the live session". Two
lessons from the old live desktop, kept because they are about the hardware, not
about Calamares:

- **`start-hyprland` exited immediately on a 2013 13" MacBook Pro** and was
  fine on a 15" and in a VM, which is how it shipped. If anything starts
  Hyprland through the watchdog wrapper on those machines, test it on the 13".
- **Scaled panels are the case VMs never exercise.** Every retina bug in the
  live session (window sizes in physical rather than logical pixels, Qt scaling
  on top of the compositor) passed in a VM, because a VM is unscaled. Judge
  anything display-related on the hardware.

## Testing

`tests/run` runs the tests, and GitHub runs them and shellcheck on every push.
They need lucent checked out, and Textual for the installer's.

`tools/README.md` — a keyboard and screendump driver, a real shell in the guest
over user-mode networking, and a virtual-pointer client for clicking. Between
them a question about a build costs seconds rather than a boot cycle.

`./test-boot.sh --monitor` boots the newest ISO with the QEMU monitor on a
socket.

**The ISO filename carries the release and the build date**
(`starch-2027.01-20261213-x86_64.iso`). More than one debugging session has gone
into a bug that was fixed the day before, on a stick that was burned from
yesterday's file. Check the name against `ls -t out/`.

## The pin is automated now, and it is branch-aware

`~/lucent` has a `post-commit` hook that pushes the commit, moves the
submodule here to it, commits the bump and pushes that too. It exists because
forgetting the pin shipped two ISOs missing the fixes they were built for.

It acts **only when both repos are on `main`**. A commit on a release branch
such as `2026-09` is a fix for something already shipped, and pinning `main` to
it would drag the next release backwards. Release branches are cut in both
repos at the same point; `2026-09` records the September ISO exactly, submodule
pin included.

## Editing a script while a build is running

bash reads a script incrementally, so a running build picks up edits mid-file
and dies on a half-written line. `rename()` is atomic and a running process
keeps its descriptor on the old inode — so write the new version to a temp file
in the same directory and `mv` it over. Verified by inode number before and
after. The same applies to anything `build.sh` reads while it runs.

## Publishing

`./tools/deploy-web.sh` publishes `web/` and the newest ISO to S3 under its
release (`starch-2026.09-x86_64.iso`) with a `latest` alias made by server-side
copy. It skips the upload when the local sha256 matches the one published
beside the last release, and invalidates CloudFront — uploading to S3 is not
publishing. The page is refused when `web/` is not what is on GitHub, because
two machines publish.

**Every ISO is uploaded with a signature**, or not at all. `signing-key.asc` is
the public key and the only setting; README's "Signing" has how to make it and
how to copy its secret half to the other machine.

**The release is the `RELEASE` file, not the build date.** `build.sh` writes it
into the ISO's label, which `deploy-web.sh` reads back, and into its filename
before the build date. A release is tagged in both repos without the century
(`26.12` for `2026.12`) when it is published, and `RELEASE` on `main` then
moves to the next one. An ISO of a tagged release that is not what was tagged
is refused. `latest` and the page follow the newest release, not the last one
published, and a checkout of an older release leaves the page alone.

lucent has a `RELEASE` of its own, shown on lucent-config's About page, and
`build.sh` stops when the two differ. Move both together.

To patch a release that is out: branch `2026-12` from tag `26.12` in both
repos, put `2026.12.1` in both `RELEASE` files, commit the fix in lucent, record it in
starch by hand (the hook acts only on `main`), push both, then build, publish
and tag `26.12.1` from there. **The `26.12` tag is older than `RELEASE`**, so a
branch from it needs the commits that added `RELEASE` cherry-picked first, in
both repos.

`./tools/deploy-cdn.sh` owns bucket access: certificate, distribution, Origin
Access Control, the policy naming that one distribution, the Route 53 alias, and
the security headers. Only it writes the bucket policy; a publish script that
also wrote one would undo the lockdown every time someone fixed a typo. Both
take `--dry-run`.

## Setting up a fresh machine

The two repos sit side by side, because lucent's post-commit hook finds starch
at `../starch`. Hooks live in `.git`, so a clone has none until it is installed:

    mkdir -p ~/gitwork && cd ~/gitwork
    git clone git@github.com:paulbeavers/lucent.git
    git clone --recurse-submodules git@github.com:paulbeavers/starch.git
    lucent/tools/git-hooks/install

The submodule's address is https, so that anyone can build. To push from inside
`starch/lucent`, set its push address as README's layout section says.

Elsewhere in this file `~/lucent` means that checkout, `~/gitwork/lucent`.
`aws login` is needed before publishing. Both repos are public, so private notes
and session history do not go in them.

## Working with the owner

- Commit and push when asked, usually "push it". Say what is ready and wait.
- The owner builds ISOs and tests on real hardware. Hand over what to check.
- For a machine or VM you cannot reach, write the diagnostic as a script they can
  copy over, which saves its output to a file they can bring back. Pasted
  one-liners do not survive that trip.
- Before writing a theory down as fact, get it confirmed on the machine.

## The aarch64 ISO, for Apple silicon VMs

Started 2026-12-07: the same installer, for UTM and VMware Fusion on Apple
silicon. Arch has no official aarch64 repository (Collabora's Holo Core port
is a preview), so it is **Arch Linux ARM**, and archiso has built aarch64
since 91. One set of scripts, branching on `uname -m`; README's "For Apple
silicon" has the table of differences. What is not visible from the code:

- **releng's `packages.aarch64` is for Arch's port, not ALARM.** It names
  `linux`, `linux-dtbs`, `stubble`, `edk2-shell`, `ghostty-terminfo`, which
  ALARM lacks or names differently; build.sh maps them, and checks both lists
  against the synced databases before downloading, so the next one releng adds
  fails in seconds with its name.
- **The kernel is `/boot/Image`, installed by the package**, not a hook.
  mkarchiso copies `/boot/vmlinuz-*`, so `customize_airootfs.sh` renames it on
  the medium only. The installed system boots `/Image`; `Image.gz` is beside
  it and systemd-boot cannot load it on arm64.
- **The squashfs is compressed with the arm64 branch filter only.** releng
  says `-Xbcj x86,arm64`, and ALARM's kernel has no x86 decoder
  (`CONFIG_XZ_DEC_X86` unset), so the blocks mksquashfs gave the x86 filter
  were unreadable on the medium: "xz decompression failed, data probably
  corrupt", the same blocks every time, while the image's sha512 matched.
  It looked like Fusion's virtual CD; it was not. Found on the first install
  (2026-12-07), which lost a wallpaper and stopped.
- **`archlinuxarm-keyring` must be named.** Nothing depends on it; without it
  in the live list pacstrap verifies nothing, and without it in the target
  pacman cannot verify its own packages. ALARM's `base` pulls only
  `archlinux-keyring`.
- **The medium carries all four ALARM databases** (core, extra, alarm, aur)
  though nothing comes from the last two: install.sh syncs every repository
  the target's pacman.conf lists, through the medium, and one missing database
  fails the sync.
- **ALARM's mirrorlist ships with its geo mirror enabled**; the installer
  leaves it as it is. `geo.mirror.pkgbuild.com` has no aarch64.
- **No AUR packages, no Broadcom, no microcode on aarch64.** `build-aur-x86_64.sh`
  exits, build.sh has no `starch-local`, the installer never offers it.
- Checked against ALARM's databases on 2026-12-07, by resolving every list
  with its dependencies: everything in `install.sh`, the pacstrap list and the
  live list exists, about 700 packages, all from core and extra.
- **Built in Docker on the Mac**, by `tools/build-in-docker-aarch64.sh`: a privileged
  container made from ALARM's signed root filesystem, with archiso built from
  Arch's PKGBUILD. An ALARM VM as build host was tried first and abandoned
  (the console froze in Fusion). pacman 7's download sandbox fails under
  Docker's seccomp profile, hence `--disable-sandbox` in the Dockerfile only.
- **Installs and runs in VMware Fusion** (2026-12-11, `starch-2026.12.11`),
  after two lucent fixes it needed: `systemd-detect-virt` answers
  `container-other` inside arch-chroot, so every starch install in a VM had
  thought it was bare metal (lucent now asks `--vm`); and SDDM's greeter needs
  `QT_QUICK_BACKEND=software` through `GreeterEnvironment`, or it dies on its
  first frame under VMware and leaves a black screen. Not yet tested in UTM.

## Virtual machines on Apple silicon

Parallels is ruled out by its price, so the guests run under UTM and VMware
Fusion. **lucent works in both** (owner-confirmed, Fedora guests); lucent's
CLAUDE.md has the workarounds. Still open:

- **Everything is soft in UTM when scaled.** It is host-side, not lucent: with
  Retina mode off, macOS stretches a half-density guest. Suggested and not tried:
  Retina mode on in the VM's display settings, then scale 2 (or about 1.6) in
  lucent-config.
- **Why Hyprland refuses GPU buffers under VMware is not established.** The fixes
  are workarounds and may need revisiting after a Hyprland update. mpv is not
  covered there and needs `vo=wlshm` by hand.
- **A self-contained Mac app like Try Omarchy** (not started; ARM disk image and
  Mac launcher, in its own repo). The recommended route is to fork
  github.com/omacom/try-omarchy (MIT) with an Arch Linux ARM and lucent guest, and
  no Omarchy in it. It is QEMU on HVF with about 35 patches and VirGL on Apple's
  OpenGL, a Swift launcher, and a guest image built by pacstrap in an ARM64
  container. As of 2026-10-25 Arch Linux ARM has every lucent desktop package
  except x86 and Mac hardware items. The Mac side needs macOS and Xcode, so the
  owner builds and tests it, and distributing it needs an Apple Developer ID.

## Open work as of 2026-12-13

`2026.12.1` is live for both architectures and tagged `26.12.1`; `main` is
2027.01.

- **Install the aarch64 `2026.12.1` ISO in a VM.** Only the x86_64 one has been
  installed from (2026-12-13, hypridle running).
- **Make the signing key.** Nothing can be published without it; README's
  "Signing" has the commands. Then run `./tools/deploy-cdn.sh` once, which turns
  the website's security headers on.
- **2027.01 has been installed in a VM only.** Still to see on hardware: the
  trackpad settings on an Intel MacBook, an NVIDIA card older than Turing, two
  real monitors, and lock, suspend and wake. The aarch64 ISO has not been built
  since `build.sh` was reorganised.
- **Make the offline repository download survive a stall.** Offered, not done.
  `build.sh` deletes the repository before downloading, so a retry restarts the
  whole 2 GiB. It could retry and keep what it has, clearing partial files
  between tries. It failed a build on 2026-11-02: `mirrors.kernel.org` stalled
  and `mirrors.logal.dev` cannot resume. Until then, comment such mirrors out in
  `/etc/pacman.d/mirrorlist` and build again.

## Do not run sudo from a tool call

There is no TTY, so sudo cannot prompt, and PAM counts each failure. With
`deny=3` three calls in one chain lock the user out of sudo for ten minutes.
Hand them the command instead. Prove a root-owned layout by installing into a
scratch prefix under `/tmp` first — that costs nothing when it is wrong.
