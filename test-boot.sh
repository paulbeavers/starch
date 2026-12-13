#!/usr/bin/env bash
# Boot the built x86_64 ISO in QEMU, so it can be checked without burning a USB.
#
#     ./test-boot.sh              boot the newest ISO, graphical window
#     ./test-boot.sh --installed  boot what is already on the test disk instead
#     ./test-boot.sh --headless   serial console only, for a machine with no display
#     ./test-boot.sh --bios       legacy BIOS instead of UEFI
#     ./test-boot.sh --monitor    also expose QEMU's monitor on a unix socket
#
# Booting the ISO resets the firmware's variable store first: after an install it
# holds a boot entry for the test disk, which the firmware prefers over the CD
# whatever -boot says.
set -euo pipefail

HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ISO="$(ls -t "$HERE"/out/starch-*-x86_64.iso 2>/dev/null | head -1 || true)"

# Not in out/, which belongs to root because build.sh runs under sudo.
VMDIR="$HERE/.vm"
mkdir -p "$VMDIR" || { echo "cannot create $VMDIR" >&2; exit 1; }
[[ -n $ISO ]] || { echo "no x86_64 ISO in $HERE/out — run ./build-all-x86_64.sh first" >&2; exit 1; }

command -v qemu-system-x86_64 >/dev/null || {
    echo "qemu is not installed:  sudo pacman -S qemu-desktop edk2-ovmf" >&2; exit 1; }

# virtio-vga-gl refuses to start unless the display has GL turned on.
MODE=uefi; MONITOR=0; INSTALLED=0
DISPLAY_ARGS=(-device virtio-vga-gl -display "gtk,gl=on")
for a in "$@"; do
    case "$a" in
        --installed) INSTALLED=1 ;;
        --headless) DISPLAY_ARGS=(-nographic) ;;
        --bios)     MODE=bios ;;
        --monitor)  MONITOR=1 ;;
        *) echo "unknown option: $a" >&2; exit 1 ;;
    esac
done

args=(
    -m 4G -smp 4 -enable-kvm
    -cpu host
    # A disk, so an install can actually be exercised — and so --installed has
    # something to boot afterwards.
    -drive "file=$VMDIR/test-disk.qcow2,if=virtio,format=qcow2"
    -device "virtio-net,netdev=n0" -netdev "user,id=n0"
)
if [[ $INSTALLED -eq 0 ]]; then
    args+=(-cdrom "$ISO" -boot d)
fi
[[ $MODE == uefi ]] && {
    OVMF=/usr/share/edk2/x64/OVMF_CODE.4m.fd
    VARS=/usr/share/edk2/x64/OVMF_VARS.4m.fd
    [[ -f $OVMF ]] || { OVMF=/usr/share/OVMF/OVMF_CODE.fd; VARS=/usr/share/OVMF/OVMF_VARS.fd; }
    [[ -f $OVMF ]] || { echo "OVMF firmware not found: sudo pacman -S edk2-ovmf" >&2; exit 1; }

    # A writable copy of the variable store: without one an install has nowhere
    # to record its boot entry, and the VM will not boot it.
    NVRAM="$VMDIR/OVMF_VARS.fd"
    if [[ $INSTALLED -eq 1 ]]; then
        [[ -f $NVRAM ]] || cp "$VARS" "$NVRAM"
    else
        cp "$VARS" "$NVRAM"
    fi
    args+=(
        -drive "if=pflash,format=raw,readonly=on,file=$OVMF"
        -drive "if=pflash,format=raw,file=$NVRAM"
    )
}

# QEMU's monitor on a socket, for tools/vm-keys. Its screendump cannot read a GL
# surface, so this also drops back to the standard VGA adapter.
if [[ $MONITOR -eq 1 ]]; then
    args+=(-monitor "unix:$VMDIR/monitor.sock,server,nowait")
    [[ ${DISPLAY_ARGS[0]} == -nographic ]] || DISPLAY_ARGS=(-vga std -display gtk)
fi

[[ -f "$VMDIR/test-disk.qcow2" ]] || qemu-img create -f qcow2 "$VMDIR/test-disk.qcow2" 20G

if [[ $INSTALLED -eq 1 ]]; then
    echo "Booting the installed system on test-disk.qcow2 in $MODE mode..."
else
    echo "Booting $(basename "$ISO") in $MODE mode (firmware variables reset)..."
fi
exec qemu-system-x86_64 "${args[@]}" "${DISPLAY_ARGS[@]}"
