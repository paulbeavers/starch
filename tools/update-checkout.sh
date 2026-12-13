#!/usr/bin/env bash
# Bring this checkout, and the lucent it records, up to date with GitHub.
#
#     ./tools/update-checkout.sh
#
# build-all-x86_64.sh and build-all-aarch64.sh run it before anything else, so
# a build is always of what is published. `git pull` alone updates starch and
# leaves lucent/ where it was, and a warning about that scrolled past in a long
# build: on 2026-12-12 an ISO nine lucent commits old went on the website.
#
# It changes nothing it would have to throw away. With changes or commits that
# are only here, or with no way to reach GitHub, it says so and fails; the
# build scripts' --no-update builds what is here instead.
#
# Runs on macOS's bash 3.2.
set -euo pipefail

HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$HERE"

C_G=$'\e[1;32m'; C_R=$'\e[1;31m'; C_0=$'\e[0m'
ok()  { printf '    %s✓%s %s\n' "$C_G" "$C_0" "$*"; }
die() { printf '\n%sERROR:%s %s\n    To build what is here anyway, add --no-update.\n' "$C_R" "$C_0" "$*" >&2; exit 1; }

# No password prompt: a build started and left must fail, not wait.
export GIT_TERMINAL_PROMPT=0

# ── starch ────────────────────────────────────────────────────────────────────
branch="$(git symbolic-ref -q --short HEAD)" || die "starch is not on a branch"
upstream="$(git rev-parse -q --abbrev-ref '@{u}' 2>/dev/null)" \
    || die "starch's branch '$branch' does not follow one on GitHub"

# lucent being at another commit is what this fixes, so it does not count here.
changes="$(git status --porcelain --untracked-files=no --ignore-submodules=all)"
[[ -z $changes ]] || die "starch has changes that are not committed:
$changes"

git fetch -q || die "could not reach GitHub to update starch"
ahead="$(git rev-list --count '@{u}..HEAD')"
[[ $ahead -eq 0 ]] || die "starch has $ahead commit(s) that are not pushed"
behind="$(git rev-list --count 'HEAD..@{u}')"
if [[ $behind -gt 0 ]]; then
    git merge -q --ff-only '@{u}' || die "could not update starch to $upstream"
    ok "starch: took $behind new commit(s)"
fi

# ── lucent ────────────────────────────────────────────────────────────────────
if [[ -e lucent/.git ]]; then
    changes="$(git -C lucent status --porcelain)"
    [[ -z $changes ]] || die "lucent/ has changes that are not committed:
$changes"
    git -C lucent fetch -q origin || die "could not reach GitHub to update lucent"
    # A commit made in lucent/ and pushed nowhere would be left with no name.
    [[ -n $(git -C lucent branch -r --contains HEAD) ]] \
        || die "lucent/ is at a commit that is not pushed"
fi
git submodule --quiet update --init lucent || die "could not update lucent"

# lucent's post-commit hook records each commit here. If it could not, main
# is missing something that was meant to ship. A release branch stays where it
# was put.
if [[ $branch == main ]]; then
    missing="$(git -C lucent log --oneline HEAD..origin/main)"
    [[ -z $missing ]] || die "lucent has commits that starch does not record yet:
$missing
    Record them:  git -C lucent checkout -q origin/main && git commit -m 'Bump lucent' lucent && git push"
fi

# ── ../lucent, the checkout lucent is edited in ───────────────────────────────
# The build never reads it, but its post-commit hook pushes from it and moves
# the pin here. Left a month behind (found 2026-12-13, at 2026-11-23 while the
# commits were made elsewhere), the next commit there would be on an old base:
# its push refused and the pin left where it was. Only a fast-forward of a
# clean main; anything else is a warning, since the build does not need it.
SIB="$HERE/../lucent"
if [[ -d $SIB/.git ]]; then
    warn() { printf '    %s!%s ../lucent: %s\n' "$C_R" "$C_0" "$*"; }
    if [[ "$(git -C "$SIB" symbolic-ref -q --short HEAD)" != main ]]; then
        warn "not on main, left alone"
    elif ! git -C "$SIB" fetch -q origin; then
        warn "could not reach GitHub, left alone"
    elif [[ -n "$(git -C "$SIB" status --porcelain --untracked-files=no)" ]]; then
        warn "has uncommitted changes, left alone"
    elif sb="$(git -C "$SIB" rev-list --count HEAD..origin/main)"; [[ $sb -gt 0 ]]; then
        if git -C "$SIB" merge -q --ff-only origin/main; then
            ok "../lucent: took $sb new commit(s)"
        else
            warn "has commits of its own and cannot fast-forward to origin/main"
        fi
    fi
fi

ok "starch $(git rev-parse --short HEAD), lucent $(git -C lucent rev-parse --short HEAD): up to date"
