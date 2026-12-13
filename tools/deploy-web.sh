#!/usr/bin/env bash
# Publish the starch site and the current ISO.
#
#     ./tools/deploy-web.sh              # site + the ISO, if it changed
#     ./tools/deploy-web.sh --no-iso     # site only, seconds rather than minutes
#     ./tools/deploy-web.sh --force-iso  # re-upload the ISO even if unchanged
#     ./tools/deploy-web.sh --dry-run    # print every AWS call, make none
#     ./tools/deploy-web.sh --allow-stale  # publish an ISO that is not current
#
# Idempotent: it creates what is missing and updates what is not, so running it
# again after editing a page is the normal way to publish.
#
# It does not touch bucket access. ./tools/deploy-cdn.sh owns that — it makes
# the bucket private and readable only through CloudFront — and a publish
# script that also set a policy would quietly undo the lockdown every time
# someone fixed a typo. Two scripts writing one policy is a bug waiting to
# happen, so only one of them writes it.
set -euo pipefail

BUCKET="${STARCH_BUCKET:-starch-downloads-133313813536}"
REGION="${STARCH_REGION:-$(aws configure get region 2>/dev/null || echo us-east-1)}"
HOST="${STARCH_HOST:-starch.pbcs.io}"

# Each release keeps its own URL, starch-2026.09-x86_64.iso, so an older one
# stays downloadable. The release is the one in the RELEASE file when the ISO
# was built, which build.sh writes into the ISO's label: not the build date, or
# a release could only be published in its own month, and a December build of
# the January one would replace December's.
#
# starch-latest-x86_64.iso is kept beside it as a stable name for anything
# that wants "whatever is current" — made with a server-side copy, so it costs
# one API call rather than a second three-gigabyte upload. It and the page
# follow the newest release, not the last one published: a patch to an older
# release (2026.12.1 once 2027.01 is out) is uploaded and changes neither.
#
# Two architectures, each with its own ISO, keys and links: x86_64 for PCs,
# aarch64 for virtual machines on Apple silicon. They are built on different
# machines, so a run publishes whichever has an ISO in out/ and links the
# other to what the bucket already has. The page's aarch64 section is taken
# out while the bucket has no aarch64 ISO.
ARCHES=(x86_64 aarch64)
latest_key() { echo "starch-latest-$1.iso"; }

# Runs on macOS's bash 3.2 and BSD tools as well as on Linux, since the
# aarch64 ISO is built on a Mac: no associative arrays, no GNU-only sed.
# Per-architecture values are plain variables, ISO_x86_64 and so on, through
# these two.
put() { printf -v "${1}_${2}" '%s' "$3"; }        # put ISO x86_64 /path
get() { local n="${1}_${2}"; printf '%s' "${!n:-}"; }
# sed -i differs between GNU and BSD; a temp file and a rename work on both.
sed_i() { sed -E "$1" "$2" > "$2.tmp" && mv "$2.tmp" "$2"; }
sha256() {
    if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi \
        | cut -d' ' -f1
}
# Releases on stdin, the newest printed. By number, since 2026.12.10 is newer
# than 2026.12.9; no sort -V, for macOS.
newest() { grep . | sort -t. -k1,1n -k2,2n -k3,3n | tail -1; }
older() { [[ $1 != "$2" && $(printf '%s\n%s\n' "$1" "$2" | newest) == "$2" ]]; }
ISO_COUNT=0

HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
WEB="$HERE/web"
OUT="$HERE/out"

DRY=0
DO_ISO=1
FORCE_ISO=0
ALLOW_STALE=0
for arg in "$@"; do
    case "$arg" in
        --dry-run)   DRY=1 ;;
        --no-iso)    DO_ISO=0 ;;
        --force-iso) FORCE_ISO=1 ;;
        --allow-stale) ALLOW_STALE=1 ;;
        -h|--help)   sed -n '2,17p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "unknown option: $arg (try --dry-run, --no-iso, --force-iso, --allow-stale)" >&2; exit 2 ;;
    esac
done

C_B=$'\e[1;34m'; C_G=$'\e[1;32m'; C_Y=$'\e[1;33m'; C_R=$'\e[1;31m'; C_0=$'\e[0m'
step() { printf '\n%s==>%s %s\n' "$C_B" "$C_0" "$*"; }
ok()   { printf '    %s✓%s %s\n' "$C_G" "$C_0" "$*"; }
warn() { printf '    %s!%s %s\n' "$C_Y" "$C_0" "$*"; }
die()  { printf '\n%sERROR:%s %s\n' "$C_R" "$C_0" "$*" >&2; exit 1; }
run()  { if [[ $DRY -eq 1 ]]; then printf '    %s[dry-run]%s %s\n' "$C_Y" "$C_0" "$*"; else "$@"; fi; }

# ── preflight ────────────────────────────────────────────────────────────────
step "Checking prerequisites"
command -v aws >/dev/null || die "the aws CLI is not installed"
[[ -f $WEB/index.html ]] || die "no site at $WEB"
aws sts get-caller-identity >/dev/null 2>&1 \
    || die "the aws CLI has no working credentials — run: aws configure"
account="$(aws sts get-caller-identity --query Account --output text)"
ok "aws CLI, account $account, region $REGION"

# build.sh writes what an ISO is into its volume label: the application field,
# 128 bytes at 574 in sector 16.
iso_label() {
    dd if="$1" bs=2048 skip=16 count=1 2>/dev/null | tail -c +575 | head -c 128 \
        | LC_ALL=C tr 'A-Z' 'a-z'
}
REL_RE='[0-9]{4}\.[0-9]{2}(\.[0-9]+)?'

# What is published already. Not knowing has to stop the run: it would look as
# if nothing newer were out, and a patch to an old release would take over.
PUBLISHED=""
if aws s3api head-bucket --bucket "$BUCKET" >/dev/null 2>&1; then
    PUBLISHED="$(aws s3 ls "s3://$BUCKET/" | awk '{print $4}')" \
        || die "could not list what is in s3://$BUCKET"
fi
published() { sed -nE "s/^starch-($REL_RE)-$1\.iso\$/\1/p" <<<"$PUBLISHED" | newest || true; }

for a in "${ARCHES[@]}"; do
    [[ $DO_ISO -eq 1 ]] || break
    # Newest by mtime rather than by name: a rebuild on the same day reuses the
    # filename, so sorting by name would publish yesterday's image.
    iso="$(ls -t "$OUT"/starch-*-"$a".iso 2>/dev/null | head -1 || true)"
    [[ -n $iso ]] || continue

    # Two builds of one release replace each other rather than littering the
    # bucket with 3GB objects. ISOs from before 2026-12-13 have no release in
    # their label; theirs is the month they were built.
    v="$(iso_label "$iso" | sed -nE "s/.* release ($REL_RE).*/\1/p")"
    [[ -n $v ]] || v="$(basename "$iso" | sed -nE 's/^starch-([0-9]{4})\.([0-9]{2})\..*/\1.\2/p')"
    [[ -n $v ]] || die "cannot read a version from $(basename "$iso")"
    put ISO "$a" "$iso"; put VERSION "$a" "$v"; put ISO_KEY "$a" "starch-${v}-${a}.iso"
    ISO_COUNT=$((ISO_COUNT + 1))
    ok "ISO: $(basename "$iso") ($(du -h "$iso" | cut -f1)) — release $v"
done
if [[ $DO_ISO -eq 1 && $ISO_COUNT -eq 0 ]]; then
    die "no ISO in $OUT — build one first, or pass --no-iso"
fi

# What the page links to: the newest release, whether it is in the bucket or
# about to be. x86_64 falls back to its latest alias, as it always has; aarch64
# with nothing published has no section on the page at all.
for a in "${ARCHES[@]}"; do
    old="$(published "$a")"; v="$(get VERSION "$a")"
    put PAGE_VERSION "$a" "$(printf '%s\n%s\n' "$old" "$v" | newest || true)"
    pv="$(get PAGE_VERSION "$a")"
    if [[ -n $pv ]]; then
        put PAGE_KEY "$a" "starch-${pv}-${a}.iso"
    elif [[ $a == x86_64 ]]; then
        put PAGE_KEY "$a" "$(latest_key "$a")"
    else
        ok "$a: nothing published, its section is left out"; continue
    fi
    if [[ -z $v ]]; then
        ok "$a: linking to $(get PAGE_KEY "$a"), already published"
    elif [[ $pv != "$v" ]]; then
        warn "$a: $v is a patch to an older release; the page and latest stay at $pv"
    fi
done

# A branch kept for an older release has that release's page, which must not
# replace the newer one's.
DO_SITE=1
here_release="$(cat "$HERE/RELEASE" 2>/dev/null || true)"
[[ $here_release =~ ^$REL_RE$ ]] || die "RELEASE should hold a release such as 2027.01, not '$here_release'"
live="$(printf '%s\n%s\n' "$(published x86_64)" "$(published aarch64)" | newest || true)"
if [[ -n $live ]] && older "$here_release" "$live"; then
    DO_SITE=0
    warn "this checkout is $here_release and $live is out: the page is left alone"
fi

# ── the bucket ───────────────────────────────────────────────────────────────
step "Bucket"
if aws s3api head-bucket --bucket "$BUCKET" >/dev/null 2>&1; then
    ok "s3://$BUCKET"
else
    # us-east-1 is the one region that must NOT be given a LocationConstraint;
    # passing it there is an InvalidLocationConstraint error.
    if [[ $REGION == us-east-1 ]]; then
        run aws s3api create-bucket --bucket "$BUCKET" --region "$REGION"
    else
        run aws s3api create-bucket --bucket "$BUCKET" --region "$REGION" \
            --create-bucket-configuration "LocationConstraint=$REGION"
    fi
    ok "created s3://$BUCKET"
    warn "new bucket — run ./tools/deploy-cdn.sh to publish it over https"
fi

# ── is each ISO current? ─────────────────────────────────────────────────────
# An ISO's label names the commits it was built from. It is current when
# nothing that goes into one has changed on GitHub since. It is asked before
# anything is uploaded, and only of an ISO that would be: one that is already
# published stays published while the page is edited.
#
# A release that has been tagged (26.12 for 2026.12) is finished, so an ISO of
# it that differs from the tag is refused too. That is RELEASE not having been
# moved on, and it would replace the release people have.
INPUTS=(RELEASE lucent build.sh extract-packages.sh installer splash tools/build-aur-x86_64.sh)
git_here() { git -C "$HERE" "$@" 2>/dev/null; }
# Prints why an ISO should not be published; nothing when it is current.
stale_reason() {
    local label s ref n tag
    label="$(iso_label "$1")"
    s="$(sed -nE 's/.* starch ([0-9a-f]{12}) lucent [0-9a-f]{12}.*/\1/p' <<<"$label")"
    [[ -n $s ]] || { echo "it does not say which version it was built from"; return; }
    case $label in *" modified"*) echo "it was built with changes that were not committed"; return ;; esac
    git_here fetch -q || { echo "GitHub could not be reached to check its version, $s"; return; }
    ref="$(git_here rev-parse -q --abbrev-ref '@{u}' || echo origin/main)"
    git_here merge-base --is-ancestor "$s" "$ref" \
        || { echo "it was built from $s, which is not on $ref"; return; }
    tag="${2#20}"
    if git_here rev-parse -q --verify "refs/tags/$tag" >/dev/null \
            && ! git_here diff --quiet "refs/tags/$tag" "$s" -- "${INPUTS[@]}"; then
        echo "release $2 is already tagged $tag, and this is not it — put the next release in RELEASE and build again"
        return
    fi
    git_here diff --quiet "$s" "$ref" -- "${INPUTS[@]}" && return
    n="$(git_here rev-list --count "$s..$ref" -- "${INPUTS[@]}")"
    echo "it was built from $s, $n change(s) behind $ref"
}

# Compare against the checksum uploaded beside the last one rather than
# re-sending three gigabytes to find out nothing changed. S3's ETag is no
# use for this: a multipart upload's ETag is not the file's MD5.
STALE=""
[[ $ISO_COUNT -eq 0 ]] || step "Checking the ISOs"
for a in "${ARCHES[@]}"; do
    iso="$(get ISO "$a")"
    [[ -n $iso ]] || continue
    sum="$(sha256 "$iso")"; put SUM "$a" "$sum"
    if [[ $FORCE_ISO -eq 0 ]]; then
        remote_sum="$(aws s3 cp "s3://$BUCKET/$(get ISO_KEY "$a").sha256" - 2>/dev/null | cut -d' ' -f1 || true)"
        if [[ $sum == "$remote_sum" ]]; then
            put SAME "$a" 1; ok "$a: already published"; continue
        fi
    fi
    why="$(stale_reason "$iso" "$(get VERSION "$a")")"
    if [[ -z $why ]]; then
        ok "$a: current"
    else
        warn "$a: $why"
        STALE+=" $(basename "$iso")"
    fi
done
if [[ -n $STALE ]]; then
    if [[ $ALLOW_STALE -eq 1 ]]; then
        warn "--allow-stale: publishing anyway"
    else
        die "not publishing:$STALE
    Build it again (./build-all-x86_64.sh or ./build-all-aarch64.sh), or pass
    --allow-stale to publish it as it is. Nothing has been uploaded."
    fi
fi

# ── the ISO ──────────────────────────────────────────────────────────────────
for a in "${ARCHES[@]}"; do
    [[ -n $(get ISO "$a") ]] || continue
    iso="$(get ISO "$a")"; key="$(get ISO_KEY "$a")"; LATEST_KEY="$(latest_key "$a")"
    step "ISO, $a"
    local_sum="$(get SUM "$a")"

    if [[ -n $(get SAME "$a") ]]; then
        ok "unchanged — skipping the upload (--force-iso overrides)"
    else
        [[ $FORCE_ISO -eq 1 ]] && warn "--force-iso: uploading even though it may be unchanged"
        warn "uploading $(du -h "$iso" | cut -f1) — this is the slow part"
        run aws s3 cp "$iso" "s3://$BUCKET/$key" \
            --content-type application/octet-stream \
            --cache-control "public, max-age=86400" \
            --only-show-errors
        ok "s3://$BUCKET/$key"

        # Written after the ISO, never before: if the upload fails, the old
        # checksum must stay, or the next run would skip a broken object.
        if [[ $DRY -eq 1 ]]; then
            printf '    %s[dry-run]%s upload the sha256 beside it\n' "$C_Y" "$C_0"
        else
            printf '%s  %s\n' "$local_sum" "$key" > /tmp/starch-iso.sha256
            aws s3 cp /tmp/starch-iso.sha256 "s3://$BUCKET/$key.sha256" \
                --content-type text/plain --cache-control "public, max-age=300" --only-show-errors
            rm -f /tmp/starch-iso.sha256
            ok "sha256 $local_sum"
        fi

        if [[ $(get PAGE_VERSION "$a") != "$(get VERSION "$a")" ]]; then
            ok "$LATEST_KEY stays at $(get PAGE_VERSION "$a")"
            continue
        fi
        # Server-side: S3 copies it internally, so "latest" costs an API call
        # rather than another three gigabytes over the wire.
        run aws s3 cp "s3://$BUCKET/$key" "s3://$BUCKET/$LATEST_KEY" \
            --content-type application/octet-stream \
            --cache-control "public, max-age=3600" --only-show-errors
        run aws s3 cp "s3://$BUCKET/$key.sha256" "s3://$BUCKET/$LATEST_KEY.sha256" \
            --content-type text/plain --cache-control "public, max-age=300" --only-show-errors
        ok "$LATEST_KEY points at $(get VERSION "$a")"
    fi
done

# ── the site ─────────────────────────────────────────────────────────────────
# The repo keeps the placeholder URL so index.html stays a template; the real
# one is substituted into a copy at deploy time. Editing the committed file to
# publish would mean the repo never matches what is live.
step "Site"
if [[ $DO_SITE -eq 1 ]]; then
stage="$(mktemp -d)"; trap 'rm -rf "$stage"' EXIT
cp -r "$WEB"/. "$stage"/
# The release label each architecture's links carry. Not overlapping strings,
# so neither replacement can eat part of the other.
version_token() { case $1 in x86_64) echo RELEASE-VERSION ;; aarch64) echo ARM-RELEASE ;; esac; }
for a in "${ARCHES[@]}"; do
    if [[ -z $(get PAGE_KEY "$a") ]]; then
        sed_i "/<!-- ARCH $a -->/,/<!-- \/ARCH $a -->/d" "$stage/index.html"
        continue
    fi
    iso_url="https://$HOST/$(get PAGE_KEY "$a")"
    sum_placeholder="https://REPLACE-ME.s3.amazonaws.com/starch-$a.iso.sha256"
    placeholder="https://REPLACE-ME.s3.amazonaws.com/starch-$a.iso"
    if grep -q "$placeholder" "$stage/index.html"; then
        # The checksum link first: it contains the ISO URL as a prefix, so
        # replacing the shorter string first would leave "…iso.sha256" mangled.
        sed_i "s|$sum_placeholder|$iso_url.sha256|g" "$stage/index.html"
        sed_i "s|$placeholder|$iso_url|g" "$stage/index.html"
        ok "$a download links point at $iso_url"
    else
        warn "no $a placeholder in index.html — its links left as they are"
    fi
    token="$(version_token "$a")"
    ver="$(get PAGE_VERSION "$a")"
    if grep -q "$token" "$stage/index.html"; then
        sed_i "s|$token|${ver:-current}|g" "$stage/index.html"
        ok "$a labelled release ${ver:-current}"
    fi
done
# The markers themselves are comments, but nothing reading the page needs them.
sed_i '/<!-- \/?ARCH [a-z0-9_]* -->/d' "$stage/index.html"

# Assets get a long cache; the page itself must not be cached, or an edit is
# invisible until it expires.
run aws s3 sync "$stage/assets/" "s3://$BUCKET/assets/" \
    --cache-control "public, max-age=604800" --only-show-errors --delete
run aws s3 cp "$stage/style.css" "s3://$BUCKET/style.css" \
    --content-type "text/css" --cache-control "public, max-age=3600" --only-show-errors
run aws s3 cp "$stage/index.html" "s3://$BUCKET/index.html" \
    --content-type "text/html; charset=utf-8" --cache-control "no-cache" --only-show-errors
ok "site uploaded"
else
    ok "left as it is: it belongs to $live, and this checkout is $here_release"
fi

# ── CloudFront ───────────────────────────────────────────────────────────────
# Uploading to S3 is not publishing. CloudFront serves what it cached until
# told otherwise, so without this an edited page stays the old one at every
# edge and the deploy looks like it silently failed.
step "CloudFront"
dist="$(aws cloudfront list-distributions \
    --query "DistributionList.Items[?contains(Aliases.Items || \`[]\`, '$HOST')].Id | [0]" \
    --output text 2>/dev/null || echo None)"

if [[ -z $dist || $dist == None ]]; then
    warn "no distribution serving $HOST — run ./tools/deploy-cdn.sh"
    site_url="s3://$BUCKET (not published over https yet)"
else
    # Invalidating /* costs nothing up to 1000 paths a month and avoids having
    # to reason about exactly which files moved.
    run aws cloudfront create-invalidation --distribution-id "$dist" --paths "/*" >/dev/null
    ok "invalidated $dist"
    site_url="https://$HOST"
fi

# ── done ─────────────────────────────────────────────────────────────────────
step "Done"
printf '\n  Site      %s\n' "$site_url"
for a in "${ARCHES[@]}"; do
    [[ -n $(get PAGE_KEY "$a") ]] || continue
    printf '  %-9s https://%s/%s  (latest: https://%s/%s)\n' \
        "$a" "$HOST" "$(get PAGE_KEY "$a")" "$HOST" "$(latest_key "$a")"
    [[ -z $(get ISO_KEY "$a") || $(get ISO_KEY "$a") == "$(get PAGE_KEY "$a")" ]] \
        || printf '  %-9s https://%s/%s\n' "" "$HOST" "$(get ISO_KEY "$a")"
done
cat <<EOF

  Re-run after editing the page. The ISO is skipped when unchanged, so this
  is cheap; --no-iso skips the check as well.

EOF
