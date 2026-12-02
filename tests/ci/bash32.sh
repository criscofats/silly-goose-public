#!/bin/bash
# bootstrap.sh's bash version guard, run under a real bash 3.2 (the official
# bash:3.2 image) with the repository at /src. This file must itself stay
# bash 3.2 compatible.
set -u
# shellcheck source=tests/ci/lib.sh
. /src/tests/ci/lib.sh

cd /src || exit 2
check_grep "this really is bash 3.2" /dev/stdin '^3\.2' <<EOF
$BASH_VERSION
EOF

echo "== not macOS"
bash ./bootstrap.sh --no-login </dev/null > /tmp/g1.log 2>&1
check_grep "explains that bash 4 or newer is needed" /tmp/g1.log 'needs bash 4 or newer; this is bash 3\.2'

echo "== macOS without Homebrew"
UNAME_S=Darwin bash ./bootstrap.sh --no-login </dev/null > /tmp/g2.log 2>&1
check_grep "points to https://brew.sh" /tmp/g2.log 'Install Homebrew from https://brew.sh'

echo "== macOS with Homebrew (-y): installs bash and re-runs itself"
mkdir -p /tmp/stub
cat > /tmp/stub/brew <<'EOF'
#!/bin/sh
echo "[stub brew] $*" >&2
case "$1" in
    --prefix) echo /tmp/fakebrew ;;
    install)
        mkdir -p /tmp/fakebrew/bin
        printf '#!/bin/sh\necho "[re-exec] $*"\n' > /tmp/fakebrew/bin/bash
        chmod +x /tmp/fakebrew/bin/bash ;;
esac
EOF
chmod +x /tmp/stub/brew
PATH="/tmp/stub:$PATH" UNAME_S=Darwin bash ./bootstrap.sh --no-login -y </dev/null > /tmp/g3.log 2>&1
check_grep "runs brew install bash" /tmp/g3.log '\[stub brew\] install bash'
check_grep "re-runs with the new bash, arguments kept" /tmp/g3.log '\[re-exec\] .*bootstrap\.sh --no-login -y'

finish
