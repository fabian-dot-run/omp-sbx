#!/usr/bin/env bash
# Shared launcher preflight.
#
# Source this file after colors and log() are defined. It provides:
#
#   ensure_sbx "<script-name>"                 install the sbx CLI
#   sandbox_name_for "<label>"                 sandbox name for a dir or branch
#   drop_stale_sandbox "<name>" "<kit-dir>"    discard a sandbox whose kit moved
#   recorded_kits "<name>"                      kits sbx recorded for a sandbox
#   kit_mixin_drift "<name>" "<kit>" <mixin…>  report mixins that need a recreate
#   kit_composition_risks "<kit>" <mixin…>     report the two kit-form hazards sbx 0.49 has

# Fall back to no color if the caller defined only some of them.
: "${C_DIM:=}"; : "${C_CYAN:=}"; : "${C_GREEN:=}"; : "${C_YELLOW:=}"
: "${C_RED:=}"; : "${C_BOLD:=}"; : "${C_RST:=}"
if ! command -v log >/dev/null 2>&1; then
  log() { printf '%s\n' "$*" >&2; }
fi

# Installs the sbx CLI when it is missing. It never installs without an
# interactive yes, and there is deliberately no flag to skip the prompt.
ensure_sbx() {
  local script_name="${1:-omp-sbx}"

  if command -v sbx >/dev/null 2>&1; then
    return 0
  fi

  log "${C_RED}${script_name}: sbx CLI not found.${C_RST}"

  # No TTY: print the plan and stop, since the install needs a yes.
  if [ ! -t 0 ]; then
    log "${C_DIM}Install sbx and re-run. See: https://github.com/docker/sbx${C_RST}"
    exit 1
  fi

  # ── Detect OS and show the install plan ──────────────────────────────────
  local os
  os="$(uname -s)"
  case "$os" in
    Darwin)
      log ""
      log "${C_BOLD}Detected macOS. Install plan:${C_RST}"
      log "  1) ${C_CYAN}brew install docker/tap/sbx${C_RST}"
      log "  2) ${C_CYAN}sbx login${C_RST}"
      log "  3) ${C_CYAN}sbx policy set-default balanced${C_RST}"
      ;;
    MINGW*|MSYS*|CYGWIN*)
      log ""
      log "${C_BOLD}Detected Windows. Install plan:${C_RST}"
      log "  1) ${C_CYAN}winget install -h Docker.sbx${C_RST}"
      log "  2) ${C_CYAN}sbx login${C_RST}"
      ;;
    Linux)
      log ""
      log "${C_BOLD}Detected Linux. Install plan:${C_RST}"
      log "  1) ${C_CYAN}curl -fsSL https://get.docker.com | sudo REPO_ONLY=1 sh${C_RST}"
      log "  2) ${C_CYAN}sudo apt-get install -y docker-sbx${C_RST}"
      log "  3) ${C_CYAN}sudo usermod -aG kvm \$USER${C_RST}"
      log "  4) ${C_CYAN}newgrp kvm${C_RST}"
      log "  5) ${C_CYAN}sbx login${C_RST}"
      ;;
    *)
      log "${C_YELLOW}Unsupported OS: $os${C_RST}"
      log "${C_DIM}See: https://github.com/docker/sbx${C_RST}"
      exit 1
      ;;
  esac

  # ── Ask for approval ─────────────────────────────────────────────────────
  log ""
  printf '%sRun these steps now? [y/N] %s' "$C_GREEN" "$C_RST" >&2
  local reply
  read -r reply < /dev/tty
  case "$reply" in
    y|Y|yes|YES) ;;
    *) log "${C_DIM}aborted${C_RST}"; exit 1 ;;
  esac

  # ── Execute the install plan ─────────────────────────────────────────────
  case "$os" in
    Darwin)
      brew install docker/tap/sbx || { log "${C_RED}brew install failed${C_RST}"; exit 1; }
      sbx login                   || { log "${C_RED}sbx login failed${C_RST}"; exit 1; }
      sbx policy set-default balanced || { log "${C_RED}sbx policy set-default failed${C_RST}"; exit 1; }
      ;;
    MINGW*|MSYS*|CYGWIN*)
      winget install -h Docker.sbx || { log "${C_RED}winget install failed${C_RST}"; exit 1; }
      sbx login                    || { log "${C_RED}sbx login failed${C_RST}"; exit 1; }
      ;;
    Linux)
      curl -fsSL https://get.docker.com | sudo REPO_ONLY=1 sh || {
        log "${C_RED}docker repo setup failed${C_RST}"; exit 1; }
      sudo apt-get install -y docker-sbx || {
        log "${C_RED}apt-get install docker-sbx failed${C_RST}"; exit 1; }
      sudo usermod -aG kvm "$USER" || { log "${C_RED}usermod kvm failed${C_RST}"; exit 1; }
      # newgrp spawns a subshell, so it cannot take effect from in here.
      log "${C_YELLOW}Note: run 'newgrp kvm' (or log out/in) for kvm access.${C_RST}"
      sbx login || { log "${C_RED}sbx login failed${C_RST}"; exit 1; }
      ;;
  esac

  # ── Verify sbx is now reachable ──────────────────────────────────────────
  if ! command -v sbx >/dev/null 2>&1; then
    log "${C_YELLOW}sbx installed but not on PATH.${C_RST}"
    log "${C_DIM}Open a new terminal and re-run ${script_name}.${C_RST}"
    exit 1
  fi

  log "${C_GREEN}✓ sbx installed and ready${C_RST}"
  log "${C_DIM}Re-run ${script_name} to start.${C_RST}"
  exit 0
}

# Prints the sandbox name for a label - a directory name, or a repo and branch
# pair. The omp- prefix groups these in `sbx ls`, and a label already carrying
# it keeps its own, so ~/src/omp-sbx is omp-sbx rather than omp-omp-sbx.
#
# Every launcher and helper has to agree on this, because the name is how they
# find each other's sandboxes.
sandbox_name_for() {
  local slug
  slug="$(printf '%s' "$1" | tr '_' '-' | tr -cd '[:alnum:]_-')"
  case "$slug" in
    omp|omp-*) printf '%s' "$slug" ;;
    *)         printf 'omp-%s' "$slug" ;;
  esac
}

# Canonicalizes a kit reference so two of them can be compared. sbx resolves a
# local path when it records it - a kit passed as /opt/homebrew/share/... comes
# back from sbx inspect as /opt/homebrew/opt/... - so comparing the strings the
# launcher built against the strings sbx stored produces a difference that isn't
# there. Resolving both sides converges. Remote references (git, OCI, a URL) have
# nothing to resolve locally and are returned as given.
normalize_kit_ref() {
  local ref="$1"
  case "$ref" in
    *"://"* | git:* | oci:*) printf '%s' "$ref" ;;
    *) printf '%s' "$(realpath "$ref" 2>/dev/null || printf '%s' "$ref")" ;;
  esac
}

# True when a newline-separated list contains an exact item.
list_contains() {
  local needle="$1" haystack="$2" line
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    [ "$line" = "$needle" ] && return 0
  done <<EOF
$haystack
EOF
  return 1
}

# The kit references sbx recorded for a sandbox, one per line: the workload kit
# first, then the mixins in the order they were attached. Prints nothing when the
# sandbox is gone or an older sbx reports no kits - callers treat empty as "no
# verdict" rather than as "nothing attached".
recorded_kits() {
  local name="$1" out
  # JSON first: it puts every kit on its own line and does not abbreviate.
  out="$(sbx inspect "$name" --format json 2>/dev/null | awk '
    function emit(item) {
      gsub(/^[[:space:]]*"?|"?[[:space:]]*,?[[:space:]]*$/, "", item)
      if (length(item)) print item
    }
    /"kits"[[:space:]]*:[[:space:]]*\[/ {
      line = $0
      sub(/.*"kits"[[:space:]]*:[[:space:]]*\[/, "", line)
      if (line ~ /\]/) { sub(/\].*/, "", line); if (length(line)) emit(line); exit }
      inkits = 1
      next
    }
    inkits && /^[[:space:]]*\]/ { exit }
    inkits { emit($0) }')"
  if [ -n "$out" ]; then
    printf '%s\n' "$out"
    return 0
  fi
  # Fallback for a sbx without --format json: the table lists them on one line.
  sbx inspect "$name" 2>/dev/null | awk '
    /^[[:space:]]*Kits:/ {
      sub(/^[[:space:]]*Kits:[[:space:]]*/, "")
      sub(/[[:space:]]*$/, "")
      if (length($0)) { gsub(/,[[:space:]]*/, "\n", $0); print $0 }
      exit
    }'
  return 0
}

# Compares the mixins requested for a launch against the mixins the sandbox was
# created with. Prints one line per difference, "missing\t<ref>" for a mixin sbx
# does not have and "stale\t<ref>" for one it has but this launch no longer asks
# for. Returns 0 when they differ, 1 when they match or sbx reported nothing.
#
# It only reports. A mixin that ships files cannot be attached to a running
# sandbox (sbx kit add refuses those), and recreating drops whatever the agent
# installed inside the container, so the decision stays with the caller's --new.
kit_mixin_drift() {
  local name="$1" workload="$2"; shift 2
  local recorded workload_norm have want ref drift=1
  recorded="$(recorded_kits "$name")"
  [ -n "$recorded" ] || return 1
  workload_norm="$(normalize_kit_ref "$workload")"
  have="$(while IFS= read -r ref; do
            [ -n "$ref" ] || continue
            [ "$(normalize_kit_ref "$ref")" = "$workload_norm" ] && continue
            printf '%s\n' "$(normalize_kit_ref "$ref")"
          done <<EOF
$recorded
EOF
  )"
  want=""
  for ref in "$@"; do
    want="${want}$(normalize_kit_ref "$ref")
"
  done
  drift=0
  for ref in "$@"; do
    list_contains "$(normalize_kit_ref "$ref")" "$have" || { printf 'missing\t%s\n' "$ref"; drift=1; }
  done
  while IFS= read -r ref; do
    [ -n "$ref" ] || continue
    list_contains "$ref" "$want" || { printf 'stale\t%s\n' "$ref"; drift=1; }
  done <<EOF
$have
EOF
  return "$drift"
}

# The kit descriptor inside a local kit reference - a directory or a .zip - as
# text. Empty for a remote reference (nothing to read locally) and for a kit with
# no descriptor. Prefers spec.yaml/spec.yml (v2's fixed name), then any other root
# *.yaml carrying a schemaVersion, because v3 accepts any descriptor name and the
# kit's name is then the file's stem (measured on sbx 0.49.1).
kit_descriptor_text() {
  local ref="$1" f name
  case "$ref" in
    *"://"* | git:* | oci:*) return 0 ;;
  esac
  if [ -d "$ref" ]; then
    for f in "$ref/spec.yaml" "$ref/spec.yml"; do
      [ -f "$f" ] && { cat "$f"; return 0; }
    done
    for f in "$ref"/*.yaml "$ref"/*.yml; do
      [ -f "$f" ] || continue
      grep -q schemaVersion "$f" && { cat "$f"; return 0; }
    done
    return 0
  fi
  case "$ref" in
    *.zip)
      command -v unzip >/dev/null 2>&1 || return 0
      for f in spec.yaml spec.yml; do
        if unzip -p "$ref" "$f" 2>/dev/null | grep -q schemaVersion; then
          unzip -p "$ref" "$f" 2>/dev/null; return 0
        fi
      done
      while IFS= read -r name; do
        case "$name" in
          *.yaml|*.yml)
            if unzip -p "$ref" "$name" 2>/dev/null | grep -q schemaVersion; then
              unzip -p "$ref" "$name" 2>/dev/null; return 0
            fi ;;
        esac
      done <<EOF
$(unzip -Z1 "$ref" 2>/dev/null)
EOF
      ;;
  esac
  return 0
}

# The schemaVersion a local kit declares - "2", "3", or empty when it cannot be
# read. Remote references and a descriptor without the field answer empty, which
# callers treat as "no verdict", never as "fine".
kit_schema_version() {
  kit_descriptor_text "$1" | awk -F: '
    /^[[:space:]]*schemaVersion[[:space:]]*:/ {
      v = $2; gsub(/["'\''[:space:]]/, "", v); print v; exit
    }'
}

# True when a kit stages files under files/home/<rel>/ - the v2 channel, applied
# by the runtime at container start. A zip's own directory entries are skipped;
# only real files count, since an empty directory costs nothing at create time.
kit_ships_v2_home_path() {
  local ref="$1" rel="$2"
  case "$ref" in
    *"://"* | git:* | oci:*) return 1 ;;
  esac
  if [ -d "$ref" ]; then
    [ -n "$(find "$ref/files/home/$rel" -type f -print -quit 2>/dev/null)" ] && return 0
    return 1
  fi
  case "$ref" in
    *.zip)
      command -v unzip >/dev/null 2>&1 || return 1
      unzip -Z1 "$ref" 2>/dev/null | grep -qE "^files/home/$rel/.+[^/]$" && return 0
      ;;
  esac
  return 1
}

# True when a kit's own dockerfile COPYes into an absolute path - the v3 channel.
kit_dockerfile_copies_into() {
  local ref="$1" path="$2" f
  case "$ref" in
    *"://"* | git:* | oci:*) return 1 ;;
  esac
  if [ -d "$ref" ]; then
    for f in "$ref"/*.dockerfile "$ref/Dockerfile"; do
      [ -f "$f" ] || continue
      grep -qE "^[[:space:]]*COPY[^(]*$path" "$f" && return 0
    done
    return 1
  fi
  return 1
}

# The two kit-form hazards of sbx 0.49, checked statically before create. One
# "kind\tref\tdetail" line per finding:
#
#   mount-shadow    a kit stages files into a path the launcher mounts from the
#                  host - the mount wins and, proven on sbx 0.49.1, create fails
#                  outright ("failed to run sandbox container")
#   v2-wipes-v3    a v2 kit in the composition resets every v3 *mixin*'s image
#                  content to the workload base - the sandbox starts, the mixin's
#                  files are silently missing while its env, network and hooks still
#                  apply. The workload kit itself survives (it IS the base), so it
#                  is never a victim here - only the attached mixins are.
#
# Both are reported, not fixed: the caller decides between a refusal and a warning.
# Remote references give no verdict.
kit_composition_risks() {
  local workload="$1"; shift
  local ref ver v2=0 v2ref="" v3ref=""
  for ref in "$workload" "$@"; do
    ver="$(kit_schema_version "$ref")"
    case "$ver" in
      2)
        v2=1; [ -n "$v2ref" ] || v2ref="$ref"
        if kit_ships_v2_home_path "$ref" ".omp"; then
          printf 'mount-shadow\t%s\tships files under files/home/.omp/ while the host ~/.omp is mounted\n' "$ref"
        fi
        ;;
      3)
        if kit_dockerfile_copies_into "$ref" "/home/agent/.omp"; then
          printf 'mount-shadow\t%s\tcopies into /home/agent/.omp while the host ~/.omp is mounted\n' "$ref"
        fi
        ;;
    esac
  done
  if [ "$v2" = 1 ]; then
    for ref in "$@"; do
      [ "$ref" = "$v2ref" ] && continue
      if [ "$(kit_schema_version "$ref")" = 3 ] && kit_has_content "$ref"; then
        v3ref="$ref"
        break
      fi
    done
    if [ -n "$v3ref" ]; then
      printf 'v2-wipes-v3\t%s\tdrops the staged files of the v3 mixin %s\n' "$v2ref" "$v3ref"
    fi
  fi
  return 0
}

# True when a v3 kit ships file content of its own (a dockerfile with a COPY).
kit_has_content() {
  local ref="$1" f
  case "$ref" in
    *"://"* | git:* | oci:*) return 1 ;;
  esac
  if [ -d "$ref" ]; then
    for f in "$ref"/*.dockerfile "$ref/Dockerfile"; do
      [ -f "$f" ] || continue
      grep -qE '^[[:space:]]*COPY' "$f" && return 0
    done
    return 1
  fi
  return 1
}

# Removes a sandbox that was created from a different workload kit directory.
# Returns 0 when it removed one, so the caller can treat the sandbox as absent.
#
# sbx records the kit at create time and keeps it, so passing a kit reference on
# a later run changes nothing. A sandbox from another checkout therefore runs
# that kit's descriptor - including hooks the current kit has already fixed -
# and fails somewhere far from the cause. Recreating is the only way to repoint
# it. This only tracks the workload path, not attached mixins: v3 sandboxes
# can't swap mixins in place anyway (sbx documents this), so a mixin-only
# change (e.g. toggling oMLX) needs an explicit --new, same as upstream sbx.
drop_stale_sandbox() {
  local name="$1" kit_dir="$2" recorded
  recorded="$(sbx inspect "$name" 2>/dev/null | awk '
    /^[[:space:]]*Kits:/ {
      sub(/^[[:space:]]*Kits:[[:space:]]*/, "")
      sub(/[[:space:]]*$/, "")
      print
      exit
    }')"

  # No sandbox, or an sbx that does not report the kit: leave it alone.
  if [ -z "$recorded" ] || [ "$recorded" = "$kit_dir" ]; then
    return 1
  fi

  log "${C_YELLOW}sandbox '${name}' was created from a different kit:${C_RST}"
  log "${C_DIM}  recorded: ${recorded}${C_RST}"
  log "${C_DIM}  current : ${kit_dir}${C_RST}"
  log "${C_DIM}recreating it - sbx cannot repoint an existing sandbox${C_RST}"
  sbx rm -f "$name" >/dev/null 2>&1 || true
  return 0
}
