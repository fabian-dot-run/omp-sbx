# Spec 0001 (draft): reduce omp-sbx to a minimum on native sbx primitives

Status: **draft — needs acceptance before any code is deleted**
Measured on: `sbx v0.49.2` (host), 2026-10-25

## Why

Today the repo is 2 399 lines whose centre of gravity is a **shared host
`~/.omp` mounted into every sandbox**. That single decision is what the
launcher exists to defend, and it is the source of most of the machinery:

| File | Lines | Exists mainly to |
|---|---|---|
| `omp-sbx` | 518 | create/name/mount the shared config, guard kit forms |
| `sbx-preflight.sh` | 417 | drift + stale-sandbox recovery around that mount |
| `omp-sbx-mcp-import` | 287 | get MCP servers into the shared config |
| `test-kit.sh` | 545 | test all of the above |
| `omp-sbxenv` | 99 | hand-rolled per-project config layering |
| `kits/omp/omp-init.sh` | 78 | symlink the mount into place at start |

We want the opposite shape: **start a new sandbox in a project fast from a
default set, let each project diverge on its own, and occasionally promote a
recurring setting into the default set.** Central use of OMP config is out of
scope.

## What was verified on this host (not read from docs)

| # | Claim | Result |
|---|---|---|
| 1 | `~/.sbxenv.yaml` merges **beneath** `<project>/sbxenv.yaml` | **TRUE** — plan reported `Files:` both, and both `env` keys present |
| 2 | user-level file rejects `name:` | **TRUE** — error states it "is merged beneath every project" |
| 3 | native naming without `--name` | **TRUE** — `sbx create <kit> <ws>` → `omp-<basename>`, agent taken from the kit |
| 4 | `com.docker.sandbox/agent-skills@1` + `config.path` | **TRUE** — native skills store mounted `virtiofs ro` at `/home/agent/.omp/agent/skills`, store contents visible |
| 5 | `sbx mcp add --url --header` registers host-side | **TRUE** — `goversbx-network` registered, consumed by `--static-mcp` |
| 6 | **blocker B** (kit staging `files/home/.omp/**` + host mount) | **GONE without the mount** — v2 kit staged `SKILL.md` fine, `~/.omp` not a mount |
| 7 | **blocker A** (v2 kit wipes v3 mixin image content) | **STILL BROKEN on 0.49.2** — `/opt/omp-sbx/extensions/omlx-provider.ts` missing, v2 file survived |
| 8 | `omp` is a built-in agent | **FALSE** — the workload kit stays |
| 9 | `sbx template save` local | exists, needs `--force` when non-tty; `--description`/`--capture-mode` are cloud-only |

Note: the earlier blocker-A evidence was recorded as "0.49.1". The host is
`v0.49.2` and it reproduces there, so it is current, not stale.

## Target model

Three layers, all native:

1. **Defaults** — the workload kit image (`kits/omp`): omp binary, baked
   default `config.yaml`, model/provider wiring, `context.md`.
2. **Per-project** — `<project>/sbxenv.yaml` (kit ref, `--kit-arg`s, env,
   network) + whatever the user then changes *inside* that sandbox.
3. **Promotion** — when the same setting recurs across projects, it moves:
   small scalar → `~/.sbxenv.yaml`; structural → `kits/omp`; a fully tuned
   sandbox → `sbx template save` as the new base.

The host `~/.omp` is **not mounted**. Each sandbox owns its own `~/.omp`;
it survives stop/start, and is disposable on `rm`. Defaults come from the
image, not from a live shared directory.

## Cut list (pending acceptance)

| Action | Target | Reason |
|---|---|---|
| delete | `omp-sbxenv` (99) | native `sbx env` + `~/.sbxenv.yaml` base does this, verified #1 |
| delete | `omp-sbx-mcp-import` (287) | `sbx mcp add` + `--static-mcp`, verified #5 |
| delete | `omp-init.sh` symlink dance (78) | no mount to link, verified #6 |
| delete | `sandbox_name_for` + `.env` parsing + `--kit` plumbing in `omp-sbx` | native naming, verified #3 |
| delete | `mount-shadow` detector + refusal + its ~8 tests | the collision it guards cannot occur, verified #6 |
| shrink | `sbx-preflight.sh` 417 → ~60 | drift recovery was mount/cache defence |
| shrink | `omp-sbx` 518 → thin wrapper over `sbx env run` | most logic is native now |
| keep | **`v2-wipes-v3` warning** | still broken, verified #7 |
| keep | `kits/omp` + `kits/omlx-mixin` | `omp` is not built in, verified #8 |

Approximate result: **~2 400 → ~600 lines**, and the kit becomes the only
place defaults live.

## The three daily workflows

```sh
# new sandbox in a project, from defaults
sbx env run .                       # reads ./sbxenv.yaml beneath ~/.sbxenv.yaml

# this project diverges — edit the project file, or just work in the sandbox
$EDITOR sbxenv.yaml && sbx env apply .

# it keeps recurring across projects → promote
$EDITOR ~/.sbxenv.yaml            # scalar defaults
sbx template save <name> omp-default:v2 --force   # or freeze a tuned sandbox
```

Skills are `sbx skills add/import/update` into the native store, mounted
read-only by `agent-skills@1` — no kit `files/`, no startup copy.

## Open questions

1. **Delete the launcher, or keep a ~40-line wrapper?** Native `sbx env run .`
   appears to cover it; a wrapper only buys muscle memory.
2. **`--static-mcp` for goversbx**: registered fine host-side, but does the
   gateway forward the `X-Goversbx-Sandbox-Name` placeholder, and does omp
   pick the gateway up? Unverified — decides whether `goversbx-omp` can be
   deleted outright (and spec 0002 with it).
3. **Spec 0002 survives only for blocker A.** If goversbx's skill and MCP
   server both move to native store + static MCP, the v3 port is moot.
4. **Sessions/credentials**: per-sandbox `~/.omp` means re-auth per sandbox
   unless `sbx secret` / `credential@1` wires the key. Which do you want?
5. **CA refresh (v0.49.2)**: eMudhra CA compromise means existing sandboxes
   carry stale trust anchors — recreate with `--pull always`. Fold into the
   migration step?

## Blocked housekeeping

`mcpprobe`, `mcpprobe2`, `skprobe`, `omp-tmp.*` are undeletable —
`delete runtime: ... context canceled`, and they report 19–20 h age seconds
after creation, i.e. **the sandbox VM clock is skewed**, which is also the
likely cause of the canceled create/exec streams. Fix is `sbx daemon restart`,
which stops your running `claude-goversbx` and `claude-lazyverein`.
`sbx reset` would nuke everything — do not want.
