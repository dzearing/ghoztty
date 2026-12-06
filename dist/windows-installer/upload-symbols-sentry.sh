#!/usr/bin/env bash
#
# Upload a release's symbol store to a Sentry-compatible crash collector
# (T4105, split from T4090 step 4).
#
# Every win-v release already publishes Ghoztty-symbols-<version>-x64.zip as a
# GitHub release asset (T1936): PDBs + images, laid out as a symbol store, each
# PDB proven to match the image that names it. That asset is what the loop's
# cdb recipe reads (scripts/fetch-symbols.ps1), and it is the one store that
# always exists. This script is the SECOND destination: a Sentry project, so
# minidumps uploaded there arrive symbolicated without anyone fetching a zip.
#
# Today the crash collector is the relay (T4107: no Sentry project exists,
# because that needs an account in the user's name), and the relay stores dumps
# rather than symbolicating them. So on today's releases this script SKIPS, and
# says why in one line. It becomes live the moment the three settings below
# exist -- a secrets/variables change, never a workflow change.
#
# WHY A SCRIPT AND NOT INLINE YAML (the T353 rule): inline, the only thing that
# could ever run it is a real release with a real token, and the skip branch --
# the one every release takes today -- would be the only branch ever exercised.
# As a file, section G of test\win32\release-symbols.ps1 runs every branch
# against a stub sentry-cli on every run of that harness.
#
# Usage:
#   upload-symbols-sentry.sh <symbols.zip>
#
# Environment:
#   SENTRY_AUTH_TOKEN   secret; unset/empty -> SKIP (exit 0)
#   SENTRY_ORG          repo variable GHOZTTY_SENTRY_ORG; unset -> SKIP
#   SENTRY_PROJECT      repo variable GHOZTTY_SENTRY_PROJECT; unset -> SKIP
#   SENTRY_URL          optional, a self-hosted Sentry (sentry-cli reads it)
#   SENTRY_CLI          the sentry-cli to run (default: sentry-cli on PATH,
#                       installed from sentry.io when absent). The harness
#                       points it at a stub.
#
# Exit: 0 uploaded or skipped (the line says which); 1 the zip is missing, or
# the upload was configured and failed; 2 usage.

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "usage: upload-symbols-sentry.sh <symbols.zip>" >&2
  exit 2
fi
ZIP="$1"

# The zip is checked before the configuration: a release that lost its
# symbols must fail here whether or not Sentry is configured, or the skip
# branch would hide it on every release that runs today.
if [ ! -f "$ZIP" ]; then
  echo "SYMBOLS SENTRY FAIL: $ZIP does not exist" >&2
  exit 1
fi

skip() {
  echo "SYMBOLS SENTRY SKIP: $1 (the symbols are still on the GitHub release as $(basename "$ZIP"))"
  exit 0
}

[ -n "${SENTRY_AUTH_TOKEN:-}" ] || skip "no SENTRY_AUTH_TOKEN secret"
[ -n "${SENTRY_ORG:-}" ] || skip "no GHOZTTY_SENTRY_ORG repo variable"
[ -n "${SENTRY_PROJECT:-}" ] || skip "no GHOZTTY_SENTRY_PROJECT repo variable"

# An unset repo variable reaches the step as an EMPTY SENTRY_URL, which
# sentry-cli would take as the server address rather than as "use sentry.io".
[ -n "${SENTRY_URL:-}" ] || unset SENTRY_URL

CLI="${SENTRY_CLI:-sentry-cli}"
if ! command -v "$CLI" >/dev/null 2>&1; then
  if [ -n "${SENTRY_CLI:-}" ]; then
    echo "SYMBOLS SENTRY FAIL: SENTRY_CLI=$SENTRY_CLI is not runnable" >&2
    exit 1
  fi
  # Installed only on the run that will use it, so a release that skips never
  # reaches out to sentry.io at all.
  BIN_DIR="${RUNNER_TEMP:-/tmp}/sentry-cli-bin"
  mkdir -p "$BIN_DIR"
  curl -sSfL https://sentry.io/get-cli/ | INSTALL_DIR="$BIN_DIR" bash
  CLI="$BIN_DIR/sentry-cli"
fi

# sentry-cli scans inside zip archives, so the store is uploaded as published:
# the bytes Sentry gets are the bytes on the release, not a re-extraction.
# --wait makes a server-side processing failure fail this step rather than
# surface days later as an unsymbolicated crash.
echo "==> uploading $(basename "$ZIP") to Sentry ($SENTRY_ORG/$SENTRY_PROJECT)"
if "$CLI" debug-files upload \
    --org "$SENTRY_ORG" --project "$SENTRY_PROJECT" \
    --type pdb --type pe --wait "$ZIP"; then
  echo "SYMBOLS SENTRY OK: $(basename "$ZIP") uploaded to $SENTRY_ORG/$SENTRY_PROJECT"
else
  rc=$?
  echo "SYMBOLS SENTRY FAIL: sentry-cli exited $rc" >&2
  exit 1
fi
