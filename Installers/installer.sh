#!/bin/bash
set -euo pipefail

# DIRECTORY ANCHOR
SCRIPT_PATH="$(readlink -f "${BASH_SOURCE[0]}")"
SCRIPT_DIR="$(dirname "$SCRIPT_PATH")"
cd "$SCRIPT_DIR" || { echo "Failed to change directory to $SCRIPT_DIR"; exit 1; }

# VISUAL STYLING
RED='\033[0;31m'
GREEN='\033[0;32m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
YELLOW='\033[1;33m'
WHITE='\033[1;37m'
NC='\033[0m'

UI_WIDTH=86
EXIT_APP_CODE=42
CHECKSUM_FILE="$SCRIPT_DIR/.checksums.sha256"

trap 'echo -e "\n${GREEN}Goodbye!${NC}"; exit $EXIT_APP_CODE' INT

# print_centered centers the given text within UI_WIDTH using an optional color and prints a single padded line.
print_centered() {
    local text="$1"
    local color="${2:-$NC}"
    local padding=$(( (UI_WIDTH - ${#text}) / 2 ))
    if [ "$padding" -lt 0 ]; then padding=0; fi
    printf "${color}%${padding}s%s${NC}\n" "" "$text"
}

# print_line prints a horizontal line of length UI_WIDTH using the specified character (default '=') and color (default $BLUE).
print_line() {
    local char="${1:-=}"
    local color="${2:-$BLUE}"
    local line
    printf -v line "%${UI_WIDTH}s" ""
    echo -e "${color}${line// /$char}${NC}"
}

# print_status prints an informational message prefixed with a cyan "[INFO]" tag.
print_status() { echo -e "${CYAN}[INFO]${NC} $1"; }
# print_success prints the given message prefixed with a green `[OK]` tag to stdout.
print_success() { echo -e "${GREEN}[OK]${NC} $1"; }
# print_warn prints a warning message prefixed with a yellow "[WARN]" tag.
print_warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
# print_error prints MESSAGE to stdout prefixed with a red '[ERROR]' tag.
print_error() { echo -e "${RED}[ERROR]${NC} $1"; }

# verify_installer checks a menu-managed script against the committed checksum manifest.
verify_installer() {
    local script_path="$1"
    local script_name expected actual count

    if [[ -L "$script_path" ]]; then
        print_error "Refusing to execute symlinked installer: $script_path"
        return 1
    fi
    if [[ ! -f "$CHECKSUM_FILE" ]] || ! command -v sha256sum &>/dev/null; then
        print_error "Checksum verification is unavailable; refusing to execute."
        return 1
    fi

    script_name=$(basename "$script_path")
    count=$(awk -v name="$script_name" '$2 == name { count++ } END { print count+0 }' "$CHECKSUM_FILE")
    if ((count != 1)); then
        print_error "Trusted manifest has no unique checksum for $script_name"
        return 1
    fi
    expected=$(awk -v name="$script_name" '$2 == name { print $1 }' "$CHECKSUM_FILE")
    actual=$(sha256sum "$script_path" | awk '{print $1}')
    if [[ ! "$expected" =~ ^[[:xdigit:]]{64}$ || "$expected" != "$actual" ]]; then
        print_error "Checksum verification failed for $script_name"
        return 1
    fi
}

# pause prints a blank line and waits for the user to press Enter to return to the menu.
pause() {
    echo ""
    read -rp "Press [Enter] to return to the menu..." || true
}

# truncate_to assigns a display value without a command substitution. Bash uses
# characters in a multibyte locale; printf's string precision would cut bytes.
truncate_to() {
    if ((${#2} > $3)); then
        printf -v "$1" '%s..' "${2:0:$(($3 - 2))}"
    else
        printf -v "$1" '%s' "$2"
    fi
}

# get_current_branch prints the current Git branch name or "unknown" if the branch cannot be determined.
get_current_branch() {
    git branch --show-current 2>/dev/null || echo "unknown"
}

# show_header clears the screen and prints the stylized ASCII art header, a centered title, and a decorative line.
show_header() {
    clear
    echo -e "${BLUE}███████╗██╗   ██╗███████╗████████╗███████╗███╗   ███╗    ███████╗███████╗████████╗██╗   ██╗██████╗ ${NC}"
    echo -e "${BLUE}██╔════╝╚██╗ ██╔╝██╔════╝╚══██╔══╝██╔════╝████╗ ████║    ██╔════╝██╔════╝╚══██╔══╝██║   ██║██╔══██╗${NC}"
    echo -e "${BLUE}███████╗ ╚████╔╝ ███████╗   ██║   █████╗  ██╔████╔██║    ███████╗█████╗     ██║   ██║   ██║██████╔╝${NC}"
    echo -e "${BLUE}╚════██║  ╚██╔╝  ╚════██║   ██║   ██╔══╝  ██║╚██╔╝██║    ╚════██║██╔══╝     ██║   ██║   ██║██╔═══╝ ${NC}"
    echo -e "${BLUE}███████║   ██║   ███████║   ██║   ███████╗██║ ╚═╝ ██║    ███████║███████╗   ██║   ╚██████╔╝██║     ${NC}"
    echo -e "${BLUE}╚══════╝   ╚═╝   ╚══════╝   ╚═╝   ╚══════╝╚═╝     ╚═╝    ╚══════╝╚══════╝   ╚═╝    ╚═════╝ ╚═╝     ${NC}"
    print_centered "QUICK APP INSTALLER  |  LIBRARY" "$CYAN"
    print_line "=" "$BLUE"
}

# show_stats prints a formatted system information panel to stdout.
# It displays OS, kernel, hostname, IP/subnet/gateway, load average, memory and disk usage, uptime, and the current Git branch.
show_stats() {
    local distro="Unknown" ID="" VERSION_ID="" PRETTY_NAME=""
    if [[ -r /etc/os-release ]]; then
        . /etc/os-release
        if [[ "$ID" == alpine ]]; then
            distro="Alpine ${VERSION_ID}"
        else
            distro="${PRETTY_NAME:-${ID:-Unknown}}"
        fi
    fi
    truncate_to distro "$distro" 32

    local kernel=""
    read -r kernel 2>/dev/null < /proc/sys/kernel/osrelease ||
        kernel=$(uname -r 2>/dev/null) || kernel="N/A"
    truncate_to kernel "$kernel" 32

    local uptime_str="N/A" uptime_secs
    if [[ -r /proc/uptime ]] && IFS='. ' read -r uptime_secs _ < /proc/uptime &&
        [[ "$uptime_secs" =~ ^[0-9]+$ ]]; then
        uptime_secs=$((10#$uptime_secs))
        local days=$((uptime_secs / 86400))
        local hours=$(( (uptime_secs % 86400) / 3600 ))
        local mins=$(( (uptime_secs % 3600) / 60 ))
        if ((days > 0)); then
            uptime_str="${days}d ${hours}h ${mins}m"
        elif ((hours > 0)); then
            uptime_str="${hours}h ${mins}m"
        else
            uptime_str="${mins}m"
        fi
    fi

    local cpu_load="N/A" load_1m
    if [[ -r /proc/loadavg ]] && read -r load_1m _ < /proc/loadavg &&
        [[ "$load_1m" =~ ^[0-9]+\.[0-9]+$ ]]; then
        LC_ALL=C printf -v cpu_load '%.2f (1m)' "$load_1m"
    fi

    local mem_usage="N/A" mem_total="" mem_avail="" key value
    if [[ -r /proc/meminfo ]]; then
        while read -r key value _; do
            [[ "$value" =~ ^[0-9]+$ ]] || continue
            case "$key" in
                MemTotal:) mem_total=$((10#$value / 1024)) ;;
                MemAvailable:) mem_avail=$((10#$value / 1024)) ;;
            esac
        done < /proc/meminfo
        if [[ -n "$mem_total" && -n "$mem_avail" ]] && ((mem_total > 0)); then
            local mem_used=$((mem_total - mem_avail))
            mem_usage="${mem_used}/${mem_total}MB ($((mem_used * 100 / mem_total))%)"
        fi
    fi

    # Read every line, including unused ones, so producers never see an early
    # pipe close. No awk/head pipelines or persistent file descriptors are needed.
    local disk_usage="N/A" used="" total="" pct="" row=0
    if command -v df &>/dev/null; then
        while read -r _ total used _ pct _; do
            row=$((row + 1))
            if ((row == 2)) && [[ "$used" =~ ^[0-9]+$ && "$total" =~ ^[0-9]+$ &&
                "$pct" =~ ^[0-9]+%$ ]]; then
                used=$((10#$used)) total=$((10#$total))
                if ((total >= 1048576)); then
                    disk_usage="$((used / 1048576))G/$((total / 1048576))G (${pct})"
                else
                    disk_usage="$((used / 1024))M/$((total / 1024))M (${pct})"
                fi
            fi
        done < <(LC_ALL=C df -P / 2>/dev/null)
    fi

    local hostname_str=""
    read -r hostname_str 2>/dev/null < /proc/sys/kernel/hostname ||
        hostname_str=$(hostname 2>/dev/null) || hostname_str="N/A"
    truncate_to hostname_str "$hostname_str" 30

    local ip_addr="N/A" subnet="N/A" gateway="N/A" full_ip="" first second third rest
    if command -v ip &>/dev/null; then
        while read -r first second rest; do
            if [[ "$first" == inet && -z "$full_ip" ]]; then full_ip="$second"; fi
        done < <(LC_ALL=C ip -4 addr show scope global 2>/dev/null)
        if [[ -n "$full_ip" ]]; then
            ip_addr="${full_ip%%/*}"
            subnet="/${full_ip##*/}"
        fi
        while read -r first second third rest; do
            if [[ "$first" == default && "$gateway" == N/A ]]; then gateway="${third:-N/A}"; fi
        done < <(LC_ALL=C ip route show default 2>/dev/null)
        truncate_to gateway "$gateway" 20
    fi

    local current_branch
    current_branch=$(get_current_branch)
    truncate_to current_branch "$current_branch" 30

    echo -e "${WHITE}SYSTEM INFORMATION${NC}"
    printf "  ${YELLOW}%-11s${NC} : %-30s ${YELLOW}%-11s${NC} : %s\n" "OS" "$distro" "IP Address" "$ip_addr"
    printf "  ${YELLOW}%-11s${NC} : %-30s ${YELLOW}%-11s${NC} : %s\n" "Kernel" "$kernel" "Subnet" "$subnet"
    printf "  ${YELLOW}%-11s${NC} : %-30s ${YELLOW}%-11s${NC} : %s\n" "Hostname" "$hostname_str" "Gateway" "$gateway"
    print_line "-" "$BLUE"
    printf "  ${YELLOW}%-11s${NC} : %-30s ${YELLOW}%-11s${NC} : %s\n" "Load Avg" "$cpu_load" "Memory" "$mem_usage"
    printf "  ${YELLOW}%-11s${NC} : %-30s ${YELLOW}%-11s${NC} : %s\n" "Disk Usage" "$disk_usage" "Uptime" "$uptime_str"
    print_line "-" "$BLUE"
    printf "  ${YELLOW}%-11s${NC} : %-30s\n" "Branch" "$current_branch"
    print_line "=" "$BLUE"
}

declare -A INSTALLERS=(
    [1]="WordPress.sh:WordPress"
    [2]="XenOrchestra.sh:Xen Orchestra"
    [3]="UniFi-Controller.sh:UniFi Controller"
    [4]="CloudFlare-Tunnels.sh:CloudFlare Tunnels"
)

TOTAL_OPTIONS=${#INSTALLERS[@]}

# execute_installer checks for updates, verifies the selected installer, then runs it.
execute_installer() {
    local script_name="$1"
    local display_name="$2"

    local launcher="$SCRIPT_DIR/../install.sh"
    local tracked_launcher local_launcher
    if [[ -f "$launcher" && ! -L "$launcher" ]] &&
       tracked_launcher=$(git -C "$SCRIPT_DIR/.." rev-parse --verify HEAD:install.sh 2>/dev/null) &&
       local_launcher=$(git hash-object --no-filters "$launcher" 2>/dev/null) &&
       [[ "$local_launcher" == "$tracked_launcher" ]]; then
        bash "$launcher" --check-app-update "$script_name" ||
            print_warn "Continuing with the installer in the local checkout."
    fi

    if [ ! -f "$script_name" ]; then
        print_error "Script not found: $SCRIPT_DIR/$script_name"
        pause
        return 0
    fi

    if [ ! -r "$script_name" ]; then
        print_error "Script '$script_name' not readable."
        pause
        return 0
    fi

    if ! verify_installer "$script_name"; then
        pause
        return 0
    fi

    echo -e "\n${GREEN}>>> Launching: $display_name${NC}"
    print_line "-" "$BLUE"
    sleep 0.5

    local -a command=(bash "$script_name")
    if head -n 20 "$script_name" | grep -qi '^# *REQUIRES_ROOT: *true' && ((EUID != 0)); then
        if ! command -v sudo &>/dev/null; then
            print_error "This installer requires root privileges and sudo is unavailable."
            pause
            return 0
        fi
        command=(sudo bash "$script_name")
    fi

    local exit_code=0
    "${command[@]}" || exit_code=$?

    echo ""
    print_line "-" "$BLUE"

    if [ $exit_code -ne 0 ]; then
        print_warn "Script exited with code: $exit_code"
    fi

    echo ""
    read -rp "Press [Enter] to continue, [b] for main menu, [q] to quit: " next_action || exit 0
    case "$next_action" in
        b|B)
            echo -e "\n${GREEN}Returning to Main Menu...${NC}"
            exit 0
            ;;
        q|Q)
            echo -e "\n${GREEN}Goodbye!${NC}"
            exit $EXIT_APP_CODE
            ;;
    esac
}

# show_menu displays the available installers in two columns and prints navigation options.
show_menu() {
    echo -e "${WHITE}AVAILABLE INSTALLERS${NC}"

    local left_keys=(1 2)
    local right_keys=(3 4)

    for i in "${!left_keys[@]}"; do
        local lk="${left_keys[$i]}"
        local rk="${right_keys[$i]}"
        local left_name="${INSTALLERS[$lk]#*:}"
        local right_name="${INSTALLERS[$rk]#*:}"
        printf "  ${CYAN}%d.${NC} %-43s ${CYAN}%d.${NC} %s\n" "$lk" "$left_name" "$rk" "$right_name"
    done

    echo ""
    printf "  ${CYAN}0.${NC} %-38s ${CYAN}q.${NC} ${RED}%s${NC}\n" "Return to Main Menu" "Exit"
    echo ""
    print_line "-" "$BLUE"
}

while true; do
    show_header
    show_stats
    show_menu

    read -rp "  Enter selection [0-$TOTAL_OPTIONS, b, q]: " choice || exit 0

    case "$choice" in
        [1-4])
            if [ -n "${INSTALLERS[$choice]:-}" ]; then
                script="${INSTALLERS[$choice]%%:*}"
                name="${INSTALLERS[$choice]#*:}"
                execute_installer "$script" "$name"
            else
                print_error "Invalid option."
                sleep 1
            fi
            ;;
        0|b|back)
            exit 0
            ;;
        q|qq|exit)
            echo -e "\n${GREEN}Goodbye!${NC}"
            exit $EXIT_APP_CODE
            ;;
        "")
            ;;
        *)
            print_error "Invalid option: $choice"
            sleep 1
            ;;
    esac
done
