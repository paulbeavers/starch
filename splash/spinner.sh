#!/usr/bin/env bash
# A ring of dots that fades round the circle, as frames in theme/. Plymouth plays
# them at a fixed rate, and a rotating arc would make any stutter obvious.
# The colour is #74c7ec, the desktop's accent.
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/theme"
# The canvas is small so that the ring clears the wordmark on a 1280x800 panel.
N=${1:-36}          # frames
S=96                # canvas
R=30                # ring radius
DOT=5
C=$((S/2))

for ((f=0; f<N; f++)); do
  args=()
  for ((i=0; i<12; i++)); do
    # Brightness falls away behind the leading dot.
    lead=$(( f * 12 / N ))
    d=$(( (i - lead + 12) % 12 ))
    a=$(awk -v d="$d" 'BEGIN{ v = 1 - d*0.085; if (v < 0.12) v = 0.12; printf "%.3f", v }')
    ang=$(awk -v i="$i" 'BEGIN{ printf "%.6f", (i*30 - 90) * 3.14159265/180 }')
    x=$(awk -v c="$C" -v r="$R" -v a="$ang" 'BEGIN{ printf "%.1f", c + r*cos(a) }')
    y=$(awk -v c="$C" -v r="$R" -v a="$ang" 'BEGIN{ printf "%.1f", c + r*sin(a) }')
    args+=( -fill "rgba(116,199,236,$a)" -draw "circle $x,$y $x,$(awk -v y="$y" -v d="$DOT" 'BEGIN{printf "%.1f", y-d}')" )
  done
  magick -size ${S}x${S} xc:none "${args[@]}" "PNG32:$(printf 'throbber-%04d.png' "$f")"
done
echo "  $N spinner frames"
