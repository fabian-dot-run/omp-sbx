## Sandbox environment

You are running inside a Docker sbx sandbox (microVM). `~/.omp` is local to
this sandbox: config, sessions and memories survive `sbx stop`/`start` but are
deleted with `sbx rm`. Nothing from the host's `~/.omp` is shared.
`~/.omp/agent/skills` is the host's shared sbx skills store, mounted
read-only; add sandbox-only skills beside it, not inside it.

GitHub authentication is proxy-managed: `gh` CLI commands work directly, and
`git push` over HTTPS uses the same credential (no separate token or SSH setup
needed). If `gh auth status` reports no token, the host has not registered the
`github` secret — nothing to fix from inside this sandbox.

`sudo` is passwordless; use it for system package installs.

The omp `browser` tool (Puppeteer/Chromium) cannot spawn inside this microVM
(ENOEXEC on the bundled chrome-linux64 binary). For browser automation use the
installed `agent-browser` CLI instead (`agent-browser open <url>`, then
`snapshot`, `click @eN`, `screenshot`, etc.). It uses a real Chromium
installed via Playwright (`AGENT_BROWSER_EXECUTABLE_PATH=/usr/local/bin/chromium`).
The sbx TLS proxy intercepts HTTPS. The proxy CA is injected into the
container trust store at runtime by sbx, so `agent-browser` validates
certificates normally — no cert-error bypass needed. For fetching static web content
(articles, docs, JSON, PDFs) prefer the `read` tool on a URL — no browser needed.
