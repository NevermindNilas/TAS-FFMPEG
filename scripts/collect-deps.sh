#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# scripts/collect-deps.sh <leg> <share>...
#
# CI only. Downloads the dependencies that the helper jobs of a leg built (see
# SHARES in .github/workflows/build.yml) into build/deps-in/, from where
# scripts/build-deps.sh unpacks them.
#
# Waits for a helper only while that job is RUNNING. One that failed, or that
# is still queued, is left alone, and build-deps.sh builds its share here. So
# a leg can never hang on a helper that is itself waiting for a free runner.
# A failed helper still fails the run, and with it the release.
# ---------------------------------------------------------------------------
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

LEG="$1"; shift
IN="$BUILD_ROOT/deps-in"
API="repos/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID"
mkdir -p "$IN"

fetch_share() {  # <artifact>
  local tmp="$IN/$1.part"
  rm -rf "$tmp"
  gh run download "$GITHUB_RUN_ID" -R "$GITHUB_REPOSITORY" -n "$1" -D "$tmp" 2>/dev/null || return 1
  mv "$tmp/deps.tar" "$IN/$1.tar"
  rm -rf "$tmp"
}

for share in "$@"; do
  art="deps-$LEG-$share" errors=0
  while ! fetch_share "$art"; do
    # On an HTTP error gh prints the body of the answer, so do not keep it.
    state="$(gh api "$API/jobs?per_page=100" \
      --jq ".jobs[] | select(.name == \"build ($LEG, deps $share)\") | .status")" || state=unknown
    case "$state" in
      in_progress) sleep 10 ;;
      unknown) errors=$((errors + 1))
               [ "$errors" -lt 30 ] || { warn "$art: the GitHub API does not answer; building its share here"; break; }
               sleep 10 ;;
      *) # It may have ended between the two calls.
         sleep 5
         fetch_share "$art" || warn "$art: helper job is '$state' and left no artifact; building its share here"
         break ;;
    esac
  done
  if [ -f "$IN/$art.tar" ]; then log "got $art"; fi
done
