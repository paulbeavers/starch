# shellcheck shell=bash
# The steps build-all-x86_64.sh and build-all-aarch64.sh share. Sourced, not run.
# Runs on macOS's bash 3.2.

# update_first <script> [--no-update]
# The update can replace the running script, and bash reads a script as it goes,
# so it starts again afterwards.
update_first() {
    case "${2-}" in
        --no-update)
            step "Not updating (--no-update): building what is here"
            [[ -f lucent/install.sh ]] || git submodule update --init lucent \
                || die "could not fetch the lucent submodule"
            ;;
        "")
            [[ -z ${STARCH_UPDATED:-} ]] || return 0
            step "Updating starch and lucent"
            ./tools/update-checkout.sh
            STARCH_UPDATED=1 exec "$1"
            ;;
        *)  die "unknown option: $2 (the only one is --no-update)" ;;
    esac
}

check_space() {
    local avail
    avail="$(free_gb .)"
    [[ $avail -ge 25 ]] || warn "the build wants about 25GB"
    ok "${avail}GB free"
}

# build_iso <arch>: run build.sh as root and say what it made.
build_iso() {
    local newest
    step "The ISO"
    warn "this needs root; sudo will ask for your password"
    sudo ./build.sh
    # shellcheck disable=SC2012
    newest="$(ls -t out/starch-*-"$1".iso | head -1)"
    step "Done"
    ok "$newest ($(du -h "$newest" | cut -f1))"
    printf '\n    Two builds on the same day share a name: check the time, not the date.\n'
}
