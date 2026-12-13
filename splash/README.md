# Boot splash

A Plymouth theme. **Escape switches to the text**, which is why this is
Plymouth and not just `quiet`.

On the medium, Escape can give a blank screen: by the time the splash is up the
kernel is quiet and systemd has finished, so there is nothing to show until the
installer draws. The machine has not hung. Showing more status messages does not
help, because none are produced in that window; `plymouth-quit` runs with
`--retain-splash` so that the splash covers it.

## Regenerating the artwork

The images are made by the scripts beside them, with ImageMagick, and land in
`theme/`:

```bash
./logo.sh          # mark + wordmark   -> watermark.png
./spinner.sh 36    # the ring of dots  -> throbber-NNNN.png
./dialog.sh        # the password dialog's pieces
./mock.sh 1920 1080 mock.png   # what a panel will show, to judge it without a boot
```

## What two-step requires

`lock.png`, `entry.png` and `bullet.png` are not optional, even on a machine that
never asks for a password. two-step loads them when it *shows* the splash, so
without one it fails to start and Plymouth falls back to a plain screen with a
row of dots. `plymouth.debug=file:/dev/ttyS0` on the kernel command line shows
it:

    00:00:02.153 two-step/plugin.c:1866:show_spl : loading lock image
    00:00:02.153 ply-boot-splash.c:553:ply_b     : can't show splash: No such file or directory

`animation-*.png` frames are optional.

## Sizing

Plymouth draws the watermark at its native size and doubles it on a hidpi
output, so it is drawn for 1080p, 440px tall. It is anchored at its centre, so
the throbber below has to clear half its height.

## Where it is installed

`build.sh` puts the theme, the initramfs hook and the kernel arguments on the
medium. `installer/starch-backend` puts the same three on the installed system.
It is not lucent's, because lucent also runs on machines whose boot is not its to
change.
