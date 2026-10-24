<p align="center">
  <img width="250" alt="Image" src="https://github.com/user-attachments/assets/c91d67e4-c6a6-46c0-a7dd-4f682cc67193" />
</p>

# omp-sbx Oh My Pi Sandbox

Run the [omp coding agent](https://omp.sh) (oh-my-pi) inside a [Docker sbx](https://docs.docker.com/ai/sandboxes/) sandbox with host configs shared.

## What it does

- Launches omp inside a Docker sbx microVM — sbx handles all security (non-root user, network policies, secret proxy, resource limits)
- Bind-mounts your `~/.omp` (agent.db, managed-skills, memories, sessions) so state persists across sandbox restarts
- Sandboxes are per-directory: running from the same cwd reconnects to the same sandbox
- Recovers automatically after a force-quit: if the sandbox is left stopped (or its agent wedged), the launcher re-attaches, then stops+restarts, and as a last resort recreates the sandbox — your omp session resumes from the shared `~/.omp` either way
- `--new` flag forces a fresh sandbox

## Prerequisites

```bash
brew install docker/tap/sbx
sbx login
sbx policy set-default balanced
```

This repo uses [v3 kits](https://docs.docker.com/ai/sandboxes/customize/use-kits/), which need **sbx v0.45 or newer**. Check with `sbx --version`.

## Install

```bash
git clone https://github.com/mikeatlas/omp-sbx.git ~/src/github.com/mikeatlas/omp-sbx
cd ~/src/github.com/mikeatlas/omp-sbx

# Resolve the omp version baked into the kit and smoke-test it
./build.sh

# Symlink the launcher onto your PATH
ln -sf "$PWD/omp-sbx" ~/.local/bin/omp-sbx

# Alias omp to always use the sandbox (in ~/.zshrc or ~/.bashrc)
echo "alias omp='omp-sbx'" >> ~/.zshrc
```

## Usage

```bash
omp                    # interactive TUI (cwd = workspace, ~/.omp shared)
omp --new              # destroy + create fresh sandbox
omp --yes              # skip the pre-launch "press any key" pause
omp --dry-run          # print the sbx command it would run, touch nothing
omp --kit ./mixin     # attach another mixin kit for this run (repeatable)
omp --kit-arg k.v=1  # a value for a kit's own argument (repeatable)
omp --version          # passthrough flags to omp
omp "fix the bug"      # one-shot prompt
```

## How it works

| Component | File | Purpose |
|---|---|---|
| Workload kit | `kits/omp/omp.yaml` + `omp.dockerfile` | v3 kit: the omp binary, dev tools, network policy, GitHub credential, agent instructions |
| Entrypoint | `kits/omp/omp-init.sh` | Finishes `~/.omp` symlinking, wires the MCP gateway, loads any mixin extensions, execs omp |
| Env (experimental) | `kits/omp/.sbxenv.yaml` + `omp-sbxenv` | Declarative alternative launcher for scripted/CI use — see [Scripted / CI use](#scripted--ci-use-experimental) |
| Launcher | `omp-sbx` | Wrapper handling banner, sandbox lifecycle, resume vs new |
| Kit helpers | `sbx-preflight.sh` | Sandbox naming, stale-kit detection, reading the kits sbx recorded |
| MCP import | `omp-sbx-mcp-import` | Registers Claude Code's MCP servers with sbx - see [MCP servers](#mcp-servers-from-claude-code) |
| MCP gateway | `kits/omp/omp-init.sh` | Always-on wiring that connects omp to the sandbox's MCP gateway |
| Browser CLI | `kits/omp/omp.dockerfile` | Installs `agent-browser` (replaces Puppeteer, which can't spawn in sbx) |
| oMLX mixin | `kits/omlx-mixin/` | Opt-in v3 mixin kit for the host's local MLX models - see [Local models (oMLX)](#local-models-on-the-host-omlx) |
| Extra kits | `OMP_SBX_EXTRA_KITS` in `.env` | Any other mixin kit on top of this workload - see [Extra kits](#extra-kits-omp_sbx_extra_kits) |

### Config sharing

`~/.omp` is passed as an extra workspace argument, so it lands at its own host
path inside the container (e.g. `/Users/<user>/.omp`). The entrypoint
symlinks this to `/home/agent/.omp` so omp's `PI_CONFIG_DIR=.omp` resolves
correctly.

The project workspace itself needs no such symlink: the kit declares
[`sbx@1`](https://github.com/docker/sandbox-kit-spec/blob/main/docs/spec/capabilities/com.docker.sandbox/sbx@1.md),
so sbx mounts it directly at the image's `WORKDIR` (`/home/agent/workspace`).

### GitHub auth forwarding

The kit declares a [`credential@1`](https://github.com/docker/sandbox-kit-spec/blob/main/docs/spec/capabilities/com.docker.sandbox/credential@1.md)
for the `github` service, so `gh` commands and `git push` over HTTPS work
without a separate token or SSH setup. This is a **convenience**, not a
security boundary — sbx's microVM isolation is the real security control (see
[Security](#security)).

**How it works.** The credential populates `GH_TOKEN` inside the sandbox with
a proxy-managed sentinel. The kit's Dockerfile wires
`git config --system credential.https://github.com.helper '!gh auth git-credential'`,
so `git push` asks `gh` for credentials, which answers from `GH_TOKEN`; the
sbx proxy substitutes the real token only on requests to `github.com` and
`api.github.com`. The real token never enters the sandbox.

**What doesn't carry over.** Unlike mounting `~/.config/gh` directly, this
doesn't forward `gh` CLI extensions, aliases, or enterprise host entries from
your host — `gh auth status` inside the sandbox won't show a populated
account, only that `GH_TOKEN` is present. Auth for `gh` API calls and
`git push` works the same either way.

**Prerequisites.**

1. On the host: `gh auth login` (so `gh auth token` below has something to read).
2. Store the GitHub secret so the sbx proxy can substitute a real token: `sbx secret set github --command 'gh auth token'`. Without it, `gh` and `git push` fail with `401 Unauthorized` (the credential is optional, so the sandbox simply runs without `GH_TOKEN` set at all).
3. Approve the kit's credential request the first time you create a sandbox.

**Verifying.** Inside the sandbox:

```bash
git push            # uses the gh credential helper, no separate token needed
gh api user         # confirms GH_TOKEN authenticates
```

If these fail with `401`, ensure the GitHub secret is stored (`sbx secret ls`) and that you approved the credential prompt. Recreate the sandbox with `omp --new` if you approved it with the wrong account.

### MCP servers from Claude Code

```bash
omp-sbx-mcp-import --dry-run   # read ~/.claude.json, print the plan
omp-sbx-mcp-import --auth      # register, then authorize the remote ones
omp-sbx-mcp-import --load      # attach them to this directory's sandbox
```

sbx keeps its own MCP registry and serves it to a sandbox through a gateway.
`omp-sbx-mcp-import` copies the servers out of `~/.claude.json` (plus a project
`.mcp.json`, or any `--file`) into that registry. It is idempotent: a second run
reports what already exists and changes nothing.

**Why not just mount the Claude config.** Registering is a host-side act, and
that is the point. A local stdio server runs on the host, and a remote server's
OAuth flow opens a host browser - so the credential never enters the sandbox,
which has no keychain and no browser to offer.

Registering gets the servers into sbx's registry; attaching them to a running
sandbox gets the agent access to them:

```bash
omp-sbx-mcp-import --load
```

No restart needed, and a connected agent sees the new tools at once.

**What does not carry over.** `sbx mcp add` has no `--env`, so a server that
reads its config from the environment gets wrapped in `env VAR=value <command>`.
The values stay on the host, and the script prints them as `VAR=...` rather than
echoing a secret. A server whose own binary fails to start on the host fails
here too, and the attach step reports the reason.

#### Letting omp see it

Every sandbox now starts with an MCP gateway (sbx's own default). omp isn't
one of the agents sbx wires up natively, so `omp-init.sh` always connects it
when a gateway is present. The tools arrive named
`mcp__sbx_gateway_<tool>`, so `searxng_web_search` becomes
`mcp__sbx_gateway_searxng_web_search`. Check what's mounted with `/mcp` in a
session.

`omp-init.sh` writes the server definition into a `--plugin-dir` root under
`~/.cache` inside the sandbox, not an `mcp.json`. Every config dir omp looks in
for `mcp.json` is a host mount here, so writing one would leave a URL in the
shared host config that resolves only inside a sandbox.

### Local models on the host (oMLX)

Off by default. A project turns it on with one line in its `.env` — the same
toggle as before, now wired through attaching a mixin kit rather than an
in-image env check:

```bash
OMP_SBX_OMLX=1
OMP_SBX_OMLX_PORT=8000           # optional, oMLX's default
```

[oMLX](https://github.com/jundot/omlx) runs on the host, where the Apple
Silicon GPU is - the sandbox only talks to it. Start it there as usual
(`omlx start` or the menu bar app); it can keep its default `127.0.0.1` bind,
because the sbx proxy reaches the host's loopback for the sandbox.

If oMLX has an API key configured, store it once on the host instead of in
`.env`:

```bash
sbx secret set omlx
```

The `kits/omlx-mixin` kit declares a proxy-managed credential for it, injected
as a Bearer header into requests to `host.docker.internal` — the key never
enters the sandbox.

Inside the session the models show up under the `omlx` provider in `/model`
(selected as `omlx/<model-id>`). The list is
discovered from oMLX at every launch, so a model added to oMLX shows up the
next time omp starts; embedding, reranker and audio models are left out, and a
VLM is marked as taking images. A model alias set in oMLX is the id omp uses.

**Why a mixin and not `models.yml`.** omp's own docs suggest a
`models.yml` provider for oMLX, but `~/.omp` is the host's config dir, shared
with every sandbox. An entry pointing at `host.docker.internal` would sit in
the host config, where that name resolves to nothing. `kits/omlx-mixin`
instead ships a small `omp` extension (`omlx-provider.ts`) that registers the
provider at runtime, and attaching the mixin is itself the opt-in — no env
var gates it from inside the sandbox anymore.

**Network policy.** The mixin allows `host.docker.internal` outright, since
the proxy checks that traffic against the actual port oMLX is bound to on the
host. If you run oMLX on something other than its default port, set
`OMP_SBX_OMLX_PORT` as shown above.

Changing the `.env` takes effect on the next launch (it's read fresh by the
launcher each time, to decide whether to attach the mixin). Changing the
mixin itself needs `omp --new`.

### Extra kits (`OMP_SBX_EXTRA_KITS`)

The oMLX mixin is one instance of a general hook: any mixin kit can ride on top
of this workload kit. That matters because **sbx has no omp agent** — a mixin
written for omp otherwise has nothing to attach to. Declare it in the project's
`.env`, or pass it on the command line:

```bash
# .env — comma-separated, ~ is expanded, each entry becomes its own --kit
OMP_SBX_EXTRA_KITS=~/src/goversbx/sandbox-kit/kits/goversbx-omp
OMP_SBX_EXTRA_KIT_ARGS=goversbx-omp.daemonPort=9787
```

```bash
omp-sbx --kit ~/src/goversbx/sandbox-kit/kits/goversbx-omp   # same, this run only
omp-sbx --dry-run                                             # show the assembled command
```

- **A `--kit` on the command line adds to `.env` rather than replacing it.** Kit
  arguments resolve last-one-wins per name, so `--kit-arg` overrides the `.env`
  value for the same key.
- **Exported beats the file.** Both variables are read from the exported environment
  when they are set at all, so `OMP_SBX_EXTRA_KITS= omp-sbx` runs without the
  mixins the project declares. `OMP_SBX_OMLX` follows the same rule.
- **Local references are checked before anything gets created.** A path that does
  not exist, or a directory with no `spec.yaml`/`<name>.yaml`, fails there instead
  of inside a sbx error about reference formats. `git+https://…`, `oci://…` and
  `.zip` references go straight to sbx.
- **Mixins are fixed at create time.** sbx records the kit list and reads it back
  on re-attach, and `sbx kit add` refuses kits that ship files. When the requested
  set differs from what the sandbox recorded, the launcher prints what is missing or
  still attached and leaves the recreate to `omp --new` — rebuilding the container
  also throws away whatever the agent installed inside it, so that stays your call.
- **Duplicates are dropped:** naming a kit in `.env` and also passing `--kit` sends it
  once.
- **Kit *form* is checked too, because sbx 0.49 has two silent failure modes here.**
  Both are read off the descriptors before `sbx create`, so they name the kit instead of
  failing somewhere far away:
  - **Refused:** a kit that stages files into `~/.omp` — v2's `files/home/.omp/**`, or a
    v3 dockerfile `COPY` into `/home/agent/.omp`. This launcher mounts your real
    `~/.omp` into every sandbox, and such a kit then dies at create with
    `error: failed to run sandbox container` (verified on sbx 0.49.1 with a single
    `SKILL.md` in the kit). The fix belongs in that kit: stage outside `$HOME` — a v3
    kit staging to `/opt/…` and installing the payload at startup. Override with
    `OMP_SBX_ALLOW_HOME_OMP_KIT=1` if you know better.
  - **Warned:** a **v2** kit next to a **v3** mixin. sbx resets the composed image to
    the workload base, so the v3 mixin's files silently disappear while its network
    policy, env vars and startup hooks keep applying — the classic symptom is "the other
    kit's feature is just missing". sbx says it itself: *"mixin composition is accepted
    in the schema but not yet applied by the runtime."* The launcher attaches anyway
    (the fix is upstream, not yours to make), it just tells you which mixin loses its
    files.

  Practical consequence today: `goversbx-omp` is still a v2 kit, so until that port
  lands it is refused here — see `~/src/goversbx/docs/specs/0002-goversbx-omp-kit-v3/`.

### LSP servers

The template ships with language servers for Python (`pyright`), TypeScript/JavaScript (`typescript-language-server`), Bash (`bash-language-server`), and Go (`gopls`).

**Two-part setup, split by concern:**

| Part | Location | Rebuild needed? |
|---|---|---|
| Binary install | `kits/omp/omp.dockerfile` (the `LSP servers` section) | Yes — next `omp --new` |
| Server registration | `~/.omp/lsp.yml` on the host | No — live via `~/.omp` bind mount |

`lsp.yml` is bind-mounted into the sandbox, so editing it takes effect immediately on the next session. Adding or changing a *binary* requires a rebuild (sbx rebuilds the kit automatically the next time you `omp --new`).

#### Lazy loading

omp starts LSP servers **lazily**, keyed on `fileTypes` matching actual files in the open workspace. A server only activates for workspaces that contain a file whose extension matches one of its `fileTypes`. The message *“No language servers configured for this project”* (from `lsp status`) means **no file in the workspace matched** any server's `fileTypes` — not that the config is missing.

`rootMarkers` (`.git`, `go.mod`, `package.json`) set the project root but do **not** start a server by themselves; a matching file type is also required.

#### Adding a server

1. Install the binary in `kits/omp/omp.dockerfile` — append to the global `npm install` line for npm packages, or add a separate `RUN` step for non-npm servers (`go install`, `cargo install`, etc.).
2. Register the server in `~/.omp/lsp.yml`:
   ```yaml
     gopls:
       command: gopls
       args: ["serve"]
       fileTypes: [".go"]
       rootMarkers:
         - "go.mod"
         - ".git"
   ```
3. Start a fresh sandbox (`omp --new`) — v3 kits build on demand, so there's no separate build step.

### Browser automation (agent-browser)

The omp `browser` tool (Puppeteer/Chromium) **cannot spawn inside the sbx microVM** — the bundled `chrome-linux64` binary fails with `ENOEXEC`. The template instead ships [`agent-browser`](https://github.com/vercel-labs/agent-browser), a native Rust CLI, paired with a real Chromium installed via **Playwright** (which provides Linux ARM64 builds, unlike Chrome for Testing or Ubuntu's `chromium-browser` snap stub).

Re-checked against sbx release notes through v0.47.0 (2026-10-05): there's no
indication this was fixed upstream, so `agent-browser` stays.

```bash
agent-browser open https://example.com      # launch + navigate
agent-browser snapshot                       # accessibility tree with @eN refs
agent-browser click @e2                      # click by ref
agent-browser fill @e3 "text"                # fill input
agent-browser screenshot page.png            # capture
agent-browser close
```

The sbx TLS proxy intercepts HTTPS, and the proxy CA is injected into the
container trust store at runtime by sbx, so `agent-browser` validates
certificates normally — no cert-error bypass needed. For **static content**
(articles, docs, GitHub issues/PRs, JSON, PDFs) no browser is needed — the
omp `read` tool fetches clean text/markdown from a URL directly. Reach for
`agent-browser` only when JS execution or interaction is required.

Changing the `agent-browser` or Playwright Chromium version needs the next `omp --new`.

### Security

All security is handled by the sbx microVM — no manual `cap_drop`, `gosu`, `umask`, or read-only rootfs configuration needed:

| Control | sbx |
|---|---|
| Isolation | MicroVM with separate kernel |
| Non-root user | Built-in `agent` UID 1000 |
| Network | Policy-based allow-list |
| Secrets | Proxy injects keys (never enter sandbox) |
| Resource limits | `sbx run --memory --cpus` |

## Scripted / CI use (experimental)

`omp-sbxenv` is an alternative launcher built on Docker sbx's declarative
`.sbxenv.yaml` + `sbx env` commands (sbx v0.39+; Docker marks `sbx env`
experimental and subject to change). It fits headless automation better than
`omp-sbx`'s interactive create/pause/attach flow:

```bash
omp-sbxenv --version   # create (if needed) + run a one-shot command
omp-sbxenv --new        # remove + recreate the environment
```

Under the hood this templates `kits/omp/.sbxenv.yaml` with `${VAR}` values the
script exports (workspace path, kit path, sandbox name) and calls
`sbx env create` / `sbx env exec` / `sbx env rm` directly — no host-mounted
secret files, since `.sbxenv.yaml` (unlike the kit descriptor) expands `${VAR}`
placeholders for real.

**Known gaps vs `omp-sbx`:**
- No force-quit recovery cascade (re-attach → restart → recreate) — just
  create-or-reuse.
- No `~/.config/gh` forwarding (`omp-sbx` doesn't do this either anymore —
  see [GitHub auth forwarding](#github-auth-forwarding)).
- No mixins at all: `sbx env` has no `--kit` equivalent, so neither the oMLX mixin
  nor `OMP_SBX_EXTRA_KITS` applies. The launcher logs that when either is set
  rather than letting the declaration look like it took effect.
- Re-running `sbx env run` on an existing environment only re-applies
  env/MCP changes; other `.sbxenv.yaml` edits need `--new`.

For day-to-day interactive use, stick with `omp-sbx`.

## Testing the kit

```bash
./test-kit.sh                     # full smoke test, cleans up after itself
TEST_KEEP=1 ./test-kit.sh         # leave the test sandboxes running to poke at
TEST_SKIP_OMLX=1 ./test-kit.sh    # skip the oMLX mixin checks
```

Builds a throwaway workload sandbox (and a workload+oMLX-mixin one) against
scratch directories — never your real project or `~/.omp` — and checks that
omp runs, the GitHub credential and workspace mount are wired correctly, the
network policy actually allows/blocks what it should, and the mixin's
extension file and args land where expected. Every check runs independently
and the script reports all of them rather than stopping at the first
failure; a full log is written to a timestamped file under `$TMPDIR` and its
path is printed at the end. Needs a real `sbx` (v0.45+) with working
virtualization — it can't run inside a sandbox that has no hypervisor access
of its own.

## Rebuild after omp upgrade

```bash
cd ~/src/github.com/mikeatlas/omp-sbx
OMP_VERSION=latest ./build.sh
```

v3 kits build on demand the next time you run `omp --new` — `build.sh` just
resolves and pins the omp version (with the same release-cooldown safety
check as before) and smoke-tests that the kit still builds.
