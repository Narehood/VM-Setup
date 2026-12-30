#!/bin/bash
set -euo pipefail

# DESCRIPTION: Import a GitHub user's public SSH keys into the current user's authorized_keys
# VERSION: 1.1.0

RED='\033[0;31m'
GREEN='\033[0;32m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
YELLOW='\033[1;33m'
WHITE='\033[1;37m'
NC='\033[0m'

UI_WIDTH=86
EXIT_APP_CODE=42


# print_centered centers a given string within the UI width and prints it using the optional ANSI color.
print_centered() {
    local text="$1"
    local color="${2:-$NC}"
    local padding=$(( (UI_WIDTH - ${#text}) / 2 ))
    if [ "$padding" -lt 0 ]; then padding=0; fi
    printf "${color}%${padding}s%s${NC}\n" "" "$text"
}

# print_line prints a full-width line of a repeated character (default `=`) using an optional color.
print_line() {
    local char="${1:-=}"
    local color="${2:-$BLUE}"
    printf "${color}%${UI_WIDTH}s${NC}\n" "" | sed "s/ /${char}/g"
}

# print_status prints an informational message prefixed with a cyan "[INFO]" tag.
print_status() { echo -e "${CYAN}[INFO]${NC} $1"; }
# print_success prints a success message prefixed with a green `[OK]` tag.
print_success() { echo -e "${GREEN}[OK]${NC} $1"; }
# print_warn prints a warning message prefixed with a yellow "[WARN]" tag.
print_warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
# print_error prints the provided message prefixed with a red `[ERROR]` tag.
print_error() { echo -e "${RED}[ERROR]${NC} $1"; }

# trim_whitespace removes leading and trailing whitespace from a string and echoes the trimmed result.
trim_whitespace() {
    local value="$1"
    value="${value#"${value%%[![:space:]]*}"}"
    value="${value%"${value##*[![:space:]]}"}"
    printf '%s\n' "$value"
}

# show_header clears the terminal and prints the script title banner centered with colored separator lines.
# It emits a blank line after the banner.
show_header() {
    clear
    print_line "=" "$BLUE"
    print_centered "GITHUB SSH KEY IMPORT" "$WHITE"
    print_line "=" "$BLUE"
    echo ""
}

# resolve_target_user determines the username to operate on, preferring SUDO_USER when set and not "root", otherwise the current login user.
resolve_target_user() {
    if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
        printf '%s\n' "$SUDO_USER"
    else
        id -un
    fi
}

# resolve_target_home resolves the home directory for a given username and echoes it, preferring `getent` and falling back to `/etc/passwd`; prints an empty line if the home cannot be determined.
resolve_target_home() {
    local user="$1"
    local home_dir=""

    if command -v getent >/dev/null 2>&1; then
        home_dir=$(getent passwd "$user" | awk -F: '{print $6}')
    fi

    if [[ -z "$home_dir" && -f /etc/passwd ]]; then
        home_dir=$(awk -F: -v user="$user" '$1 == user {print $6}' /etc/passwd)
    fi

    printf '%s\n' "$home_dir"
}

# fetch_keys downloads a GitHub user's public SSH keys from https://github.com/<user>.keys into the specified output file using curl or wget; it fails if neither tool is available or the fetch fails.
fetch_keys() {
    local github_user="$1"
    local output_file="$2"
    local url="https://github.com/${github_user}.keys"

    # Added connection and transfer timeouts to prevent hanging
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --connect-timeout 10 --max-time 30 "$url" -o "$output_file"
    elif command -v wget >/dev/null 2>&1; then
        wget -q --timeout=30 --tries=3 -O "$output_file" "$url"
    else
        print_error "Neither curl nor wget is installed. Please install one and try again."
        return 1
    fi
}

# is_valid_ssh_public_key tests whether a line is a supported SSH public key (accepted types: ssh-rsa, ssh-ed25519, ecdsa-sha2-nistp(256|384|521), sk-ssh-ed25519@openssh.com, sk-ecdsa-sha2-nistp256@openssh.com) and contains a base64 key blob; returns success (0) if it matches and failure (non-zero) otherwise.
is_valid_ssh_public_key() {
    local key_line="$1"
    [[ "$key_line" =~ ^(ssh-rsa|ssh-ed25519|ecdsa-sha2-nistp(256|384|521)|sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp256@openssh\.com)[[:space:]]+[A-Za-z0-9+/=]+([[:space:]].*)?$ ]]
}

# validate_key_file verifies that the given file contains at least one valid SSH public key and that every non-empty line matches the expected SSH public key format. It prints an error and returns failure if any non-empty line is invalid or if no valid keys are found.
validate_key_file() {
    local key_file="$1"
    local valid_count=0
    local line=""

    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -z "$line" ]] && continue

        if ! is_valid_ssh_public_key "$line"; then
            print_error "Received non-SSH-key output. Aborting without making changes."
            return 1
        fi

        valid_count=$((valid_count + 1))
    done < "$key_file"

    if [[ "$valid_count" -eq 0 ]]; then
        print_error "No public SSH keys were found for that GitHub user."
        return 1
    fi

    return 0
}

# merge_fetched_keys appends missing lines to the staging file and prints the added
# count. Match the old grep -F substring rule, even inside comments/options and
# when a fetched blob is only a prefix of an existing blob. This is not an SSH
# authorized_keys parser: changing that rule would change which keys are added.
merge_fetched_keys() {
    local fetched_file="$1" merged_file="$2" line=""
    # pipefail also propagates a failed input read/normalization to main.
    while IFS= read -r line || [[ -n "$line" ]]; do
        # Use the same Bash read as validation/the old loop (also for NULs).
        printf '%s\n' "$line"
    done < "$fetched_file" | awk '
        function record_matches(text, candidate, size, id) {
            # Normal ids have a supported type, one literal space, and base64.
            # Check only the lengths requested by this fetch, rather than every
            # fetched key against every existing line.
            for (id in unusual) if (index(text, id)) seen[id] = 1
            while (match(text, /(ssh-rsa|ssh-ed25519|ecdsa-sha2-nistp(256|384|521)|sk-ssh-ed25519@openssh[.]com|sk-ecdsa-sha2-nistp256@openssh[.]com) [A-Za-z0-9+\/=]+/)) {
                candidate = substr(text, RSTART, RLENGTH)
                for (size in sizes) {
                    if (size + 0 <= length(candidate)) {
                        id = substr(candidate, 1, size)
                        if (id in wanted) seen[id] = 1
                    }
                }
                # A base64 blob can end with the start of another key type.
                # Advance one character so overlapping substring matches survive.
                text = substr(text, RSTART + 1)
            }
        }
        FILENAME == ARGV[1] {
            if ($0 == "") next
            lines[++count] = $0
            ids[count] = id = $1 " " $2
            wanted[id] = 1
            if (id ~ /^(ssh-rsa|ssh-ed25519|ecdsa-sha2-nistp(256|384|521)|sk-ssh-ed25519@openssh[.]com|sk-ecdsa-sha2-nistp256@openssh[.]com) [A-Za-z0-9+\/=]+$/)
                sizes[length(id)] = 1
            else
                # Preserve awk field splitting for unusual valid whitespace,
                # including CR/vertical-tab characters in the extracted id.
                unusual[id] = 1
            next
        }
        { record_matches($0) }
        END {
            for (i = 1; i <= count; i++) {
                if (ids[i] in seen) continue
                print lines[i] >> ARGV[2]
                added++
                # An earlier fetched line (including its comment) can suppress
                # a later one, just as grep on the growing staging file did.
                record_matches(lines[i])
            }
            print added + 0
        }
    ' - "$merged_file"
}

# ensure_ssh_paths creates the SSH directory if missing and ensures the authorized_keys file exists, setting directory permissions to 700 and file permissions to 600.
ensure_ssh_paths() {
    local ssh_dir="$1"
    local auth_keys="$2"

    mkdir -p "$ssh_dir"
    chmod 700 "$ssh_dir"

    if [[ ! -f "$auth_keys" ]]; then
        : > "$auth_keys"
    fi
    chmod 600 "$auth_keys"
}

# create_backup copies the authorized_keys file to the specified backup path and prints a status message.
create_backup() {
    local auth_keys="$1"
    local backup_file="$2"

    cp "$auth_keys" "$backup_file"
    print_status "Backup created: $backup_file"
}

# set_target_ownership sets ownership of the SSH directory and authorized_keys file to the specified user when running as root and prints a warning if ownership cannot be updated.
set_target_ownership() {
    local target_user="$1"
    local ssh_dir="$2"
    local auth_keys="$3"

    if [[ "$EUID" -eq 0 ]]; then
        chown "$target_user":"$target_user" "$ssh_dir" "$auth_keys" 2>/dev/null || \
            chown "$target_user" "$ssh_dir" "$auth_keys" 2>/dev/null || \
            print_warn "Could not update ownership for ${ssh_dir} and ${auth_keys}."
    fi
}

# main orchestrates importing a GitHub user's public SSH keys into the resolved target user's ~/.ssh/authorized_keys by fetching and validating keys, merging them without duplicates, creating a timestamped backup if existing keys are modified, and enforcing SSH directory/file permissions and ownership.
main() {
    local target_user=""
    local target_home=""
    local ssh_dir=""
    local auth_keys=""
    local backup_file=""
    local github_user=""
    local fetched_file=""
    local merged_file=""
    local line=""
    local fetched_count=0
    local added_count=0
    local skipped_count=0
    local had_existing_auth_keys="false"

    show_header

    target_user=$(resolve_target_user)
    target_home=$(resolve_target_home "$target_user")

    if [[ -z "$target_home" || ! -d "$target_home" ]]; then
        print_error "Could not resolve a valid home directory for user '$target_user'."
        exit 1
    fi

    ssh_dir="${target_home}/.ssh"
    auth_keys="${ssh_dir}/authorized_keys"

    print_status "Target user: ${target_user}"
    print_status "Target SSH directory: ${ssh_dir}"
    echo ""

    read -rp "Enter GitHub username: " github_user
    github_user=$(trim_whitespace "$github_user")

    if [[ -z "$github_user" ]]; then
        print_error "GitHub username is required."
        exit 1
    fi

    if [[ ! "$github_user" =~ ^[A-Za-z0-9][A-Za-z0-9-]{0,38}$ ]]; then
        print_error "GitHub username contains unsupported characters."
        exit 1
    fi

    fetched_file=$(mktemp)
    merged_file=""
    cleanup_key_import() { rm -f -- "$SSH_FETCHED_FILE" "${SSH_MERGED_FILE:-}"; }
    SSH_FETCHED_FILE="$fetched_file"
    SSH_MERGED_FILE=""
    trap cleanup_key_import EXIT

    print_status "Fetching public keys from GitHub..."
    if ! fetch_keys "$github_user" "$fetched_file"; then
        print_error "Failed to fetch public keys for GitHub user '${github_user}'."
        exit 1
    fi

    if ! validate_key_file "$fetched_file"; then
        exit 1
    fi

    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -z "$line" ]] && continue
        fetched_count=$((fetched_count + 1))
    done < "$fetched_file"

    if [[ -f "$auth_keys" ]]; then
        had_existing_auth_keys="true"
    fi

    if [[ -L "$ssh_dir" || -L "$auth_keys" ]]; then
        print_error "Refusing to replace symlinked SSH paths."
        exit 1
    fi
    ensure_ssh_paths "$ssh_dir" "$auth_keys"
    merged_file=$(mktemp "$ssh_dir/.authorized_keys.XXXXXXXX")
    SSH_MERGED_FILE="$merged_file"
    # awk supplies a final newline without changing existing key restrictions.
    awk '{ print }' "$auth_keys" > "$merged_file"

    # Keep small batches cheap on large existing files. If echo escape
    # expansion is enabled, retain its historical effect on extracted key ids.
    if [[ "$fetched_count" -le 10 ]] || shopt -q xpg_echo; then
        while IFS= read -r line || [[ -n "$line" ]]; do
            [[ -z "$line" ]] && continue

            # Extract the key type and base64 string to avoid duplicates with different comments
            key_id=$(echo "$line" | awk '{print $1, $2}')

            if grep -Fq "$key_id" "$merged_file"; then
                skipped_count=$((skipped_count + 1))
                continue
            fi

            printf '%s\n' "$line" >> "$merged_file"
            added_count=$((added_count + 1))
        done < "$fetched_file"
    else
        added_count=$(merge_fetched_keys "$fetched_file" "$merged_file")
        skipped_count=$((fetched_count - added_count))
    fi

    if [[ "$added_count" -eq 0 ]]; then
        print_warn "All fetched keys are already present in ${auth_keys}."
        set_target_ownership "$target_user" "$ssh_dir" "$auth_keys"
        chmod 700 "$ssh_dir"
        chmod 600 "$auth_keys"
        echo ""
        print_line "-" "$BLUE"
        print_success "Summary"
        printf "  ${YELLOW}%-14s${NC} : %s\n" "Target User" "$target_user"
        printf "  ${YELLOW}%-14s${NC} : %s\n" "Target File" "$auth_keys"
        printf "  ${YELLOW}%-14s${NC} : %s\n" "Fetched Keys" "$fetched_count"
        printf "  ${YELLOW}%-14s${NC} : %s\n" "Added Keys" "$added_count"
        printf "  ${YELLOW}%-14s${NC} : %s\n" "Duplicates" "$skipped_count"
        print_line "-" "$BLUE"
        return 0
    fi

    if [[ "$had_existing_auth_keys" == "true" ]]; then
        backup_file="${auth_keys}.bak.$(date +%Y%m%d_%H%M%S)"
        create_backup "$auth_keys" "$backup_file"
    fi

    chmod 600 "$merged_file"
    set_target_ownership "$target_user" "$ssh_dir" "$merged_file"
    mv -- "$merged_file" "$auth_keys"
    chmod 600 "$auth_keys"
    chmod 700 "$ssh_dir"
    set_target_ownership "$target_user" "$ssh_dir" "$auth_keys"

    echo ""
    print_line "-" "$BLUE"
    print_success "Imported GitHub public keys successfully."
    printf "  ${YELLOW}%-14s${NC} : %s\n" "Target User" "$target_user"
    printf "  ${YELLOW}%-14s${NC} : %s\n" "Target File" "$auth_keys"
    printf "  ${YELLOW}%-14s${NC} : %s\n" "Fetched Keys" "$fetched_count"
    printf "  ${YELLOW}%-14s${NC} : %s\n" "Added Keys" "$added_count"
    printf "  ${YELLOW}%-14s${NC} : %s\n" "Duplicates" "$skipped_count"
    if [[ -n "$backup_file" ]]; then
        printf "  ${YELLOW}%-14s${NC} : %s\n" "Backup File" "$backup_file"
    fi
    print_line "-" "$BLUE"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    trap 'exit "$EXIT_APP_CODE"' INT
    main "$@"
fi
