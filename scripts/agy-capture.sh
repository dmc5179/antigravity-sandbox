#!/bin/bash
# Capture agy HTTPS request metadata without retaining credential values.
set -euo pipefail

readonly DUMMY_DEFAULT='AIzaDUMMY-not-a-real-key-0000000000000'
readonly AGY_IMAGE='quay.io/danclark/agy-sandbox:1.6.4'
readonly MITM_IMAGE='docker.io/mitmproxy/mitmproxy:12.2.1'

allow_real=false
force_http1=false
output=/tmp/agy-requests.jsonl
prompt='Reply with pong'
skip_permissions=false
model=

usage() {
    echo "usage: $0 [--allow-real-key] [--http1] [--output FILE] [--prompt TEXT] [--model NAME] [--skip-permissions]" >&2
    echo "  The key comes from AGY_CAPTURE_API_KEY_FILE or AGY_CAPTURE_API_KEY (default: a dummy key)." >&2
}

while (($#)); do
    case $1 in
        --allow-real-key) allow_real=true; shift ;;
        --http1) force_http1=true; shift ;;
        --skip-permissions) skip_permissions=true; shift ;;
        --model)
            (($# >= 2)) || { usage; exit 2; }
            model=$2
            shift 2
            ;;
        --prompt)
            (($# >= 2)) || { usage; exit 2; }
            prompt=$2
            shift 2
            ;;
        --output)
            (($# >= 2)) || { usage; exit 2; }
            output=$2
            shift 2
            ;;
        -h|--help) usage; exit 0 ;;
        *) usage; exit 2 ;;
    esac
done

if [[ -n ${AGY_CAPTURE_API_KEY_FILE:-} ]]; then
    capture_key=$(tr -d '\n' <"$AGY_CAPTURE_API_KEY_FILE")
else
    capture_key=${AGY_CAPTURE_API_KEY:-$DUMMY_DEFAULT}
fi
if [[ $capture_key != AIzaDUMMY* && $allow_real != true ]]; then
    echo 'refusing non-dummy key; pass --allow-real-key to override' >&2
    exit 2
fi

repo_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
capture_dir=$(mktemp -d /tmp/agy-capture.XXXXXX)
chmod 0777 "$capture_dir"
network="agy-capture-$$"
proxy="agy-mitm-$$"
client="agy-client-$$"

cleanup() {
    podman rm -f "$client" "$proxy" >/dev/null 2>&1 || true
    podman network rm "$network" >/dev/null 2>&1 || true
    rm -f "$capture_dir"/*
    rmdir "$capture_dir" 2>/dev/null || true
}
trap cleanup EXIT INT TERM

# Keys reach the containers through the environment (`-e NAME`), never argv.
export CAPTURE_API_KEY="$capture_key" GEMINI_API_KEY="$capture_key"
agy_args=(agy -p "$prompt" --print-timeout 60s --output-format json)
$skip_permissions && agy_args+=(--dangerously-skip-permissions)
[[ -n $model ]] && agy_args+=(--model "$model")

podman image exists "$AGY_IMAGE"
podman image exists "$MITM_IMAGE"
podman network create "$network" >/dev/null

mitm_args=(
    mitmdump --listen-host 0.0.0.0 --listen-port 8080
    --set confdir=/capture --set flow_detail=0 -s /addon.py
)
if [[ $force_http1 == true ]]; then
    mitm_args+=(--set http2=false)
fi

podman run -d --name "$proxy" --network "$network" --network-alias proxy \
    -e CAPTURE_API_KEY \
    -v "$capture_dir:/capture:z" \
    -v "$repo_dir/scripts/agy-mitm-addon.py:/addon.py:ro,z" \
    "$MITM_IMAGE" "${mitm_args[@]}" >/dev/null

# $1 is intentionally expanded by the inner shell.
# shellcheck disable=SC2016
timeout 20 bash -c \
    'until test -s "$1/mitmproxy-ca-cert.pem"; do sleep 1; done' \
    _ "$capture_dir"

set +e
timeout 90 podman run --rm --name "$client" --network "$network" \
    --userns="keep-id:uid=$(id -u),gid=0" --user "$(id -u):0" \
    -e GEMINI_API_KEY \
    -e HTTPS_PROXY=http://proxy:8080 -e HTTP_PROXY=http://proxy:8080 \
    -e SSL_CERT_FILE=/ca/mitmproxy-ca-cert.pem \
    -v "$repo_dir/deploy/base/settings.json:/etc/agy/settings.json:ro,Z" \
    -v "$capture_dir/mitmproxy-ca-cert.pem:/ca/mitmproxy-ca-cert.pem:ro,z" \
    "$AGY_IMAGE" "${agy_args[@]}" \
    >"$capture_dir/agy-output.txt" 2>&1
agy_rc=$?
set -e

podman stop "$proxy" >/dev/null
test -s "$capture_dir/requests.jsonl"
cp "$capture_dir/requests.jsonl" "$output"

echo "agy exit status: $agy_rc (3 is expected for API_KEY_INVALID)"
sed -n '1,3p' "$capture_dir/agy-output.txt"
echo "sanitized request metadata: $output"
