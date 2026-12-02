#!/usr/bin/env bash
set -euo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$repo_root"

script="Installers/serverSetup.sh"
[[ -f "$script" ]] || {
    echo "Missing $script" >&2
    exit 1
}

bash -n "$script"

for required in \
    'ensure_alpine_community_repos' \
    'install_alpine_xe_guest_utilities' \
    'Edit /etc/apk/repositories directly' \
    '@edge' \
    '/community'
do
    if ! grep -Fq -- "$required" "$script"; then
        echo "serverSetup.sh is missing expected content: $required" >&2
        exit 1
    fi
done

if grep -Fq 'setup-apkrepos -c' "$script"; then
    echo "serverSetup.sh must not call setup-apkrepos -c (it can hang interactively)." >&2
    exit 1
fi

# shellcheck source=Installers/serverSetup.sh
source "$script"
QUIET="true"
OS="alpine"
OS_VERSION="3.24.1"
PKG_MANAGER_UPDATED="false"

repos_tmp=$(mktemp)
trap 'rm -f -- "$repos_tmp"' EXIT
cat > "$repos_tmp" <<'EOF'
https://dl-cdn.alpinelinux.org/alpine/v3.24/main
#https://dl-cdn.alpinelinux.org/alpine/v3.24/community
EOF
ALPINE_REPOS_FILE="$repos_tmp"

ensure_alpine_community_repos --with-edge

grep -Eq '^https://dl-cdn.alpinelinux.org/alpine/v3.24/community$' "$repos_tmp" || {
    echo "Expected uncommented/added v3.24/community line" >&2
    cat "$repos_tmp" >&2
    exit 1
}
grep -Eq '^@edge https://dl-cdn.alpinelinux.org/alpine/edge/community$' "$repos_tmp" || {
    echo "Expected tagged @edge community overlay" >&2
    cat "$repos_tmp" >&2
    exit 1
}

# Idempotent on second run.
ensure_alpine_community_repos --with-edge
community_count=$(grep -c '/alpine/v3.24/community' "$repos_tmp" || true)
edge_count=$(grep -c '^@edge .*/alpine/edge/community' "$repos_tmp" || true)
[[ "$community_count" -eq 1 ]] || {
    echo "Community line should remain unique, got $community_count" >&2
    cat "$repos_tmp" >&2
    exit 1
}
[[ "$edge_count" -eq 1 ]] || {
    echo "Edge overlay should remain unique, got $edge_count" >&2
    cat "$repos_tmp" >&2
    exit 1
}

# Exercise the standard install with guest tools declined and only a main repo configured.
prompt_yes_no() { return 1; }
apk() {
    case "$1" in
        update)
            grep -Fxq "$repo_base/community" "$repos_tmp" || return 1
            repo_updated=true
            ;;
        add)
            [[ "$repo_updated" == true ]] || return 1
            apk_add_args=" $* "
            ;;
        *) return 1 ;;
    esac
}

for branch in v3.24 edge latest-stable; do
    repo_base="https://mirror.example.org/alpine/$branch"
    printf '%s\n' "$repo_base/main/" > "$repos_tmp"
    PKG_MANAGER_UPDATED="true"
    repo_updated=false
    apk_add_args=""
    eval "$(sed -n '/^# XCP-NG Tools Installation$/,/^# Hostname Configuration/p' "$script")"
    [[ "$apk_add_args" == *" cloud-utils-growpart "* && "$apk_add_args" == *" e2fsprogs-extra "* ]]
    [[ $(cat "$repos_tmp") == "$repo_base/main/"$'\n'"$repo_base/community" ]]
done

echo "Server setup Alpine repo and package checks passed."
