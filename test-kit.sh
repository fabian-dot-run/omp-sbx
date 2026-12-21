#!/usr/bin/env bash
###############################################################################
# test-kit.sh - smoke test for the omp workload kit.
#
# The launcher is gone: sbx does the naming, the config layering and the
# skills distribution natively. So this tests the kit, and the native
# behaviour the kit now depends on.
#
#   ./test-kit.sh                     run everything, clean up on exit
#   TEST_KEEP=1 ./test-kit.sh       leave the test sandboxes up to inspect
#   TEST_SKIP_SANDBOX=1 ./test-kit.sh   static checks only - seconds, no build
#   TEST_SKIP_OMLX=1 ./test-kit.sh  skip the oMLX mixin checks
#
# Needs a real `sbx` (v0.56+) with working virtualization, so it cannot run
# inside a sandbox that has no hypervisor access of its own.
#
# Checks continue past a failure - one run reports everything, not just the
# first problem. Full log path is printed at the end; exit code is the number
# of failed checks.
###############################################################################
set -uo pipefail

SCRIPT_PATH="$0"
while [ -L "$SCRIPT_PATH" ]; do
  SCRIPT_DIR="$(cd "$(dirname "$SCRIPT_PATH")" && pwd)"
  SCRIPT_PATH="$(readlink "$SCRIPT_PATH")"
  case "$SCRIPT_PATH" in /*) ;; *) SCRIPT_PATH="$SCRIPT_DIR/$SCRIPT_PATH" ;; esac
done
REPO_DIR="$(cd "$(dirname "$SCRIPT_PATH")" && pwd)"
KIT_DIR="$REPO_DIR/kits/omp"
OMLX_KIT_DIR="$REPO_DIR/kits/omlx-mixin"

# ── Logging ──────────────────────────────────────────────────────────────────
if [ -t 1 ]; then
  C_DIM=$'\033[2m'; C_CYAN=$'\033[36m'; C_GREEN=$'\033[32m'
  C_YELLOW=$'\033[33m'; C_RED=$'\033[31m'; C_BOLD=$'\033[1m'; C_RST=$'\033[0m'
else
  C_DIM=''; C_CYAN=''; C_GREEN=''; C_YELLOW=''; C_RED=''; C_BOLD=''; C_RST=''
fi

LOG_FILE="${TMPDIR:-/tmp}/omp-sbx-test-kit-$(date +%Y%m%d-%H%M%S).log"
: >"$LOG_FILE"

log() {
  printf '%s\n' "$*" >&2
  printf '%s\n' "$*" | sed -E $'s/\x1b\\[[0-9;]*m//g' >>"$LOG_FILE"
}

PASS_COUNT=0
FAIL_COUNT=0
SKIP_COUNT=0
declare -a FAILED_CHECKS=()

check() {
  local label="$1"; shift
  log ""
  log "${C_BOLD}▶ ${label}${C_RST}"
  local output
  if output="$("$@" 2>&1)"; then
    log "${C_GREEN}  PASS${C_RST}"
    [ -n "$output" ] && log "${C_DIM}$(printf '%s' "$output" | sed 's/^/  /')${C_RST}"
    PASS_COUNT=$((PASS_COUNT + 1))
    return 0
  else
    local rc=$?
    log "${C_RED}  FAIL (exit $rc)${C_RST}"
    [ -n "$output" ] && log "${C_RED}$(printf '%s' "$output" | sed 's/^/  /')${C_RST}"
    FAIL_COUNT=$((FAIL_COUNT + 1))
    FAILED_CHECKS+=("$label")
    return 1
  fi
}

# For a command slow enough that capturing its output would look like a hang -
# a first-time `sbx create` builds an image and can take minutes.
check_streaming() {
  local label="$1"; shift
  log ""
  log "${C_BOLD}▶ ${label}${C_RST}"
  log "${C_DIM}  (streaming live - a first-time build can take several minutes)${C_RST}"
  if "$@" > >(tee -a "$LOG_FILE") 2>&1; then
    log "${C_GREEN}  PASS${C_RST}"
    PASS_COUNT=$((PASS_COUNT + 1))
    return 0
  else
    log "${C_RED}  FAIL${C_RST}"
    FAIL_COUNT=$((FAIL_COUNT + 1))
    FAILED_CHECKS+=("$label")
    return 1
  fi
}

skip() {
  local label="$1" reason="$2"
  log ""
  log "${C_BOLD}▶ ${label}${C_RST}"
  log "${C_YELLOW}  SKIP - ${reason}${C_RST}"
  SKIP_COUNT=$((SKIP_COUNT + 1))
}

in_sandbox() {
  local name="$1"; shift
  sbx exec "$name" -- bash -lc "$*"
}

expect_allowed() {
  local name="$1" host="$2"
  in_sandbox "$name" "curl -fsS --max-time 8 -o /dev/null -w '%{http_code}' 'https://${host}' || curl -fsS --max-time 8 -o /dev/null -w '%{http_code}' 'http://${host}'"
}

# A non-allow-listed host under the "balanced" policy comes back as
# "Approval required for <host>" rather than a hard block; both mean the
# request never reached the host unapproved.
expect_blocked() {
  local name="$1" host="$2"
  local out
  out="$(sbx exec "$name" -- bash -lc "curl -sv --max-time 8 'https://${host}' 2>&1" || true)"
  if grep -qi "blocked by network policy\|blocked by local rule\|blocked by org policy\|approval required for" <<<"$out"; then
    printf '%s' "$out"
    return 0
  fi
  printf 'expected a network-policy block, got:\n%s' "$out"
  return 1
}

# Doesn't require anything to be listening - connection-refused still proves
# policy let the attempt through.
expect_not_blocked() {
  local name="$1" host="$2"
  local out
  out="$(sbx exec "$name" -- bash -lc "curl -sv --max-time 8 'http://${host}' 2>&1" || true)"
  if grep -qi "blocked by network policy\|blocked by local rule\|blocked by org policy" <<<"$out"; then
    printf 'network policy blocked this host (expected it to be allowed):\n%s' "$out"
    return 1
  fi
  printf '%s' "$out"
  return 0
}

verify_tls_trust() {
  local name="$1"
  sbx exec -i "$name" -- bash -s <"$KIT_DIR/verify-tls-trust.sh"
}

# ── Preflight ────────────────────────────────────────────────────────────────
log "${C_BOLD}omp-sbx kit tests${C_RST}"
log "${C_DIM}repo ${REPO_DIR}${C_RST}"

if command -v sbx >/dev/null 2>&1; then
  log "${C_DIM}sbx $(sbx version 2>&1 | head -1)${C_RST}"
elif [ "${TEST_SKIP_SANDBOX:-0}" != "1" ]; then
  log "${C_RED}sbx CLI not found - these tests drive a real sandbox (TEST_SKIP_SANDBOX=1 for static checks only).${C_RST}"
  exit 1
fi

# ── Static checks ────────────────────────────────────────────────────────────
# These need no sandbox and no build, so they run on every invocation.
log ""
log "${C_BOLD}${C_CYAN}── static ──${C_RST}"

# sbx v0.51+ refuses to combine v1/v2 kits with v3 kits, and v0.57 deprecates
# v1/v2. Both kits here must stay v3, or the mixin can no longer be composed
# with the workload.
check "every kit in this repo is schemaVersion 3" bash -c '
  bad=""
  for d in '"$REPO_DIR"'/kits/*/; do
    f="$(ls "$d"*.yaml 2>/dev/null | head -1)"
    if [ -z "$f" ]; then echo "no descriptor in $d"; exit 1; fi
    grep -q "^schemaVersion: \"3\"" "$f" || bad="$bad $(basename "$d")"
  done
  if [ -n "$bad" ]; then echo "v2 kit(s):$bad - sbx refuses to mix them with v3 kits"; exit 1; fi
  echo "all v3"
'

# The host ~/.omp mount was the whole point of the old launcher, and the
# source of blocker B. Nothing may reintroduce it.
check "nothing mounts the host ~/.omp" bash -c '
  hits="$(grep -rn "HOME/\.omp\")\|HOME}/\.omp\b" '"$REPO_DIR"' --include="*.sh" --include="*.yaml" 2>/dev/null | grep -v "agent/\.omp" || true)"
  if [ -n "$hits" ]; then echo "$hits"; exit 1; fi
  echo "no host ~/.omp mount"
'

check "launchers stay deleted" bash -c '
  for f in omp-sbx omp-sbxenv omp-sbx-mcp-import sbx-preflight.sh; do
    [ -e "'"$REPO_DIR"'/$f" ] && { echo "found $f - it was removed on purpose"; exit 1; }
  done
  echo "omp-sbx, omp-sbxenv, omp-sbx-mcp-import, sbx-preflight.sh all absent"
'

# Attaching the mixin kit is the oMLX opt-in - the mixin stages the extension,
# the entrypoint loads it. The launcher-era OMP_SBX_OMLX env switch and the
# .env that carried it must not come back. (Scoping to kits/ keeps this check's
# own pattern from matching itself.)
check "no env-var gate for oMLX" bash -c '
  hits="$(grep -rn "OMP_SBX_OMLX\b" '"$REPO_DIR"'/kits 2>/dev/null || true)"
  if [ -n "$hits" ]; then echo "$hits"; exit 1; fi
  if [ -e "'"$REPO_DIR"'/.env" ]; then echo ".env is back - attaching the mixin kit is the opt-in"; exit 1; fi
  echo "opt-in is kit attachment only"
'

# Skills come from sbx store, mounted read-only at omp skills path - the kit
# ships no skills and copies none at startup.
check "kit declares agent-skills@1 at the omp skills path" bash -c '
  if grep -q "agent-skills@1" '"$KIT_DIR"'/omp.yaml && \
     grep -q "path: /home/agent/.omp/agent/skills" '"$KIT_DIR"'/omp.yaml; then
    echo ok
  else
    echo "agent-skills@1 with the omp skills path is what replaces kit-shipped skills"
    exit 1
  fi
'

check "entrypoint no longer symlinks a host ~/.omp" bash -c '
  if grep -q "OMP_HOST" '"$KIT_DIR"'/omp-init.sh; then
    echo "omp-init.sh still resolves a host config mount"; exit 1
  fi
  echo ok
'

check "build.sh does not source the deleted preflight" bash -c '
  if grep -q "sbx-preflight" '"$REPO_DIR"'/build.sh; then
    echo "build.sh still sources sbx-preflight.sh"; exit 1
  fi
  echo ok
'

# ── Sandbox fixtures ─────────────────────────────────────────────────────────
SANDBOX_1="omp-test-workload"
SANDBOX_2="omp-test-omlx"
MARKER="omp-sbx-test-marker"
TMP_WORKSPACE="$(mktemp -d)"
: >"$TMP_WORKSPACE/$MARKER"

cleanup() {
  if [ "${TEST_KEEP:-}" = "1" ]; then
    log "${C_YELLOW}TEST_KEEP=1 - leaving ${SANDBOX_1} ${SANDBOX_2} up${C_RST}"
    return
  fi
  sbx rm -f "$SANDBOX_1" "$SANDBOX_2" >/dev/null 2>&1 || true
  rm -rf "$TMP_WORKSPACE"
}
trap cleanup EXIT

# ── Workload-only sandbox ────────────────────────────────────────────────────
log ""
log "${C_BOLD}${C_CYAN}── workload: ${SANDBOX_1} ──${C_RST}"

if [ "${TEST_SKIP_SANDBOX:-}" = "1" ]; then
  skip "workload sandbox checks" "TEST_SKIP_SANDBOX=1"
elif check_streaming "create workload sandbox" sbx create --name "$SANDBOX_1" "$KIT_DIR" "$TMP_WORKSPACE"; then
  sleep 2
  check "omp binary runs"            in_sandbox "$SANDBOX_1" "omp --version"
  # sbx@1 runs omp-init.sh as an on-demand agent launch, not as PID 1, so a
  # plain `sbx exec` never triggers it. Prime it explicitly.
  check "entrypoint runs (omp-init.sh --version)" in_sandbox "$SANDBOX_1" "omp-init.sh --version"
  check "bash present"               in_sandbox "$SANDBOX_1" "command -v bash"
  check "agent-browser installed"    in_sandbox "$SANDBOX_1" "agent-browser --version"
  check "LSP servers installed"      in_sandbox "$SANDBOX_1" "command -v pyright && command -v gopls && command -v typescript-language-server && command -v bash-language-server"
  check "gh credential helper wired" in_sandbox "$SANDBOX_1" "git config --get credential.https://github.com.helper"

  check "workspace reachable at the stable path" in_sandbox "$SANDBOX_1" '
    if [ -f /home/agent/workspace/'"$MARKER"' ]; then echo ok
    else echo "virtiofs mounts:"; grep virtiofs /proc/mounts; exit 1
    fi
  '

  # The config dir belongs to the sandbox now: a real directory in the image,
  # not a host bind. This is the check that fails if anyone remounts it.
  # shellcheck disable=SC2088 # a label, not a path
  check "~/.omp is sandbox-local, not a host mount" in_sandbox "$SANDBOX_1" '
    if grep -q " /.omp \| /.omp$" /proc/mounts; then
      echo "~/.omp is mounted from the host:"; grep omp /proc/mounts; exit 1
    fi
    ls -d "$HOME/.omp" >/dev/null 2>&1 || { echo "no ~/.omp at all"; exit 1; }
    echo "sandbox-local config dir"
  '

  check "skills store mounted read-only at the omp skills path" in_sandbox "$SANDBOX_1" '
    if grep -q "/home/agent/.omp/agent/skills.*virtiofs.*ro" /proc/mounts; then
      echo ok
    else echo "skills mount missing:"; grep -i skill /proc/mounts || echo "(none)"; exit 1
    fi
  '

  check "AGENTS.md materialized"     in_sandbox "$SANDBOX_1" 'test -f /home/agent/AGENTS.md'
  check "extensions dir exists"      in_sandbox "$SANDBOX_1" 'test -d /opt/omp-sbx/extensions'
  check "allowed host reachable (github.com)"      expect_allowed "$SANDBOX_1" "github.com"
  check "non-allowed host blocked (example.com)"   expect_blocked "$SANDBOX_1" "example.com"

  GH_TOKEN_STATE="$(in_sandbox "$SANDBOX_1" '[ -n "${GH_TOKEN:-}" ] && echo set || echo unset' 2>&1)"
  log ""
  log "${C_BOLD}▶ GH_TOKEN (informational only)${C_RST}"
  log "${C_DIM}  ${GH_TOKEN_STATE} - unset is expected unless you have run: sbx secret set github --command 'gh auth token'${C_RST}"

  if [ -f "$KIT_DIR/verify-tls-trust.sh" ]; then
    check "verify-tls-trust.sh passes" verify_tls_trust "$SANDBOX_1"
  fi
else
  skip "workload checks" "sandbox create failed, see above"
fi

# ── Workload + oMLX mixin sandbox ────────────────────────────────────────────
if [ "${TEST_SKIP_OMLX:-}" = "1" ] || [ "${TEST_SKIP_SANDBOX:-}" = "1" ]; then
  skip "oMLX mixin checks" "TEST_SKIP_OMLX=1 or TEST_SKIP_SANDBOX=1"
else
  log ""
  log "${C_BOLD}${C_CYAN}── workload + oMLX mixin: ${SANDBOX_2} ──${C_RST}"

  if check_streaming "create workload+mixin sandbox" sbx create --name "$SANDBOX_2" --kit "$OMLX_KIT_DIR" --kit-arg omlx-mixin.port=8000 "$KIT_DIR" "$TMP_WORKSPACE"; then
    sleep 2
    check "omp still runs with the mixin attached" in_sandbox "$SANDBOX_2" "omp --version"
    check "entrypoint runs with the mixin extension" in_sandbox "$SANDBOX_2" "omp-init.sh --version"
    check "omlx-provider.ts staged" in_sandbox "$SANDBOX_2" '
      if [ -f /opt/omp-sbx/extensions/omlx-provider.ts ]; then echo ok
      else echo "ls -la /opt/omp-sbx/extensions:"; ls -la /opt/omp-sbx/extensions 2>&1; exit 1
      fi
    '
    check "OMP_SBX_OMLX_PORT=8000" in_sandbox "$SANDBOX_2" '
      [ "${OMP_SBX_OMLX_PORT:-}" = 8000 ] || { echo "OMP_SBX_OMLX_PORT=${OMP_SBX_OMLX_PORT:-<unset>}"; exit 1; }
      echo ok
    '
    check "host.docker.internal allowed" expect_not_blocked "$SANDBOX_2" "host.docker.internal:8000"
  else
    skip "oMLX mixin checks" "sandbox create failed, see above"
  fi
fi

# ── Summary ──────────────────────────────────────────────────────────────────
log ""
log "${C_BOLD}${C_CYAN}── summary ──${C_RST}"
log "${C_GREEN}${PASS_COUNT} passed${C_RST}, ${C_RED}${FAIL_COUNT} failed${C_RST}, ${C_YELLOW}${SKIP_COUNT} skipped${C_RST}"
if [ "$FAIL_COUNT" -gt 0 ]; then
  log ""
  log "${C_RED}Failed checks:${C_RST}"
  for f in "${FAILED_CHECKS[@]}"; do
    log "${C_RED}  - ${f}${C_RST}"
  done
fi
log ""
log "${C_DIM}Full log: ${LOG_FILE}${C_RST}"

exit "$FAIL_COUNT"
