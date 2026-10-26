#!/usr/bin/env bash
# Pin the omp version baked into the kit, and smoke-test that it builds.
#
# v3 kits build on demand from the local directory (sbx run ./kits/omp ...),
# so there's no separate "build + load a template image" step anymore. This
# script's job is narrower: resolve which omp release to pin, apply the same
# release-cooldown safety check build.sh always had, write that version into
# kits/omp/omp.yaml, and create+remove a throwaway sandbox to confirm the kit
# still builds and omp still starts.
#
# OMP_VERSION picks the release to pin: unset leaves the current pin alone,
# X.Y.Z pins explicitly, and "latest" resolves the newest GitHub release.
# "latest" also refuses a release younger than RELEASE_COOLDOWN_DAYS unless
# you confirm, which buys time for a compromised upstream to be caught:
#
#   RELEASE_COOLDOWN_DAYS=0 OMP_VERSION=latest ./build.sh
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
KIT_YAML="$DIR/kits/omp/omp.yaml"
RELEASE_COOLDOWN_DAYS="${RELEASE_COOLDOWN_DAYS:-3}"

# Colors (only when stderr is a tty)
if [ -t 2 ]; then
  C_DIM=$'\033[2m'; C_CYAN=$'\033[36m'; C_YELLOW=$'\033[33m'; C_RED=$'\033[31m'; C_GREEN=$'\033[32m'; C_BOLD=$'\033[1m'; C_RST=$'\033[0m'
else
  C_DIM=''; C_CYAN=''; C_YELLOW=''; C_RED=''; C_GREEN=''; C_BOLD=''; C_RST=''
fi

# ── sbx presence ────────────────────────────────────────────────────────────
# A pointer, not an installer: sbx ships per-platform instructions of its own
# and this repo should not be in the package-manager business.
if ! command -v sbx >/dev/null 2>&1; then
  echo "build.sh: sbx CLI not found." >&2
  case "$(uname -s)" in
    Darwin)         echo "  brew install docker/tap/sbx && sbx login" >&2 ;;
    MINGW*|MSYS*|CYGWIN*) echo "  winget install -h Docker.sbx && sbx login" >&2 ;;
    *)              echo "  see https://github.com/docker/sbx" >&2 ;;
  esac
  exit 1
fi

CURRENT_VERSION="$(sed -n 's/^    default: "\([0-9.]*\)"/\1/p' "$KIT_YAML" | head -1)"
CURRENT_VERSION="${CURRENT_VERSION:?could not read the current pinned version from $KIT_YAML}"

if [ -z "${OMP_VERSION:-}" ]; then
  OMP_VERSION="$CURRENT_VERSION"
  echo ">> using pinned omp v${OMP_VERSION} (set OMP_VERSION=latest to fetch the newest release)" >&2
elif [ "$OMP_VERSION" = "latest" ]; then
  echo ">> fetching latest omp release tag" >&2

  RELEASE_JSON="$(curl -fsSL https://api.github.com/repos/can1357/oh-my-pi/releases/latest)"
  OMP_VERSION="$(printf '%s\n' "$RELEASE_JSON" | sed -n 's/.*"tag_name": *"v\([^"]*\)".*/\1/p' | head -1)"
  PUBLISHED_AT="$(printf '%s\n' "$RELEASE_JSON" | sed -n 's/.*"published_at": *"\([^"]*\)".*/\1/p' | head -1)"

  OMP_VERSION="${OMP_VERSION:?could not determine OMP_VERSION}"

  # An unparseable date skips the cooldown rather than blocking the build.
  if [ "${RELEASE_COOLDOWN_DAYS}" -gt 0 ] && [ -n "$PUBLISHED_AT" ]; then
    # BSD date first, then GNU date - this runs on macOS and Linux.
    RELEASE_TS="$(date -u -j -f "%Y-%m-%dT%H:%M:%SZ" "$PUBLISHED_AT" +%s 2>/dev/null || \
                  date -u -d "$PUBLISHED_AT" +%s 2>/dev/null || echo "")"
    NOW_TS="$(date -u +%s)"

    if [ -n "$RELEASE_TS" ]; then
      AGE_DAYS=$(( (NOW_TS - RELEASE_TS) / 86400 ))
      AGE_HOURS=$(( (NOW_TS - RELEASE_TS) / 3600 ))

      if [ "$AGE_DAYS" -lt "$RELEASE_COOLDOWN_DAYS" ]; then
        echo "" >&2
        echo "${C_YELLOW}⚠ WARNING: omp v${OMP_VERSION} was published ${AGE_HOURS}h ago${C_RST}" >&2
        echo "${C_YELLOW}  (released: ${PUBLISHED_AT}, cooldown: ${RELEASE_COOLDOWN_DAYS} days)${C_RST}" >&2
        echo "${C_DIM}  This release is very new and may not have been vetted by the community yet.${C_RST}" >&2
        echo "${C_DIM}  If this is a compromised upstream, running it could execute malicious code.${C_RST}" >&2
        echo "" >&2

        if [ -t 0 ]; then
          printf '%sProceed anyway? [y/N] %s' "${C_YELLOW}" "${C_RST}" >&2
          read -r answer < /dev/tty
          case "$answer" in
            y|Y|yes|YES)
              echo "${C_DIM}proceeding with v${OMP_VERSION}${C_RST}" >&2
              ;;
            *)
              echo "${C_RED}aborted. Pin a specific version with: OMP_VERSION=18.6.1 $0${C_RST}" >&2
              exit 1
              ;;
          esac
        else
          echo "${C_RED}non-interactive shell; aborting. Set RELEASE_COOLDOWN_DAYS=0 to skip this check${C_RST}" >&2
          exit 1
        fi
      else
        echo "${C_DIM}>> omp v${OMP_VERSION} released ${AGE_DAYS}d ago (within cooldown)${C_RST}" >&2
      fi
    fi
  fi
fi

OMP_VERSION="${OMP_VERSION:?could not determine OMP_VERSION}"

if [ "$OMP_VERSION" != "$CURRENT_VERSION" ]; then
  echo ">> pinning kits/omp/omp.yaml to omp v${OMP_VERSION} (was v${CURRENT_VERSION})"
  sed -i.bak "s/default: \"${CURRENT_VERSION}\"gene/default: \"${OMP_VERSION}\"/" "$KIT_YAML"
  rm -f "${KIT_YAML}.bak"
else
  echo ">> kits/omp/omp.yaml already pinned to v${OMP_VERSION}"
fi

echo ">> building + smoke-testing the kit (sbx builds local kit directories on demand)"
VERIFY_NAME="omp-verify"
cleanup_verify() { sbx rm -f "$VERIFY_NAME" 2>/dev/null || true; }
trap cleanup_verify EXIT
cleanup_verify
sbx create --name "$VERIFY_NAME" "$DIR/kits/omp"
sbx exec "$VERIFY_NAME" -- omp --version
cleanup_verify
trap - EXIT
echo "✓ done"
