#!/bin/bash
# files/goose-verify.sh, run as root in a Fedora container (repository at
# /src) with stand-ins for rpm, systemctl, goose and goose-redhat's login
# script. Covers the exit codes (0 verified, 2 not registered, 1 failure)
# and the optional MCP server reporting.
set -uo pipefail
# shellcheck source=tests/ci/lib.sh
. /src/tests/ci/lib.sh

STUB=/opt/stub
mkdir -p "$STUB" /usr/share/goose-redhat /etc/profile.d /etc/pki/consumer
for c in rpm systemctl; do printf '#!/bin/bash\nexit 0\n' > "$STUB/$c"; done
cat > "$STUB/goose" <<'EOF'
#!/bin/bash
echo "    __( O)>  ● new session · ${FAKE_BANNER:-rhel_cla RHEL-command-line-assistant}"
echo OK
exit "${FAKE_RC:-0}"
EOF
chmod +x "$STUB"/*
# stand-in for goose-redhat's /etc/profile.d/goose-init.sh (copies the shipped
# config and provider into ~/.config/goose when missing)
cat > /etc/profile.d/goose-init.sh <<'EOF'
mkdir -p "$HOME/.config/goose/custom_providers"
[ -f "$HOME/.config/goose/custom_providers/rhel_cla.json" ] || cp -p /usr/share/goose-redhat/rhel_cla.json "$HOME/.config/goose/custom_providers/rhel_cla.json"
[ -f "$HOME/.config/goose/config.yaml" ] || cp -p /usr/share/goose-redhat/config.yaml "$HOME/.config/goose/config.yaml"
EOF
echo '{"name": "rhel_cla"}' > /usr/share/goose-redhat/rhel_cla.json

ship() {   # ship <off|on>: install the shipped config with MCP disabled/enabled
    cp /src/tests/ci/fixtures/goose-redhat-config.yaml /usr/share/goose-redhat/config.yaml
    [ "$1" = on ] && bash /src/files/goose-enable-mcp.sh /usr/share/goose-redhat/config.yaml >/dev/null
    return 0
}
fresh_user() { rm -rf /root/.config/goose; }
registered() { if [ "$1" = yes ]; then touch /etc/pki/consumer/cert.pem; else rm -f /etc/pki/consumer/cert.pem; fi; }
verify() {   # verify <log> [env...]: run goose-verify, record its exit code
    env PATH="$STUB:$PATH" "${@:2}" bash /src/files/goose-verify.sh > "$1" 2>&1
    echo $? > "$1.rc"
}
rc() { cat "$1.rc"; }

L=/tmp/gv
mkdir -p "$L"

echo "== exit codes"
ship off; fresh_user; registered no; verify "$L/unreg"
check_eq "not registered: exit 2" "$(rc "$L/unreg")" 2
check_grep "not registered: explains the skip" "$L/unreg" '^SKIP: system is not registered'
fresh_user; registered yes; verify "$L/ok"
check_eq "registered and backend answers: exit 0" "$(rc "$L/ok")" 0
check_grep "reports the backend answered" "$L/ok" '^OK: RHEL command-line assistant backend answered'
fresh_user; verify "$L/wrong" FAKE_BANNER="openai gpt-4o"
check_eq "session on the wrong provider: exit 1" "$(rc "$L/wrong")" 1
fresh_user; verify "$L/backend" FAKE_RC=1
check_eq "backend request fails: exit 1" "$(rc "$L/backend")" 1
fresh_user; sed -i 's/^GOOSE_PROVIDER: rhel_cla$/GOOSE_PROVIDER: openai/' /usr/share/goose-redhat/config.yaml; verify "$L/notcla"
check_eq "config not on rhel_cla: exit 1" "$(rc "$L/notcla")" 1

echo "== MCP server for RHEL"
ship off; fresh_user; registered yes; verify "$L/mcp-off"
check_no_grep "MCP disabled: nothing reported" "$L/mcp-off" 'MCP'
ship on; fresh_user; printf '#!/bin/bash\n' > "$STUB/linux-mcp-server"; chmod +x "$STUB/linux-mcp-server"; verify "$L/mcp-on"
check_eq "MCP enabled and installed: exit 0" "$(rc "$L/mcp-on")" 0
check_grep "MCP enabled: OK line" "$L/mcp-on" '^OK: MCP server for RHEL enabled'
ship off; fresh_user; verify "$L/seed" >/dev/null; ship on; verify "$L/mcp-old"
check_grep "user config predates MCP: explains how to pick it up" "$L/mcp-old" '^NOTE: this image enables the MCP server for RHEL'
check_eq "user config predates MCP: still exit 0" "$(rc "$L/mcp-old")" 0
rm -f "$STUB/linux-mcp-server"; fresh_user; verify "$L/mcp-nobin"
check_eq "MCP enabled but server missing: exit 1" "$(rc "$L/mcp-nobin")" 1
check_grep "MCP enabled but server missing: explains" "$L/mcp-nobin" 'linux-mcp-server is not installed'

finish
