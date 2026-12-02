#!/bin/bash
# Template and build-helper tests that need only Ansible (run in the lint job,
# or locally from the repository root):  bash tests/ci/templates.sh
#
# - Containerfile: goose_mcp_server off (default) adds nothing; on adds
#   linux-mcp-server and the enable step.
# - files/goose-enable-mcp.sh against a copy of goose-redhat's real config
#   layout (tests/ci/fixtures/goose-redhat-config.yaml).
set -uo pipefail
# shellcheck source=tests/ci/lib.sh
. "$(dirname "$0")/lib.sh"

REPO="$(pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

render() {   # render <dest> [extra -e ...]
    local dest="$1"
    shift
    cat > "$WORK/render.yml" <<EOF
- hosts: localhost
  connection: local
  gather_facts: false
  vars_files: [$REPO/vars/goose.yml]
  tasks:
    - ansible.builtin.template: {src: $REPO/templates/Containerfile.j2, dest: "$dest"}
EOF
    ansible-playbook "$WORK/render.yml" "$@" >/dev/null 2>&1
}

echo "== Containerfile, goose_mcp_server off (default)"
render "$WORK/Containerfile.off"
check_cmd "renders" test -s "$WORK/Containerfile.off"
check_no_grep "no linux-mcp-server package" "$WORK/Containerfile.off" 'linux-mcp-server'
check_no_grep "no MCP enable step" "$WORK/Containerfile.off" 'goose-enable-mcp'

echo "== Containerfile, goose_mcp_server on"
render "$WORK/Containerfile.on" -e goose_mcp_server=true
check_grep "installs linux-mcp-server" "$WORK/Containerfile.on" '^        linux-mcp-server'
check_grep "runs the enable step" "$WORK/Containerfile.on" 'bash /tmp/goose-enable-mcp.sh /usr/share/goose-redhat/config.yaml'
check_grep "checks the server binary is installed" "$WORK/Containerfile.on" 'test -x /usr/bin/linux-mcp-server'
render "$WORK/Containerfile.str" -e goose_mcp_server=false
check_no_grep "string 'false' from -e keeps it off" "$WORK/Containerfile.str" 'linux-mcp-server'

echo "== goose-enable-mcp.sh against goose-redhat's config layout"
block() { sed -n "/^  $2:\$/,/^  [A-Za-z0-9_-]*:\$/p" "$1"; }
cp tests/ci/fixtures/goose-redhat-config.yaml "$WORK/config.yaml"
bash files/goose-enable-mcp.sh "$WORK/config.yaml" > "$WORK/enable.log" 2>&1
check_eq "exits 0" "$?" 0
check_cmd "mcp-server-for-rhel is now enabled" grep -qx '    enabled: true' <(block "$WORK/config.yaml" mcp-server-for-rhel)
check_cmd "extensionmanager unchanged (enabled)" grep -qx '    enabled: true' <(block "$WORK/config.yaml" extensionmanager)
check_cmd "developer unchanged (disabled)" grep -qx '    enabled: false' <(block "$WORK/config.yaml" developer)
check_eq "only one line changed" "$(diff tests/ci/fixtures/goose-redhat-config.yaml "$WORK/config.yaml" | grep -c '^[<>]')" 2
cp "$WORK/config.yaml" "$WORK/once.yaml"
bash files/goose-enable-mcp.sh "$WORK/config.yaml" >/dev/null 2>&1
check_cmd "running it twice changes nothing" cmp -s "$WORK/once.yaml" "$WORK/config.yaml"
printf 'extensions:\n  developer:\n    enabled: false\n' > "$WORK/nomcp.yaml"
bash files/goose-enable-mcp.sh "$WORK/nomcp.yaml" > "$WORK/nomcp.log" 2>&1
check_eq "fails when the extension block is missing" "$?" 1
check_grep "explains the missing block" "$WORK/nomcp.log" 'no mcp-server-for-rhel extension'
bash files/goose-enable-mcp.sh "$WORK/does-not-exist.yaml" >/dev/null 2>&1
check_eq "fails when the config file is missing" "$?" 1

finish
