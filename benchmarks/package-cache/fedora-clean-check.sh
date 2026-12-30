#!/usr/bin/env bash
set -euo pipefail
work=/root/10wh-fedora-cache
mkdir -p "$work"
dnf --dump-main-config > "$work/main-config.txt"
grep -E 'cachedir|keepcache|metadata_expire' "$work/main-config.txt"
exec 9>/tmp/bench.lock
flock 9
for mode in packages all; do
    cache="$work/$mode"
    mkdir -p "$cache"
    cp -a /var/cache/libdnf5/. "$cache/"
    repo=$(find "$cache" -mindepth 1 -maxdepth 1 -type d | head -n 1)
    mkdir -p "$repo/packages"
    printf 'cache-clean-test\n' > "$repo/packages/10wh-test.rpm"
    find "$cache" -type f ! -name '*.rpm' -exec sha256sum {} + | sed "s|$cache/||" | sort > "$work/$mode.before.sha256"
    du -sk "$cache"
    dnf --setopt=cachedir="$cache" --setopt=system_cachedir="$cache" clean "$mode"
    if [[ -f "$repo/packages/10wh-test.rpm" ]]; then
        echo 'ERROR: package artifact survived cleanup' >&2
        exit 1
    fi
    find "$cache" -type f ! -name '*.rpm' -exec sha256sum {} + | sed "s|$cache/||" | sort > "$work/$mode.after.sha256"
    if [[ $mode == packages ]]; then
        diff -u "$work/$mode.before.sha256" "$work/$mode.after.sha256"
        echo 'packages: repository metadata hashes unchanged'
    fi
    du -sk "$cache"
    start=$(date +%s%N)
    set +e
    unshare -n dnf --setopt=cachedir="$cache" --setopt=system_cachedir="$cache" --cacheonly repoquery --available bash > "$work/$mode.query.txt" 2>&1
    rc=$?
    set -e
    elapsed=$((($(date +%s%N)-start)/1000000))
    printf '%s offline available bash query: rc=%d wall_ms=%d\n' "$mode" "$rc" "$elapsed"
    cat "$work/$mode.query.txt"
done
