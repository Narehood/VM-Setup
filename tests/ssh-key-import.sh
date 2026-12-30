#!/usr/bin/env bash
set -euo pipefail
repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
fixture=$(mktemp -d)
trap 'rm -rf -- "$fixture"' EXIT
# shellcheck source=Installers/github-ssh-keys.sh
source "$repo_root/Installers/github-ssh-keys.sh"

# Independent compatibility oracle: the original per-line echo/awk + grep -F.
# These are intentionally SUBSTRING matches, not parsed authorized_keys entries.
reference_merge() {
    local line="" key_id="" added=0
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -z "$line" ]] && continue
        key_id=$(echo "$line" | awk '{print $1, $2}')
        if ! grep -Fq "$key_id" "$2"; then
            printf '%s\n' "$line" >> "$2"
            added=$((added + 1))
        fi
    done < "$1"
    printf '%s\n' "$added"
}

compare_merge() {
    local expected actual
    validate_key_file "$fixture/fetched"
    awk '{print}' "$fixture/existing" > "$fixture/expected"
    cp "$fixture/expected" "$fixture/actual"
    expected=$(reference_merge "$fixture/fetched" "$fixture/expected")
    actual=$(merge_fetched_keys "$fixture/fetched" "$fixture/actual")
    [[ "$expected" == "$actual" ]]
    cmp "$fixture/expected" "$fixture/actual"
}

cat > "$fixture/existing" <<'EOF'
restrict,from="192.0.2.0/24",command="printf \"ssh-ed25519 AAAABBBB\"" ssh-rsa ZZZZ restricted
# ssh-ed25519 BBBB disabled
prefixssh-rsa CCCC+/==suffix
ssh-rsa DDDD comment contains ssh-ed25519 EEEE
ssh-ed25519	FFFF tabs do not match a literal space
EOF
printf 'ssh-ed25519 AAAA prefix\nssh-ed25519 BBBB commented\nssh-rsa CCCC+/= embedded\nssh-ed25519 EEEE comment\nssh-ed25519 FFFF new\n' > "$fixture/fetched"
compare_merge
[[ "$(tail -n1 "$fixture/actual")" == 'ssh-ed25519 FFFF new' ]]
[[ "$(wc -l < "$fixture/actual")" -eq 6 ]]

# A matched blob can contain the start of an overlapping key-type substring.
printf '# ssh-rsa AAAAssh-rsa BBBB\n' > "$fixture/existing"
printf 'ssh-rsa BBBB second\nssh-ed25519 CCCC third\n' > "$fixture/fetched"
compare_merge
[[ "$(wc -l < "$fixture/actual")" -eq 2 ]]

# awk array indices are strings: compare requested lengths numerically, including
# one-digit lengths that would sort after longer two-digit candidate lengths.
printf 'ssh-rsa AAAAAAAAAAAAAAAA\n' > "$fixture/existing"
printf 'ssh-rsa A prefix\nssh-ed25519 CCCC new\n' > "$fixture/fetched"
compare_merge
[[ "$(wc -l < "$fixture/actual")" -eq 2 ]]

# Earlier fetched comments suppress later ids; reversing prefix order matters.
: > "$fixture/existing"
printf 'ssh-rsa AAAABBBB first ssh-ed25519 CCCC\nssh-rsa AAAA shorter\nssh-ed25519 CCCC in-comment\nssh-ed25519 DDDD first\nssh-ed25519 DDDDEEEE longer\nssh-ed25519 DDDD renamed\n' > "$fixture/fetched"
compare_merge
[[ "$(wc -l < "$fixture/actual")" -eq 3 ]]

# Every supported type, field spacing, blank lines, CR, VT, FF, backslashes,
# non-ASCII comments, NUL handling, and both missing-final-newline cases.
printf 'restrict ssh-ed25519 AAAA old' > "$fixture/existing"
printf '\nssh-ed25519\tAAAA renamed\nssh-rsa  BBBB  literal\\n café\n' > "$fixture/fetched"
for kind in ecdsa-sha2-nistp256 ecdsa-sha2-nistp384 ecdsa-sha2-nistp521 sk-ssh-ed25519@openssh.com sk-ecdsa-sha2-nistp256@openssh.com; do
    printf '%s CCCC comment\n' "$kind" >> "$fixture/fetched"
done
printf 'ssh-ed25519 DDDD\r\nssh-rsa\vEEEE unusual\nssh-rsa\fFFFF unusual\nssh-ed25519 GG\0GG last' >> "$fixture/fetched"
compare_merge

# A failed feeder must fail the merge rather than look like an empty fetch.
if merge_fetched_keys "$fixture/missing-input" "$fixture/actual" > "$fixture/count" 2>/dev/null; then
    echo 'Missing merge input was accepted' >&2
    exit 1
fi

# Exercise main in an errexit-enabled subshell, never in an if condition (which
# would disable errexit in its callees). All files/HOME/TMPDIR are private.
run_main() {
    local fault="$1" status
    set +e
    (
        set -e
        export HOME="$fixture/home" TMPDIR="$fixture/home/tmp"
        show_header() { :; }
        resolve_target_user() { id -un; }
        resolve_target_home() { printf '%s\n' "$HOME"; }
        fetch_keys() {
            [[ "$fault" != fetch ]] || return 17
            command cp "$fixture/fetched" "$2"
        }
        awk() {
            if [[ "$fault" == merge && "$1" == *'function record_matches'* ]]; then return 17; fi
            command awk "$@"
        }
        cp() {
            if [[ "$fault" == backup && "${*: -1}" == *.bak.* ]]; then return 17; fi
            command cp "$@"
        }
        mv() { [[ "$fault" != replace ]] || return 17; command mv "$@"; }
        [[ "$fault" != echo ]] || shopt -s xpg_echo
        main <<< example
    ) > "$fixture/output" 2>&1
    status=$?
    set -e
    [[ "$status" == "$2" ]]
    [[ -z "$(find "$fixture/home/tmp" -type f -print)" ]]
    [[ -z "$(find "$fixture/home/.ssh" -name '.authorized_keys.*' -print)" ]]
}

reset_home() {
    rm -rf -- "${fixture:?}/home"
    mkdir -p "$fixture/home/.ssh" "$fixture/home/tmp"
    printf 'restrict ssh-ed25519 AAAA original' > "$fixture/original"
    cp "$fixture/original" "$fixture/home/.ssh/authorized_keys"
}

printf 'ssh-ed25519 AAAA renamed\nssh-rsa BBBB new\nssh-rsa BBBB duplicate' > "$fixture/fetched"
for ((i=0; i<9; i++)); do printf '\nssh-rsa BBBB duplicate' >> "$fixture/fetched"; done
reset_home
run_main none 0
printf 'restrict ssh-ed25519 AAAA original\nssh-rsa BBBB new\n' > "$fixture/expected"
cmp "$fixture/expected" "$fixture/home/.ssh/authorized_keys"
cmp "$fixture/original" "$fixture/home/.ssh/authorized_keys".bak.*
[[ "$(stat -c %a "$fixture/home/.ssh")" == 700 ]]
[[ "$(stat -c %a "$fixture/home/.ssh/authorized_keys")" == 600 ]]
[[ "$(stat -c %u "$fixture/home/.ssh/authorized_keys")" == "$(id -u)" ]]
grep -Eq 'Fetched Keys.*: 12$' "$fixture/output"
grep -Eq 'Added Keys.*: 1$' "$fixture/output"
grep -Eq 'Duplicates.*: 11$' "$fixture/output"

reset_home
run_main fetch 1
cmp "$fixture/original" "$fixture/home/.ssh/authorized_keys"
for fault in merge backup replace; do
    reset_home
    run_main "$fault" 17
    cmp "$fixture/original" "$fixture/home/.ssh/authorized_keys"
done

# No-op preserves bytes, inode, and absent final newline and creates no backup.
for ((i=0; i<12; i++)); do printf 'ssh-ed25519 AAAA renamed\n'; done > "$fixture/fetched"
reset_home
inode=$(stat -c %i "$fixture/home/.ssh/authorized_keys")
run_main none 0
cmp "$fixture/original" "$fixture/home/.ssh/authorized_keys"
[[ "$(stat -c %i "$fixture/home/.ssh/authorized_keys")" == "$inode" ]]
[[ -z "$(find "$fixture/home/.ssh" -name '*.bak.*' -print)" ]]

# Single-key fast path and historical echo expansion (multiple grep patterns).
printf 'ssh-ed25519 AAAA renamed' > "$fixture/fetched"
run_main none 0
cmp "$fixture/original" "$fixture/home/.ssh/authorized_keys"
printf 'ssh-rsa ZZZZ original' > "$fixture/home/.ssh/authorized_keys"
printf 'ssh-ed25519 BBBB \\nssh-rsa ZZZZ\nssh-rsa ZZZZ renamed\n' > "$fixture/fetched"
for ((i=0; i<10; i++)); do printf 'ssh-rsa ZZZZ renamed\n' >> "$fixture/fetched"; done
run_main echo 0
[[ "$(cat "$fixture/home/.ssh/authorized_keys")" == 'ssh-rsa ZZZZ original' ]]

# Invalid fetch and symlink refusal leave existing data untouched.
printf 'not-a-key\n' > "$fixture/fetched"
reset_home
run_main none 1
cmp "$fixture/original" "$fixture/home/.ssh/authorized_keys"
reset_home
rm "$fixture/home/.ssh/authorized_keys"
printf 'ssh-ed25519 BBBB new\nssh-rsa CCCC new\n' > "$fixture/fetched"
run_main none 0
cmp "$fixture/fetched" "$fixture/home/.ssh/authorized_keys"
[[ -z "$(find "$fixture/home/.ssh" -name '*.bak.*' -print)" ]]
printf 'ssh-ed25519 BBBB new\nssh-rsa CCCC new\n' > "$fixture/fetched"
rm "$fixture/home/.ssh/authorized_keys"
ln -s "$fixture/original" "$fixture/home/.ssh/authorized_keys"
run_main none 1
cmp "$fixture/original" "$fixture/home/.ssh/authorized_keys"
echo 'SSH substring compatibility, merge, backup, ownership and failure regressions: passed.'
