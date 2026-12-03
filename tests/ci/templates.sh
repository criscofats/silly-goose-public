#!/bin/bash
# Template and build-helper tests that need only Ansible (run in the lint job,
# or locally from the repository root):  bash tests/ci/templates.sh
#
# - Containerfile: goose_mcp_server off (default) adds nothing; on adds
#   linux-mcp-server and the enable step. The node never uses the build
#   host's subscription (no subscription-manager container mode).
# - config.toml: console password line only with admin_password_hash; the
#   deploy refuses anything that isn't a crypt hash.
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

echo "== Containerfile: node registration works on a RHEL build host"
check_grep "removes the links to the host's subscription (container mode)" "$WORK/Containerfile.off" '^RUN rm -f /etc/rhsm-host /etc/pki/entitlement-host$'
check_grep "skips polkit and rpc_pipefs in a container" "$WORK/Containerfile.off" 'ConditionVirtualization=!container'
LINKS="$(grep -n 'rm -f /etc/rhsm-host' "$WORK/Containerfile.on" | cut -d: -f1)"
LASTDNF="$(grep -nE 'dnf (install|clean)' "$WORK/Containerfile.on" | tail -n1 | cut -d: -f1)"
check_cmd "links are removed after the last dnf step (the build still uses the host entitlement)" test "${LINKS:-0}" -gt "${LASTDNF:-999}"

echo "== config.toml (KVM admin user): console password only when a hash is set"
render_toml() {   # render_toml <dest> [extra -e ...]
    local dest="$1"
    shift
    cat > "$WORK/toml.yml" <<EOF
- hosts: localhost
  connection: local
  gather_facts: false
  vars_files: [$REPO/vars/goose.yml]
  tasks:
    - ansible.builtin.template: {src: $REPO/templates/config.toml.j2, dest: "$dest"}
EOF
    ansible-playbook "$WORK/toml.yml" -e '{"admin_ssh_pubkey": "ssh-ed25519 AAAAci ci"}' "$@" >/dev/null 2>&1
}
HASH="\$6\$cisalt\$0123456789abcdefABCDEF./"
render_toml "$WORK/config.default.toml"
check_grep "default: user gets the SSH key" "$WORK/config.default.toml" '^key = "ssh-ed25519 AAAAci ci"$'
check_no_grep "default: no password line (SSH key only)" "$WORK/config.default.toml" '^password'
render_toml "$WORK/config.hash.toml" -e "{\"admin_password_hash\": \"$HASH\"}"
check_grep "with admin_password_hash: password line holds the hash" "$WORK/config.hash.toml" "^password = \"\\\$6\\\$cisalt\\\$"

echo "== deploy validates admin_password_hash (KVM mode)"
json_str() { local s="${1//\\/\\\\}"; s="${s//\"/\\\"}"; printf '"%s"' "$s"; }
validate() {   # validate <log> <hash>  (passed as JSON, so quotes survive)
    ansible-playbook deploy-goose-server.yml -e ansible_become=false -e deployment_mode=kvm \
        -e "{\"admin_password_hash\": $(json_str "$2")}" \
        --start-at-task 'Validate the admin console password hash' 2>&1 | strip > "$1"
}
validate "$WORK/v-plain.log" 'MyPlainPassword'
check_grep "refuses a plain-text password" "$WORK/v-plain.log" 'admin_password_hash must be a crypt hash'
validate "$WORK/v-quote.log" "\$6\$salt\$ab\"cd"
check_grep "refuses a hash containing a quote" "$WORK/v-quote.log" 'admin_password_hash must be a crypt hash'
validate "$WORK/v-ok.log" "$HASH"
check_no_grep "accepts a SHA-512 crypt hash" "$WORK/v-ok.log" 'admin_password_hash must be a crypt hash'
check_grep "the validation task ran" "$WORK/v-ok.log" 'TASK \[Validate the admin console password hash\]'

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
