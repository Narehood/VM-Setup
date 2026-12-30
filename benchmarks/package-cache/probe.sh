#!/usr/bin/env bash
# Functional probes against a copy of run.sh's private cache. Disposable VM only.
set -euo pipefail
script=$(realpath "${BASH_SOURCE[0]}")
if [[ ${1:-} == __mount ]]; then
    mount --bind "$3/cache" "$5"
    exec /bin/bash "$script" __worker "$2" "$3" "$4"
fi
if [[ ${1:-} == __worker ]]; then
    repo=$2 work=$3 manager=$4
    metadata_hashes() {
        find "$work/cache" -type f ! -name '*.rpm' -exec sha256sum {} + | sort
    }
    if [[ $manager == dnf ]]; then
        target=$(find "$work/cache" -mindepth 1 -maxdepth 1 -type d | head -n1)/packages
    else
        alias_dir=$(find "$work/cache/raw" -mindepth 1 -maxdepth 1 -type d | head -n1)
        target="$work/cache/packages/$(basename "$alias_dir")"
    fi
    mkdir -p "$target"
    printf 'cleanup-fixture\n' > "$target/10wh-test.rpm"
    metadata_hashes > "$work/before.sha256"
    bash "$repo/benchmarks/package-cache/run.sh" __worker "$work" "$repo" "$manager" probe retained cleanup
    [[ ! -f $target/10wh-test.rpm ]]
    metadata_hashes > "$work/after.sha256"
    diff -u "$work/before.sha256" "$work/after.sha256"
    echo 'PASS: production cleanup removed the seeded RPM; all metadata hashes unchanged'

    if [[ $manager == dnf ]]; then
        dnf clean expire-cache
        status=0
        unshare -n dnf --setopt=timeout=3 --setopt=retries=0 makecache > "$work/expired-offline.log" 2>&1 || status=$?
        printf 'expired cache with dropped link: rc=%s\n' "$status"
        [[ $status != 0 ]]
        dnf --refresh makecache
        # Damage raw metadata and remove derived caches. Cache-only mode may
        # reject missing derived caches before it attempts to parse the raw data.
        mapfile -t raw < <(find "$work/cache" -type f -name '*primary.xml*')
        ((${#raw[@]} > 0))
        printf 'damaged-cache\n' > "${raw[0]}"
        find "$work/cache" -type f -name '*.solv*' -delete
        status=0
        unshare -n dnf --cacheonly repoquery --available bash > "$work/corrupt.log" 2>&1 || status=$?
        printf 'corrupt raw metadata, cache-only query: rc=%s\n' "$status"
        # Recovery is an explicit administrator action, never an automatic bypass.
        dnf clean all
        dnf makecache
    else
        status=0
        unshare -n timeout 30 zypper --non-interactive refresh > "$work/expired-offline.log" 2>&1 || status=$?
        printf 'explicit refresh with dropped link: rc=%s\n' "$status"
        [[ $status != 0 ]]
        mapfile -t solv < <(find "$work/cache/solv" -type f -name solv)
        ((${#solv[@]} > 0))
        printf 'damaged-cache\n' > "${solv[0]}"
        status=0
        zypper --non-interactive --no-refresh search --match-exact bash > "$work/corrupt.log" 2>&1 || status=$?
        printf 'corrupt solver cache, no-refresh query: rc=%s\n' "$status"
        zypper --non-interactive refresh --force
    fi
    echo 'PASS: explicit online metadata rebuild completed'
    exit
fi

repo=$(realpath "${1:?Usage: probe.sh REPO COMPLETED_RUN_DIR NEW_PROBE_DIR}")
seed=$(realpath "${2:?Specify a completed run.sh work directory}")
work=$(realpath -m "${3:?Specify a new private probe directory}")
[[ $EUID == 0 && ! -e $work ]]
mkdir -p "$work/logs"
exec 9>/tmp/bench.lock
flock 9
cp -a "$seed/cache" "$work/cache"
if command -v zypper >/dev/null; then manager=zypper; cache=/var/cache/zypp
else
    manager=dnf; cache=/var/cache/dnf
    # Match run.sh: DNF5 keeps its system cache in a different directory.
    if [[ $(readlink -f "$(command -v dnf)") == *dnf5* ]]; then cache=/var/cache/libdnf5; fi
fi
timeout 600 unshare --mount --propagation private \
    /bin/bash "$script" __mount "$repo" "$work" "$manager" "$cache" </dev/null
