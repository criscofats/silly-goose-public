#!/bin/bash
# bootstrap.sh's macOS branch, run on Linux (as root, in a Fedora container,
# repository at /src) with stand-ins for sw_vers, brew and podman. Uses the
# test-only UNAME_S override.
set -uo pipefail
# shellcheck source=tests/ci/lib.sh
. /src/tests/ci/lib.sh

REPO=/home/tester/repo
STUB=/opt/stub
STATE=/tmp/stub-state
LOGS=/tmp/ci-logs
mkdir -p "$LOGS" "$STUB" "$STATE"
useradd -m tester
cp -r /src "$REPO"
rm -f "$REPO"/secrets.yml "$REPO"/settings.yml
chown -R tester: "$REPO"
chmod 777 "$STATE"

cat > "$STUB/sw_vers" <<'EOF'
#!/bin/bash
echo 15.2
EOF
cat > "$STUB/brew" <<EOF
#!/bin/bash
echo "[stub brew] \$*" >> $STATE/brew.log
[ "\$1" = "--prefix" ] && echo /opt/homebrew
exit 0
EOF
cat > "$STUB/podman" <<EOF
#!/bin/bash
case "\$*" in
    "info") [ -f $STATE/started ] && exit 0 || exit 125 ;;
    "info --format {{.Host.Arch}}") echo arm64 ;;
    "machine inspect") [ -f $STATE/inited ] && exit 0 || exit 125 ;;
    machine\ init*) echo "[stub] podman \$*"; touch $STATE/inited ;;
    "machine start") echo "[stub] podman machine start"; touch $STATE/started ;;
    *) echo "[stub podman] unexpected: \$*" >&2; exit 1 ;;
esac
EOF
chmod +x "$STUB"/*

echo "== no podman machine yet; asks for KVM mode first; copied entitlement folder"
# -y accepts the (stub) Homebrew installs and the podman machine setup.
# answers: mode kvm (refused) then podman, no org ID, entitlement option 2
# with the default path, MCP server [no], don't run the deploy
printf 'kvm\npodman\n\n2\n\n\nn\n' | \
    sudo -u tester -H env PATH="$STUB:$PATH" UNAME_S=Darwin bash -c "cd $REPO && ./bootstrap.sh --no-login -y" 2>&1 | strip > "$LOGS/macos.log"
check_grep "detects macOS" "$LOGS/macos.log" '✓ Supported OS: macOS 15\.2'
check_grep "skips the systemd check" "$LOGS/macos.log" "systemd isn't needed here"
check_grep "creates the podman machine" "$LOGS/macos.log" '\[stub\] podman machine init --cpus 4 --memory 8192 --disk-size 60'
check_grep "starts the podman machine" "$LOGS/macos.log" 'podman machine started'
check_grep "reports Apple Silicon" "$LOGS/macos.log" 'Apple Silicon: the node image is built for aarch64'
check_grep "refuses KVM mode" "$LOGS/macos.log" "KVM mode isn't available on macOS; use podman"
check_cmd "settings.yml selects podman mode" grep -q "^deployment_mode: 'podman'" "$REPO/settings.yml"
check_cmd "entitlement folder defaults under \$HOME" grep -q "^rhsm_secrets_dir: '/home/tester/.config/goose/rhsm-secrets'" "$REPO/settings.yml"
check_grep "deploy command without -K" "$LOGS/macos.log" 'ansible-playbook deploy-goose-server\.yml$'
check_no_grep "no -K anywhere in the printed commands" "$LOGS/macos.log" 'ansible-playbook .* -K'

echo "== Homebrew missing"
mkdir -p /opt/stub2
cp "$STUB/sw_vers" /opt/stub2/
sudo -u tester -H env PATH="/opt/stub2:/usr/bin:/bin" UNAME_S=Darwin bash -c "cd $REPO && ./bootstrap.sh --no-login --no-secrets" </dev/null 2>&1 | strip > "$LOGS/nobrew.log"
check_grep "stops with the Homebrew instructions" "$LOGS/nobrew.log" 'Homebrew not found\. Install it from https://brew\.sh'

finish
