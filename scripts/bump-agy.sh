#!/usr/bin/env bash
set -euo pipefail

readonly DEFAULT_MANIFEST_URL="https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/linux_amd64.json"
readonly MANIFEST_URL="${AGY_MANIFEST_URL:-$DEFAULT_MANIFEST_URL}"

usage() {
    printf 'Usage: %s [--check]\n' "${0##*/}"
}

check_only=false
case "${1:-}" in
    "") ;;
    --check) check_only=true ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
esac
(($# <= 1)) || { usage >&2; exit 2; }

for command in curl jq rg sed; do
    command -v "$command" >/dev/null || {
        printf 'Required command not found: %s\n' "$command" >&2
        exit 1
    }
done

repo_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$repo_dir"

current_version=$(sed -n 's/^ARG AGY_VERSION=//p' Containerfile | head -n 1)
[[ -n $current_version ]] || {
    printf 'Could not read the current AGY_VERSION from Containerfile\n' >&2
    exit 1
}

manifest=$(curl -fsSL "$MANIFEST_URL")
latest_version=$(jq -er '.version | select(type == "string" and length > 0)' <<<"$manifest") || {
    printf 'Manifest has no non-empty string version field\n' >&2
    exit 1
}
latest_url=$(jq -er '.url | select(type == "string" and length > 0)' <<<"$manifest") || {
    printf 'Manifest has no non-empty string url field\n' >&2
    exit 1
}
latest_sha512=$(jq -er '.sha512 | select(type == "string" and length > 0)' <<<"$manifest") || {
    printf 'Manifest has no non-empty string sha512 field\n' >&2
    exit 1
}

[[ $latest_version =~ ^[0-9A-Za-z][0-9A-Za-z._+-]*$ ]] || {
    printf 'Manifest version contains unsupported characters: %s\n' "$latest_version" >&2
    exit 1
}
[[ $latest_sha512 =~ ^[[:xdigit:]]{128}$ ]] || {
    printf 'Manifest sha512 must be exactly 128 hexadecimal characters\n' >&2
    exit 1
}
[[ $latest_url =~ ^https://storage\.googleapis\.com/[^[:space:]]+$ ]] || {
    printf 'Manifest URL must use https on storage.googleapis.com: %s\n' "$latest_url" >&2
    exit 1
}

printf 'Current pinned agy version: %s\n' "$current_version"
printf 'Latest upstream agy version: %s\n' "$latest_version"

if [[ $current_version == "$latest_version" ]]; then
    printf 'agy is already pinned to the latest version.\n'
    exit 0
fi

if $check_only; then
    printf 'A newer agy version is available.\n'
    exit 10
fi

# Only files that pin the version. Docs and comments that record which version
# a test or capture actually ran against stay as they are: a bump doesn't
# re-run those, so rewriting them would claim results nobody measured.
readonly PIN_FILES=(
    Containerfile
    workbench/Containerfile
    build.sh
    deploy.sh
    deploy/base/sandbox.yaml
    scripts/verify.sh
    scripts/agy-capture.sh
)
version_files=()
for file in "${PIN_FILES[@]}"; do
    if rg -q -F -- "$current_version" "$file"; then
        version_files+=("$file")
    fi
done

((${#version_files[@]} > 0)) || {
    printf 'No pin file contains the current version %s\n' "$current_version" >&2
    exit 1
}

replacement_version=${latest_version//&/\\&}
replacement_url=${latest_url//&/\\&}
replacement_sha512=${latest_sha512//&/\\&}
for file in "${version_files[@]}"; do
    sed -i "s|${current_version//./\\.}|${replacement_version}|g" "$file"
done

for containerfile in Containerfile workbench/Containerfile; do
    sed -i \
        -e "s|^ARG AGY_URL=.*$|ARG AGY_URL=${replacement_url}|" \
        -e "s|^ARG AGY_SHA512=.*$|ARG AGY_SHA512=${replacement_sha512}|" \
        "$containerfile"
done

printf 'Updated agy pin to %s in:\n' "$latest_version"
printf '  %s\n' "${version_files[@]}"
printf '\nWorkbench image digests were not changed. After ./build.sh all push, inspect the pushed image with:\n'
printf "  skopeo inspect --no-creds --format '{{.Digest}}' 'docker://quay.io/danclark/agy-sandbox:workbench-%s'\n" "$latest_version"
printf 'Then replace all workbench image digest references in deploy/workbench/notebook.yaml.\n'
