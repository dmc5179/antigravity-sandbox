#!/bin/bash
# Build the agy images locally, smoke-test them as an arbitrary UID (as
# OpenShift's restricted-v2 SCC runs them), and optionally push to quay.io.
#
# Usage: ./build.sh [sandbox|workbench|all] [test|push|run]
#   sandbox    Containerfile            -> $IMAGE_REPO:<agy version>  (default)
#   workbench  workbench/Containerfile  -> $IMAGE_REPO:workbench-<agy version>
#   all        both
#   test       build + smoke test (default)
#   push       build + smoke test + push (uses $AUTHFILE)
#   run        build + interactive agy session (sandbox only; needs GEMINI_API_KEY)
set -euo pipefail

IMAGE_REPO="${IMAGE_REPO:-quay.io/danclark/agy-sandbox}"
AGY_VERSION="${AGY_VERSION:-1.5.32}"
AUTHFILE="${AUTHFILE:-$HOME/quay-pull-secret.json}"
# An arbitrary non-root UID with no passwd entry, like restricted-v2 assigns.
TEST_UID="${TEST_UID:-1000870000}"
SETTINGS="deploy/base/settings.json"

target="${1:-sandbox}"
action="${2:-test}"
cd "$(dirname "$0")"

case "$target" in
    sandbox|workbench) targets=("$target") ;;
    all) targets=(sandbox workbench) ;;
    *) echo "usage: $0 [sandbox|workbench|all] [test|push|run]" >&2; exit 1 ;;
esac
case "$action" in
    test|push|run) ;;
    *) echo "usage: $0 [sandbox|workbench|all] [test|push|run]" >&2; exit 1 ;;
esac

image_for() {
    case "$1" in
        sandbox) echo "${IMAGE_REPO}:${AGY_VERSION}" ;;
        workbench) echo "${IMAGE_REPO}:workbench-${AGY_VERSION}" ;;
    esac
}

containerfile_for() {
    case "$1" in
        sandbox) echo Containerfile ;;
        workbench) echo workbench/Containerfile ;;
    esac
}

# Rootless podman can only use UIDs inside its mapped range, so map the test
# UID into the container's user namespace with keep-id.
run_as_random_uid() {
    podman run --rm --userns="keep-id:uid=${TEST_UID},gid=0" --user "${TEST_UID}:0" "$@"
}

build() {
    local t=$1 image
    image=$(image_for "$t")
    echo "--- building ${image}"
    podman build --platform linux/amd64 --build-arg AGY_VERSION="${AGY_VERSION}" \
        -t "${image}" -f "$(containerfile_for "$t")" .
    if [[ $t == sandbox ]]; then
        podman tag "${image}" "${IMAGE_REPO}:latest"
    fi
}

# $HOME must expand inside the container, not here.
# shellcheck disable=SC2016
smoke_test() {
    local image
    image=$(image_for "$1")
    echo "--- smoke test ${image} as UID ${TEST_UID}, GID 0"
    run_as_random_uid --entrypoint bash \
        -v "$PWD/${SETTINGS}:/etc/agy/settings.json:ro,Z" \
        "${image}" -c '
            set -e
            id
            test -x /usr/local/lib/agy/antigravity
            test ! -e /opt/"agy"
            agy --version
            agy --help >/dev/null
            test -f "$HOME/.gemini/antigravity-cli/settings.json"
            touch "$HOME/.write-test" && rm "$HOME/.write-test"
            echo "smoke test OK"'
}

push() {
    local t=$1 image
    image=$(image_for "$t")
    podman push --authfile "${AUTHFILE}" "${image}"
    if [[ $t == sandbox ]]; then
        podman push --authfile "${AUTHFILE}" "${IMAGE_REPO}:latest"
    fi
    echo "pushed ${image}; digest: $(skopeo inspect --no-creds --format '{{.Digest}}' "docker://${image}")"
}

for t in "${targets[@]}"; do
    build "$t"
    case "$action" in
        test) smoke_test "$t" ;;
        push) smoke_test "$t"; push "$t" ;;
        run)
            [[ $t == sandbox ]] || { echo "run is only for the sandbox image" >&2; exit 1; }
            : "${GEMINI_API_KEY:?export GEMINI_API_KEY first}"
            run_as_random_uid -it -e GEMINI_API_KEY \
                -v "$PWD/${SETTINGS}:/etc/agy/settings.json:ro,Z" \
                "$(image_for sandbox)" agy
            ;;
    esac
done
