#!/usr/bin/env bash
###############################################################################
# test-kit.sh - deterministic smoke test for the v3 kit conversion.
#
# Run this on a host with a real `sbx` (v0.45+) and working virtualization
# (KVM on Linux, Apple's Virtualization framework on macOS) - it cannot run
# inside a sandbox that has no hypervisor access of its own.
#
#   ./test-kit.sh                run every check, clean up on exit
#   TEST_KEEP=1 ./test-kit.sh    leave the test sandboxes running for inspection
#   TEST_SKIP_OMLX=1 ./test-kit.sh   skip the oMLX mixin checks
#   TEST_SKIP_SANDBOX=1 ./test-kit.sh  only the launcher/kit logic - creates no
#                              sandbox, so it runs in seconds (and needs no build)
#
# Every check is independent and continues past a failure, so one run reports
# everything that's wrong instead of stopping at the first problem. A log of
# the full run is written next to this script's output and its path is
# printed at the end. Exit code is the number of failed checks (0 = all green).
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

# The terminal gets the colored line; the log file gets the same line with
# this script's own color codes stripped, so it stays readable in a plain
# text editor or when pasted somewhere that doesn't render ANSI.
log() {
  printf '%s\n' "$*" >&2
  printf '%s\n' "$*" | sed -E $'s/\x1b\\[[0-9;]*m//g' >>"$LOG_FILE"
}

PASS_COUNT=0
FAIL_COUNT=0
SKIP_COUNT=0
declare -a FAILED_CHECKS=()

# Runs one check: a human label, then a command. Logs PASS/FAIL/output either
# way and keeps going - this is deliberately not `set -e` territory, since a
# smoke test that stops at the first red light tells you about one problem
# per run instead of all of them.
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

# Same as check(), but for a command slow enough that burying its output
# until it finishes (check()'s $(...) capture) would look indistinguishable
# from a hang - a first-time `sbx create` can take several minutes building
# the image. Streams output live via process substitution instead of
# capturing it, so progress is visible as it happens; still logs everything.
check_streaming() {
  local label="$1"; shift
  log ""
  log "${C_BOLD}▶ ${label}${C_RST}"
  log "${C_DIM}  (streaming live below - a first-time build can take several minutes)${C_RST}"
  if "$@" > >(tee -a "$LOG_FILE") 2>&1; then
    log "${C_GREEN}  PASS${C_RST}"
    PASS_COUNT=$((PASS_COUNT + 1))
    return 0
  else
    local rc=$?
    log "${C_RED}  FAIL (exit $rc)${C_RST}"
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

# Runs a command inside a sandbox via `sbx exec`, as a single check() target.
in_sandbox() {
  local name="$1"; shift
  sbx exec "$name" -- bash -lc "$*"
}

# Expects the given host to be reachable from inside the sandbox.
expect_allowed() {
  local name="$1" host="$2"
  in_sandbox "$name" "curl -fsS --max-time 8 -o /dev/null -w '%{http_code}' 'https://${host}' || curl -fsS --max-time 8 -o /dev/null -w '%{http_code}' 'http://${host}'"
}

# Expects the given host to be refused by network policy, not merely
# unreachable for some other reason - the error text has to say so. Under the
# "balanced" policy default (this repo's own documented prerequisite), a
# non-allow-listed host doesn't come back as a hard block - it comes back
# "Approval required for <host>", a 403 from the proxy itself. Both mean the
# request never reached the host unapproved.
expect_blocked() {
  local name="$1" host="$2"
  local out
  out="$(sbx exec "$name" -- bash -lc "curl -sv --max-time 8 'https://${host}' 2>&1" || true)"
  if printf '%s' "$out" | grep -qi "blocked by network policy\|blocked by local rule\|blocked by org policy\|approval required for"; then
    printf '%s' "$out"
    return 0
  fi
  printf 'expected a network-policy block, got:\n%s' "$out"
  return 1
}

# Expects the given host to NOT be refused by network policy. Unlike
# expect_allowed, this doesn't require anything to actually be listening on
# the other end - a connection-refused or timeout still proves the policy let
# the attempt through, which is all a mixin whose service isn't running right
# now (e.g. oMLX) can be held to.
expect_not_blocked() {
  local name="$1" host="$2"
  local out
  out="$(sbx exec "$name" -- bash -lc "curl -sv --max-time 8 'http://${host}' 2>&1" || true)"
  if printf '%s' "$out" | grep -qi "blocked by network policy\|blocked by local rule\|blocked by org policy"; then
    printf 'network policy blocked this host (expected it to be allowed):\n%s' "$out"
    return 1
  fi
  printf '%s' "$out"
  return 0
}

# Pipes the local verify-tls-trust.sh into the sandbox over stdin rather than
# assuming any particular file-copy subcommand exists on this sbx version.
verify_tls_trust() {
  local name="$1"
  sbx exec -i "$name" -- bash -s <"$KIT_DIR/verify-tls-trust.sh"
}

# ── Preflight ────────────────────────────────────────────────────────────────
log "${C_BOLD}${C_CYAN}omp-sbx v3 kit smoke test${C_RST}"
log "${C_DIM}log: ${LOG_FILE}${C_RST}"

if ! command -v sbx >/dev/null 2>&1; then
  log "${C_RED}sbx not found on PATH. Install it first: https://github.com/docker/sbx${C_RST}"
  exit 1
fi

# The exact version subcommand isn't consistent across sbx builds (some
# reject --version as an unknown flag), so try the ones seen in the wild in
# order and take the first one that actually runs.
SBX_VERSION_RAW=""
for v_cmd in "version" "--version" "-v"; do
  if out="$(sbx $v_cmd 2>&1)"; then
    SBX_VERSION_RAW="$(printf '%s' "$out" | head -1)"
    break
  fi
done
if [ -z "$SBX_VERSION_RAW" ]; then
  SBX_VERSION_RAW="(couldn't determine - tried 'sbx version', 'sbx --version', 'sbx -v')"
fi
check "sbx is installed (found: ${SBX_VERSION_RAW})" true

SBX_VERSION="$(printf '%s' "$SBX_VERSION_RAW" | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)"
if [ -n "$SBX_VERSION" ]; then
  SBX_MAJOR="$(printf '%s' "$SBX_VERSION" | cut -d. -f1)"
  SBX_MINOR="$(printf '%s' "$SBX_VERSION" | cut -d. -f2)"
  # v3 kits landed in 0.45. Any major above 0 is newer than that by
  # definition; within major 0, the minor has to be at least 45.
  if [ "$SBX_MAJOR" -gt 0 ] 2>/dev/null || { [ "$SBX_MAJOR" -eq 0 ] 2>/dev/null && [ "$SBX_MINOR" -ge 45 ] 2>/dev/null; }; then
    check "sbx version >= 0.45 (v3 kit support)" true
  else
    check "sbx version >= 0.45 (v3 kit support)" false
  fi
else
  skip "sbx version >= 0.45 (v3 kit support)" "couldn't parse a version from: ${SBX_VERSION_RAW}"
fi

check "docker is running" docker info

case "$(uname -s)" in
  Linux)
    if [ -e /dev/kvm ]; then
      check "/dev/kvm is present" true
    else
      check "/dev/kvm is present (sbx needs hardware virtualization on Linux)" false
    fi
    ;;
  Darwin)
    skip "/dev/kvm check" "not applicable on macOS (sbx uses Apple's Virtualization framework)"
    ;;
esac

# Runs `sbx kit validate` on a kit dir as a check(), except that "no kit
# builder configured" isn't a verdict on the kit - it means this sbx install
# has no local buildx builder registered for source-kit validation, which is
# an environment gap to flag separately rather than count as a kit defect.
validate_kit() {
  local label="$1" dir="$2"
  local out
  if out="$(sbx kit validate "$dir" 2>&1)"; then
    check "$label" true
  elif printf '%s' "$out" | grep -qi "no kit builder configured"; then
    skip "$label" "sbx has no kit builder configured for source-kit validation - see: $out"
  else
    log ""
    log "${C_BOLD}▶ ${label}${C_RST}"
    log "${C_RED}  FAIL${C_RST}"
    log "${C_RED}$(printf '%s' "$out" | sed 's/^/  /')${C_RST}"
    FAIL_COUNT=$((FAIL_COUNT + 1))
    FAILED_CHECKS+=("$label")
  fi
}

if sbx kit --help 2>&1 | grep -q 'validate'; then
  validate_kit "kits/omp validates" "$KIT_DIR"
  validate_kit "kits/omlx-mixin validates" "$OMLX_KIT_DIR"
else
  skip "kit validate" "this sbx version has no 'sbx kit validate' subcommand"
fi

# ── Launcher kit wiring (no sandbox needed) ────────────────────────────────
# `omp-sbx --dry-run` resolves mixins, kit args and mounts and prints the sbx
# command without calling create, so these checks cost no build time and never
# touch a real project - they run in a scratch cwd with a scratch mixin.
log ""
log "${C_BOLD}${C_CYAN}── launcher kit wiring ──${C_RST}"

TMP_FAKE_MIXIN="$(mktemp -d "${TMPDIR:-/tmp}/omp-sbx-test-mixin.XXXXXX")"
printf 'schemaVersion: "2"\nkind: mixin\nname: test-mixin\n' >"$TMP_FAKE_MIXIN/spec.yaml"
TMP_LAUNCH_WS="$(mktemp -d "${TMPDIR:-/tmp}/omp-sbx-test-launchws.XXXXXX")"

# Runs the launcher with --dry-run in the scratch cwd and captures everything.
# DRY_RUN_ENV holds optional VAR=value assignments for one call; it splits on
# spaces on purpose, since no test value here contains one.
DRY_RUN_ENV=""
dry_run() { (cd "$TMP_LAUNCH_WS" && env $DRY_RUN_ENV "$REPO_DIR/omp-sbx" --dry-run "$@" 2>&1); }

# Passes when the assembled command contains the pattern, and prints the line it
# matched, so a pass is verifiable in the log rather than just green. check()
# supplies the label, so these helpers take the pattern first - anything else and
# a pattern like "--kit" would be read as one of the launcher's own flags.
dry_run_shows() {
  local pattern="$1"; shift
  local out
  out="$(dry_run "$@")"
  if [ $? -ne 0 ]; then
    printf 'the dry run itself failed:\n%s' "$out"
    return 1
  fi
  if ! printf '%s' "$out" | grep -qE -e "$pattern"; then
    printf 'expected /%s/ in the assembled command, got:\n%s' "$pattern" "$out"
    return 1
  fi
  printf '%s\n' "$out" | grep -E -e "$pattern" | sed -n '1,2p'
  return 0
}

# Passes when the assembled command does NOT contain the pattern - how a dropped
# or overridden mixin or kit argument gets checked.
dry_run_hides() {
  local pattern="$1"; shift
  local out
  out="$(dry_run "$@")"
  if [ $? -ne 0 ]; then
    printf 'the dry run itself failed:\n%s' "$out"
    return 1
  fi
  if printf '%s' "$out" | grep -qE -e "$pattern"; then
    printf 'expected /%s/ to be absent, got:\n%s' "$pattern" "$out"
    return 1
  fi
  return 0
}

# Passes when the launcher refuses, and names the problem in its message - a
# missing or typo'd kit reference should fail here, not inside sbx create.
dry_run_rejects() {
  local pattern="$1"; shift
  local out rc=0
  out="$(dry_run "$@")" || rc=$?
  if [ "$rc" -eq 0 ]; then
    printf 'expected a refusal (exit != 0), the dry run succeeded:\n%s' "$out"
    return 1
  fi
  if ! printf '%s' "$out" | grep -qE -e "$pattern"; then
    printf 'refused, but the message does not name the problem (/%s/):\n%s' "$pattern" "$out"
    return 1
  fi
  printf '%s\n' "$out" | grep -E -e "$pattern" | sed -n '1,2p'
  return 0
}

# Passes when --kit appears exactly <expected> times - both attached, duplicates
# collapsed, nothing silently swallowed. "--kit " with the trailing space does not
# match "--kit-arg".
dry_run_kit_count() {
  local expected="$1"; shift
  local out count
  out="$(dry_run "$@")"
  if [ $? -ne 0 ]; then
    printf 'the dry run itself failed:\n%s' "$out"
    return 1
  fi
  count="$(printf '%s\n' "$out" | grep -oE -e '--kit ' | wc -l | tr -d ' ')"
  if [ "$count" != "$expected" ]; then
    printf 'expected %s --kit, got %s in:\n%s' "$expected" "$count" "$out"
    return 1
  fi
  printf '%s --kit as expected\n' "$expected"
  return 0
}

check "--dry-run assembles a plain create" dry_run_shows 'sbx create --name omp-'
check "--kit REF is forwarded" dry_run_shows "--kit ${TMP_FAKE_MIXIN}" --kit "$TMP_FAKE_MIXIN"
check "--kit=REF works too" dry_run_shows "--kit ${TMP_FAKE_MIXIN}" --kit="$TMP_FAKE_MIXIN"
check "two --kit flags both attach" dry_run_kit_count 2 --kit "$TMP_FAKE_MIXIN" --kit "$OMLX_KIT_DIR"
check "--kit-arg is forwarded" dry_run_shows "--kit-arg test-mixin.port=9787" --kit "$TMP_FAKE_MIXIN" --kit-arg test-mixin.port=9787
check "--kit-arg=NAME=VALUE works too" dry_run_shows "--kit-arg test-mixin.port=9787" --kit "$TMP_FAKE_MIXIN" --kit-arg=test-mixin.port=9787
check "omp flags still pass through" dry_run_shows 'mode      : omp -p --model=opus' -p --model=opus

# .env: the project's own declaration, including the ~ a shell would expand.
mkdir -p "$HOME/.omp-sbx-test-mixin-tilde" 2>/dev/null || true
printf 'schemaVersion: "2"\nkind: mixin\nname: tilde-mixin\n' >"$HOME/.omp-sbx-test-mixin-tilde/spec.yaml"
printf 'OMP_SBX_OMLX=1\nOMP_SBX_OMLX_PORT=8000\nOMP_SBX_EXTRA_KITS=~/.omp-sbx-test-mixin-tilde\nOMP_SBX_EXTRA_KIT_ARGS=tilde-mixin.port=9787\n' >"$TMP_LAUNCH_WS/.env"

check "OMP_SBX_EXTRA_KITS from .env, ~ expanded" dry_run_shows "--kit ${OMLX_KIT_DIR} --kit ${HOME}/\.omp-sbx-test-mixin-tilde"
check "OMP_SBX_EXTRA_KIT_ARGS from .env" dry_run_shows '--kit-arg tilde-mixin.port=9787'
check "--kit-arg overrides the .env value for a key" dry_run_shows '--kit-arg tilde-mixin.port=1234' --kit "$TMP_FAKE_MIXIN" --kit-arg tilde-mixin.port=1234
check "the overridden value appears only once" dry_run_hides 'tilde-mixin\.port=9787' --kit "$TMP_FAKE_MIXIN" --kit-arg tilde-mixin.port=1234
check "duplicated --kit flags collapse" dry_run_kit_count 3 --kit "$TMP_FAKE_MIXIN" --kit "$HOME/.omp-sbx-test-mixin-tilde" --kit "$TMP_FAKE_MIXIN"
DRY_RUN_ENV="OMP_SBX_EXTRA_KITS="
check "exported empty drops the .env extra kit" dry_run_kit_count 2 --kit "$TMP_FAKE_MIXIN"
check "the .env extra kit is really gone" dry_run_hides 'omp-sbx-test-mixin-tilde'
DRY_RUN_ENV="OMP_SBX_OMLX= OMP_SBX_EXTRA_KITS="
check "exported empty drops every mixin" dry_run_kit_count 1 --kit "$TMP_FAKE_MIXIN"
DRY_RUN_ENV=""
rm -rf "$TMP_LAUNCH_WS"/.env "$HOME/.omp-sbx-test-mixin-tilde"

check "a missing --kit is refused with its path" dry_run_rejects 'does not exist' --kit "$TMP_LAUNCH_WS/nope-mixin"
TMP_EMPTY_KIT="$(mktemp -d "${TMPDIR:-/tmp}/omp-sbx-test-empty.XXXXXX")"
check "a dir with no kit descriptor is refused" dry_run_rejects 'no kit descriptor' --kit "$TMP_EMPTY_KIT"
check "a bare --kit is refused" dry_run_rejects 'needs a kit reference' --kit
check "a typo'd kit flag is refused, not passed to omp" dry_run_rejects 'unknown flag' --kits "$TMP_FAKE_MIXIN"
rm -rf "$TMP_EMPTY_KIT"

# ── Kit form hazards (sbx 0.49, both proven on a real host) ─────────────────
# Two static checks on the kit descriptors, run before create because both fail
# far from their cause otherwise:
#   mount-shadow  - a kit that stages files into ~/.omp cannot coexist with the
#                   host ~/.omp this launcher always mounts: create dies with
#                   "failed to run sandbox container" and names nothing.
#   v2-wipes-v3   - a v2 kit in the composition silently drops every v3 mixin's
#                   image content (sbx: "mixin composition is accepted in the schema
#                   but not yet applied by the runtime").
TMP_V2_MIXIN="$(mktemp -d "${TMPDIR:-/tmp}/omp-sbx-test-v2.XXXXXX")"
mkdir -p "$TMP_V2_MIXIN/files/home/.elsewhere"
printf 'schemaVersion: "2"\nkind: mixin\nname: plain-v2\n' >"$TMP_V2_MIXIN/spec.yaml"
touch "$TMP_V2_MIXIN/files/home/.elsewhere/f.txt"
TMP_V2_OMP_MIXIN="$(mktemp -d "${TMPDIR:-/tmp}/omp-sbx-test-v2omp.XXXXXX")"
mkdir -p "$TMP_V2_OMP_MIXIN/files/home/.omp/agent/skills/probe"
printf 'schemaVersion: "2"\nkind: mixin\nname: v2-omp-mixin\n' >"$TMP_V2_OMP_MIXIN/spec.yaml"
printf -- '---\nname: probe\ndescription: probe\n---\nhi\n' >"$TMP_V2_OMP_MIXIN/files/home/.omp/agent/skills/probe/SKILL.md"

check "a v2 mixin beside a v3 one warns and names the mixin at risk" \
  dry_run_shows 'v2 kit.*drops the staged files of the v3 mixin' --kit "$TMP_V2_MIXIN" --kit "$OMLX_KIT_DIR"
check "the v3 mixin is still attached when it warns" dry_run_shows "--kit ${OMLX_KIT_DIR}" --kit "$TMP_V2_MIXIN" --kit "$OMLX_KIT_DIR"
check "a v2 mixin alone does not warn" dry_run_hides 'v2 kit' --kit "$TMP_V2_MIXIN"
check "two v3 mixins do not warn" dry_run_hides 'v2 kit|mount-shadow' --kit "$OMLX_KIT_DIR"
check "a kit staging into ~/.omp is refused, naming the path" \
  dry_run_rejects 'ships files under files/home/\.omp/' --kit "$TMP_V2_OMP_MIXIN"
check "the refusal names the fix" dry_run_rejects 'v3 kit staging to /opt' --kit "$TMP_V2_OMP_MIXIN"
DRY_RUN_ENV="OMP_SBX_ALLOW_HOME_OMP_KIT=1"
check "OMP_SBX_ALLOW_HOME_OMP_KIT=1 lets the staging kit through" \
  dry_run_shows "--kit ${TMP_V2_OMP_MIXIN}" --kit "$TMP_V2_OMP_MIXIN"
check "and says it was allowed" dry_run_shows 'allowed by OMP_SBX_ALLOW_HOME_OMP_KIT' --kit "$TMP_V2_OMP_MIXIN"
DRY_RUN_ENV=""
rm -rf "$TMP_V2_MIXIN" "$TMP_V2_OMP_MIXIN"

# ── Scratch fixtures ─────────────────────────────────────────────────────────
# A throwaway workspace and a throwaway ~/.omp-equivalent, so this test never
# touches the real project tree or the real shared ~/.omp config.
TMP_WORKSPACE="$(mktemp -d "${TMPDIR:-/tmp}/omp-sbx-test-workspace.XXXXXX")"
# Has to literally end in /.omp: the entrypoint's host-mount detection greps
# /proc/mounts for a virtiofs mount path ending in /.omp, same as it would
# for the real $HOME/.omp.
TMP_OMP_PARENT="$(mktemp -d "${TMPDIR:-/tmp}/omp-sbx-test-home.XXXXXX")"
TMP_OMP="$TMP_OMP_PARENT/.omp"
mkdir -p "$TMP_OMP"
MARKER="workspace-marker-$$"
touch "$TMP_WORKSPACE/$MARKER"

RUN_ID="$$-$(date +%s)"
SANDBOX_1="omp-kit-test-${RUN_ID}"
SANDBOX_2="omp-kit-test-omlx-${RUN_ID}"

cleanup() {
  if [ "${TEST_KEEP:-}" = "1" ]; then
    log ""
    log "${C_YELLOW}TEST_KEEP=1 set - leaving sandboxes up: ${SANDBOX_1}, ${SANDBOX_2}${C_RST}"
    log "${C_YELLOW}Remove them later with: sbx rm -f ${SANDBOX_1} ${SANDBOX_2}${C_RST}"
  else
    sbx rm -f "$SANDBOX_1" >/dev/null 2>&1 || true
    sbx rm -f "$SANDBOX_2" >/dev/null 2>&1 || true
    rm -rf "$TMP_FAKE_MIXIN" 2>/dev/null || true
    rm -rf "$TMP_LAUNCH_WS" 2>/dev/null || true
    rm -rf "$HOME/.omp-sbx-test-mixin-tilde" 2>/dev/null || true
  fi
  rm -rf "$TMP_WORKSPACE" "$TMP_OMP_PARENT"
}
trap cleanup EXIT

# ── Workload-only sandbox ────────────────────────────────────────────────────
log ""
log "${C_BOLD}${C_CYAN}── workload: ${SANDBOX_1} ──${C_RST}"

if [ "${TEST_SKIP_SANDBOX:-}" = "1" ]; then
  skip "workload sandbox checks" "TEST_SKIP_SANDBOX=1"
elif check_streaming "create workload sandbox" sbx create --name "$SANDBOX_1" "$KIT_DIR" "$TMP_WORKSPACE" "$TMP_OMP"; then
  sleep 2
  check "omp binary runs" in_sandbox "$SANDBOX_1" "omp --version"
  # sbx@1 means the host runs omp-init.sh as a separate, on-demand launch of
  # the agent rather than as the container's own PID 1 - plain `sbx exec`
  # commands never trigger it. Prime it explicitly, the same way omp-sbx's
  # own one-shot path does, before checking anything it's responsible for.
  check "entrypoint runs (omp-init.sh --version)" in_sandbox "$SANDBOX_1" "omp-init.sh --version"
  check "bash present"           in_sandbox "$SANDBOX_1" "command -v bash"
  check "agent-browser installed" in_sandbox "$SANDBOX_1" "agent-browser --version"
  check "LSP servers installed"  in_sandbox "$SANDBOX_1" "command -v pyright && command -v gopls && command -v typescript-language-server && command -v bash-language-server"
  check "gh credential helper wired" in_sandbox "$SANDBOX_1" "git config --get credential.https://github.com.helper"
  check "workspace symlinked" in_sandbox "$SANDBOX_1" '
    if [ -L /home/agent/workspace ] && [ -f /home/agent/workspace/'"$MARKER"' ]; then
      echo ok
    else
      echo "ls -la /home/agent:"; ls -la /home/agent
      echo "ls -la /home/agent/workspace:"; ls -la /home/agent/workspace 2>&1
      exit 1
    fi
  '
  check "~/.omp symlinked" in_sandbox "$SANDBOX_1" '
    if [ -L "$HOME/.omp" ] && [ -d "$HOME/.omp" ]; then
      echo ok
    else
      echo "ls -la \$HOME:"; ls -la "$HOME"
      echo "virtiofs mounts:"; grep virtiofs /proc/mounts
      exit 1
    fi
  '
  check "AGENTS.md materialized" in_sandbox "$SANDBOX_1" '
    if [ -f /home/agent/AGENTS.md ]; then echo ok
    else echo "ls -la /home/agent:"; ls -la /home/agent; exit 1
    fi
  '
  check "extensions dir exists" in_sandbox "$SANDBOX_1" '
    if [ -d /opt/omp-sbx/extensions ]; then echo ok
    else echo "ls -la /opt/omp-sbx:"; ls -la /opt/omp-sbx 2>&1; exit 1
    fi
  '
  check "allowed host reachable (github.com)" expect_allowed "$SANDBOX_1" "github.com"
  check "non-allowed host blocked (example.com)" expect_blocked "$SANDBOX_1" "example.com"

  GH_TOKEN_STATE="$(in_sandbox "$SANDBOX_1" '[ -n "${GH_TOKEN:-}" ] && echo set || echo unset' 2>&1)"
  log ""
  log "${C_BOLD}▶ GH_TOKEN (informational only)${C_RST}"
  log "${C_DIM}  ${GH_TOKEN_STATE} - unset is expected unless you've run: sbx secret set github --command 'gh auth token'${C_RST}"

  if [ -f "$KIT_DIR/verify-tls-trust.sh" ]; then
    check "verify-tls-trust.sh passes" verify_tls_trust "$SANDBOX_1"
  fi
else
  skip "workload checks" "sandbox create failed, see above"
fi

# ── Workload + oMLX mixin sandbox ───────────────────────────────────────────
OMLX_SKIP_REASON="TEST_SKIP_SANDBOX=1"
if [ -n "${TEST_SKIP_OMLX:-}" ]; then OMLX_SKIP_REASON="TEST_SKIP_OMLX=1"; fi
if [ "${TEST_SKIP_OMLX:-}" = "1" ] || [ "${TEST_SKIP_SANDBOX:-}" = "1" ]; then
  skip "oMLX mixin checks" "$OMLX_SKIP_REASON"
else
  log ""
  log "${C_BOLD}${C_CYAN}── workload + oMLX mixin: ${SANDBOX_2} ──${C_RST}"

  if check_streaming "create workload+mixin sandbox" sbx create --name "$SANDBOX_2" --kit "$OMLX_KIT_DIR" --kit-arg omlx-mixin.port=8000 "$KIT_DIR" "$TMP_WORKSPACE" "$TMP_OMP"; then
    sleep 2
    check "omp still runs with the mixin attached" in_sandbox "$SANDBOX_2" "omp --version"
    check "entrypoint runs with the mixin's extension" in_sandbox "$SANDBOX_2" "omp-init.sh --version"
    check "omlx-provider.ts staged" in_sandbox "$SANDBOX_2" '
      if [ -f /opt/omp-sbx/extensions/omlx-provider.ts ]; then echo ok
      else
        echo "ls -la /opt/omp-sbx/extensions:"; ls -la /opt/omp-sbx/extensions 2>&1
        echo "find /opt:"; find /opt -xdev 2>&1
        exit 1
      fi
    '
    check "OMP_SBX_OMLX_PORT=8000" in_sandbox "$SANDBOX_2" '
      if [ "${OMP_SBX_OMLX_PORT:-}" = 8000 ]; then echo ok
      else echo "OMP_SBX_OMLX_PORT=${OMP_SBX_OMLX_PORT:-<unset>}"; exit 1
      fi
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
