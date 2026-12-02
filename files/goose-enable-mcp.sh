#!/bin/bash
# Enable goose-redhat's bundled "mcp-server-for-rhel" extension (developer
# preview) in its shipped config, so new users' goose sessions get the MCP
# server for RHEL. Run at image build time when goose_mcp_server is true.
#
#   goose-enable-mcp.sh [config]   (default: /usr/share/goose-redhat/config.yaml)
#
# Fails loudly if the extension block isn't where it's expected, so a future
# change to goose-redhat's config layout stops the build instead of silently
# shipping the extension disabled.
set -euo pipefail

cfg="${1:-/usr/share/goose-redhat/config.yaml}"
start='^  mcp-server-for-rhel:$'
next='^  [A-Za-z0-9_-]*:$'   # the next extension entry ends the block

[[ -f "$cfg" ]] || { echo "goose-enable-mcp: $cfg not found" >&2; exit 1; }
grep -q "$start" "$cfg" || { echo "goose-enable-mcp: no mcp-server-for-rhel extension in $cfg" >&2; exit 1; }

sed -i "/$start/,/$next/ s/^    enabled: false\$/    enabled: true/" "$cfg"

if ! sed -n "/$start/,/$next/p" "$cfg" | grep -qx '    enabled: true'; then
    echo "goose-enable-mcp: could not enable mcp-server-for-rhel in $cfg" >&2
    exit 1
fi
echo "goose-enable-mcp: mcp-server-for-rhel enabled in $cfg"
