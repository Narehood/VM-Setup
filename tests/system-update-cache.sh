#!/usr/bin/env bash
set -euo pipefail
repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
fixture=$(mktemp -d)
trap 'rm -rf -- "$fixture"' EXIT

# Run in a fresh shell so an expected failure does not disable production errexit.
cat > "$fixture/run" <<'EOF'
source "$1/Installers/systemUpdate.sh"
OS=$2 QUIET=true LOG_ENABLED=false DRY_RUN=$3
trace=$4 fail_at=$5
detect_os() { :; }
record() {
    printf '%s\n' "$*" >> "$trace"
    if [[ "$*" == "$fail_at" ]]; then return 23; fi
}
dnf() { record dnf "$@"; }
zypper() { record zypper "$@"; }
update_system
printf 'completed\n' >> "$trace"
EOF

for distro in fedora rhel redhat centos rocky almalinux opensuse-leap opensuse-tumbleweed opensuse-slowroll suse sles; do
    case "$distro" in
        opensuse-tumbleweed|opensuse-slowroll)
            commands=('zypper refresh' 'zypper --non-interactive dup' 'zypper clean') ;;
        opensuse*|suse|sles)
            commands=('zypper refresh' 'zypper --non-interactive update' 'zypper clean') ;;
        *) commands=('dnf upgrade --refresh -y' 'dnf autoremove -y' 'dnf clean packages') ;;
    esac
    printf '%s\n' "${commands[@]}" completed > "$fixture/expected"
    bash "$fixture/run" "$repo_root" "$distro" false "$fixture/trace" ''
    diff -u "$fixture/expected" "$fixture/trace"
    rm "$fixture/trace"

    # Dry runs must not refresh, upgrade, autoremove or clean anything.
    bash "$fixture/run" "$repo_root" "$distro" true "$fixture/trace" ''
    [[ $(cat "$fixture/trace") == completed ]]
    rm "$fixture/trace"

    # Refresh/upgrade, autoremove/update and cleanup failures all stop the run.
    for index in 0 1 2; do
        status=0
        bash "$fixture/run" "$repo_root" "$distro" false "$fixture/trace" "${commands[index]}" || status=$?
        [[ "$status" == 23 ]]
        printf '%s\n' "${commands[@]:0:index+1}" > "$fixture/expected"
        diff -u "$fixture/expected" "$fixture/trace"
        rm "$fixture/trace"
    done
done

echo 'System update metadata retention, refresh order, dry runs and failure propagation: passed.'
