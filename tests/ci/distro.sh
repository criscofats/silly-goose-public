#!/bin/bash
# Host-platform test, run as root inside a fresh distribution container with
# the repository mounted at /src:
#
#   distro.sh <fedora|debian|ubuntu|opensuse|arch> [podman-too-old]
#
# Covers what can run without systemd or Red Hat credentials: bootstrap.sh
# installs the dependencies; the deploy detects the platform, installs the KVM
# packages by their real names and stops at the systemd check (containers have
# no systemd); the Podman version gate; and the Quadlet template booleans.
set -uo pipefail
# shellcheck source=tests/ci/lib.sh
. /src/tests/ci/lib.sh

FAMILY="$1"
EXPECT="${2:-}"
LOGS=/tmp/ci-logs
REPO=/home/tester/repo
mkdir -p "$LOGS"

# retry <command...>: package mirrors occasionally fail in CI; try 3 times
retry() {
    local n
    for n in 1 2 3; do
        "$@" >> "$LOGS/setup.log" 2>&1 && return 0
        echo "  (attempt $n failed: $*)" >> "$LOGS/setup.log"
        sleep 10
    done
    return 1
}

# A fresh install: sudo plus an unprivileged admin user, like a real user.
# A setup failure is an infrastructure problem, not a test result: stop with
# the package manager's output instead of cascading into test failures.
setup_ok=1
case "$FAMILY" in
    debian|ubuntu)
        export DEBIAN_FRONTEND=noninteractive
        retry apt-get -q update && retry apt-get -q install -y sudo || setup_ok=0
        GROUP=sudo ;;
    opensuse)
        # the optional openh264 codec repo often fails to refresh in CI; not needed here
        zypper -n modifyrepo --disable repo-openh264 >/dev/null 2>&1 || true
        retry zypper -n --gpg-auto-import-keys refresh && retry zypper -n install sudo || setup_ok=0
        groupadd -f wheel
        GROUP=wheel ;;
    arch)
        retry pacman -Syu --noconfirm --needed sudo || setup_ok=0
        mkdir -p /etc/sudoers.d
        GROUP=wheel ;;
    fedora)
        command -v sudo >/dev/null || retry dnf -y install sudo || setup_ok=0
        GROUP=wheel ;;
    *) echo "unknown family $FAMILY"; exit 2 ;;
esac
if [ "$setup_ok" -ne 1 ] || ! command -v sudo >/dev/null; then
    echo "SETUP FAILED: could not install sudo in the $FAMILY container. Package manager output:"
    tail -n 40 "$LOGS/setup.log" | sed 's/^/  | /'
    exit 2
fi
useradd -m -G "$GROUP" tester
echo 'tester ALL=(ALL) NOPASSWD: ALL' > /etc/sudoers.d/tester
cp -r /src "$REPO"
rm -f "$REPO"/secrets.yml "$REPO"/settings.yml
chown -R tester: "$REPO"
cd "$REPO" || exit 2

echo "== bootstrap.sh -y (as an unprivileged user with sudo)"
sudo -u tester -H bash -c './bootstrap.sh -y --no-login --no-secrets </dev/null' 2>&1 | strip > "$LOGS/bootstrap.log"
rc=${PIPESTATUS[0]}
check_eq "bootstrap.sh exits 0" "$rc" 0
check_grep "bootstrap detects a supported OS" "$LOGS/bootstrap.log" '✓ Supported OS'
check_grep "bootstrap installs or finds every dependency" "$LOGS/bootstrap.log" '✓ (Installed:|All dependencies present)'
check_cmd "ansible-playbook is installed" command -v ansible-playbook
check_cmd "podman is installed" command -v podman

PB=(ansible-playbook deploy-goose-server.yml -e ansible_become=false)

echo "== deploy, KVM mode (packages, then the systemd check)"
"${PB[@]}" -e deployment_mode=kvm -e '{"admin_ssh_pubkey": "ssh-ed25519 AAAAci ci"}' 2>&1 | strip > "$LOGS/kvm.log"
check_grep "deploy detects the host platform" "$LOGS/kvm.log" 'TASK \[Load host platform settings .* for (fedora_rhel|debian|suse|archlinux)\]'
check_cmd "deploy installed virt-install" command -v virt-install
check_cmd "deploy installed virsh" command -v virsh
check_cmd "deploy installed qemu-img" command -v qemu-img
check_grep "deploy stops at the systemd check (no systemd in a container)" "$LOGS/kvm.log" 'This host is not running systemd'

echo "== deploy, Podman mode (version gate)"
"${PB[@]}" -e deployment_mode=podman 2>&1 | strip > "$LOGS/podman.log"
if [ "$EXPECT" = podman-too-old ]; then
    check_grep "deploy refuses Podman older than 4.4" "$LOGS/podman.log" 'is too old: Podman mode needs Podman 4.4'
else
    check_no_grep "deploy accepts this Podman version" "$LOGS/podman.log" "is too old: Podman mode needs"
    check_grep "deploy reaches the systemd check" "$LOGS/podman.log" 'This host is not running systemd'
fi

echo "== Quadlet template booleans (registration off / on)"
cat > /tmp/tpl.yml <<EOF
- hosts: localhost
  connection: local
  gather_facts: false
  vars_files: [$REPO/vars/goose.yml]
  tasks:
    - ansible.builtin.template: {src: $REPO/templates/goose-node.container.j2, dest: /tmp/unit.container}
EOF
if ansible-playbook /tmp/tpl.yml >/dev/null 2>&1 && ! grep -q credstore /tmp/unit.container; then
    pass "no credstore mount when registration is off"
else
    fail "no credstore mount when registration is off"
fi
if ansible-playbook /tmp/tpl.yml -e insights_org_id=1 -e insights_activation_key=k >/dev/null 2>&1 && grep -q credstore /tmp/unit.container; then
    pass "credstore mount when registration is on"
else
    fail "credstore mount when registration is on"
fi

echo
echo "versions: $(ansible --version | head -n 1) | $(podman --version)"
finish
