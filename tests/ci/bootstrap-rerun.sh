#!/bin/bash
# bootstrap.sh's settings and credentials questions on a fresh run and on
# re-runs, as an unprivileged user in a Fedora container (repository at
# /src, run as root). Re-runs handle settings.yml and secrets.yml separately:
# "Change your settings?" and "Replace your credentials?".
set -uo pipefail
# shellcheck source=tests/ci/lib.sh
. /src/tests/ci/lib.sh

REPO=/home/tester/repo
LOGS=/tmp/ci-logs
mkdir -p "$LOGS"
command -v sudo >/dev/null || dnf -y -q install sudo >/dev/null
useradd -m tester
echo 'tester ALL=(ALL) NOPASSWD: ALL' > /etc/sudoers.d/tester
cp -r /src "$REPO"
rm -f "$REPO"/secrets.yml "$REPO"/settings.yml "$REPO"/*.bak-*
mkdir -p /home/tester/.ssh
echo 'ssh-ed25519 AAAAci tester@ci' > /home/tester/.ssh/id_ed25519.pub   # KVM mode needs a key
chown -R tester: /home/tester

# boot <log> <answers>: run bootstrap.sh as tester (-y installs dependencies)
boot() {
    printf '%b' "$2" | sudo -u tester -H bash -c "cd $REPO && ./bootstrap.sh -y --no-login" 2>&1 | strip > "$LOGS/$1"
}
sum() { sha256sum "$1" | cut -d' ' -f1; }
content() { grep -v '^#' "$1"; }   # settings without the timestamped comment header
SET="$REPO/settings.yml"
SEC="$REPO/secrets.yml"

echo "== 1. fresh run asks everything (including the MCP server)"
# mode podman, org ID, activation key, RHEL content 1, MCP yes, don't encrypt, don't deploy
boot fresh.log 'podman\n1234567\ngoose-ci-node-2026\n1\ny\nn\nn\n'
check_grep "asks about the MCP server" "$LOGS/fresh.log" 'MCP server for RHEL'
check_cmd "settings.yml: podman mode" grep -qx "deployment_mode: 'podman'" "$SET"
check_cmd "settings.yml: Red Hat account builder" grep -qx 'rhsm_builder_register: true' "$SET"
check_cmd "settings.yml: MCP server on" grep -qx 'goose_mcp_server: true' "$SET"
check_cmd "secrets.yml: org ID" grep -qx "insights_org_id: '1234567'" "$SEC"
check_grep "deploy command passes secrets.yml" "$LOGS/fresh.log" 'ansible-playbook deploy-goose-server\.yml -K -e @secrets\.yml'
check_grep "teardown command needs no secrets.yml" "$LOGS/fresh.log" 'ansible-playbook teardown-goose-server\.yml -K$'
SEC1="$(sum "$SEC")"

echo "== 2. change settings only (switch to KVM), keep credentials"
# change settings y, replace credentials n, mode kvm, RHEL content [1], MCP [y], don't deploy
boot settings.log 'y\nn\nkvm\n\n\nn\n'
check_grep "shows the current settings" "$LOGS/settings.log" 'Current settings: mode podman, RHEL content from Red Hat account, MCP server true'
check_cmd "settings.yml: now KVM mode" grep -qx "deployment_mode: 'kvm'" "$SET"
check_cmd "settings.yml: MCP default kept (on)" grep -qx 'goose_mcp_server: true' "$SET"
check_cmd "settings.yml: builder default kept" grep -qx 'rhsm_builder_register: true' "$SET"
check_eq "secrets.yml untouched" "$(sum "$SEC")" "$SEC1"
check_cmd "settings.yml backed up" compgen -G "$SET.bak-*"
check_grep "KVM: explains how to add a console password later" "$LOGS/settings.log" 'Console password: unchanged'

echo "== 3. keep both"
SET2="$(sum "$SET")"
boot keep.log 'n\nn\nn\n'
check_grep "says it keeps both" "$LOGS/keep.log" 'Keeping your settings and credentials'
check_eq "settings.yml untouched" "$(sum "$SET")" "$SET2"
check_eq "secrets.yml untouched" "$(sum "$SEC")" "$SEC1"

echo "== 4. change settings, accept every default: same settings"
BEFORE="$(content "$SET")"
sleep 1   # distinct backup timestamp
boot defaults.log 'y\nn\n\n\n\nn\n'
check_eq "settings content unchanged when every default is accepted" "$(content "$SET")" "$BEFORE"

echo "== 5. replace credentials only, keep settings"
SET3="$(sum "$SET")"
sleep 1
# change settings n, replace credentials y, new org + key, console password n, don't encrypt, don't deploy
boot creds.log 'n\ny\n7654321\nother-ci-node-2026\nn\nn\nn\n'
check_eq "settings.yml untouched" "$(sum "$SET")" "$SET3"
check_cmd "secrets.yml: new org ID" grep -qx "insights_org_id: '7654321'" "$SEC"
check_cmd "secrets.yml backed up" compgen -G "$SEC.bak-*"
check_grep "KVM mode (from settings): console password offered" "$LOGS/creds.log" 'A password is only needed'

finish
