#!/bin/bash
# WSL 2 behaviour, simulated in a Fedora container (no Windows needed).
# Run as root with the repository at /src. Uses bootstrap.sh's test-only
# overrides OSRELEASE_FILE and SYSTEMD_DIR.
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
rm -f "$REPO"/secrets.yml "$REPO"/settings.yml
chown -R tester: "$REPO"
printf '5.15.167.4-microsoft-standard-WSL2\n' > /tmp/osrel-wsl2
printf '4.4.0-19041-Microsoft\n' > /tmp/osrel-wsl1
mkdir -p /tmp/fake-systemd

# run bootstrap.sh as the tester user with extra environment variables
boot() { sudo -u tester -H env "$@" bash -c "cd $REPO && ./bootstrap.sh --no-login --no-secrets -y" 2>&1 | strip; }

echo "== /etc/wsl.conf editing (wsl_conf_with_systemd)"
sed -n '/^wsl_conf_with_systemd() {/,/^}/p' "$REPO/bootstrap.sh" > /tmp/fn.sh
edit() { bash -c ". /tmp/fn.sh; wsl_conf_with_systemd $1"; }
check_eq "no file: [boot] systemd=true is created" "$(edit /nonexistent)" $'[boot]\nsystemd=true'
printf '[automount]\nenabled=true\n\n[boot]\nsystemd=false\ncommand=echo hi\n\n[network]\nhostname=box\n' > /tmp/c2
check_eq "systemd=false in [boot] is replaced, other sections kept" "$(edit /tmp/c2)" \
    $'[automount]\nenabled=true\n\n[boot]\nsystemd=true\ncommand=echo hi\n\n[network]\nhostname=box'
printf '[network]\ngenerateResolvConf=false\n' > /tmp/c3
check_eq "no [boot] section: one is appended" "$(edit /tmp/c3)" $'[network]\ngenerateResolvConf=false\n[boot]\nsystemd=true'
printf '[user]\ndefault=me\n[boot]\ncommand=echo hi\n' > /tmp/c4
check_eq "[boot] last without systemd: the line is added" "$(edit /tmp/c4)" $'[user]\ndefault=me\n[boot]\ncommand=echo hi\nsystemd=true'
printf '[boot]\nsystemd = false' > /tmp/c5
check_eq "file without a trailing newline" "$(edit /tmp/c5)" $'[boot]\nsystemd=true'
edit /tmp/c2 > /tmp/o1
edit /tmp/o1 > /tmp/o2
check_eq "editing twice gives the same result" "$(cat /tmp/o2)" "$(cat /tmp/o1)"

echo "== bootstrap.sh, WSL 2 without systemd (accept the offer)"
printf '[network]\nhostname=box\n' > /etc/wsl.conf
printf 'y\n' | boot OSRELEASE_FILE=/tmp/osrel-wsl2 SYSTEMD_DIR=/nonexistent > "$LOGS/wsl2-nosystemd.log"
check_grep "detects WSL 2" "$LOGS/wsl2-nosystemd.log" 'Running in WSL 2'
check_grep "enables systemd in /etc/wsl.conf" "$LOGS/wsl2-nosystemd.log" 'Enabled systemd in /etc/wsl.conf'
check_grep "explains wsl --shutdown" "$LOGS/wsl2-nosystemd.log" 'wsl --shutdown'
check_cmd "/etc/wsl.conf now has systemd=true" grep -qx 'systemd=true' /etc/wsl.conf
check_cmd "/etc/wsl.conf keeps the existing [network] setting" grep -qx 'hostname=box' /etc/wsl.conf
check_cmd "the original /etc/wsl.conf was backed up" compgen -G '/etc/wsl.conf.bak-*'

echo "== bootstrap.sh, re-run before restarting WSL"
boot OSRELEASE_FILE=/tmp/osrel-wsl2 SYSTEMD_DIR=/nonexistent </dev/null > "$LOGS/wsl2-again.log"
check_grep "says only a restart is needed" "$LOGS/wsl2-again.log" 'already enables it'

echo "== bootstrap.sh, WSL 1"
boot OSRELEASE_FILE=/tmp/osrel-wsl1 </dev/null > "$LOGS/wsl1.log"
check_grep "refuses WSL 1 with the conversion command" "$LOGS/wsl1.log" 'This is WSL 1.*wsl --set-version'

echo "== bootstrap.sh, WSL 2 with systemd running"
boot OSRELEASE_FILE=/tmp/osrel-wsl2 SYSTEMD_DIR=/tmp/fake-systemd </dev/null > "$LOGS/wsl2-systemd.log"
check_grep "continues when systemd is running" "$LOGS/wsl2-systemd.log" 'systemd is running'
check_grep "installs or finds the dependencies" "$LOGS/wsl2-systemd.log" '✓ (Installed:|All dependencies present)'
if [ -e /dev/kvm ]; then
    pass "WSL /dev/kvm hint (skipped: this machine has /dev/kvm)"
else
    check_grep "WSL hint for a missing /dev/kvm" "$LOGS/wsl2-systemd.log" 'nestedVirtualization=true'
fi

echo "== bootstrap.sh warns when the repository is on a Windows drive (/mnt/c)"
mkdir -p /mnt/c/Users/tester
cp -r "$REPO" /mnt/c/Users/tester/repo
chown -R tester: /mnt/c/Users/tester
sudo -u tester -H env OSRELEASE_FILE=/tmp/osrel-wsl2 SYSTEMD_DIR=/tmp/fake-systemd \
    bash -c "cd /mnt/c/Users/tester/repo && ./bootstrap.sh --no-login --no-secrets -y" </dev/null 2>&1 | strip > "$LOGS/wsl-mnt.log"
check_grep "warns about the Windows drive" "$LOGS/wsl-mnt.log" 'on a Windows drive \(/mnt/c/'
check_no_grep "no such warning for a copy inside the distribution" "$LOGS/wsl2-systemd.log" 'on a Windows drive'

echo "== playbook WSL messages"
cd "$REPO" || exit 2
PB=(ansible-playbook deploy-goose-server.yml -e ansible_become=false -e host_is_wsl=true)
"${PB[@]}" -e host_wsl_version=2 2>&1 | strip > "$LOGS/pb-wsl2.log"
check_grep "playbook: WSL-specific systemd message" "$LOGS/pb-wsl2.log" 'systemd is not running in this WSL distribution'
"${PB[@]}" -e host_wsl_version=1 2>&1 | strip > "$LOGS/pb-wsl1.log"
check_grep "playbook: refuses WSL 1" "$LOGS/pb-wsl1.log" 'This is WSL 1'

finish
