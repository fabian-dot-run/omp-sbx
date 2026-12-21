# HANDOFF

## State

**The launcher is gone.** `omp-sbx`, `omp-sbxenv`, `omp-sbx-mcp-import` and
`sbx-preflight.sh` are deleted (~1 330 lines), along with `kits/omp/.sbxenv.yaml`
(the `omp-sbxenv` template). What remains is the kit and its tests.

Reason: the launcher existed to defend a **shared host `~/.omp` mounted into
every sandbox**. That mount was out of scope per the owner, and removing it
removed the reason for most of the code — and one of the two blockers.

## Verified on this host (sbx v0.49.2), not read from release notes

| Finding | Evidence |
|---|---|
| `~/.sbxenv.yaml` merges beneath `./sbxenv.yaml` | `sbx env plan` listed `Files:` both, and both `env` keys |
| home file must not carry `name:` | rejected: *"merged beneath every project"* |
| naming is native | `sbx create kits/omp <ws>` → `omp-<basename>` |
| skills store mounts at omp's path | `agent-skills@1` + `config.path` → `virtiofs ro` at `/home/agent/.omp/agent/skills`, store contents visible |
| `sbx mcp add --url --header` works | `goversbx-network` registered; consumed via `--static-mcp` |
| **blocker B was self-inflicted** | v2 kit `files/home/.omp/**` stages fine with no host mount; `/proc/mounts` clean |
| **blocker A still open** | v2 kit attached → `/opt/omp-sbx/extensions/omlx-provider.ts` missing, v2 file survived |
| workspace is the only **rw** host mount | `host /tmp/demoproj virtiofs rw` vs skills `ro` — the entrypoint now uses `rw` to find it, instead of pattern-matching `/.omp` |
| `omp` is not a built-in agent | agents: claude, codex, copilot, cursor, devin, docker-agent, droid, gemini, kiro, opencode, shell |

Earlier notes recorded blocker A on 0.49.1; the host was on **0.49.2** and it
reproduces there. Not stale.

**sbx v0.51+ changed blocker A:** mixing v1/v2 and v3 kits is now refused
outright (and v1/v2 are deprecated in v0.57), so a v2 kit can no longer wipe
mixin content — it cannot join at all.

**sbx v0.56/v0.57 alignment:** `omp-init.sh` uses `$WORKSPACE_DIR` (set by
sbx v0.56+) instead of parsing `/proc/mounts`, and no longer overrides
`sbx run --workdir`. Base image `docker/sandbox-templates:shell-nightly` is
still open: sbx v0.51 stopped refreshing `:shell`; candidates are
`docker.io/sbx/shell-image` (Debian 13) or `dhi.io/sbx-templates:shell`.

## Changes since the launcher was removed

- `kits/omp/omp.yaml` — added `com.docker.sandbox/agent-skills@1` at
  `/home/agent/.omp/agent/skills`.
- `kits/omp/omp-init.sh` — dropped the `~/.omp` host-mount symlink section;
  workspace now located by the `rw` virtiofs mount, not by `/.omp` matching.
  Kept: MCP gateway plugin wiring, `/opt/omp-sbx/extensions/*.ts` → `--extension`.
- `build.sh` — no longer sources `sbx-preflight.sh`; inline sbx-presence pointer
  instead of the old 100-line OS auto-installer.
- `test-kit.sh` — rewritten: 6 static guards + real-sandbox checks. Static
  guards verified to *fire* against synthetic violations (a v2 kit, a
  `MOUNTS=("$HOME/.omp")` line), so they are not vacuous.

## Next slice (unstarted)

**Bake defaults into the image.** `omp.dockerfile` sets `PI_CONFIG_DIR=.omp`
but writes **no** config — a new sandbox currently falls back to omp's own
first-run setup. "Start fast with a default config" needs a `config.yaml`
staged in the image at `/home/agent/.omp/`, which is also where "promote a
recurring setting" lands. See `docs/specs/0001-minimal-native-scope/epic.md`.

## Open questions

1. ~~**Does the MCP gateway forward custom headers?**~~ Moot since sbx v0.56:
   `sbx mcp add --sandbox-identity-headers` makes the gateway send
   `X-SBX-Sandbox-ID` / `X-SBX-Sandbox-Name` natively. goversbx should key on
   those instead of the `X-Goversbx-Sandbox-Name` placeholder.
2. **Credentials per sandbox**: with no shared `~/.omp`, each sandbox re-auths
   unless `sbx secret` / `credential@1` wires the provider key. Only `github`
   is wired today.
3. **CA refresh**: v0.49.2 fixed an eMudhra CA compromise — existing sandboxes
   carry stale trust anchors; recreate with `--pull always`.

## Housekeeping done

Wedged sandboxd (`delete runtime: context canceled`, sandboxes reporting 19–20 h
age seconds after creation — skewed VM clock) fixed via `sbx daemon restart`,
owner-approved. All probe sandboxes removed; host `~/.sbxenv.yaml` used only
during probing and deleted again.
