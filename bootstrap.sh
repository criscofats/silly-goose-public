#!/usr/bin/env bash
# bootstrap.sh - prepare a fresh Fedora / RHEL-family host to run this project.
#
#   1. Checks for (and offers to install) everything needed before Ansible can
#      take over: ansible-core, podman, openssh-clients, python3.
#   2. Checks the registry.redhat.io login and offers to log in.
#   3. Prompts for the local settings and credentials and writes two
#      git-ignored files: settings.yml (plain; loaded automatically by the
#      playbooks) and secrets.yml (credentials only, mode 0600, optionally
#      ansible-vault encrypted as a whole).
#   4. Prints (and optionally runs) the deploy command.
#
# The playbook itself installs the KVM packages (libvirt, virt-install,
# qemu-kvm) when deployment_mode is kvm, so they are not installed here.
set -euo pipefail

# --- bash 4+ needed. macOS ships bash 3.2, so re-run with Homebrew's bash.
# (This block must stay bash-3.2 compatible.)
if [ "${BASH_VERSINFO[0]:-0}" -lt 4 ]; then
    for b in /opt/homebrew/bin/bash /usr/local/bin/bash; do
        # shellcheck disable=SC2016  # evaluated by the candidate bash, not this one
        if [ -x "$b" ] && "$b" -c '[ "${BASH_VERSINFO[0]}" -ge 4 ]' 2>/dev/null; then
            exec "$b" "$0" "$@"
        fi
    done
    echo "bootstrap.sh needs bash 4 or newer; this is bash ${BASH_VERSION}."
    if [ "${UNAME_S:-$(uname -s)}" = Darwin ]; then
        if command -v brew >/dev/null 2>&1; then
            yes_flag=0
            for a in "$@"; do case "$a" in -y|--yes) yes_flag=1 ;; esac; done
            ans=y
            if [ "$yes_flag" -eq 0 ]; then
                printf '  Install a current bash with Homebrew (brew install bash)? [Y/n] '
                read -r ans || ans=""
            fi
            case "${ans:-y}" in
                [Nn]*) exit 1 ;;
                *) brew install bash && exec "$(brew --prefix)/bin/bash" "$0" "$@" ;;
            esac
        fi
        echo "  Install Homebrew from https://brew.sh, then run: brew install bash"
    fi
    exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SECRETS_FILE="${SCRIPT_DIR}/secrets.yml"
SETTINGS_FILE="${SCRIPT_DIR}/settings.yml"
MIN_ANSIBLE_CORE="2.14"
REGISTRY="registry.redhat.io"

ASSUME_YES=0
SKIP_SECRETS=0
SKIP_LOGIN=0
ALLOW_ROOT=0

usage() {
    cat <<EOF
Usage: $(basename "$0") [options]

Prepare this host to run deploy-goose-server.yml.

Options:
  -y, --yes          Install missing packages without asking
      --no-secrets   Skip the settings.yml / secrets.yml questions
      --no-login     Skip the registry.redhat.io login check
      --allow-root   Allow running as root (not recommended; see README)
  -h, --help         Show this help
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -y|--yes) ASSUME_YES=1 ;;
        --no-secrets) SKIP_SECRETS=1 ;;
        --no-login) SKIP_LOGIN=1 ;;
        --allow-root) ALLOW_ROOT=1 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
    esac
    shift
done

# --------------------------------------------------------------- helpers
if [[ -t 1 ]]; then
    B=$'\033[1m'; BLUE=$'\033[1;34m'; GREEN=$'\033[1;32m'; YELLOW=$'\033[1;33m'; RED=$'\033[1;31m'; N=$'\033[0m'
else
    B=""; BLUE=""; GREEN=""; YELLOW=""; RED=""; N=""
fi
step() { printf '\n%s==>%s %s%s%s\n' "$BLUE" "$N" "$B" "$*" "$N"; }
ok()   { printf '  %s✓%s %s\n' "$GREEN" "$N" "$*"; }
warn() { printf '  %s!%s %s\n' "$YELLOW" "$N" "$*"; }
err()  { printf '  %s✗%s %s\n' "$RED" "$N" "$*" >&2; }
die()  { err "$*"; exit 1; }

# ask_yn "question" default(y|n) -> returns 0 for yes
ask_yn() {
    local q="$1" def="${2:-n}" ans hint
    [[ "$def" == y ]] && hint="[Y/n]" || hint="[y/N]"
    read -r -p "  $q $hint " ans || ans=""
    ans="${ans:-$def}"
    [[ "$ans" =~ ^[Yy] ]]
}

# ask "prompt" "default" -> prints answer
ask() {
    local q="$1" def="${2:-}" ans
    if [[ -n "$def" ]]; then
        read -r -p "  $q [$def]: " ans || ans=""
    else
        read -r -p "  $q: " ans || ans=""
    fi
    printf '%s' "${ans:-$def}"
}

# ask_secret "prompt" -> prints answer (input hidden)
ask_secret() {
    local q="$1" ans
    read -r -s -p "  $q: " ans || ans=""
    printf '\n' >&2
    printf '%s' "$ans"
}

# ask_masked "prompt" -> prints answer, echoing '*' for each character typed.
# Backspace deletes, Ctrl-U clears, arrow/escape keys are ignored. When stdin
# is not a terminal (piped or scripted input) it falls back to hidden input.
ask_masked() {
    local q="$1" ans="" ch
    if [[ ! -t 0 ]]; then
        read -r -s ans || ans=""
        printf '%s' "$ans"
        return
    fi
    printf '  %s: ' "$q" >&2
    while IFS= read -r -s -n1 ch; do
        case "$ch" in
            "") break ;;                                   # Enter
            $'\x7f'|$'\b')                                 # Backspace / Ctrl-H
                if [[ -n "$ans" ]]; then ans="${ans%?}"; printf '\b \b' >&2; fi ;;
            $'\x15')                                       # Ctrl-U: clear the line
                while [[ -n "$ans" ]]; do ans="${ans%?}"; printf '\b \b' >&2; done ;;
            $'\e') read -r -s -n2 -t 0.1 _ || true ;;       # swallow arrow-key sequences
            *) ans+="$ch"; printf '*' >&2 ;;
        esac
    done
    printf '\n' >&2
    printf '%s' "$ans"
}

# YAML single-quoted scalar ('' escapes a quote). Inputs are single-line.
yq() { local s="${1//\'/\'\'}"; printf "'%s'" "$s"; }

# version_ge A B: true if version A >= B (numeric dotted parts; no sort -V on macOS)
version_ge() {
    local i a b
    IFS=. read -r -a a <<< "$1"
    IFS=. read -r -a b <<< "$2"
    for ((i = 0; i < ${#a[@]} || i < ${#b[@]}; i++)); do
        (( 10#${a[i]:-0} > 10#${b[i]:-0} )) && return 0
        (( 10#${a[i]:-0} < 10#${b[i]:-0} )) && return 1
    done
    return 0
}

# portable ISO-8601 timestamp (BSD date has no -I)
iso_now() { date +%Y-%m-%dT%H:%M:%S%z; }

# ------------------------------------------------------------ preflight
step "Checking this host"

if [[ $EUID -eq 0 && $ALLOW_ROOT -eq 0 ]]; then
    die "Run this as your normal user, not root. The playbook escalates with sudo itself, and the registry login and SSH key should belong to you. (Use --allow-root to override.)"
fi
SUDO="sudo"
[[ $EUID -eq 0 ]] && SUDO=""

# ------------------------------------------------------- host platform
# Each supported platform defines (add a platform with another case below, plus
# vars/host/<platform>.yml for the playbooks):
#   PLATFORM     name, matching vars/host/<platform>.yml
#   PKG_MGR      package manager command (must exist on the host)
#   PKG_INSTALL  install command; packages are appended
#   PKG_REFRESH  optional command run first to refresh the package index
#   PKG_FOR      command -> package that provides it
#   ADMIN_GROUP  group that grants sudo
PLATFORM="unsupported"
PKG_MGR=""
PKG_INSTALL=()
PKG_REFRESH=()
ADMIN_GROUP="wheel"
PKG_AS_USER=0       # 1 = install packages as the current user (Homebrew refuses sudo)
declare -A PKG_FOR=()
UNAME_S="${UNAME_S:-$(uname -s)}"   # test-only override
OS_ID="unknown"; OS_LIKE=""; OS_NAME="$UNAME_S"
if [[ -r /etc/os-release ]]; then
    # shellcheck source=/dev/null
    . /etc/os-release
    OS_ID="${ID:-unknown}"; OS_LIKE="${ID_LIKE:-}"; OS_NAME="${PRETTY_NAME:-$OS_ID}"
fi
if [[ "$UNAME_S" == Darwin ]]; then
    OS_ID="macos"
    OS_NAME="macOS $(sw_vers -productVersion 2>/dev/null || echo)"
fi
case " $OS_ID $OS_LIKE " in
    *" macos "*)
        # Podman mode only: containers run in a podman machine VM. KVM mode isn't available.
        PLATFORM="macos"
        PKG_MGR="brew"
        PKG_INSTALL=(brew install)
        PKG_AS_USER=1
        ADMIN_GROUP="admin"
        PKG_FOR=([python3]=python [ansible-playbook]=ansible [podman]=podman
                 [ssh]=openssh [ssh-keygen]=openssh)
        ;;
    *" fedora "*|*" rhel "*|*" centos "*)
        PLATFORM="fedora_rhel"
        PKG_MGR="dnf"
        PKG_INSTALL=(dnf install -y)
        PKG_FOR=([python3]=python3 [ansible-playbook]=ansible-core [podman]=podman
                 [ssh]=openssh-clients [ssh-keygen]=openssh-clients)
        ;;
    *" debian "*|*" ubuntu "*)
        PLATFORM="debian"
        PKG_MGR="apt-get"
        PKG_REFRESH=(apt-get update)
        PKG_INSTALL=(env DEBIAN_FRONTEND=noninteractive apt-get install -y)
        ADMIN_GROUP="sudo"
        PKG_FOR=([python3]=python3 [ansible-playbook]=ansible-core [podman]=podman
                 [ssh]=openssh-client [ssh-keygen]=openssh-client)
        ;;
    *" suse "*|*" opensuse "*)
        PLATFORM="suse"
        PKG_MGR="zypper"
        PKG_INSTALL=(zypper --non-interactive install)
        # full "ansible": its community.general collection provides the zypper module
        PKG_FOR=([python3]=python3 [ansible-playbook]=ansible [podman]=podman
                 [ssh]=openssh-clients [ssh-keygen]=openssh-clients)
        ;;
    *" arch "*)
        PLATFORM="archlinux"
        PKG_MGR="pacman"
        # Arch doesn't support partial upgrades, so syncing also upgrades the system.
        PKG_INSTALL=(pacman -Syu --needed --noconfirm)
        # full "ansible": its community.general collection provides the pacman module
        PKG_FOR=([python3]=python [ansible-playbook]=ansible [podman]=podman
                 [ssh]=openssh [ssh-keygen]=openssh)
        ;;
esac
[[ "$PLATFORM" != unsupported ]] \
    || die "Unsupported OS '${OS_NAME}'. Supported: Fedora/RHEL-family, Debian/Ubuntu, openSUSE/SLES, Arch Linux (also in WSL 2) and macOS."
ok "Supported OS: ${OS_NAME}"
if [[ "$PLATFORM" == macos ]]; then
    command -v brew >/dev/null 2>&1 || die "Homebrew not found. Install it from https://brew.sh, then re-run ./bootstrap.sh."
    SUDO=""   # nothing here needs root on macOS
fi
command -v "$PKG_MGR" >/dev/null 2>&1 || die "${PKG_MGR} not found."
IS_RHEL=0
[[ "$OS_ID" == "rhel" ]] && IS_RHEL=1

if [[ -n "$SUDO" ]] && ! command -v sudo >/dev/null 2>&1; then
    die "sudo is not installed. Install it as root (${PKG_INSTALL[*]} sudo) and add your user to the ${ADMIN_GROUP} group."
fi
# sudo-rs (Ubuntu 25.10+ default): ansible-core before 2.22.1 can't answer its
# password prompt. The playbooks then escalate with classic sudo (sudo.ws).
if sudo --version 2>/dev/null | grep -q sudo-rs; then
    if command -v sudo.ws >/dev/null 2>&1; then
        ok "sudo is sudo-rs: the playbooks will escalate with classic sudo (sudo.ws)"
    else
        warn "sudo is sudo-rs and classic sudo (sudo.ws) isn't installed. ansible-core older than 2.22.1"
        warn "can't answer sudo-rs password prompts, so the playbooks would time out. Fix either way:"
        echo "    install classic sudo (on Ubuntu: sudo apt-get install sudo), or use ansible-core 2.22.1 or newer."
    fi
fi

# ------------------------------------------------------- WSL and systemd
# Test-only overrides: OSRELEASE_FILE (kernel release) and SYSTEMD_DIR.
OSRELEASE_FILE="${OSRELEASE_FILE:-/proc/sys/kernel/osrelease}"
SYSTEMD_DIR="${SYSTEMD_DIR:-/run/systemd/system}"
IS_WSL=0
kernel_rel="$(cat "$OSRELEASE_FILE" 2>/dev/null || true)"
if [[ "${kernel_rel,,}" == *microsoft* ]]; then
    IS_WSL=1
    [[ "${kernel_rel,,}" == *wsl2* ]] || die "This is WSL 1, which can't run containers or systemd. Convert it to WSL 2 in PowerShell: wsl --set-version <distro> 2   (list with: wsl --list --verbose)"
    ok "Running in WSL 2 (kernel ${kernel_rel})"
    if [[ "$SCRIPT_DIR" =~ ^/mnt/[a-z]/ ]]; then
        warn "This copy is on a Windows drive ($SCRIPT_DIR). WSL doesn't apply Linux file"
        warn "permissions there by default, so secrets.yml's mode 0600 isn't enforced, and access is slower."
        warn "Cloning inside the distribution avoids both: cd ~ && git clone https://github.com/criscofats/silly-goose-public.git"
    fi
fi

# wsl_conf_with_systemd <file>: print the file with "systemd=true" in [boot],
# keeping every other line (an existing systemd= line in [boot] is replaced).
wsl_conf_with_systemd() {
    local f="$1" line in_boot=0 seen_boot=0 placed=0
    if [[ -f "$f" ]]; then
        while IFS= read -r line || [[ -n "$line" ]]; do
            if [[ "$line" =~ ^[[:space:]]*\[ ]]; then
                if [[ $in_boot -eq 1 && $placed -eq 0 ]]; then echo "systemd=true"; placed=1; fi
                in_boot=0
                if [[ "$line" =~ ^[[:space:]]*\[boot\] ]]; then in_boot=1; seen_boot=1; fi
                printf '%s\n' "$line"
                continue
            fi
            if [[ $in_boot -eq 1 && "$line" =~ ^[[:space:]]*systemd[[:space:]]*= ]]; then
                if [[ $placed -eq 0 ]]; then echo "systemd=true"; placed=1; fi
                continue
            fi
            printf '%s\n' "$line"
        done < "$f"
    fi
    if [[ $in_boot -eq 1 && $placed -eq 0 ]]; then echo "systemd=true"; placed=1; fi
    if [[ $seen_boot -eq 0 ]]; then printf '[boot]\nsystemd=true\n'; fi
}

if [[ "$PLATFORM" == macos ]]; then
    ok "macOS: containers run in a podman machine VM, so systemd isn't needed here"
elif [[ -d "$SYSTEMD_DIR" ]]; then
    ok "systemd is running"
elif [[ $IS_WSL -eq 1 ]]; then
    warn "systemd is not running in this WSL distribution; the playbooks need it."
    if grep -Eq '^[[:space:]]*systemd[[:space:]]*=[[:space:]]*true' /etc/wsl.conf 2>/dev/null; then
        warn "/etc/wsl.conf already enables it, so WSL just needs a restart:"
        echo "    in PowerShell run:  wsl --shutdown"
        echo "    then reopen this distribution and run ./bootstrap.sh again."
        exit 1
    fi
    if ask_yn "Enable systemd in /etc/wsl.conf now?" y; then
        tmp="$(mktemp)"
        wsl_conf_with_systemd /etc/wsl.conf > "$tmp"
        if [[ -f /etc/wsl.conf ]]; then
            $SUDO cp -p /etc/wsl.conf "/etc/wsl.conf.bak-$(date +%Y%m%d-%H%M%S)" || die "Could not back up /etc/wsl.conf."
        fi
        $SUDO install -m 0644 "$tmp" /etc/wsl.conf || die "Could not write /etc/wsl.conf."
        rm -f "$tmp"
        ok "Enabled systemd in /etc/wsl.conf (previous file backed up as /etc/wsl.conf.bak-*)"
        echo "    Next, in PowerShell run:  wsl --shutdown"
        echo "    then reopen this distribution and run ./bootstrap.sh again."
        exit 0
    fi
    die "systemd is required. Add \"[boot]\" and \"systemd=true\" to /etc/wsl.conf, then run 'wsl --shutdown' in PowerShell."
else
    warn "systemd is not running (PID 1 is '$(cat /proc/1/comm 2>/dev/null || echo unknown)'); the playbooks need it on the deployment host."
fi

# --------------------------------------------------------- dependencies
step "Checking dependencies"

declare -a MISSING=()
check_cmd() {   # check_cmd <command> <why>; package comes from PKG_FOR
    if command -v "$1" >/dev/null 2>&1; then
        ok "$1 ($2)"
    else
        warn "$1 missing ($2) -> package ${PKG_FOR[$1]}"
        MISSING+=("${PKG_FOR[$1]}")
    fi
}
check_cmd python3          "runs Ansible"
check_cmd ansible-playbook "runs the playbooks"
check_cmd podman           "registry login, image build"
check_cmd ssh              "KVM verification/teardown over SSH"
check_cmd ssh-keygen       "creates the KVM admin SSH key"

if command -v ansible-playbook >/dev/null 2>&1; then
    ver="$(ansible-playbook --version 2>/dev/null | sed -nE '1s/.*core ([0-9]+\.[0-9]+(\.[0-9]+)?).*/\1/p')"
    if [[ -n "$ver" ]] && ! version_ge "$ver" "$MIN_ANSIBLE_CORE"; then
        warn "ansible-core $ver is older than $MIN_ANSIBLE_CORE -> will offer to upgrade"
        MISSING+=("${PKG_FOR[ansible-playbook]}")
    elif [[ -n "$ver" ]]; then
        ok "ansible-core $ver (>= $MIN_ANSIBLE_CORE)"
    fi
fi

# zypper/pacman hosts: ansible.builtin.package needs community.general's module.
case "$PLATFORM" in
    suse) PKG_MODULE="community.general.zypper" ;;
    archlinux) PKG_MODULE="community.general.pacman" ;;
    *) PKG_MODULE="" ;;
esac
if [[ -n "$PKG_MODULE" ]] && command -v ansible-doc >/dev/null 2>&1; then
    # ansible-doc exits 0 even for unknown modules; -j prints {} when it's missing.
    if ansible-doc -j -t module "$PKG_MODULE" 2>/dev/null | grep -q "\"${PKG_MODULE}\""; then
        ok "$PKG_MODULE module available"
    else
        warn "$PKG_MODULE module missing (needed for package installs) -> package ${PKG_FOR[ansible-playbook]}"
        MISSING+=("${PKG_FOR[ansible-playbook]}")
    fi
fi

if [[ ${#MISSING[@]} -gt 0 ]]; then
    mapfile -t MISSING < <(printf '%s\n' "${MISSING[@]}" | sort -u)
    echo
    echo "  Missing: ${MISSING[*]}"
    [[ "$PLATFORM" == archlinux ]] && echo "  (On Arch this syncs the package databases and upgrades the system, as Arch requires.)"
    inst_prefix="${SUDO:+sudo }"; [[ $PKG_AS_USER -eq 1 ]] && inst_prefix=""
    if [[ $ASSUME_YES -eq 1 ]] || ask_yn "Install them now with '${inst_prefix}${PKG_INSTALL[*]} ${MISSING[*]}'?" y; then
        PKG_SUDO="$SUDO"; [[ $PKG_AS_USER -eq 1 ]] && PKG_SUDO=""
        if [[ ${#PKG_REFRESH[@]} -gt 0 ]] && ! $PKG_SUDO "${PKG_REFRESH[@]}"; then
            die "'${PKG_REFRESH[*]}' failed; check your network and package sources, then re-run."
        fi
        if ! $PKG_SUDO "${PKG_INSTALL[@]}" "${MISSING[@]}"; then
            if [[ $IS_RHEL -eq 1 ]]; then
                die "${PKG_MGR} failed. On RHEL these packages come from BaseOS/AppStream: make sure the host is registered (sudo subscription-manager register) and try again."
            fi
            die "${PKG_MGR} failed; install the packages above manually and re-run."
        fi
        ok "Installed: ${MISSING[*]}"
    else
        die "Cannot continue without: ${MISSING[*]}"
    fi
else
    ok "All dependencies present"
fi

if [[ "$PLATFORM" == macos ]]; then
    ok "KVM mode isn't available on macOS; Podman mode runs the node in a podman machine VM"
elif [[ -e /dev/kvm ]]; then
    ok "/dev/kvm present (KVM mode available)"
else
    warn "/dev/kvm not found: KVM mode won't work on this host (Podman mode will)"
    if [[ $IS_WSL -eq 1 ]]; then
        echo "    For KVM mode in WSL, enable nested virtualization (Windows 11, supported CPU):"
        echo "    in %UserProfile%\\.wslconfig on Windows add  [wsl2]  and  nestedVirtualization=true,"
        echo "    then run 'wsl --shutdown' in PowerShell and reopen this distribution."
    fi
fi

# --------------------------------------------------------- podman machine (macOS)
if [[ "$PLATFORM" == macos ]]; then
    step "Checking the podman machine"
    if podman info >/dev/null 2>&1; then
        ok "podman machine is running"
    else
        if ! podman machine inspect >/dev/null 2>&1; then
            warn "No podman machine yet. Podman on macOS runs containers in a small Linux VM."
            if [[ $ASSUME_YES -eq 1 ]] || ask_yn "Create one now (4 CPUs, 8 GB RAM, 60 GB disk)?" y; then
                podman machine init --cpus 4 --memory 8192 --disk-size 60 || die "podman machine init failed."
            else
                die "A podman machine is required: podman machine init && podman machine start"
            fi
        fi
        if [[ $ASSUME_YES -eq 1 ]] || ask_yn "Start the podman machine now?" y; then
            podman machine start || die "podman machine start failed."
            ok "podman machine started"
        else
            die "Start it with: podman machine start"
        fi
    fi
    machine_arch="$(podman info --format '{{.Host.Arch}}' 2>/dev/null || echo unknown)"
    ok "podman machine architecture: ${machine_arch}"
    if [[ "$machine_arch" == arm64 || "$machine_arch" == aarch64 ]]; then
        ok "Apple Silicon: the node image is built for aarch64 (goose-redhat, goose and goose-proxy are published for it)"
    fi
fi

# --------------------------------------------------------- registry login
if [[ $SKIP_LOGIN -eq 0 ]]; then
    step "Checking ${REGISTRY} login"
    if login="$(podman login --get-login "$REGISTRY" 2>/dev/null)"; then
        ok "Logged in as ${login}"
    else
        warn "Not logged in to ${REGISTRY} (needed to pull the RHEL bootc images)."
        echo "    Use your Red Hat login or a registry service account (https://access.redhat.com/terms-based-registry/)."
        if ask_yn "Log in now?" y; then
            podman login "$REGISTRY" || warn "Login failed; run 'podman login ${REGISTRY}' before deploying."
        else
            warn "Run 'podman login ${REGISTRY}' before deploying."
        fi
    fi
fi

# ------------------------------------------------- settings.yml + secrets.yml
# settings.yml holds plain settings; secrets.yml holds ONLY credentials. Keep
# them apart: ansible-core 2.22+ registers every value of a vault-encrypted
# vars file as a secret and redacts that text everywhere in output, so a
# setting like deployment_mode: podman in an encrypted file shows as $REDACTED$.
#
# On a re-run the two files are handled independently: "Change your settings?"
# rewrites only settings.yml (current values are the defaults), and "Replace
# your credentials?" rewrites only secrets.yml (which may be encrypted, so it
# is never read).
ENCRYPTED=0
DEPLOY_MODE="podman"
is_vault() { grep -q 'ANSIBLE_VAULT' "$1" 2>/dev/null; }

# setting_value <key>: current value from settings.yml (quotes stripped), or ""
setting_value() {
    [[ -f "$SETTINGS_FILE" ]] || return 0
    sed -n "s/^$1:[[:space:]]*//p" "$SETTINGS_FILE" | head -n 1 \
        | sed -e "s/^'\(.*\)'\$/\1/" -e 's/^"\(.*\)"$/\1/'
}

# backup <file>: keep a timestamped copy before rewriting it
backup() {
    local f="$1" stamp
    [[ -e "$f" ]] || return 0
    stamp="$(date +%Y%m%d-%H%M%S)"
    cp -p "$f" "${f}.bak-${stamp}"
    ok "Backed up $(basename "$f") to $(basename "$f").bak-${stamp}"
}

# current settings (defaults for a re-run)
CUR_MODE="$(setting_value deployment_mode)"
CUR_DIR="$(setting_value rhsm_secrets_dir)"
CUR_MCP="$(setting_value goose_mcp_server)"
if [[ "$(setting_value rhsm_builder_register)" == true ]]; then CUR_ENT=1
elif [[ -n "$CUR_DIR" ]]; then CUR_ENT=2
elif [[ -f "$SETTINGS_FILE" ]]; then CUR_ENT=3
elif [[ $IS_RHEL -eq 1 ]]; then CUR_ENT=3
else CUR_ENT=1
fi
if [[ -z "$CUR_DIR" ]]; then
    CUR_DIR=/etc/goose/rhsm-secrets
    # podman machine only shares the home directory with its VM
    [[ "$PLATFORM" == macos ]] && CUR_DIR="$HOME/.config/goose/rhsm-secrets"
fi

prompt_mode() {
    while :; do
        DEPLOY_MODE="$(ask "Deployment mode (podman or kvm)" "${CUR_MODE:-podman}")"
        if [[ "$PLATFORM" == macos && "$DEPLOY_MODE" == kvm ]]; then
            warn "KVM mode isn't available on macOS; use podman."
            continue
        fi
        [[ "$DEPLOY_MODE" == podman || "$DEPLOY_MODE" == kvm ]] && break
        warn "Enter 'podman' or 'kvm'."
    done
}

prompt_credentials() {
    echo
    echo "  ${B}Red Hat registration${N} - the deployed node registers itself with Red Hat"
    echo "  and Insights on boot (required for the goose command-line assistant backend)."
    echo "  Create an activation key at https://console.redhat.com/insights/connector/activation-keys"
    while :; do
        ORG_ID="$(ask_masked "Organization ID (blank to skip automatic registration)")"
        [[ -z "$ORG_ID" || "$ORG_ID" =~ ^[0-9]+$ ]] && break
        warn "The organization ID is numeric."
    done
    [[ -n "$ORG_ID" ]] || return 0
    while :; do
        ACT_KEY="$(ask_secret "Activation key name (hidden)")"
        [[ "$ACT_KEY" =~ ^[A-Za-z0-9._-]+$ ]] && break
        warn "Activation key names use letters, digits, '.', '_' and '-' only."
    done
    # Ansible redacts a vault-encrypted value wherever its full text appears
    # in output. A short key, or one contained in text this project prints,
    # would garble unrelated output (e.g. key 'goose' -> '$REDACTED$-proxy').
    local clash="" term
    for term in goose-admin-node goose-proxy goose-image-builder goose-rhel10-troubleshooter \
                goose-verify goose-register podman kvm rhel redhat registry.redhat.io insights \
                localhost admin root latest deploy teardown systemd quadlet bootc; do
        [[ "$term" == *"$ACT_KEY"* ]] && { clash="$term"; break; }
    done
    if [[ -n "$clash" || ${#ACT_KEY} -lt 8 ]]; then
        if [[ -n "$clash" ]]; then
            warn "This activation key name is part of '$clash', which appears in normal output."
        else
            warn "This activation key name is short (under 8 characters)."
        fi
        warn "If secrets.yml is encrypted, Ansible will show every occurrence of it as \$REDACTED\$."
        warn "A longer, specific key name (e.g. goose-demo-node-2026) avoids that. Continuing anyway."
    fi
}

prompt_entitlement() {
    echo
    echo "  ${B}RHEL content for the image build${N}"
    echo "    1) Use my Red Hat account (registers a 'goose-image-builder' identity; no files to copy)"
    echo "    2) Use a folder of entitlement files copied from a registered RHEL system"
    echo "    3) This host is a registered RHEL system (nothing needed)"
    while :; do
        ENT="$(ask "Choose 1, 2 or 3" "$CUR_ENT")"
        [[ "$ENT" =~ ^[123]$ ]] && break
    done
    case "$ENT" in
        2)
            SECRETS_DIR="$(ask "Path to the entitlement folder" "$CUR_DIR")"
            if $SUDO test -d "$SECRETS_DIR/etc-pki-entitlement" && $SUDO test -d "$SECRETS_DIR/rhsm" && $SUDO test -f "$SECRETS_DIR/redhat.repo"; then
                ok "$SECRETS_DIR has the expected layout"
            else
                warn "$SECRETS_DIR doesn't (yet) contain etc-pki-entitlement/, rhsm/ and redhat.repo - see README 'Building on a non-RHEL host'."
            fi
            ;;
        3)
            if [[ $IS_RHEL -eq 0 ]]; then
                warn "This host is not RHEL; the playbook will stop and ask for an entitlement source."
            fi
            ;;
    esac
}

prompt_builder_login() {
    echo "  No activation key given, so the builder needs your Red Hat login."
    BUILDER_USER="$(ask "Red Hat username" "")"
    [[ -n "$BUILDER_USER" ]] || die "A username or an activation key is required for option 1."
    local p2
    while :; do
        BUILDER_PASS="$(ask_secret "Red Hat password (hidden)")"
        p2="$(ask_secret "Repeat password")"
        [[ -n "$BUILDER_PASS" && "$BUILDER_PASS" == "$p2" ]] && break
        warn "Passwords were empty or didn't match."
    done
    BUILDER_ORG="$(ask_masked "Organization ID for the builder (only if your login belongs to several orgs)")"
}

prompt_mcp() {
    echo
    echo "  ${B}MCP server for RHEL${N} (developer preview) - lets goose run read-only diagnostics"
    echo "  on the node itself (failed services, logs, disk). goose still asks before running any tool."
    local def=n
    [[ "$CUR_MCP" == true ]] && def=y
    if ask_yn "Enable the MCP server for RHEL?" "$def"; then GOOSE_MCP=true; else GOOSE_MCP=false; fi
}

# KVM mode: the admin user's SSH key, and (credentials phase only) an
# optional console password
prompt_kvm_access() {
    echo
    if [[ -f "$HOME/.ssh/id_ed25519.pub" ]]; then
        ok "SSH key found: ~/.ssh/id_ed25519.pub (used for the VM's 'goose' admin user)"
    elif ask_yn "No ~/.ssh/id_ed25519.pub - create one now for the VM's admin user?" y; then
        mkdir -p "$HOME/.ssh" && chmod 700 "$HOME/.ssh"
        ssh-keygen -t ed25519 -f "$HOME/.ssh/id_ed25519" -C "${USER:-goose}@goose-admin-node"
    else
        warn "KVM deploys need an SSH public key (admin_ssh_pubkey_file)."
    fi
    if [[ $DO_SECRETS -eq 0 ]]; then
        echo "  Console password: unchanged (it lives in secrets.yml). To set one, re-run and replace"
        echo "  your credentials, or add admin_password_hash with: ansible-vault edit secrets.yml"
        return 0
    fi
    echo "  The VM's 'goose' user logs in with your SSH key. A password is only needed"
    echo "  for the serial console (sudo virsh console), e.g. when networking is broken."
    ask_yn "Set a console password for 'goose'?" n || return 0
    if ! command -v openssl >/dev/null 2>&1; then
        warn "openssl not found, so no password hash can be made; skipping (SSH still works)."
        return 0
    fi
    local cp1 cp2
    while :; do
        cp1="$(ask_secret "Console password (hidden)")"
        cp2="$(ask_secret "Repeat console password")"
        [[ -n "$cp1" && "$cp1" == "$cp2" ]] && break
        warn "Passwords were empty or didn't match."
    done
    # password on stdin, never on a command line; only the hash is kept
    ADMIN_HASH="$(printf '%s\n' "$cp1" | openssl passwd -6 -stdin)"
    [[ "$ADMIN_HASH" == "\$6\$"* ]] || die "openssl did not return a SHA-512 crypt hash."
    ok "Console password set (stored only as a SHA-512 hash in secrets.yml)"
}

write_settings() {
    local tmp
    tmp="$(mktemp "${SCRIPT_DIR}/.settings.yml.XXXXXX")"
    chmod 644 "$tmp"
    {
        echo "---"
        echo "# Local, machine-specific settings (no credentials). Ignored by git."
        echo "# Generated by bootstrap.sh on $(iso_now). The playbooks load this file"
        echo "# automatically; -e on the command line overrides it."
        echo "deployment_mode: $(yq "$DEPLOY_MODE")"
        case "$ENT" in
            1) echo "rhsm_builder_register: true" ;;
            2) echo "rhsm_secrets_dir: $(yq "$SECRETS_DIR")" ;;
        esac
        echo "goose_mcp_server: $GOOSE_MCP"
    } > "$tmp"
    mv -f "$tmp" "$SETTINGS_FILE"
    ok "Wrote settings.yml (plain text, ignored by git)"
}

write_secrets() {
    local tmp
    if [[ -z "$ORG_ID$ACT_KEY$BUILDER_USER$BUILDER_PASS$BUILDER_ORG$ADMIN_HASH" ]]; then
        rm -f "$SECRETS_FILE"
        ENCRYPTED=0
        ok "No credentials entered, so no secrets.yml (automatic registration stays off)"
        return 0
    fi
    tmp="$(mktemp "${SCRIPT_DIR}/.secrets.yml.XXXXXX")"
    chmod 600 "$tmp"
    {
        echo "---"
        echo "# Credentials only. Ignored by git - never commit. Generated by bootstrap.sh"
        echo "# on $(iso_now). Use with: -e @secrets.yml (add --ask-vault-pass if encrypted)."
        echo "# Keep non-secret settings in settings.yml: Ansible redacts every value of an"
        echo "# encrypted vars file wherever that text appears in output."
        echo "insights_org_id: $(yq "$ORG_ID")"
        echo "insights_activation_key: $(yq "$ACT_KEY")"
        if [[ -n "$BUILDER_USER" ]]; then
            echo "rhsm_builder_username: $(yq "$BUILDER_USER")"
            echo "rhsm_builder_password: $(yq "$BUILDER_PASS")"
            echo "rhsm_builder_org_id: $(yq "$BUILDER_ORG")"
        fi
        if [[ -n "$ADMIN_HASH" ]]; then
            echo "admin_password_hash: $(yq "$ADMIN_HASH")"
        fi
    } > "$tmp"
    mv -f "$tmp" "$SECRETS_FILE"
    ENCRYPTED=0
    ok "Wrote secrets.yml (mode 0600, ignored by git)"
    if ask_yn "Encrypt secrets.yml with ansible-vault? (recommended; you'll choose a vault password)" y; then
        if ansible-vault encrypt "$SECRETS_FILE"; then
            ENCRYPTED=1
            ok "secrets.yml encrypted - edit it later with: ansible-vault edit secrets.yml"
        else
            warn "Encryption failed; secrets.yml is still plain text (mode 0600)."
        fi
    fi
}

if [[ $SKIP_SECRETS -eq 0 ]]; then
    step "Local settings (settings.yml) and credentials (secrets.yml)"
    DO_SETTINGS=1
    DO_SECRETS=1
    [[ -e "$SECRETS_FILE" ]] && is_vault "$SECRETS_FILE" && ENCRYPTED=1

    if [[ -e "$SETTINGS_FILE" ]]; then
        case "$CUR_ENT" in 1) ent_desc="Red Hat account" ;; 2) ent_desc="folder $CUR_DIR" ;; *) ent_desc="this RHEL host" ;; esac
        ok "Current settings: mode ${CUR_MODE:-podman}, RHEL content from ${ent_desc}, MCP server ${CUR_MCP:-false}"
        ask_yn "Change your settings (deployment mode, RHEL content source, MCP server)?" n || DO_SETTINGS=0
    elif [[ -e "$SECRETS_FILE" ]]; then
        warn "No settings.yml: secrets.yml is probably the older combined format (settings and"
        warn "credentials in one file). If it is encrypted, Ansible redacts every value in it from"
        warn "output - e.g. 'podman' shows as \$REDACTED\$. Replace your credentials to split it."
    fi
    if [[ -e "$SECRETS_FILE" ]]; then
        if [[ $ENCRYPTED -eq 1 ]]; then ok "secrets.yml exists (ansible-vault encrypted)"; else ok "secrets.yml exists"; fi
        ask_yn "Replace your credentials (org ID, activation key, builder login, console password)?" n || DO_SECRETS=0
    elif [[ -e "$SETTINGS_FILE" ]]; then
        ask_yn "Add credentials (registration org ID and activation key, console password)?" n || DO_SECRETS=0
    fi

    if [[ $DO_SETTINGS -eq 0 && $DO_SECRETS -eq 0 ]]; then
        DEPLOY_MODE="${CUR_MODE:-podman}"
        ok "Keeping your settings and credentials"
    else
        echo "  Press Enter to accept a [default]. Nothing you type here is echoed or logged."
        ORG_ID=""; ACT_KEY=""; BUILDER_USER=""; BUILDER_PASS=""; BUILDER_ORG=""; ADMIN_HASH=""
        ENT="$CUR_ENT"; SECRETS_DIR="$CUR_DIR"; GOOSE_MCP="${CUR_MCP:-false}"; DEPLOY_MODE="${CUR_MODE:-podman}"

        if [[ $DO_SETTINGS -eq 1 ]]; then
            echo
            prompt_mode
        fi
        [[ $DO_SECRETS -eq 1 ]] && prompt_credentials
        [[ $DO_SETTINGS -eq 1 ]] && prompt_entitlement
        if [[ "$ENT" == 1 ]]; then
            if [[ $DO_SECRETS -eq 0 ]]; then
                [[ $DO_SETTINGS -eq 1 ]] && ok "The builder will use the credentials already in secrets.yml (activation key or Red Hat login)."
            elif [[ -n "$ACT_KEY" ]]; then
                ok "The builder will use the organization ID and activation key above."
            else
                prompt_builder_login
            fi
        fi
        [[ $DO_SETTINGS -eq 1 ]] && prompt_mcp
        [[ "$DEPLOY_MODE" == kvm ]] && prompt_kvm_access

        if [[ $DO_SETTINGS -eq 1 ]]; then backup "$SETTINGS_FILE"; write_settings; fi
        if [[ $DO_SECRETS -eq 1 ]]; then backup "$SECRETS_FILE"; write_secrets; fi
        unset BUILDER_PASS ACT_KEY
    fi
fi

# ---------------------------------------------------------------- summary
step "Ready"
# -K: sudo password for the playbooks' privilege escalation (not used on macOS)
common=()
[[ "$PLATFORM" != macos ]] && common+=(-K)
if [[ -e "$SECRETS_FILE" ]]; then
    common+=(-e @secrets.yml)
    [[ $ENCRYPTED -eq 1 ]] && common+=(--ask-vault-pass)
fi
cmd=(ansible-playbook deploy-goose-server.yml ${common[@]+"${common[@]}"})
# teardown uses no credentials: no secrets.yml, no vault password
td=(ansible-playbook teardown-goose-server.yml)
[[ "$PLATFORM" != macos ]] && td+=(-K)
echo "  Deploy with:"
echo "    cd ${SCRIPT_DIR} && ${cmd[*]}"
echo "  Tear down with:"
echo "    cd ${SCRIPT_DIR} && ${td[*]}"
echo
if ask_yn "Run the deploy now?" n; then
    cd "$SCRIPT_DIR"
    exec "${cmd[@]}"
fi
