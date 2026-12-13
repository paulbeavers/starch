#!/usr/bin/env bash
# Bring this checkout, and the lucent it records, up to date with GitHub.
#
#     ./tools/update-checkout.sh
#
# The build-all scripts run it first, so a build is always of what is
# published; `git pull` alone leaves the files in lucent/ where they were.
#
# It throws nothing away. With changes or commits that are only here, or with
# GitHub out of reach, it fails.
# Runs on macOS's bash 3.2.
set -euo pipefail

HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$HERE"
# shellcheck source=tools/lib.sh
source tools/lib.sh
refuse() { die "$*
    To build what is here anyway, add --no-update."; }

# A build started and left must fail, not wait for a password.
export GIT_TERMINAL_PROMPT=0

# ── starch ────────────────────────────────────────────────────────────────────
branch="$(git symbolic-ref -q --short HEAD)" || refuse "starch is not on a branch"
upstream="$(git rev-parse -q --abbrev-ref '@{u}' 2>/dev/null)" \
    || refuse "starch's branch '$branch' does not follow one on GitHub"

# lucent being at another commit is what this fixes, so it does not count here.
changes="$(git status --porcelain --untracked-files=no --ignore-submodules=all)"
[[ -z $changes ]] || refuse "starch has changes that are not committed:
$changes"

git fetch -q || refuse "could not reach GitHub to update starch"
ahead="$(git rev-list --count '@{u}..HEAD')"
[[ $ahead -eq 0 ]] || refuse "starch has $ahead commit(s) that are not pushed"
behind="$(git rev-list --count 'HEAD..@{u}')"
if [[ $behind -gt 0 ]]; then
    git merge -q --ff-only '@{u}' || refuse "could not update starch to $upstream"
    ok "starch: took $behind new commit(s)"
fi

# ── lucent ────────────────────────────────────────────────────────────────────
if [[ -e lucent/.git ]]; then
    changes="$(git -C lucent status --porcelain)"
    [[ -z $changes ]] || refuse "lucent/ has changes that are not committed:
$changes"
    git -C lucent fetch -q origin || refuse "could not reach GitHub to update lucent"
    # A commit made in lucent/ and pushed nowhere would be left with no name.
    [[ -n $(git -C lucent branch -r --contains HEAD) ]] \
        || refuse "lucent/ is at a commit that is not pushed"
fi
git submodule --quiet update --init lucent || refuse "could not update lucent"

# On main, everything in lucent is meant to ship. A release branch stays at the
# commit it was put on.
if [[ $branch == main ]]; then
    missing="$(git -C lucent log --oneline HEAD..origin/main)"
    [[ -z $missing ]] || refuse "lucent has commits that starch does not record yet:
$missing
    Record them:  git -C lucent checkout -q origin/main && git commit -m 'Bump lucent' lucent && git push"
fi

# ── ../lucent, the checkout lucent is edited in ───────────────────────────────
# The build does not read it, so nothing here stops one. But a commit made
# there on an old base is refused by GitHub, and never reaches the pin here.
SIB="$HERE/../lucent"
if [[ -d $SIB/.git ]]; then
    if [[ "$(git -C "$SIB" symbolic-ref -q --short HEAD)" != main ]]; then
        warn "../lucent: not on main, left alone"
    elif [[ -n "$(git -C "$SIB" status --porcelain --untracked-files=no)" ]]; then
        warn "../lucent: has uncommitted changes, left alone"
    elif ! git -C "$SIB" pull -q --ff-only origin main; then
        warn "../lucent: could not fast-forward to GitHub's main"
    fi
fi

ok "starch $(git rev-parse --short HEAD), lucent $(git -C lucent rev-parse --short HEAD): up to date"
