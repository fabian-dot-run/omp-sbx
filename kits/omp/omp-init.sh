#!/usr/bin/env bash
# omp-init.sh - the image entrypoint: finish setup, then exec omp.
#
# sbx@1 hands the host this command to run the agent with, rather than
# running it as the container's own PID 1 - so this executes once per agent
# launch, not once per sandbox boot. Each mounted workspace lands at its own
# absolute host-mirrored path (e.g. /Users/ww/project, /Users/ww/.omp), never
# at a path of this image's choosing, so everything below is symlinks into
# place rather than relying on a fixed mount location.
set -euo pipefail

# Every "host"-sourced virtiofs mount, in the order they were passed to
# `sbx create`/`sbx run` - the workspace is always first, config/extra mounts
# follow.
mapfile -t HOST_MOUNTS < <(awk '$1 == "host" && $3 == "virtiofs" {print $2}' /proc/mounts)

# ── Workspace symlink ────────────────────────────────────────────────────────
# The primary workspace is the first host mount that isn't the ~/.omp config
# mount (matching ~/.omp's own distinguishing grep below).
WS_HOST=""
for m in "${HOST_MOUNTS[@]+"${HOST_MOUNTS[@]}"}"; do
  case "$m" in
    */.omp) ;;
    *) WS_HOST="$m"; break ;;
  esac
done
if [ -n "$WS_HOST" ] && [ "$WS_HOST" != "/home/agent/workspace" ]; then
  rm -rf /home/agent/workspace
  ln -sfn "$WS_HOST" /home/agent/workspace
fi

# ── Host config mount symlink ────────────────────────────────────────────────
# ~/.omp is passed as an extra workspace argument, so it lands at its own
# absolute host path (e.g. /Users/ww/.omp) and ~/.omp has to point at it.
#
# Both flags matter. Replace a real directory rather than symlinking into it:
# plain `ln -s` onto an existing directory nests the link (~/.omp/.omp) and omp
# then reads an empty local config, re-running first-time setup. -n covers the
# same hazard on a second launch, where ~/.omp is already the symlink: without
# it ln follows the link and writes the nested one into the host config dir.
OMP_HOST="$(printf '%s\n' "${HOST_MOUNTS[@]+"${HOST_MOUNTS[@]}"}" | grep '/\.omp$' | head -1 || true)"
if [ -n "$OMP_HOST" ] && [ "$OMP_HOST" != "$HOME/.omp" ]; then
  if [ -e "$HOME/.omp" ] && [ ! -L "$HOME/.omp" ]; then
    rm -rf "$HOME/.omp"
  fi
  ln -sfn "$OMP_HOST" "$HOME/.omp"
  # A .omp inside the config dir can only be that self-reference, and it makes
  # a config lookup ambiguous.
  if [ -L "$OMP_HOST/.omp" ]; then
    rm -f "$OMP_HOST/.omp"
  fi
fi

# ── MCP gateway ──────────────────────────────────────────────────────────────
# Every sandbox gets an MCP gateway from sbx itself. omp isn't one of the
# agents sbx wires up natively, so when a gateway is present, point omp at it
# through a plugin root rather than an mcp.json: every config dir omp looks in
# for mcp.json is a host mount here, and a URL written there would resolve
# only inside a sandbox.
OMP_ARGS=()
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
for ext in /opt/omp-sbx/extensions/*.ts; do
  [ -f "$ext" ] && OMP_ARGS+=(--extension "$ext")
done

cd /home/agent/workspace
exec omp "${OMP_ARGS[@]}" "$@"
