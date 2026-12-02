#!/bin/bash
# Host test for the GitHub Actions Ubuntu runner VM, which (unlike a container)
# has real systemd, Podman and password-less sudo. Run from the repository
# root as the runner user:  bash tests/ci/runner-host.sh
#
# Covers bootstrap.sh and the deploy with real privilege escalation and
# systemd, up to the registry login (no Red Hat credentials in CI), plus
# teardown. Not meant for developer machines: it installs packages.
set -uo pipefail
# shellcheck source=tests/ci/lib.sh
. "$(dirname "$0")/lib.sh"

LOGS="$(mktemp -d)"

echo "== bootstrap.sh -y"
./bootstrap.sh -y --no-login --no-secrets </dev/null 2>&1 | strip > "$LOGS/bootstrap.log"
check_eq "bootstrap.sh exits 0" "${PIPESTATUS[0]}" 0
check_grep "systemd is detected" "$LOGS/bootstrap.log" 'systemd is running'
check_grep "dependencies installed or present" "$LOGS/bootstrap.log" '✓ (Installed:|All dependencies present)'

echo "== deploy, Podman mode, with sudo and systemd"
ansible-playbook deploy-goose-server.yml 2>&1 | strip > "$LOGS/podman.log"
check_grep "platform detected" "$LOGS/podman.log" 'TASK \[Load host platform settings .* for debian\]'
check_no_grep "Podman version accepted" "$LOGS/podman.log" 'is too old: Podman mode needs'
check_no_grep "systemd check passes" "$LOGS/podman.log" 'not running systemd'
check_no_grep "privilege escalation works" "$LOGS/podman.log" 'Timed out waiting for become'
check_grep "stops at the registry login (no credentials in CI)" "$LOGS/podman.log" 'No working registry\.redhat\.io login found'

echo "== deploy, KVM mode, with sudo and systemd"
if [ -e /dev/kvm ]; then
    ansible-playbook deploy-goose-server.yml -e deployment_mode=kvm \
        -e '{"admin_ssh_pubkey": "ssh-ed25519 AAAAci ci"}' 2>&1 | strip > "$LOGS/kvm.log"
    check_no_grep "/dev/kvm check passes" "$LOGS/kvm.log" '/dev/kvm is missing'
    check_cmd "virt-install installed" command -v virt-install
    check_cmd "virsh installed" command -v virsh
    check_grep "stops at the registry login (no credentials in CI)" "$LOGS/kvm.log" 'No working registry\.redhat\.io login found'
else
    echo "SKIP  KVM mode (this runner has no /dev/kvm)"
fi

echo "== teardown with dummy names"
TMP="$(mktemp -d)"
ansible-playbook teardown-goose-server.yml -e teardown_confirm=yes -e vm_name=goose-ci-teardown \
    -e image_name=goose-ci-teardown -e "build_dir=$TMP/build" -e "libvirt_image_dir=$TMP" \
    -e "quadlet_path=$TMP/goose-ci-teardown.container" -e "rhsm_builder_dir=$TMP/rb" 2>&1 | strip > "$LOGS/teardown.log"
check_grep "teardown completes" "$LOGS/teardown.log" 'failed=0'

finish
