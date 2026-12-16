#!/bin/bash

# Build
podman build -t rhel9-antigravity-cli -f Containerfile .

# Headless API Key
mkdir -p ~/.gemini/antigravity-cli
cat << 'EOF' > ~/.gemini/antigravity-cli/settings.json
{
  "modelProvider": "gemini"
}
EOF

# Run container with key and mount
podman run -it --rm \
  -e GEMINI_API_KEY="your_api_key_here" \
  -v "$PWD":/workspace:Z \
  -v ~/.gemini/antigravity-cli:/home/devuser/.gemini/antigravity-cli:Z \
  rhel9-antigravity-cli
