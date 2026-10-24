# Handoff (kurz) — extra kits + der v3-Port in goversbx

2026-10-24 · Detailversion mit Beweismatrix, Minimal-Repro und Verifikationsblock:
`~/IdeaProjects/goversbx/docs/handoff-goversbx-omp-v3.md` (Kurzversion dort:
`~/IdeaProjects/goversbx/docs/handoff.md`)

## Stand in diesem Repo (committed in bad3c39, Tests grün)

Extra-kits support im Launcher: `--kit` / `--kit-arg` (werden konsumiert und nicht an omp
durchgereicht), `OMP_SBX_EXTRA_KITS` + `OMP_SBX_EXTRA_KIT_ARGS` aus `.env` oder exportierter
Umgebung (exported schlägt Datei, exported-leer entfernt die deklarierten Mixins),
`~`-Expansion, Validierung lokaler Referenzen **vor** dem Create, Dupes collapse,
kit-args last-one-wins pro Name, Mixin-Drift-Warnung (`not attached` / `still attached` →
`omp-sbx --new`), `--dry-run` gibt die tatsächlich assembledete `sbx create` / `sbx run` aus.

| Datei | Was |
|---|---|
| `omp-sbx` | Flags, Settings, Validierung, Drift-Warnung, `--dry-run`, `CREATE_CMD` als gemeinsame Quelle, **Kit-Form-Check vor dem Create** (siehe unten) |
| `sbx-preflight.sh` | `normalize_kit_ref`, `recorded_kits` (JSON first, Table-Fallback), `list_contains`, `kit_mixin_drift`, `kit_descriptor_text`, `kit_schema_version`, `kit_ships_v2_home_path`, `kit_dockerfile_copies_into`, `kit_has_content`, `kit_composition_risks` |
| `omp-sbxenv` | Warnung, wenn ein Mixin deklariert ist — `sbx env` hat kein `--kit` |
| `test-kit.sh` | neue Sektion *launcher kit wiring* (ohne Sandbox) + `TEST_SKIP_SANDBOX=1` + 8 Checks für die Kit-Form-Blocker |
| `README.md` | neuer Abschnitt *Extra kits (`OMP_SBX_EXTRA_KITS`)*, Usage-Block, Komponenten-Tabelle, sbxenv-Gaps, die beiden Kit-Form-Grenzen |

`kits/omlx-mixin/` ist **unverändert (HEAD)** — sein Dockerfile-Staging funktioniert; die
Extension fehlt nur, wenn ein v2-Kit mit in der Komposition ist.

`TEST_SKIP_SANDBOX=1 ./test-kit.sh` → 32 passed, 0 failed (läuft auch unter bash 3.2, geprüft).

**Beide Blocker sind jetzt im Launcher abgefangen** (`kit_composition_risks`, statisch auf den
Deskriptoren, **vor** dem Create — beide sonst mitten in `sbx create` und ohne Namen):

- `mount-shadow` → **Abbruch**: ein Kit, das nach `files/home/.omp/**` (v2) oder per
  dockerfile-COPY nach `/home/agent/.omp` (v3) staged. Der Launcher mountet das echte
  `~/.omp` immer, also fräst es die Dateien zu — und create stirbt. Ausweg:
  `OMP_SBX_ALLOW_HOME_OMP_KIT=1`. Trifft heute `goversbx-omp` und `goversbx-claude` nicht,
  aber `goversbx-omp` (v2) **tatsächlich** — bis der Port aus Spec 0002 landet.
- `v2-wipes-v3` → **Warnung** (Anhängen bleibt erlaubt, die Behebung liegt nicht beim Launcher):
  ein v2-Kit neben einem v3-Mixin mit Inhalt; benennt das v3-Mixin, dessen Dateien fehlen.
  Der v2-Workload selbst ist nie Opfer (er *ist* die Base).

## Zwei bewiesene Blocker (E2e auf echtem sbx v0.49.1, signed-in)

- **A — ein v2-Kit fräst die Inhalte aller v3-Mixins weg.** `omp + omlx` →
  `/opt/omp-sbx/extensions/omlx-provider.ts` vorhanden; `omp + omlx + goversbx-omp (v2)` → weg,
  in beiden Reihenfolgen. Zwei v3-Mixins mit Inhalt komponieren sauber. Runtime-String im sbx:
  *"mixin composition is accepted in the schema but not yet applied by the runtime"*. Folge: der
  oMLX-Provider verschwindet still — Netzwerk, Env und Startup-Hooks greifen weiter.
- **B — `files/home/.omp/**` kollidiert mit dem Host-Mount.** `~/.omp` wird als extra Workspace
  gemountet; ein v2-Kit, das `files/home/.omp/agent/skills/…` shipped, bringt `sbx create` mit
  `error: failed to run sandbox container` zu Fall (Minimal-Repro mit genau einer Datei im
  Detail-Doc). `com.docker.sandbox/agent-skills@1` ist kein Ausweg — es mountet den
  Host-Skills-Store in den Sandbox.

## Entscheidung und nächster Schritt (passiert in `~/IdeaProjects/goversbx`)

**2026-10-24, später am Abend:** Spec ist geschrieben —
`~/IdeaProjects/goversbx/docs/specs/0002-goversbx-omp-kit-v3/` (`epic.md` + `slice-1.md`),
Status `draft`, wartet auf Abnahme (Repo-Regel: Spec wird vom User abgenommen, nicht vom Agenten).
Umgesetzt ist noch nichts. Fünf Punkte dort unter *Open questions* brauchen eine Antwort, zwei
davon betreffen dieses Repo direkt: ob `~/.omp` als Host-Mount die Skill-Installation
(dann zur Laufzeit) behalten darf, und ob `goversbx-omp` eine Versionsnummer im Deskriptor trägt.

Zwei Annahmen aus diesem Dokument sind durch Messung ersetzt (Details in `epic.md`, Evidence-Tabelle):

- Der Deskriptor heißt **`goversbx-omp.yaml`**, nicht `kit.yaml`. v3 erkennt ein Root-`*.yaml`
  mit `schemaVersion: "3"` unter jedem Namen; v2 verlangt zwingend `spec.yaml`/`spec.yml`
  (`error: artifact: spec.yaml (or spec.yml) is required`). Name = Dateistamm, deshalb bleibt
  `--kit-arg goversbx-omp.daemonPort=…` so, wie es heute schon funktioniert.
- `sbx kit validate --offline` **kann v3 nicht prüfen** (`kit … is a v3 source kit and this load
  path has no kit builder configured`). v3-Schema-Validierung läuft über das
  `sbx-kit-builder`-Sandbox-Image, das auf diesem Host noch nicht existiert — der erste
  `sbx kit validate` auf dem portierten Kit ist gleichzeitig der erste echte Schema-Check.

Option 1: `sandbox-kit/kits/goversbx-omp` auf `schemaVersion: "3"` portieren —
`goversbx-omp.yaml` + `goversbx-omp.dockerfile`, Payload nach `/opt/goversbx/` (außerhalb von
`$HOME` und außerhalb aller Pfade, die der omp-Workload selbst anlegt), Skill-Installation zur
Laufzeit durch `register-omp-mcp.sh`. Die anderen drei Kits bleiben v2 — und lösen dann weiterhin
Blocker A für eventuelle v3-Mixins aus, deshalb in einer Komposition nur `goversbx-omp` von uns
anhängen.

1. Spec unter `docs/specs/` — **erledigt** (`0002-goversbx-omp-kit-v3/`, vier Szenarien in S1–S4:
   Komposition mit v3-Content-Kit, `~/.omp` als Host-Mount, Skill + `mcp.json` im laufenden
   Sandbox, `sbx kit add` weiterhin verweigert)
2. Port: `goversbx-omp.yaml`, `goversbx-omp.dockerfile`, `.dockerignore`, `stage/opt/goversbx/…`
3. `sandbox-kit/build.gradle.kts`: `kitSkillDirs["goversbx-omp"]` → `stage/opt/goversbx/skills`
4. `scripts/e2e-omp.sh` Schritt 0/5 anpassen + Schritt, dass **beide** Dateien in einem Sandbox
   existieren (`/opt/goversbx/register-omp-mcp.sh`, `/opt/omp-sbx/extensions/omlx-provider.ts`)
5. AGENTS.md §"Sandbox kit", README, "Verification state", CHANGELOG, Version-Checkliste
   (sie nennt "vier `kits/*/spec.yaml`" — das omp-Kit hat dann keins)

## Neu seit der ersten Fassung: die beiden Blocker sind jetzt im Launcher abgefangen

`kit_composition_risks` in `sbx-preflight.sh` liest die Deskriptoren der lokalen
Kit-Referenzen und läuft im Launcher **vor** dem Create — beide Blocker scheitern sonst
mitten in `sbx create` und nennen dort nichts:

- **`mount-shadow` → Abbruch (rc=1).** Ein Kit, das nach `files/home/.omp/**` (v2-Kanal)
  oder per dockerfile-`COPY` nach `/home/agent/.omp` (v3-Kanal) staged. Diesen Launcher
  mountet das echte `~/.omp` in *jeden* Sandbox, also kollidiert es — und create stirbt
  mit `failed to run sandbox container`. Die Meldung nennt das Kit, den Pfad und den Fix
  (außerhalb von `$HOME` stageln, z. B. `/opt/…` + Skill zur Laufzeit installieren).
  Ausweg für den Fall, dass es irgendwo doch geht: `OMP_SBX_ALLOW_HOME_OMP_KIT=1`.
  **Betrifft aktuell `goversbx-omp`** — bis Spec 0002 slice 1 landet.
- **`v2-wipes-v3` → Warnung, anhängen bleibt erlaubt.** Ein v2-Kit neben einem v3-*Mixin*
  mit eigenem Inhalt (dockerfile mit `COPY`); benennt das Mixin, dessen Dateien fehlen.
  Der v2-Workload ist nie Opfer — er *ist* die Base. Nicht verweigern ist Absicht: die
  Behebung liegt beim anderen Kit bzw. bei sbx, nicht beim Launcher.

Beides statisch und ohne Sandbox, also auch in `--dry-run` sichtbar. Fünf neue Tests in
`test-kit.sh` (Warnung nennt das Mixin, Refusal nennt Pfad und Fix, Override lässt durch,
Einzelkits bleiben still). Das README-Extra-kits-Segment beschreibt beide Grenzen und den
Override.

## Umgebungs-Fakten

goversbx-Daemon läuft (sandbox 8787, admin 8788, 0.3.0-dev). oMLX auf `127.0.0.1:8000` ohne
API-Key (`OMLX_API_KEY=proxy-managed`, `SBX_CRED_OMLX_MODE=none`). Homebrew-Kit ist 0.2.7 →
beim Iterieren den Repo-Pfad (0.3.0) benutzen. sbx v0.49.1 installiert, v0.49.2 verfügbar →
Blocker-A-Matrix nach dem Upgrade erneut fahren. Alle Probe-Sandboxes (`e2e-*`, `omp-proj*`)
sind entfernt, `~/.omp/agent/mcp.json` byte-identisch restauriert.

## Nutzung, sobald das goversbx-Kit v3 ist

```bash
# .env im Projekt
OMP_SBX_OMLX=1
OMP_SBX_EXTRA_KITS=~/IdeaProjects/goversbx/sandbox-kit/kits/goversbx-omp
omp-sbx --dry-run && omp-sbx --new
```
