#!/usr/bin/env bash
# Pin the deployed images to the digests just pushed for the agy version in
# Containerfile. Run after `./build.sh all push`. A tag on quay.io can be moved;
# a digest can't, so deployments reference digests only.
#
# Updates:
#   deploy.sh                       DEFAULT_IMAGE (sandbox image)
#   deploy/base/sandbox.yaml        sandbox image
#   deploy/workbench/notebook.yaml  workbench image (all three references)
set -euo pipefail

readonly REPO="quay.io/danclark/agy-sandbox"

for command in skopeo sed rg; do
    command -v "$command" >/dev/null || {
        printf 'Required command not found: %s\n' "$command" >&2
        exit 1
    }
done

cd "$(dirname "${BASH_SOURCE[0]}")/.."

version=$(sed -n 's/^ARG AGY_VERSION=//p' Containerfile | head -n 1)
[[ -n $version ]] || { printf 'No AGY_VERSION in Containerfile\n' >&2; exit 1; }

digest_of() {
    skopeo inspect --no-creds --format '{{.Digest}}' "docker://${REPO}:$1"
}

sandbox_digest=$(digest_of "$version") || {
    printf '%s:%s is not on the registry; run ./build.sh all push first\n' "$REPO" "$version" >&2
    exit 1
}
workbench_digest=$(digest_of "workbench-$version") || {
    printf '%s:workbench-%s is not on the registry; run ./build.sh all push first\n' "$REPO" "$version" >&2
    exit 1
}
for d in "$sandbox_digest" "$workbench_digest"; do
    [[ $d =~ ^sha256:[0-9a-f]{64}$ ]] || { printf 'Unexpected digest: %s\n' "$d" >&2; exit 1; }
done

sandbox_ref="${REPO}@${sandbox_digest}"
workbench_ref="${REPO}@${workbench_digest}"
repo_re=${REPO//./\\.}

# Each file has one marked line ("pinned: agy <version>") above or on the image.
sed -i -E \
    -e "s|^readonly DEFAULT_IMAGE=\"[^\"]*\"|readonly DEFAULT_IMAGE=\"${sandbox_ref}\"|" \
    -e "s|^# pinned: agy .*|# pinned: agy ${version} (scripts/pin-images.sh)|" \
    deploy.sh
sed -i -E \
    -e "s|^( +image: )${repo_re}[:@][^ ]*$|\1${sandbox_ref}|" \
    -e "s|^( +)# pinned: agy .*|\1# pinned: agy ${version} (scripts/pin-images.sh)|" \
    deploy/base/sandbox.yaml
sed -i -E \
    -e "s|${repo_re}@sha256:[0-9a-f]{64}|${workbench_ref}|g" \
    -e "s|^( +)# pinned: agy .*|\1# pinned: agy ${version} (scripts/pin-images.sh)|" \
    deploy/workbench/notebook.yaml

# Verify every file now carries the new digests.
rg -q -F "$sandbox_ref" deploy.sh
rg -q -F "$sandbox_ref" deploy/base/sandbox.yaml
(($(rg -c -F "$workbench_ref" deploy/workbench/notebook.yaml) == 3)) || {
    printf 'notebook.yaml does not have 3 workbench digest references\n' >&2
    exit 1
}

printf 'Pinned agy %s:\n  sandbox   %s\n  workbench %s\n' "$version" "$sandbox_ref" "$workbench_ref"
