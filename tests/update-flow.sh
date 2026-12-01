#!/usr/bin/env bash
set -euo pipefail
repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
fixture=$(mktemp -d)
trap 'rm -rf -- "$fixture"' EXIT
mkdir -p "$fixture/remote/Installers"
cp "$repo_root/"{install.sh,.gitattributes} "$fixture/remote/"
cp "$repo_root/Installers/"{Docker-Prep,installer,linutil}.sh "$fixture/remote/Installers/"
printf '#!/bin/bash\necho "old installer ran"\n' > "$fixture/remote/Installers/XenOrchestra.sh"
write_fixture_checksum() (
    cd "$fixture/remote/Installers"
    for script in installer.sh XenOrchestra.sh; do
        sha256sum "$script" | awk -v name="$script" '{print $1 "  " name}'
    done > .checksums.sha256
)
write_fixture_checksum
printf '.update-state\nsettings.local.conf\n' > "$fixture/remote/.gitignore"
git init -q -b main "$fixture/remote"
git -C "$fixture/remote" config user.name Test
git -C "$fixture/remote" config user.email test@example.invalid
git -C "$fixture/remote" -c core.autocrlf=false add .
git -C "$fixture/remote" -c commit.gpgsign=false commit -qm initial
git -c core.autocrlf=false clone -q "$fixture/remote" "$fixture/behind"
git -c core.autocrlf=false clone -q "$fixture/remote" "$fixture/ahead"
(
    cd "$fixture/behind"
    # shellcheck source=install.sh
    source ./install.sh
    prepare_update_check
    [[ "$UPDATE_RELATION" == equal ]]
)
git -C "$fixture/ahead" -c user.name=Test -c user.email=test@example.invalid -c commit.gpgsign=false commit -q --allow-empty -m local
(
    cd "$fixture/ahead"
    # shellcheck source=install.sh
    source ./install.sh
    exec() { echo restarted > "$fixture/unexpected-restart"; }
    prepare_update_check
    [[ "$UPDATE_RELATION" == ahead ]]
    if apply_repository_update auto; then exit 1; fi
    [[ ! -e "$fixture/unexpected-restart" ]]
)
git -C "$fixture/remote" -c commit.gpgsign=false commit -q --allow-empty -m upstream
new_commit=$(git -C "$fixture/remote" rev-parse HEAD)
(
    cd "$fixture/ahead"
    # shellcheck source=install.sh
    source ./install.sh
    prepare_update_check
    [[ "$UPDATE_RELATION" == diverged ]]
    if apply_repository_update auto; then exit 1; fi
)
(
    cd "$fixture/behind"
    # shellcheck source=install.sh
    source ./install.sh
    exec() { echo restarted >> "$fixture/restarts"; }
    sleep() { :; }
    prepare_update_check
    [[ "$UPDATE_RELATION" == behind ]]
    echo dirty > untracked
    if apply_repository_update auto; then exit 1; fi
    rm untracked
    apply_repository_update auto
    [[ "$(git rev-parse HEAD)" == "$new_commit" ]]
    grep -Fq "new_commit=$new_commit" .update-state
    [[ "$(wc -l < "$fixture/restarts")" -eq 1 ]]
    prepare_update_check
    [[ "$UPDATE_RELATION" == equal ]]
    if apply_repository_update auto; then exit 1; fi
    [[ "$(wc -l < "$fixture/restarts")" -eq 1 ]]
)
echo 'Real Git equal/ahead/behind/diverged, dirty-tree protection and single restart: passed.'

app_output="$fixture/app-menu-output"
trap 'cat "$app_output"' ERR
run_app_menu() (
    clear() { :; }
    df() { printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\n/dev/test 1024 256 768 25%% /\n'; }
    export -f clear df
    bash "$fixture/behind/${1:-Installers/installer.sh}" > "$app_output" 2>&1
)

git -C "$fixture/remote" -c commit.gpgsign=false commit -q --allow-empty -m unrelated
printf '2\nb\n' | run_app_menu
grep -Fq 'old installer ran' "$fixture/app-menu-output"
if grep -Fq 'An update for XenOrchestra.sh is available' "$fixture/app-menu-output"; then exit 1; fi
[[ "$(git -C "$fixture/behind" rev-parse HEAD)" == "$new_commit" ]]

printf '#!/bin/bash\necho "new installer ran"\n' > "$fixture/remote/Installers/XenOrchestra.sh"
write_fixture_checksum
git -C "$fixture/remote" commit -qam 'Update Xen Orchestra installer' --no-gpg-sign
app_commit=$(git -C "$fixture/remote" rev-parse HEAD)

printf '2\n\nb\n' | run_app_menu
grep -Fq 'An update for XenOrchestra.sh is available' "$fixture/app-menu-output"
grep -Fq 'old installer ran' "$fixture/app-menu-output"
[[ "$(git -C "$fixture/behind" rev-parse HEAD)" == "$new_commit" ]]

echo dirty > "$fixture/behind/untracked"
printf '2\ny\nb\n' | run_app_menu
grep -Fq 'VM-Setup has local changes' "$fixture/app-menu-output"
grep -Fq 'Continuing with the installer in the local checkout.' "$app_output"
grep -Fq 'old installer ran' "$fixture/app-menu-output"
[[ -f "$fixture/behind/untracked" ]]
rm "$fixture/behind/untracked"
[[ "$(git -C "$fixture/behind" rev-parse HEAD)" == "$new_commit" ]]

(
    cd "$fixture/behind"
    # shellcheck source=install.sh
    source ./install.sh
    confirm_prompt() { git switch -qc different; }
    if check_for_app_installer_update XenOrchestra.sh; then exit 1; fi
    [[ "$(git rev-parse HEAD)" == "$new_commit" ]]
    git switch -q main
)

rm "$fixture/behind/.update-state"
printf '2\n2\ny\nb\n0\n' | run_app_menu install.sh
grep -Fq 'VM-Setup updated.' "$fixture/app-menu-output"
grep -Fq 'new installer ran' "$fixture/app-menu-output"
[[ "$(git -C "$fixture/behind" rev-parse HEAD)" == "$app_commit" ]]
grep -Fq "new_commit=$app_commit" "$fixture/behind/.update-state"

git -C "$fixture/remote" rm -q Installers/XenOrchestra.sh
git -C "$fixture/remote" -c commit.gpgsign=false commit -qm 'Remove Xen Orchestra installer'
printf '2\nb\n' | run_app_menu
grep -Fq 'new installer ran' "$app_output"
if grep -Fq 'An update for XenOrchestra.sh is available' "$app_output"; then exit 1; fi
[[ "$(git -C "$fixture/behind" rev-parse HEAD)" == "$app_commit" ]]

printf '#!/bin/bash\necho "untrusted launcher ran"\n' > "$fixture/behind/install.sh"
printf '2\nb\n' | run_app_menu
grep -Fq 'new installer ran' "$app_output"
if grep -Fq 'untrusted launcher ran' "$app_output"; then exit 1; fi
git -C "$fixture/behind" restore -- install.sh

git -C "$fixture/behind" remote set-url origin "$fixture/unavailable"
printf '2\nb\n' | run_app_menu
grep -Eq '\[WARN\].*Failed to fetch from remote' "$app_output"
grep -Fq 'new installer ran' "$fixture/app-menu-output"

printf '\necho "tampered installer ran"\n' >> "$fixture/behind/Installers/XenOrchestra.sh"
printf '2\n\nb\n' | run_app_menu
grep -Fq 'Checksum verification failed for XenOrchestra.sh' "$fixture/app-menu-output"
if grep -Fq 'tampered installer ran' "$fixture/app-menu-output"; then exit 1; fi
echo 'App menu update detection, confirmation, clean-tree protection, offline fallback and checksum enforcement: passed.'
