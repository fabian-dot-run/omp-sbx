## Sandbox environment

You are running inside a Docker sbx sandbox (microVM). Your configs (`~/.omp`)
are bind-mounted from the host — agent.db, managed-skills, memories, and
sessions persist across sandbox restarts.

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
