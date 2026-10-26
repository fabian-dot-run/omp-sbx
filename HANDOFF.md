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

1. **Does the MCP gateway forward custom headers?** `sbx mcp add` registered
   `goversbx-network` with `X-Goversbx-Sandbox-Name: <placeholder>` and create
   accepted `--static-mcp`, but the placeholder→token substitution reaching the
   goversbx daemon is **unverified**. This decides whether `goversbx-omp` can
   be deleted outright, which would moot spec 0002's v3 port.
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
