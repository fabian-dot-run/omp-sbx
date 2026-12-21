#!/usr/bin/env bash
# omp-init.sh - the image entrypoint: finish setup, then exec omp.
#
# sbx@1 hands the host this command to run the agent with, rather than running
# it as the container's own PID 1 - so this executes once per agent launch.
#
# There is no host config mount: each sandbox owns its own ~/.omp, seeded from
# this image and disposable with the sandbox. Defaults live in the image, not
# in a shared host directory.
set -euo pipefail

# ── Workspace symlink ────────────────────────────────────────────────────────
# sbx mounts the workspace at its own host path (e.g. /tmp/demoproj) and
# exports that path as WORKSPACE_DIR (sbx v0.56+). Present it at a stable path
# so this entrypoint does not depend on where the workspace landed.
WS="${WORKSPACE_DIR:-}"
if [ -n "${WS:-}" ] && [ "$WS" != "/home/agent/workspace" ]; then
  rm -rf /home/agent/workspace
  ln -sfn "$WS" /home/agent/workspace
fi

OMP_ARGS=()

# ── MCP gateway ──────────────────────────────────────────────────────────────
# sbx gives every sandbox an MCP gateway (see `sbx mcp add` + `--static-mcp`).
# omp is not one of the agents sbx wires up natively, so point it at the
# gateway through a plugin root. The URL only resolves inside the sandbox,
# which is exactly why it is written here rather than in a config file.
if [ -n "${MCP_GATEWAY_URL:-}" ]; then
  MCP_PLUGIN_DIR="$HOME/.cache/omp-sbx/plugins/sbx"
  mkdir -p "$MCP_PLUGIN_DIR"
  printf '{"name":"sbx","version":"local"}\n' >"$MCP_PLUGIN_DIR/plugin.json"
  printf '{"mcpServers":{"gateway":{"type":"http","url":"%s"}}}\n' "$MCP_GATEWAY_URL" \
    >"$MCP_PLUGIN_DIR/.mcp.json"
  OMP_ARGS+=(--plugin-dir "$MCP_PLUGIN_DIR")
fi

# ── Mixin extensions ─────────────────────────────────────────────────────────
# A mixin that wants an omp extension drops a .ts file at this path via its
# own overlay layers - the workload doesn't need to know what mixins exist.
# A v1/v2 kit cannot join this composition at all: sbx v0.51+ refuses mixed
# kit formats.
for ext in /opt/omp-sbx/extensions/*.ts; do
  [ -f "$ext" ] && OMP_ARGS+=(--extension "$ext")
done

# `sbx run --workdir` starts the agent in a subdirectory of the workspace;
# keep that. Only move when launched outside the workspace (e.g. WORKDIR).
case "$PWD" in
  "${WS:-/home/agent/workspace}" | "${WS:-/home/agent/workspace}"/* | /home/agent/workspace | /home/agent/workspace/*) ;;
  *) cd /home/agent/workspace ;;
esac
exec omp "${OMP_ARGS[@]}" "$@"
