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

- sbx v0.56+ (`sbx version`) with virtualization working — Apple Virtualization
  on macOS, KVM on Linux.
- `sbx login`, and a policy that lets the hosts you need through:
  `sbx policy set-default balanced`.

## Install

Nothing to install: `sbx` builds the kit straight from this repository.

```sh
OMP_KIT='git+https://github.com/fabian-dot-run/omp-sbx.git#ref=v0.1.0&dir=kits/omp'
OMLX_KIT='git+https://github.com/fabian-dot-run/omp-sbx.git#ref=v0.1.0&dir=kits/omlx-mixin'
```

`ref` pins a release tag (or a commit). The first create builds the image
locally and takes a few minutes; later creates reuse it.

## Usage

```sh
cd ~/code/my-project
sbx create "$OMP_KIT" "$PWD"   # -> sandbox named omp-my-project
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
kits:
  - git+https://github.com/fabian-dot-run/omp-sbx.git#ref=v0.1.0&dir=kits/omp
  # uncomment to make oMLX the default in every new env on this machine
  # - git+https://github.com/fabian-dot-run/omp-sbx.git#ref=v0.1.0&dir=kits/omlx-mixin
```

```sh
# ./sbxenv.yaml — this project; the mixin entry is what turns oMLX on
schemaVersion: "1"
name: omp-my-project
kits:
  - git+https://github.com/fabian-dot-run/omp-sbx.git#ref=v0.1.0&dir=kits/omp
  - git+https://github.com/fabian-dot-run/omp-sbx.git#ref=v0.1.0&dir=kits/omlx-mixin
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
sbx create --static-mcp my-server "$OMP_KIT" "$PWD"
```

omp is not one of the agents sbx wires up natively, so `omp-init.sh` points it
at the sandbox's `MCP_GATEWAY_URL` through a generated plugin root. The gateway
URL only resolves inside the sandbox, which is why that wiring lives in the
entrypoint and not in a config file.

### Local models on the host (oMLX, macOS)

The mixin is the switch: configured → the `omlx` provider is there; not
configured → it isn't. No env variable gates it — `OMP_SBX_OMLX` died with the
launcher.

Per project, declare it in `./sbxenv.yaml` (example above):

```sh
sbx env apply . && sbx env run .
```

Or attach it at create time:

```sh
sbx create --kit "$OMLX_KIT" --kit-arg omlx-mixin.port=8000 "$OMP_KIT" "$PWD"
```

The mixin stages `/opt/omp-sbx/extensions/omlx-provider.ts`, which the
entrypoint picks up as `--extension` without the workload knowing any mixin
exists. The port arrives as `OMP_SBX_OMLX_PORT` from the mixin's `port` arg —
plumbing between mixin and extension, not a switch you touch.

If oMLX has an API key (`sbx secret set omlx`): since sbx v0.55, host
credentials are only injected into HTTPS requests, and oMLX is plain HTTP on
the host. Allow plaintext injection for loopback targets once:

```sh
sbx settings set secret.allowPlaintextHTTP localhost
```

### Credentials

Stored once on the host, injected by the sbx proxy — the real values never
enter the sandbox:

```sh
sbx secret set github --command 'gh auth token'   # gh + git push over HTTPS
sbx secret set anthropic                           # ANTHROPIC_API_KEY for omp
sbx secret set openai                              # OPENAI_API_KEY for omp
```

All three are optional. Without a provider key, log in from inside omp; that
login lives in the sandbox's own `~/.omp`. OpenRouter has no built-in sbx
service — register it with `sbx secret set-custom`. The image sets the `gh`
credential helper system-wide.

### Prebuilt images

Every release tag also publishes signed multi-arch images, which skip the
local build:

```sh
sbx create ghcr.io/fabian-dot-run/omp-sbx/omp:v0.1.0 "$PWD"
```

The mixin is `ghcr.io/fabian-dot-run/omp-sbx/omlx-mixin:<tag>`. Verify with
`cosign verify --certificate-identity-regexp 'https://github.com/fabian-dot-run/omp-sbx/' --certificate-oidc-issuer https://token.actions.githubusercontent.com <image>`.

## Known limitations

**v1/v2 kits cannot join a v3 composition.** sbx v0.51+ refuses to mix kit
formats, and v0.57 deprecates v1/v2. (On v0.49 a v2 kit was accepted but
silently wiped every v3 mixin's image content.) Both kits here are v3, and
`test-kit.sh` fails the build if either regresses to v2.

The other historical blocker — a kit staging `files/home/.omp/**` colliding
with a host-mounted `~/.omp` — **does not apply here**, because nothing mounts
the host `~/.omp`. Verified: a v2 kit's `files/home/.omp/**` stages cleanly
when the config dir is sandbox-local.

## Development

From a clone, use the kit directories directly instead of the Git references:

```sh
./build.sh                       # pin the omp version into the kit, smoke-test the build
OMP_VERSION=latest ./build.sh   # newest release, with a release-cooldown check
sbx create ./kits/omp "$PWD"
```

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

## License

[MIT](LICENSE)
