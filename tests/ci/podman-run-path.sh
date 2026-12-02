#!/bin/bash
# The Podman-mode path for hosts without Quadlet (macOS), exercised on Linux:
# deploy's container lifecycle (create, no-op re-run, start when stopped,
# recreate on option or image change) and teardown, with the macOS host
# settings. Uses Red Hat's public ubi10/ubi-init image as a stand-in for the
# built node image, so no registry credentials are needed.
#
# Run from the repository root, rootless or as root:  bash tests/ci/podman-run-path.sh
set -uo pipefail
# shellcheck source=tests/ci/lib.sh
. "$(dirname "$0")/lib.sh"

NAME=goose-ci-podmanrun
IMAGE_NAME=goose-ci-podmanrun
STANDIN=registry.access.redhat.com/ubi10/ubi-init:latest
WORK="$(mktemp -d)"
LOGS="$WORK/logs"
mkdir -p "$LOGS" "$WORK/build"
cleanup() {
    podman rm -f "$NAME" >/dev/null 2>&1
    podman volume rm -f "$NAME-var" "$NAME-rhsm-consumer" "$NAME-rhsm-entitlement" >/dev/null 2>&1
    podman rmi -f "localhost/$IMAGE_NAME:latest" >/dev/null 2>&1
    rm -rf "$WORK"
}
trap cleanup EXIT

podman pull -q "$STANDIN" >/dev/null
podman tag "$STANDIN" "localhost/$IMAGE_NAME:latest"

COMMON=(-e @vars/host/macos.yml -e goose_become=false -e ansible_become=false
        -e "image_name=$IMAGE_NAME" -e "vm_name=$NAME" -e goose_verify=false
        -e "build_dir=$WORK/build" -e "rhsm_builder_dir=$WORK/rb")

deploy() {   # deploy <log> [extra -e ...]: run the Podman-mode container steps
    local log="$1"
    shift
    local id
    id="$(podman image inspect --format '{{.Id}}' "localhost/$IMAGE_NAME:latest")"
    ansible-playbook deploy-goose-server.yml "${COMMON[@]}" -e "image_id=$id" "$@" \
        --start-at-task 'Inspect running container' 2>&1 | strip > "$LOGS/$log"
}
cid() { podman inspect --format '{{.Id}}' "$NAME" 2>/dev/null; }
label() { podman inspect --format '{{index .Config.Labels "goose.options-hash"}}' "$NAME" 2>/dev/null; }

echo "== first run creates the container"
deploy run1.log
check_cmd "container exists" podman container exists "$NAME"
check_eq "restart policy is always" "$(podman inspect --format '{{.HostConfig.RestartPolicy.Name}}' "$NAME")" always
check_cmd "options-hash label is set" test -n "$(label)"
FIRST="$(cid)"
FIRST_HASH="$(label)"

echo "== unchanged re-run changes nothing"
deploy run2.log
check_eq "same container after an unchanged re-run" "$(cid)" "$FIRST"

echo "== a stopped container is started, not recreated"
podman stop -t 2 "$NAME" >/dev/null
deploy run3.log
check_eq "same container after start" "$(cid)" "$FIRST"
check_eq "container is running again" "$(podman inspect --format '{{.State.Running}}' "$NAME")" true

echo "== a changed run option recreates the container"
deploy run4.log -e podman_privileged=true
check_cmd "new container after an option change" test "$(cid)" != "$FIRST"
check_cmd "options-hash label changed" test "$(label)" != "$FIRST_HASH"
SECOND="$(cid)"

echo "== a new image recreates the container"
printf 'FROM localhost/%s:latest\nLABEL goose.ci=v2\n' "$IMAGE_NAME" | podman build -q -t "localhost/$IMAGE_NAME:latest" - >/dev/null
NEWIMG="$(podman image inspect --format '{{.Id}}' "localhost/$IMAGE_NAME:latest")"
deploy run5.log -e podman_privileged=true
check_cmd "new container after an image change" test "$(cid)" != "$SECOND"
check_eq "container runs the new image" "$(podman inspect --format '{{.Image}}' "$NAME")" "$NEWIMG"

echo "== next-steps summary on macOS: no sudo, no -K"
check_no_grep "summary has no sudo" "$LOGS/run5.log" '"  sudo '
check_grep "summary reminds to start the podman machine" "$LOGS/run5.log" 'podman machine start'

echo "== teardown removes container, volumes, image and working folder"
ansible-playbook teardown-goose-server.yml "${COMMON[@]}" -e teardown_confirm=yes 2>&1 | strip > "$LOGS/teardown.log"
check_grep "teardown completes" "$LOGS/teardown.log" 'failed=0'
check_cmd "container removed" test -z "$(podman ps -a -q --filter "name=^$NAME\$")"
check_eq "volumes removed" "$(podman volume ls -q | grep -c "^$NAME-" || true)" 0
check_cmd "image tag removed" test -z "$(podman images -q "localhost/$IMAGE_NAME:latest")"
check_cmd "build directory removed" test ! -e "$WORK/build"

finish
