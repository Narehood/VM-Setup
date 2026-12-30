#!/usr/bin/env bash
set -euo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
fixture=$(mktemp -d)
trap 'rm -rf -- "$fixture"' EXIT
mkdir "$fixture/bin"

# Extract the real rendering functions without running an interactive submenu.
# Redirect only their fixed Linux file paths into deterministic fixtures. This
# needs no root privileges, mount namespace, or runtime override in production.
render_functions() {
    awk '
        /^(print_line|truncate_string|truncate_to|get_os_info|get_current_branch|show_stats)\(\) \{/ { emit=1 }
        emit { print }
        emit && /^}/ { emit=0 }
    ' "$1" | sed \
        -e "s|/etc/os-release|$fixture/os-release|g" \
        -e "s|/proc/uptime|$fixture/uptime|g" \
        -e "s|/proc/loadavg|$fixture/loadavg|g" \
        -e "s|/proc/meminfo|$fixture/meminfo|g" \
        -e "s|/proc/sys/kernel/hostname|$fixture/hostname|g" \
        -e "s|/proc/sys/kernel/osrelease|$fixture/kernel|g"
}

cat > "$fixture/bin/df" <<'EOF'
#!/bin/sh
cat "$MENU_FIXTURE/disk"
EOF
cat > "$fixture/bin/ip" <<'EOF'
#!/bin/sh
case "$1" in
    -4) cat "$MENU_FIXTURE/addresses" ;;
    route) cat "$MENU_FIXTURE/routes" ;;
esac
EOF
cat > "$fixture/bin/git" <<'EOF'
#!/bin/sh
[ ! -f "$MENU_FIXTURE/git-fails" ] || exit 1
cat "$MENU_FIXTURE/branch"
EOF
cat > "$fixture/bin/hostname" <<'EOF'
#!/bin/sh
cat "$MENU_FIXTURE/hostname"
EOF
cat > "$fixture/bin/uname" <<'EOF'
#!/bin/sh
cat "$MENU_FIXTURE/kernel"
EOF
chmod +x "$fixture/bin/"*
export MENU_FIXTURE="$fixture" PATH="$fixture/bin:$PATH"

reset_data() {
    printf 'ID=debian\nVERSION_ID="13"\nPRETTY_NAME="Debian GNU/Linux 13"\n' > "$fixture/os-release"
    printf '93784.55 1000.00\n' > "$fixture/uptime"
    printf '0.37 0.20 0.10 1/99 1234\n' > "$fixture/loadavg"
    printf 'MemAvailable: 524288 kB\nOther: 1 kB\nMemTotal: 2097152 kB\n' > "$fixture/meminfo"
    printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\n/dev/vda 20971520 3145728 17825792 15%% /\n' > "$fixture/disk"
    printf 'node-with-a-hostname-longer-than-thirty-characters\n' > "$fixture/hostname"
    printf '6.12.0-a-kernel-name-longer-than-thirty-two-characters\n' > "$fixture/kernel"
    printf '2: eth0: <UP>\n    inet 192.0.2.10/24 scope global eth0\n    inet 198.51.100.9/16 scope global eth1\n' > "$fixture/addresses"
    printf 'default via 192.0.2.1 dev eth0\ndefault via 198.51.100.1 dev eth1\n' > "$fixture/routes"
    printf 'feature/a-branch-name-longer-than-thirty-characters\n' > "$fixture/branch"
    rm -f "$fixture/git-fails"
}

cat > "$fixture/run" <<'EOF'
set -euo pipefail
BLUE='\033[0;34m' YELLOW='\033[1;33m' WHITE='\033[1;37m' NC='\033[0m'
UI_WIDTH=86 HAS_GIT=1
# shellcheck disable=SC1090
source "$1"
if [[ "${MISSING_TOOLS:-0}" == 1 ]]; then
    command() {
        if [[ "$*" == '-v df' || "$*" == '-v ip' ]]; then return 1; fi
        builtin command "$@"
    }
fi
if [[ "${CHECK_TRUNCATION:-0}" == 1 ]]; then
    for size in 20 30 32; do
        value='éééééééééééééééééééééééééééééééééééééééé'
        truncate_to result "$value" "$size"
        [[ "$result" == "${value:0:$((size-2))}.." && ${#result} == "$size" ]]
    done
    truncate_to result 'é%\\&' 20
    [[ "$result" == 'é%\\&' ]]
else
    show_stats
fi
EOF

assert_contains() { grep -Fq -- "$1" "$fixture/output"; }
# Two fields share each row, so match only the value right after this label.
assert_field() { grep -Eq -- "$1 *"$'\033'"\[0m : $2" "$fixture/output"; }
for menu in install.sh Installers/installer.sh Installers/serverConfig.sh; do
    render_functions "$repo_root/$menu" > "$fixture/functions"
    reset_data
    bash "$fixture/run" "$fixture/functions" > "$fixture/output"
    for expected in 'Debian GNU/Linux 13' '6.12.0-a-kernel-name-longer-th..' \
        'node-with-a-hostname-longer-..' '192.0.2.10' '/24' '192.0.2.1' \
        '0.37 (1m)' '1536/2048MB (75%)' '3G/20G (15%)' '1d 2h 3m' \
        'feature/a-branch-name-longer..'; do
        assert_contains "$expected"
    done

    # Optional byte-for-byte comparison against the specified baseline checkout.
    # This compares valid deterministic panels, never elapsed failure times.
    if [[ -n "${BASELINE_ROOT:-}" ]]; then
        render_functions "$BASELINE_ROOT/$menu" > "$fixture/baseline-functions"
        # Main's original show_stats expects its startup kernel cache.
        CACHED_KERNEL=$(cat "$fixture/kernel") bash "$fixture/run" "$fixture/baseline-functions" > "$fixture/baseline"
        cmp "$fixture/baseline" "$fixture/output"
    fi

    printf 'ID=alpine\nVERSION_ID="3.24"\nPRETTY_NAME="Alpine Linux"\n' > "$fixture/os-release"
    printf '3661.00 0.00\n' > "$fixture/uptime"
    printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\ntmpfs 524288 65536 458752 13%% /\n' > "$fixture/disk"
    bash "$fixture/run" "$fixture/functions" > "$fixture/output"
    assert_contains 'Alpine 3.24'; assert_contains '1h 1m'; assert_contains '64M/512M (13%)'

    # Missing fields, empty command output and failed Git must remain renderable.
    printf '# missing optional os-release fields\n' > "$fixture/os-release"
    printf '59.00 0.00\n' > "$fixture/uptime"
    printf 'MemTotal: 2097152 kB\n' > "$fixture/meminfo"
    : > "$fixture/addresses"; : > "$fixture/routes"; : > "$fixture/disk"
    touch "$fixture/git-fails"
    MISSING_TOOLS=1 bash "$fixture/run" "$fixture/functions" > "$fixture/output"
    assert_contains 'Unknown'; assert_contains 'unknown'; assert_contains 'N/A'; assert_contains '0m'
    for name in 'IP Address' Subnet Gateway Memory 'Disk Usage'; do assert_field "$name" 'N/A'; done

    # Unavailable proc files and zero/malformed memory data retain placeholders.
    reset_data
    rm "$fixture/uptime" "$fixture/loadavg"
    printf 'MemTotal: 0 kB\nMemAvailable: invalid kB\n' > "$fixture/meminfo"
    bash "$fixture/run" "$fixture/functions" > "$fixture/output"
    for name in Uptime 'Load Avg' Memory; do assert_field "$name" 'N/A'; done

    # Failed proc reads fall back to the commands; if those fail too, the menu
    # must show placeholders instead of exiting under set -e.
    reset_data
    rm "$fixture/hostname" "$fixture/kernel"
    bash "$fixture/run" "$fixture/functions" > "$fixture/output"
    for name in Hostname Kernel; do assert_field "$name" 'N/A'; done

    # Locale-sensitive printf must still accept the dot decimal in /proc.
    reset_data
    LC_ALL=C bash "$fixture/run" "$fixture/functions" > "$fixture/output"
    assert_contains '0.37 (1m)'
    if [[ -n "${MENU_DECIMAL_LOCALE:-}" ]]; then
        LC_ALL="$MENU_DECIMAL_LOCALE" bash "$fixture/run" "$fixture/functions" > "$fixture/output"
        assert_contains '0.37 (1m)'
    fi
    LC_ALL=C.UTF-8 CHECK_TRUNCATION=1 bash "$fixture/run" "$fixture/functions"

    # Many interfaces/routes used to risk SIGPIPE with early-exiting consumers.
    for ((i=0; i<2048; i++)); do
        printf '    inet 198.51.100.9/16 scope global eth1\n'
    done >> "$fixture/addresses"
    for ((i=0; i<2048; i++)); do
        printf 'default via 198.51.100.1 dev eth1\n'
    done >> "$fixture/routes"
    bash "$fixture/run" "$fixture/functions" > "$fixture/output"
    assert_contains '192.0.2.10'
    printf 'Menu rendering passed: %s\n' "$menu"
done
