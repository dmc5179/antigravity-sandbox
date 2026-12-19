# Antigravity CLI (agy) image for OpenShift Agent Sandbox.
#
# Works under the restricted-v2 SCC: OpenShift runs the container as an
# arbitrary UID with GID 0, so nothing depends on a named user's home.
# The agy binary is pinned and checksum-verified at build time; it is not
# writable at runtime, so agy's background self-update cannot change it.
#
# Update the pin from:
#   https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/linux_amd64.json

# --- Stage 1: download and verify the agy release -----------------------------
FROM registry.access.redhat.com/ubi9/ubi-minimal:latest AS fetch

ARG AGY_VERSION=1.6.1
ARG AGY_URL=https://storage.googleapis.com/antigravity-public/antigravity-cli/1.6.1-5833254750781440/linux-x64/cli_linux_x64.tar.gz
ARG AGY_SHA512=30b9f46b8d3574f6b264ea4599d98ef026e32b46e0bcb1605221d8e2796968adf7ab5e5fafefde73719bca5fc3cc481fdc2716061d0463c76961533e3ebcf2c0

RUN microdnf install -y tar gzip && microdnf clean all
RUN curl -fsSL -o /tmp/agy.tar.gz "${AGY_URL}" \
    && echo "${AGY_SHA512}  /tmp/agy.tar.gz" | sha512sum -c - \
    && mkdir -p /usr/local/lib/agy \
    && tar -xzf /tmp/agy.tar.gz -C /usr/local/lib/agy antigravity \
    && chmod 0755 /usr/local/lib/agy/antigravity

# --- Stage 2: runtime ------------------------------------------------------------
FROM registry.access.redhat.com/ubi9/ubi-minimal:latest

ARG AGY_VERSION=1.6.1
LABEL name="agy-sandbox" \
      summary="Google Antigravity CLI for OpenShift Agent Sandbox" \
      io.k8s.description="Google Antigravity CLI (agy) on UBI 9, arbitrary-UID friendly" \
      agy.version="${AGY_VERSION}"

# Tools agy's agent commonly shells out to. git-core avoids pulling in perl.
RUN microdnf install -y \
        git-core \
        tar \
        gzip \
        findutils \
        diffutils \
        which \
        less \
        procps-ng \
        ca-certificates \
    && microdnf clean all

COPY --from=fetch /usr/local/lib/agy/antigravity /usr/local/lib/agy/antigravity
COPY agy-wrapper.sh /usr/local/bin/agy

# HOME and /workspace must be writable by any UID in group 0.
# In the sandbox both are replaced by PVCs; these directories cover plain runs.
RUN mkdir -p /home/agy /workspace \
    && chgrp -R 0 /home/agy /workspace \
    && chmod -R g=u /home/agy /workspace \
    && chmod 0755 /usr/local/bin/agy

ENV HOME=/home/agy \
    AGY_SETTINGS_SEED=/etc/agy/settings.json

WORKDIR /workspace
USER 1001

# Keep the pod alive; users run agy interactively with `oc exec -it <pod> -- agy`.
CMD ["sleep", "infinity"]
