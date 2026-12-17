#!/bin/bash
# Wrapper for the Antigravity CLI.
# On first run, seed ~/.gemini/antigravity-cli/settings.json from a mounted
# file (ConfigMap in OpenShift), then hand off to the real binary. The copy in
# HOME stays editable and persists on the home PVC.
set -euo pipefail

cfg_dir="${HOME}/.gemini/antigravity-cli"
seed="${AGY_SETTINGS_SEED:-/etc/agy/settings.json}"

mkdir -p "${cfg_dir}"
if [ -f "${seed}" ] && [ ! -f "${cfg_dir}/settings.json" ]; then
    cp "${seed}" "${cfg_dir}/settings.json"
fi

exec /usr/local/lib/agy/antigravity "$@"
