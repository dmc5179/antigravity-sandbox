#!/bin/bash
# Build the agy image locally, smoke-test it as an arbitrary UID (as OpenShift
# would run it), and optionally push it to quay.io.
#
# Usage:
#   ./build.sh            build + smoke test
#   ./build.sh run        build + interactive agy session (needs GEMINI_API_KEY)
#   ./build.sh push       build + smoke test + push to $IMAGE_REPO
set -euo pipefail

IMAGE_REPO="${IMAGE_REPO:-quay.io/danclark/agy-sandbox}"
AGY_VERSION="${AGY_VERSION:-1.5.32}"
IMAGE="${IMAGE_REPO}:${AGY_VERSION}"
AUTHFILE="${AUTHFILE:-$HOME/quay-pull-secret.json}"
# An arbitrary non-root UID with no passwd entry, like restricted-v2 assigns.
TEST_UID="${TEST_UID:-1000870000}"

cd "$(dirname "$0")"

podman build --platform linux/amd64 \
    --build-arg AGY_VERSION="${AGY_VERSION}" \
    -t "${IMAGE}" -t "${IMAGE_REPO}:latest" -f Containerfile .

# Rootless podman can only use UIDs inside its mapped range, so map the test
# UID into the container's user namespace with keep-id.
run_as_random_uid() {
    podman run --rm --userns="keep-id:uid=${TEST_UID},gid=0" --user "${TEST_UID}:0" "$@"
}

smoke_test() {
    echo "--- smoke test as UID ${TEST_UID}, GID 0"
    run_as_random_uid \
        -v "$PWD/deploy/settings.json:/etc/agy/settings.json:ro,Z" \
        "${IMAGE}" bash -c '
            set -e
            id
            agy --version
            test -f "$HOME/.gemini/antigravity-cli/settings.json"
            touch /workspace/.write-test && rm /workspace/.write-test
            echo "smoke test OK"'
}

case "${1:-test}" in
    test)
        smoke_test
        ;;
    run)
        : "${GEMINI_API_KEY:?export GEMINI_API_KEY first}"
        run_as_random_uid -it \
            -e GEMINI_API_KEY \
            -v "$PWD/deploy/settings.json:/etc/agy/settings.json:ro,Z" \
            "${IMAGE}" agy
        ;;
    push)
        smoke_test
        podman push --authfile "${AUTHFILE}" "${IMAGE}"
        podman push --authfile "${AUTHFILE}" "${IMAGE_REPO}:latest"
        echo "pushed ${IMAGE}; digest:"
        skopeo inspect --format '{{.Digest}}' "docker://${IMAGE}"
        ;;
    *)
        echo "usage: $0 [test|run|push]" >&2
        exit 1
        ;;
esac
