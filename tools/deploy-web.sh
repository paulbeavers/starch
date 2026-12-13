#!/usr/bin/env bash
# Publish the starch site and the newest ISO of each architecture in out/.
#
#     ./tools/deploy-web.sh                # the site, and the ISOs that changed
#     ./tools/deploy-web.sh --no-iso       # the site only
#     ./tools/deploy-web.sh --force-iso    # upload the ISOs even if unchanged
#     ./tools/deploy-web.sh --allow-stale  # publish what is not current
#     ./tools/deploy-web.sh --dry-run      # print what would change, change nothing
#
# Running it again is safe: it finds what is missing or different and does that.
# ISOs are signed with the key in signing-key.asc, whose secret half has to be
# in this machine's gpg keyring.
#
# Bucket access belongs to ./tools/deploy-cdn.sh, and only to it.
#
# Runs on macOS's bash 3.2 and BSD tools, since the aarch64 ISO is built there.
set -euo pipefail

HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tools/lib.sh
source "$HERE/tools/lib.sh"
WEB="$HERE/web"
OUT="$HERE/out"
SIGNING_KEY="$HERE/signing-key.asc"

BUCKET="${STARCH_BUCKET:-starch-downloads-133313813536}"
REGION="${STARCH_REGION:-$(aws configure get region 2>/dev/null || echo us-east-1)}"
HOST="${STARCH_HOST:-starch.pbcs.io}"
ARCHES=(x86_64 aarch64)

DRY=0
DO_ISO=1
FORCE_ISO=0
ALLOW_STALE=0
for arg in "$@"; do
    case "$arg" in
        --dry-run)     DRY=1 ;;
        --no-iso)      DO_ISO=0 ;;
        --force-iso)   FORCE_ISO=1 ;;
        --allow-stale) ALLOW_STALE=1 ;;
        -h|--help)     usage "${BASH_SOURCE[0]}"; exit 0 ;;
        *) echo "unknown option: $arg (see --help)" >&2; exit 2 ;;
    esac
done

# ── helpers ──────────────────────────────────────────────────────────────────
# A value per architecture, ISO_x86_64 and so on: bash 3.2 has no associative
# arrays.
put() { printf -v "${1}_${2}" '%s' "$3"; }        # put ISO x86_64 /path
get() { local n="${1}_${2}"; printf '%s' "${!n:-}"; }

# sed -i differs between GNU and BSD.
sed_i() { sed -E "$1" "$2" > "$2.tmp" && mv "$2.tmp" "$2"; }
sha256() {
    if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi \
        | cut -d' ' -f1
}

REL_RE='[0-9]{4}\.[0-9]{2}(\.[0-9]+)?'
# The newest of the releases on stdin. By number, since 2026.12.10 is newer
# than 2026.12.9, and macOS has no sort -V.
newest() { grep . | sort -t. -k1,1n -k2,2n -k3,3n | tail -1; }
older() { [[ $1 != "$2" && $(printf '%s\n%s\n' "$1" "$2" | newest) == "$2" ]]; }

# What build.sh says an ISO is: the volume's application field, 128 bytes at
# 574 in sector 16.
iso_label() {
    dd if="$1" bs=2048 skip=16 count=1 2>/dev/null | tail -c +575 | head -c 128 \
        | LC_ALL=C tr 'A-Z' 'a-z'
}
# The same sector says how many 2048-byte blocks the volume has, at byte 80.
# A file with fewer was cut short.
iso_complete() {
    local blocks
    blocks="$(od -An -tu4 -j32848 -N4 "$1")"
    [[ $(wc -c < "$1") -ge $((blocks * 2048)) ]]
}

published() { grep -qxF -- "$1" <<<"$PUBLISHED"; }              # published <key>
newest_published() { sed -nE "s/^starch-($REL_RE)-$1\.iso\$/\1/p" <<<"$PUBLISHED" | newest || true; }
remote_sum() { aws s3 cp "s3://$BUCKET/$1.sha256" - 2>/dev/null | cut -d' ' -f1 || true; }

# upload <file, - or s3 URL> <key> <content type> <max-age, or no-cache>
upload() {
    local cache="public, max-age=$4"
    [[ $4 == no-cache ]] && cache=no-cache
    run aws s3 cp "$1" "s3://$BUCKET/$2" --content-type "$3" \
        --cache-control "$cache" --only-show-errors
    PUBLISHED+=$'\n'"$2"
}
upload_sum() { upload - "$2.sha256" text/plain 300 <<<"$1  $2"; }     # upload_sum <sum> <key>

# ── what is published ────────────────────────────────────────────────────────
step "Checking prerequisites"
command -v aws >/dev/null || die "the aws CLI is not installed"
account="$(aws sts get-caller-identity --query Account --output text 2>/dev/null)" \
    || die "the aws CLI has no working credentials — run: aws login"
ok "aws CLI, account $account, region $REGION"

# Only a bucket known not to exist counts as nothing published. Guessing that
# would let a patch to an old release take over the page and `latest`.
PUBLISHED=""
HAVE_BUCKET=1
if err="$(aws s3api head-bucket --bucket "$BUCKET" 2>&1 >/dev/null)"; then
    PUBLISHED="$(aws s3 ls "s3://$BUCKET/" | awk '{print $4}')" \
        || die "could not list what is in s3://$BUCKET"
elif [[ $err == *"(404)"* ]]; then
    HAVE_BUCKET=0
else
    die "could not look at s3://$BUCKET: $err"
fi

# ── the ISOs here ────────────────────────────────────────────────────────────
# They are built on different machines, so there may be one or two. Each keeps
# the URL of its release, which is what RELEASE held when it was built, so an
# older one stays downloadable and a rebuild replaces it.
found=0
for a in "${ARCHES[@]}"; do
    [[ $DO_ISO -eq 1 ]] || break
    # By time, not name: a rebuild on the same day reuses the filename.
    # shellcheck disable=SC2012
    iso="$(ls -t "$OUT"/starch-*-"$a".iso 2>/dev/null | head -1 || true)"
    [[ -n $iso ]] || continue
    iso_complete "$iso" || die "$(basename "$iso") is cut short: the build did not finish. Build it again."
    v="$(iso_label "$iso" | sed -nE "s/.* release ($REL_RE).*/\1/p")"
    [[ -n $v ]] || die "$(basename "$iso") does not say which release it is; build it again"
    put ISO "$a" "$iso"; put VERSION "$a" "$v"; put ISO_KEY "$a" "starch-$v-$a.iso"
    found=1
    ok "ISO: $(basename "$iso") ($(du -h "$iso" | cut -f1)) — release $v"
done
[[ $DO_ISO -eq 0 || $found -eq 1 ]] || die "no ISO in $OUT — build one first, or pass --no-iso"

# The page and `latest` follow the newest release, not the last one published:
# a patch to an older release changes neither.
for a in "${ARCHES[@]}"; do
    v="$(get VERSION "$a")"
    pv="$(printf '%s\n%s\n' "$(newest_published "$a")" "$v" | newest || true)"
    if [[ -z $pv ]]; then
        ok "$a: nothing published, so it is left off the page"
        continue
    fi
    put PAGE_VERSION "$a" "$pv"; put PAGE_KEY "$a" "starch-$pv-$a.iso"
    if [[ -z $v ]]; then
        ok "$a: linking to $pv, already published"
    elif [[ $pv != "$v" ]]; then
        warn "$a: $v is a patch to an older release; the page and latest stay at $pv"
    fi
done

# A checkout of an older release has that release's page.
DO_SITE=1
here_release="$(cat "$HERE/RELEASE" 2>/dev/null || true)"
[[ $here_release =~ ^$REL_RE$ ]] || die "RELEASE should hold a release such as 2027.01, not '$here_release'"
live="$(printf '%s\n%s\n' "$(newest_published x86_64)" "$(newest_published aarch64)" | newest || true)"
if [[ -n $live ]] && older "$here_release" "$live"; then
    DO_SITE=0
    warn "this checkout is $here_release and $live is out: the page is left alone"
fi

# ── is it current? ───────────────────────────────────────────────────────────
# Everything is checked before anything is uploaded.
step "Checking against GitHub"
git_here() { git -C "$HERE" "$@" 2>/dev/null; }
upstream="$(git_here rev-parse -q --abbrev-ref '@{u}' || echo origin/main)"
fetched=1
git_here fetch -q || fetched=0

# Why an ISO should not be published; nothing when it is current. It is when
# nothing that goes into one has changed since it was built.
iso_stale() {       # iso_stale <iso> <release>
    local label s tag="${2#20}"
    label="$(iso_label "$1")"
    s="$(sed -nE 's/.* starch ([0-9a-f]{12}) lucent [0-9a-f]{12}.*/\1/p' <<<"$label")"
    [[ -n $s ]] || { echo "it does not say which version it was built from"; return; }
    [[ $label != *" modified"* ]] || { echo "it was built with changes that were not committed"; return; }
    [[ $fetched -eq 1 ]] || { echo "GitHub could not be reached to check its version, $s"; return; }
    git_here merge-base --is-ancestor "$s" "$upstream" \
        || { echo "it was built from $s, which is not on $upstream"; return; }
    # A tagged release is finished: its ISO is what was tagged and nothing else.
    if git_here rev-parse -q --verify "refs/tags/$tag" >/dev/null; then
        git_here diff --quiet "refs/tags/$tag" "$s" -- "${ISO_INPUTS[@]}" \
            || echo "release $2 is already tagged $tag, and this is not it — put the next release in RELEASE and build again"
        return
    fi
    git_here diff --quiet "$s" "$upstream" -- "${ISO_INPUTS[@]}" \
        || echo "it was built from $s, $(git_here rev-list --count "$s..$upstream" -- "${ISO_INPUTS[@]}") change(s) behind $upstream"
}
# The same for the page. Two machines publish, and an old checkout on one would
# undo what the other put up.
page_stale() {
    [[ -z $(git_here status --porcelain -- web) ]] || { echo "web/ has changes that are not committed"; return; }
    [[ $fetched -eq 1 ]] || { echo "GitHub could not be reached to check web/"; return; }
    git_here diff --quiet HEAD "$upstream" -- web || echo "web/ here is not what is on $upstream"
}

stale=""
if [[ $DO_SITE -eq 1 ]]; then
    why="$(page_stale)"
    if [[ -z $why ]]; then ok "the page is current"; else warn "the page: $why"; stale+=" the page"; fi
fi
must_sign=0
for a in "${ARCHES[@]}"; do
    iso="$(get ISO "$a")"; key="$(get ISO_KEY "$a")"
    [[ -n $iso ]] || continue
    put SUM "$a" "$(sha256 "$iso")"
    if [[ $FORCE_ISO -eq 0 && $(get SUM "$a") == "$(remote_sum "$key")" ]]; then
        put SAME "$a" 1; ok "$a: already published"
        continue
    fi
    must_sign=1
    why="$(iso_stale "$iso" "$(get VERSION "$a")")"
    if [[ -z $why ]]; then ok "$a: current"; else warn "$a: $why"; stale+=" $(basename "$iso")"; fi
done
if [[ -n $stale ]]; then
    [[ $ALLOW_STALE -eq 1 ]] || die "not publishing:$stale
    Update and build again (build-all-*.sh do both), or pass --allow-stale to
    publish it as it is. Nothing has been uploaded."
    warn "--allow-stale: publishing anyway"
fi

# ── signing ──────────────────────────────────────────────────────────────────
# The checksum beside an ISO is only as good as the bucket. The signature is
# checked against a key people get from GitHub.
no_key=""
if [[ ! -f $SIGNING_KEY ]]; then
    no_key="there is no signing key: signing-key.asc is not in this checkout. README.md, \"Signing\", says how to make one"
elif ! command -v gpg >/dev/null; then
    no_key="gpg is not installed"
else
    signer="$(gpg --batch --show-keys --with-colons "$SIGNING_KEY" | awk -F: '$1 == "fpr" { print $10; exit }')"
    [[ -n $signer ]] || die "signing-key.asc holds no key"
    gpg --batch --list-secret-keys "$signer" >/dev/null 2>&1 \
        || no_key="the secret half of signing-key.asc ($signer) is not on this machine. README.md, \"Signing\", says how to copy it"
fi
[[ $must_sign -eq 0 || -z $no_key ]] || die "ISOs are published signed, and $no_key. Nothing has been uploaded."

if [[ -t 0 ]]; then GPG_TTY="$(tty)"; export GPG_TTY; fi     # where gpg asks for the passphrase
stage="$(mktemp -d)"; trap 'rm -rf "$stage"' EXIT
for a in "${ARCHES[@]}"; do
    iso="$(get ISO "$a")"; key="$(get ISO_KEY "$a")"
    [[ -n $iso ]] || continue
    [[ -z $(get SAME "$a") ]] || ! published "$key.sig" || continue
    if [[ -n $no_key ]]; then
        warn "$key is published without a signature, and $no_key"
        continue
    fi
    run gpg --yes --local-user "$signer" --output "$stage/$key.sig" --detach-sign "$iso" \
        || die "could not sign $(basename "$iso")"
    put SIGNED "$a" 1
done

# ── upload ───────────────────────────────────────────────────────────────────
if [[ $HAVE_BUCKET -eq 0 ]]; then
    step "Bucket"
    # us-east-1 is the one region that must not be given a LocationConstraint.
    if [[ $REGION == us-east-1 ]]; then
        run aws s3api create-bucket --bucket "$BUCKET" --region "$REGION"
    else
        run aws s3api create-bucket --bucket "$BUCKET" --region "$REGION" \
            --create-bucket-configuration "LocationConstraint=$REGION"
    fi
    warn "new bucket — run ./tools/deploy-cdn.sh to publish it over https"
fi

for a in "${ARCHES[@]}"; do
    iso="$(get ISO "$a")"; key="$(get ISO_KEY "$a")"
    [[ -n $iso ]] || continue
    step "ISO, $a"
    if [[ -z $(get SAME "$a") ]]; then
        warn "uploading $(du -h "$iso" | cut -f1) — this is the slow part"
        upload "$iso" "$key" application/octet-stream 86400
    fi
    [[ -z $(get SIGNED "$a") ]] || upload "$stage/$key.sig" "$key.sig" application/octet-stream 300
    # Last: the checksum is what says this ISO is published.
    [[ -n $(get SAME "$a") ]] || upload_sum "$(get SUM "$a")" "$key"
    ok "$key, sha256 $(get SUM "$a")"

    # `latest` is checked on its own, so a copy that failed is made next time.
    # S3 copies it internally.
    page_key="$(get PAGE_KEY "$a")"; latest="starch-latest-$a.iso"
    want="$(get SUM "$a")"
    [[ $page_key == "$key" ]] || want="$(remote_sum "$page_key")"
    if [[ $(remote_sum "$latest") != "$want" ]]; then
        upload "s3://$BUCKET/$page_key" "$latest" application/octet-stream 3600
        ! published "$page_key.sig" \
            || upload "s3://$BUCKET/$page_key.sig" "$latest.sig" application/octet-stream 300
        upload_sum "$want" "$latest"
    elif published "$page_key.sig" && ! published "$latest.sig"; then
        upload "s3://$BUCKET/$page_key.sig" "$latest.sig" application/octet-stream 300
    fi
    ok "$latest is $(get PAGE_VERSION "$a")"
done

# ── the site ─────────────────────────────────────────────────────────────────
# web/index.html is a template: @URL_x86_64@, @FILE_x86_64@ and
# @VERSION_x86_64@ are the ISO, and what stands between <!-- ARCH x --> or
# <!-- SIG x --> and its closing comment goes when there is no such ISO or
# signature (SIG any: no signature at all).
step "Site"
if [[ $DO_SITE -eq 1 ]]; then
    mkdir "$stage/web"
    cp -R "$WEB"/. "$stage/web/"
    page="$stage/web/index.html"
    signed=0
    for a in "${ARCHES[@]}"; do
        key="$(get PAGE_KEY "$a")"
        [[ -n $key ]] || sed_i "/<!-- ARCH $a -->/,/<!-- \/ARCH $a -->/d" "$page"
        if published "$key.sig"; then signed=1
        else sed_i "/<!-- SIG $a -->/,/<!-- \/SIG $a -->/d" "$page"; fi
        sed_i "s|@URL_$a@|https://$HOST/$key|g; s|@FILE_$a@|$key|g; s|@VERSION_$a@|$(get PAGE_VERSION "$a")|g" "$page"
    done
    [[ $signed -eq 1 ]] || sed_i '/<!-- SIG any -->/,/<!-- \/SIG any -->/d' "$page"
    sed_i '/<!-- \/?(ARCH|SIG) [a-z0-9_]+ -->/d' "$page"
    ! grep -nE '@[A-Z]+_|REPLACE' "$page" || die "index.html still has placeholders in it"

    # Assets are cached for long. The page is not, or an edit would not show.
    run aws s3 sync "$stage/web/assets/" "s3://$BUCKET/assets/" \
        --cache-control "public, max-age=604800" --only-show-errors --delete
    upload "$stage/web/style.css" style.css text/css 3600
    upload "$page" index.html "text/html; charset=utf-8" no-cache
    ok "site uploaded"
else
    ok "left as it is: it belongs to $live, and this checkout is $here_release"
fi

# ── CloudFront ───────────────────────────────────────────────────────────────
# It serves what it has cached until told otherwise.
step "CloudFront"
dist="$(aws cloudfront list-distributions \
    --query "DistributionList.Items[?contains(Aliases.Items || \`[]\`, '$HOST')].Id | [0]" \
    --output text)" || die "everything is uploaded, but CloudFront could not be asked to show it. Run this again."
if [[ -z $dist || $dist == None ]]; then
    warn "no distribution serving $HOST — run ./tools/deploy-cdn.sh"
else
    run aws cloudfront create-invalidation --distribution-id "$dist" --paths "/*" \
        --query Invalidation.Status --output text
    ok "invalidated $dist"
fi

step "Done"
printf '\n  %-9s https://%s\n' Site "$HOST"
for a in "${ARCHES[@]}"; do
    for key in "$(get PAGE_KEY "$a")" "$(get ISO_KEY "$a")"; do
        [[ -z $key ]] || printf '  %-9s https://%s/%s\n' "$a" "$HOST" "$key"
    done | uniq
done
echo
