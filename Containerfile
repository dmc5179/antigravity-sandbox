FROM registry.access.redhat.com/ubi9/ubi:latest

# Install required tools for the installer, TLS verification, and agent file/git operations
# Note: curl-minimal is pre-installed in ubi9, so --allowerasing replaces it with full curl if needed
RUN dnf install -y --allowerasing \
    curl \
    tar \
    gzip \
    git \
    ca-certificates \
    && dnf clean all

# Create a non-root user (recommended when running autonomous agents)
RUN useradd -m -s /bin/bash devuser
USER devuser
WORKDIR /home/devuser

# Install Antigravity CLI (agy)
RUN curl -fsSL https://antigravity.google/cli/install.sh | bash

# Add the default local binary path to PATH
ENV PATH="/home/devuser/.local/bin:${PATH}"

WORKDIR /workspace
CMD ["agy"]
