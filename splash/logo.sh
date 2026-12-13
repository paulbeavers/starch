#!/usr/bin/env bash
# The mark over the wordmark.
#
#     ./logo.sh                       -> theme/watermark.png, 440px tall
#     HEIGHT=1100 ./logo.sh out.png    -> a bigger one, somewhere else
#
# Plymouth draws it at its native size, doubled on a hidpi output, so the
# default is right for a 1080p panel.
set -euo pipefail

HEIGHT="${HEIGHT:-440}"
HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# Before the cd below, which would change what a relative path means.
OUT="${1:-$HERE/theme/watermark.png}"
[[ $OUT == /* ]] || OUT="$PWD/$OUT"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
cd "$WORK"

bash "$HERE/mark.sh" mark.png

magick -background none -fill '#cdd6f4' \
  -font 'JetBrains-Mono-ExtraBold' -pointsize 190 -kerning 26 \
  label:'starch' -trim +repage PNG32:word.png

magick -background none -fill '#6c7086' \
  -font 'JetBrains-Mono-Medium' -pointsize 46 -kerning 16 \
  label:'ARCH LINUX' -trim +repage PNG32:tag.png

# Gaps between the three come from a transparent border on each, so -append
# does not have to be told about spacing.
magick mark.png -resize x420 -bordercolor none -border 30x36 PNG32:a.png
magick word.png -resize x140 -bordercolor none -border 30x22 PNG32:b.png
magick tag.png                -bordercolor none -border 30x14 PNG32:c.png

magick a.png b.png c.png -background none -gravity center -append +repage \
  -trim +repage -resize "x$HEIGHT" "PNG32:$WORK/out.png"

install -m 644 "$WORK/out.png" "$OUT"
identify -format '  %f %wx%h\n' "$OUT"
