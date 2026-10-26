# omp-sbx

Run [omp](https://omp.sh) (oh-my-pi) inside a [Docker sbx](https://github.com/docker/sbx)
sandbox. This repo is one workload **kit** plus the tests that keep it honest.

There is no launcher. `sbx` names the sandbox, layers the config and distributes
skills natively, and this repo's job is to make `omp` available as a kit so
`sbx` can do all of that around it.

## What it does

`kits/omp` is a sbx **kit v3** workload: it bakes omp, bun, uv, LSP servers,
`gh` and `agent-browser` into the sandbox image, wires omp to sbx's MCP gateway,
and mounts sbx's shared skills store read-only at omp's skills path.

## Prerequisites

- sbx v0.45+ (`sbx version`) with virtualization working — Apple Virtualization
  on macOS, KVM on Linux.
- `sbx login`, and a policy that lets the hosts you need through:
  `sbx policy set-default balanced`.

## Install

```sh
./build.sh                       # pin the omp version into the kit, smoke-test the build
OMP_VERSION=latest ./build.sh   # newest release, with a release-cooldown check
```

No PATH symlinks, no aliases: you call `sbx`.

## Usage

```sh
cd ~/code/my-project
sbx create ~/path/to/omp-sbx/kits/omp "$PWD"   # -> sandbox named omp-my-project
sbx shell omp-my-project
```

`sbx` derives the name from the kit (`omp`) and the workspace directory, so
`--name` is optional. `sbx run ...` does create-and-attach in one step.

### Defaults, then per-project divergence

Three layers, all native:

| Layer | Where | Promote into it when… |
|---|---|---|
| defaults | `kits/omp` image | the setting is structural (tools, deps, network allow-list) |
| your machine | `~/.sbxenv.yaml` | you've typed the same value into several projects |
| this project | `./sbxenv.yaml` | it belongs to this project only |

```sh
# ~/.sbxenv.yaml — user-level base, merged beneath every project file
schemaVersion: "1"
agent: omp
kit: /Users/you/path/to/omp-sbx/kits/omp
```

```sh
# ./sbxenv.yaml — this project
schemaVersion: "1"
name: omp-my-project
env:
  OMP_SBX_OMLX_PORT: "8000"
```

```sh
sbx env plan .    # shows both files and what would change
sbx env apply .
sbx env run .
```

Verified on this host: the home file is merged beneath the project file, and it
must **not** carry `name:` — `sbx` rejects it there, because it describes every
project rather than one.

Each sandbox owns its own `~/.omp`. It survives `stop`/`start` and disappears
with `rm`. **Nothing mounts the host `~/.omp`** — deliberately, see
[Known limitations](#known-limitations).

### Skills

Skills come from sbx's store, mounted read-only at `/home/agent/.omp/agent/skills`
via the kit's `agent-skills@1` capability. The kit ships no skills and copies
none at startup.

```sh
sbx skills add https://github.com/anthropics/skills --skill frontend-design
sbx skills import ./my-skills
sbx skills ls
```

Read-only means a sandbox can still add its own skills beside the shared set.
`--skills=off` opts out per sandbox.

### MCP servers

Register once on the host, attach at create:

```sh
sbx mcp add my-server --url http://127.0.0.1:8787/mcp --header "X-Foo: bar"
sbx create --static-mcp my-server ~/path/to/omp-sbx/kits/omp "$PWD"
```

omp is not one of the agents sbx wires up natively, so `omp-init.sh` points it
at the sandbox's `MCP_GATEWAY_URL` through a generated plugin root. The gateway
URL only resolves inside the sandbox, which is why that wiring lives in the
entrypoint and not in a config file.

### Local models on the host (oMLX)

```sh
sbx create --kit kits/omlx-mixin --kit-arg omlx-mixin.port=8000 \
           kits/omp "$PWD"
```

The mixin stages `/opt/omp-sbx/extensions/omlx-provider.ts`, which the
entrypoint picks up as `--extension` without the workload knowing any mixin
exists.

### GitHub auth

```sh
sbx secret set github --command 'gh auth token'
```

Injected as `GH_TOKEN` through the gateway for `api.github.com` / `github.com`;
the image sets the `gh` credential helper system-wide.

## Known limitations

**A v2 kit in the same composition wipes every v3 mixin's image content.**
Measured on sbx v0.49.2, not inferred: with a v2 kit attached,
`/opt/omp-sbx/extensions/omlx-provider.ts` is gone while the v2 kit's own
files land fine — `mixin composition is accepted in the schema but not yet
applied by the runtime`. Both kits here are therefore v3, and
`test-kit.sh` fails the build if either regresses to v2.

The other historical blocker — a kit staging `files/home/.omp/**` colliding
with a host-mounted `~/.omp` — **does not apply here**, because nothing mounts
the host `~/.omp`. Verified: a v2 kit's `files/home/.omp/**` stages cleanly
when the config dir is sandbox-local.

## Testing

```sh
./test-kit.sh                        # full: real sandboxes, several minutes
TEST_SKIP_SANDBOX=1 ./test-kit.sh  # static guards only, seconds
TEST_KEEP=1 ./test-kit.sh          # leave sandboxes up to inspect
```

Exit code is the number of failed checks; every check continues past a failure.

## Layout

```
kits/omp/            the workload kit (v3): descriptor, dockerfile, entrypoint, context
kits/omlx-mixin/   optional mixin: local oMLX provider as an omp extension
build.sh           pin the omp version + smoke-test the kit build
test-kit.sh        static guards and real-sandbox checks
docs/specs/        specs, in order of acceptance
```
