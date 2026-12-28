#!/usr/bin/env bash
# Generate CycloneDX SBOMs and scan the locally built sandbox images.
set -euo pipefail

readonly IMAGE_REPO="quay.io/danclark/agy-sandbox"
severity="${TRIVY_SEVERITY:-CRITICAL}"
output_dir="${SBOM_DIR:-./sbom}"
ignore_unfixed=false
report_only=","

usage() {
    cat <<'EOF'
Usage: scripts/scan-images.sh [OPTIONS]

Generate CycloneDX SBOMs and scan both local agy images with Trivy.

Options:
  --severity LIST    Comma-separated severities that fail the scan
                     (default: CRITICAL; env: TRIVY_SEVERITY)
  --ignore-unfixed   Report and gate only vulnerabilities with a fix
  --output-dir DIR   SBOM destination (default: ./sbom; env: SBOM_DIR)
  --report-only NAME Scan and report NAME (sandbox or workbench) without
                     failing on it; repeatable
  -h, --help         Show this help
EOF
}

while (($#)); do
    case "$1" in
        --severity)
            (($# >= 2)) || { printf '%s requires a value\n' "$1" >&2; exit 2; }
            severity=$2
            shift 2
            ;;
        --ignore-unfixed)
            ignore_unfixed=true
            shift
            ;;
        --report-only)
            (($# >= 2)) || { printf '%s requires a value\n' "$1" >&2; exit 2; }
            case $2 in sandbox|workbench) ;; *) printf 'Unknown image: %s\n' "$2" >&2; exit 2 ;; esac
            report_only+="$2,"
            shift 2
            ;;
        --output-dir)
            (($# >= 2)) || { printf '%s requires a value\n' "$1" >&2; exit 2; }
            output_dir=$2
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            printf 'Unknown option: %s\n' "$1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

command -v trivy >/dev/null || { printf 'Required command not found: trivy\n' >&2; exit 1; }

cd "$(dirname "${BASH_SOURCE[0]}")/.."
version=$(sed -n 's/^ARG AGY_VERSION=//p' Containerfile | head -n 1)
[[ -n $version ]] || { printf 'No AGY_VERSION in Containerfile\n' >&2; exit 1; }
mkdir -p "$output_dir"

trivy_args=(--image-src podman --scanners vuln)
if [[ $ignore_unfixed == true ]]; then
    trivy_args+=(--ignore-unfixed)
fi

scan_failed=0
for name in sandbox workbench; do
    if [[ $name == sandbox ]]; then
        tag=$version
    else
        tag="workbench-$version"
    fi
    image="${IMAGE_REPO}:${tag}"
    sbom="${output_dir}/${name}-${version}.cdx.json"

    printf '\nGenerating %s\n' "$sbom"
    trivy image --image-src podman --format cyclonedx --output "$sbom" "$image"

    printf '\nVulnerability summary for %s (failure threshold: %s)\n' "$image" "$severity"
    if [[ $report_only == *",$name,"* ]]; then
        trivy image "${trivy_args[@]}" --format table --severity "$severity" "$image"
        printf '%s is report-only: the findings above do not fail the scan.\n' "$name"
    elif ! trivy image "${trivy_args[@]}" --format table --severity "$severity" \
        --exit-code 1 "$image"; then
        scan_failed=1
    fi
done

exit "$scan_failed"
