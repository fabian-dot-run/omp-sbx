# syntax=docker/dockerfile:1.7
###############################################################################
# omp kit - v3 sandbox workload for the omp coding agent.
#
# The base image (docker.io/sbx/shell-image, Debian 13 - the published v3
# shell base since sbx v0.51) supplies the non-root `agent` user, Node,
# Python, git, curl and sudo. This adds Go, gh, the omp binary, bun, uv, LSP
# servers, agent-browser and the dev tools the shell image leaves out.
###############################################################################

FROM docker.io/sbx/shell-image:latest

USER root

# ── Dev tools and Chromium's shared libraries ────────────────────────────────
RUN apt-get update && apt-get install -y --no-install-recommends \
      fd-find fzf sqlite3 build-essential pkg-config libssl-dev golang-go gh \
      unzip xz-utils file less procps \
      libglib2.0-0t64 libatk1.0-0t64 libatk-bridge2.0-0t64 libcups2t64 \
      libxcb1 libxkbcommon0 libasound2t64 libgbm1 libx11-6 libxext6 \
      libcairo2 libpango-1.0-0 libxcomposite1 libxdamage1 libxfixes3 \
      libxrandr2 libatspi2.0-0t64 libnss3 libnspr4 libdrm2 \
    && rm -rf /var/lib/apt/lists/* \
    && ln -sf /usr/bin/fdfind /usr/local/bin/fd

# git push over HTTPS asks gh for credentials; gh answers from GH_TOKEN, which
# the kit's credential@1 capability populates with a proxy-managed sentinel.
# No secret is baked in here - this just wires the credential helper.
RUN git config --system credential.https://github.com.helper '!gh auth git-credential'

USER agent

# ── Bun ──────────────────────────────────────────────────────────────────────
RUN curl -fsSL https://bun.sh/install | bash -s "bun-v1.3.14"
ENV BUN_INSTALL=/home/agent/.bun
ENV PATH="${BUN_INSTALL}/bin:${PATH}"

# ── uv (Python package manager for the pi kernel) ───────────────────────────
RUN curl -LsSf https://astral.sh/uv/0.14.0/install.sh | sh
ENV PATH="/home/agent/.local/bin:${PATH}"

# ── LSP servers ──────────────────────────────────────────────────────────────
# Pinned like omp and bun; bump deliberately. gopls needs a newer Go than
# Debian ships, which GOTOOLCHAIN=auto fetches at build time.
RUN npm install -g pyright@1.1.414 typescript-language-server@6.1.0 \
      typescript@7.1.2 bash-language-server@5.8.1
RUN go install golang.org/x/tools/gopls@v0.25.0
ENV PATH="/home/agent/go/bin:${PATH}"

# ── agent-browser + Chromium (Playwright build) ──────────────────────────────
# The omp `browser` tool cannot spawn its bundled Chromium in the microVM
# (ENOEXEC), and distro chromium packages are snap stubs or lag behind.
# Playwright's Chromium is a real build for both arm64 and amd64, and
# agent-browser drives it through AGENT_BROWSER_EXECUTABLE_PATH.
RUN npm install -g agent-browser@0.45.1
RUN npx playwright@1.61.1 install chromium
# Playwright names the directory chrome-linux or chrome-linux64 depending on
# arch and release; resolve whichever exists, and fail if none does.
USER root
RUN chrome="$(ls -d /home/agent/.cache/ms-playwright/chromium-*/chrome-linux*/chrome | head -1)" && \
    test -x "$chrome" && ln -sf "$chrome" /usr/local/bin/chromium
USER agent
ENV AGENT_BROWSER_EXECUTABLE_PATH=/usr/local/bin/chromium

# ── omp prebuilt binary ──────────────────────────────────────────────────────
# The `omp --version` smoke test leaves a root-free but half-initialised
# /home/agent/.omp behind; drop it so the image's ~/.omp is created cleanly
# (with the right owner) further down.
ARG OMP_VERSION
RUN ARCH="$(uname -m)" && \
    case "$ARCH" in \
      aarch64|arm64) OMP_ARCH="arm64" ;; \
      x86_64|amd64)  OMP_ARCH="x64"   ;; \
      *) echo "unsupported arch: $ARCH" >&2; exit 1 ;; \
    esac && \
    curl -fsSL "https://github.com/can1357/oh-my-pi/releases/download/v${OMP_VERSION}/omp-linux-${OMP_ARCH}" \
      -o /home/agent/.local/bin/omp && \
    chmod +x /home/agent/.local/bin/omp && \
    omp --version && \
    rm -rf /home/agent/.omp

# ── Entrypoint ───────────────────────────────────────────────────────────────
USER root
COPY omp-init.sh /usr/local/bin/omp-init.sh
RUN chmod +x /usr/local/bin/omp-init.sh
# Mixins drop extension files here; omp-init.sh loads whatever it finds. Mode
# is explicit (not left to umask) because a mixin merging its own directory
# entry at this same path can otherwise reset it to root-only.
RUN mkdir -p /opt/omp-sbx/extensions && chmod -R 0755 /opt/omp-sbx && chown -R agent:agent /opt/omp-sbx

# Own the config dir's parents *before* sbx mounts inside them. The kit's
# agent-skills@1 capability mounts the shared skills store at
# ~/.omp/agent/skills, and sbx creates the parent directories for that mount as
# root - which left omp unable to mkdir ~/.omp/natives and fail at startup with
# "Failed to load pi_natives native addon for linux-arm64". Creating them here,
# as agent, is what keeps omp able to write its own config.
RUN mkdir -p /home/agent/.omp/agent/skills /home/agent/.omp/natives && \
    chown -R agent:agent /home/agent/.omp && chmod 0755 /home/agent/.omp
USER agent

# ── Environment ───────────────────────────────────────────────────────────────
ENV PI_CONFIG_DIR=.omp \
    HOME=/home/agent \
    # Keep validation on: sbx puts its proxy CA in the OS trust store.
    AGENT_BROWSER_IGNORE_HTTPS_ERRORS=false

# Not /home/agent/workspace: the workspace lands at its own host-mirrored
# path, not at WORKDIR, and omp-init.sh symlinks it into place. An OCI exec
# against a moving WORKDIR fails, so this stays a stable path.
WORKDIR /home/agent

ENTRYPOINT ["omp-init.sh"]
