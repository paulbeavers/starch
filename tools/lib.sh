# shellcheck shell=bash
# What the build and publish scripts share. Sourced, not run.
# Runs on macOS's bash 3.2.

C_B=$'\e[1;34m'; C_G=$'\e[1;32m'; C_Y=$'\e[1;33m'; C_R=$'\e[1;31m'; C_0=$'\e[0m'
step() { printf '\n%s==>%s %s\n' "$C_B" "$C_0" "$*"; }
ok()   { printf '    %s✓%s %s\n' "$C_G" "$C_0" "$*"; }
warn() { printf '    %s!%s %s\n' "$C_Y" "$C_0" "$*"; }
die()  { printf '\n%sERROR:%s %s\n' "$C_R" "$C_0" "$*" >&2; exit 1; }

# With DRY=1, print a command rather than run it.
run()  { if [[ ${DRY:-0} -eq 1 ]]; then printf '    %s[dry-run]%s %s\n' "$C_Y" "$C_0" "$*"; else "$@"; fi; }

# What an ISO is built from. build.sh marks an ISO "modified" when any of it is
# uncommitted, and deploy-web.sh refuses one when any of it has changed since,
# so everything build.sh reads has to be here.
# shellcheck disable=SC2034
ISO_INPUTS=(RELEASE lucent build.sh extract-packages.sh installer splash
            airootfs airootfs.x86_64 tools/lib.sh tools/build-aur-x86_64.sh)

# Print a script's header comment, for --help.
usage() { awk 'NR > 1 { if (!/^#/) exit; sub(/^# ?/, ""); print }' "$1"; }

# Free space in GB where $1 is. -Pk, because macOS's df has no -B or --output.
free_gb() { df -Pk "$1" | awk 'NR == 2 { print int($4 / 1048576) }'; }
