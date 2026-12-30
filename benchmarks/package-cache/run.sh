#!/usr/bin/env bash
# Disposable systemd VM only. No package installs or system upgrades.
set -euo pipefail
script=$(realpath "${BASH_SOURCE[0]}")

if [[ ${1:-} == __account ]]; then
    systemctl show "$2" -p IPIngressBytes -p IPEgressBytes -p CPUUsageNSec > "$3/account"
    exit
fi

if [[ ${1:-} == __worker ]]; then
    work=$2 repo=$3 manager=$4 label=$5 mode=$6 phase=$7
    exec > "$work/logs/$label.log" 2>&1
    if [[ $phase == followup ]]; then
        if [[ $manager == dnf ]]; then dnf makecache; else zypper --non-interactive refresh; fi
    else
        # Exercise the real updater's cleanup branch. Skip preceding transactions:
        # this benchmark measures the *next* operation, not a full system update.
        # shellcheck source=Installers/systemUpdate.sh
        source "$repo/Installers/systemUpdate.sh"
        QUIET=true LOG_ENABLED=false
        dnf() {
            if [[ $1 == clean ]]; then
                if [[ $mode == baseline ]]; then command dnf clean all; else command dnf "$@"; fi
            else printf 'Skipped preceding transaction: dnf %s\n' "$*"; fi
        }
        zypper() {
            if [[ $1 == clean ]]; then
                if [[ $mode == baseline ]]; then command zypper clean -a; else command zypper "$@"; fi
            else printf 'Skipped preceding transaction: zypper %s\n' "$*"; fi
        }
        update_system
    fi
    exit
fi

resume=false
if [[ ${1:-} == --resume-retained ]]; then resume=true; shift; fi
repo=$(realpath "${1:?Usage: run.sh [--resume-retained] REPO PRIVATE_WORK_DIR [ROUNDS]}")
work=$(realpath -m "${2:?Specify a new private benchmark directory}")
rounds=${3:-3}
[[ $EUID == 0 && $rounds =~ ^[1-9][0-9]*$ ]]
# ExecStopPost uses systemd command-line parsing; keep these paths unambiguous.
[[ $script$work =~ ^[a-zA-Z0-9_./-]+$ ]]
[[ $work != / ]]
if [[ $resume == true ]]; then [[ -s $work/results.tsv ]]; else [[ ! -e $work/results.tsv ]]; fi
mkdir -p "$work/cache" "$work/logs"
exec 9>/tmp/bench.lock
flock 9
if command -v zypper >/dev/null; then manager=zypper; cache=/var/cache/zypp
else manager=dnf; cache=/var/cache/dnf
    # Fedora uses DNF5; mount its system cache as well as the DNF4 location.
    if [[ $(readlink -f "$(command -v dnf)") == *dnf5* ]]; then cache=/var/cache/libdnf5; fi
fi
if [[ $resume == false ]]; then
{
    date -u --iso-8601=seconds
    cat /etc/os-release
    "$manager" --version
    printf 'repo=%s\nprivate_cache=%s\n' "$repo" "$work/cache"
} > "$work/environment.txt"
printf 'label\twall_ms\tcpu_ms\trx_bytes\ttx_bytes\tcache_KiB_before\tcache_KiB_after\trc\n' > "$work/results.tsv"
fi
sequence=0
measure() {
    local label=$1 mode=$2 phase=$3 unit start end before after status=0 cpu rx tx
    sequence=$((sequence+1))
    unit="10wh-cache-$$-$sequence"
    before=$(du -sk "$work/cache" | cut -f1)
    rm -f "$work/account"
    start=$(date +%s%N)
    systemd-run --quiet --wait --unit "$unit" -p IPAccounting=yes -p CPUAccounting=yes \
        -p "BindPaths=$work/cache:$cache" -p RuntimeMaxSec=600 \
        -p "ExecStopPost=/bin/bash $script __account $unit.service $work" \
        /bin/bash "$script" __worker "$work" "$repo" "$manager" "$label" "$mode" "$phase" </dev/null || status=$?
    end=$(date +%s%N)
    after=$(du -sk "$work/cache" | cut -f1)
    cpu=$(sed -n 's/^CPUUsageNSec=//p' "$work/account")
    rx=$(sed -n 's/^IPIngressBytes=//p' "$work/account")
    tx=$(sed -n 's/^IPEgressBytes=//p' "$work/account")
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$label" "$(((end-start)/1000000))" \
        "$((cpu/1000000))" "$rx" "$tx" "$before" "$after" "$status" | tee -a "$work/results.tsv"
    return "$status"
}

if [[ $resume == true ]]; then
    measure final-retained-cleanup retained cleanup
    measure final-retained-followup retained followup
    exit
fi
measure seed retained followup
for ((round=1; round<=rounds; round++)); do
    # Reverse the order every other round to reduce order bias.
    modes=(baseline retained)
    if ((round % 2 == 0)); then modes=(retained baseline); fi
    for mode in "${modes[@]}"; do
        measure "r$round-$mode-cleanup" "$mode" cleanup
        measure "r$round-$mode-followup" "$mode" followup
    done
done
