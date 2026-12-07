#!/usr/bin/env bash
# build-release-artifacts.sh -- produce the full set of Windows release
# artifacts for one version (T38).
#
# This is the single definition of "what a Windows release ships", shared by
# its callers:
#
#   * .github/workflows/release-windows.yml -- fires on a vX.Y.Z or win-v*
#     tag push, and is the ONLY thing that builds a release (T1328 retired
#     the on-box path that packaged inside the msitools Docker image).
#   * .github/workflows/fork-ci.yml -- compiles and packages the same thing
#     on every push, so a release-time break is found before release time.
#
# Both end up with byte-identical artifact SETS because the layout, the
# names, and the build flags live here and nowhere else.
#
# Produces, in --out-dir (default zig-out):
#   Ghoztty-<semver>-x64.msi           per-user installer (build-msi.sh)
#   Ghoztty-portable-<semver>-x64.zip  no-installer layout (build-portable-zip.sh)
#   Ghoztty-Setup-<semver>-x64.exe     the installer's front door: embeds that
#                                      ZIP and lays it out as the side-by-side
#                                      install (T2197/T4157/T4162)
#   Ghoztty-symbols-<semver>-x64.zip   PDBs + images as a symbol store
#                                      (build-symbols-zip.py, T1936)
#
# Usage:
#   dist/windows-installer/build-release-artifacts.sh --semver <X.Y.Z>
#       [--build-num <N|clock>] [--stamp <s>] [--out-dir <dir>]
#       [--skip-build | --build-only]
#
#   --skip-build  reuse zig-out/bin/ghoztty.exe + zig-out/share. The exe
#                 must ALREADY carry -Dversion-string=<semver>+<hash> (the
#                 on-box script builds natively on Windows, then packages
#                 here); this script verifies that rather than assuming it.
#   --build-only  the mirror image: cross-compile the exe (and assert its
#                 embedded version) and STOP, packaging nothing. It exists so
#                 a caller can get the compile verdict before it has touched
#                 the packaging toolchain at all -- fork-ci runs this first,
#                 then installs msitools, then runs --skip-build over the
#                 same zig-out (T1481). Same one definition of the build
#                 command either way; the split is in when it runs, not what
#                 it does.
#
# Requires: wixl + msiinfo + python3 (packaging), and zig (the exe unless
# --skip-build; the setup exe, which embeds the portable ZIP, always). Everything runs on Linux/macOS -- no Windows box needed.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(git -C "$SCRIPT_DIR" rev-parse --show-toplevel)"

SEMVER=""
BUILD_NUM=1
STAMP=""
OUT_DIR=""
SKIP_BUILD=0
BUILD_ONLY=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --semver)      SEMVER="${2:?--semver needs a value}"; shift 2 ;;
    --semver=*)    SEMVER="${1#*=}"; shift ;;
    --build-num)   BUILD_NUM="${2:?--build-num needs a value}"; shift 2 ;;
    --build-num=*) BUILD_NUM="${1#*=}"; shift ;;
    --stamp)       STAMP="${2:?--stamp needs a value}"; shift 2 ;;
    --stamp=*)     STAMP="${1#*=}"; shift ;;
    --out-dir)     OUT_DIR="${2:?--out-dir needs a value}"; shift 2 ;;
    --out-dir=*)   OUT_DIR="${1#*=}"; shift ;;
    --skip-build)  SKIP_BUILD=1; shift ;;
    --build-only)  BUILD_ONLY=1; shift ;;
    -h|--help)     awk 'NR==1 {next} /^#/ {print; next} {exit}' "${BASH_SOURCE[0]}"; exit 0 ;;
    *)             echo "error: unknown arg: $1" >&2; exit 2 ;;
  esac
done

if [[ "$SKIP_BUILD" -eq 1 && "$BUILD_ONLY" -eq 1 ]]; then
  echo "error: --skip-build and --build-only are opposites; pass at most one" >&2
  exit 2
fi

[[ -n "$SEMVER" ]] || { echo "error: --semver <X.Y.Z> is required" >&2; exit 2; }
[[ "$SEMVER" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || {
  echo "error: --semver must be X.Y.Z (got '$SEMVER')" >&2; exit 2; }

cd "$REPO_ROOT"
HASH="$(git rev-parse --short HEAD)"
# build-msi.sh is asked twice below (FILEVERSION, then the package), and each
# run reads the date-derived fields off the clock: pin it once so both runs
# describe the same moment, even one that straddles midnight (T2320).
export GHOZTTY_BUILD_EPOCH="${GHOZTTY_BUILD_EPOCH:-$(date +%s)}"
[[ -n "$STAMP" ]] || STAMP="$(date -d "@$GHOZTTY_BUILD_EPOCH" +%Y%m%d 2>/dev/null || date -r "$GHOZTTY_BUILD_EPOCH" +%Y%m%d)-$HASH"
[[ -n "$OUT_DIR" ]] || OUT_DIR="$REPO_ROOT/zig-out"
mkdir -p "$OUT_DIR"

MSI="$OUT_DIR/Ghoztty-$SEMVER-x64.msi"
ZIP="$OUT_DIR/Ghoztty-portable-$SEMVER-x64.zip"
SYMBOLS="$OUT_DIR/Ghoztty-symbols-$SEMVER-x64.zip"
SETUP="$OUT_DIR/Ghoztty-Setup-$SEMVER-x64.exe"

# The FILEVERSION rule lives in build-msi.sh; ask for it (see its
# --print-file-version) instead of keeping a second copy of the formula.
FILE_VERSION="$(bash "$SCRIPT_DIR/build-msi.sh" --print-file-version --build-num "$BUILD_NUM")"

echo "== windows release artifacts: $SEMVER+$HASH (stamp $STAMP, FILEVERSION $FILE_VERSION) =="

# The one set of build flags. Both builds below use it -- the exe here and
# the setup exe after the MSI (step 2a) -- so the setup is compiled for the
# same target, mode and FILEVERSION as the payload it carries.
ZIG_ARGS=(
  -Dapp-runtime=win32 -Dtarget=x86_64-windows-gnu -Doptimize=ReleaseFast
  -Dstrip=false
  "-Dwindows-file-version=$FILE_VERSION"
  "-Dversion-string=$SEMVER+$HASH"
  "-Dagent-semver=$SEMVER"
  "-Dwindows-update-check=true"
)

# -- 1. the exe ----------------------------------------------------------
if [[ "$SKIP_BUILD" -eq 0 ]]; then
  command -v zig >/dev/null || { echo "error: zig not found (needed without --skip-build)" >&2; exit 1; }
  echo "==> zig build (ReleaseFast, x86_64-windows-gnu, win32 apprt)"
  # -Dwindows-update-check=true: only channel builds phone home (T24).
  # -Dagent-semver: the agent sibling's VERSIONINFO matches the tag (T89h).
  # -Dstrip=false: a stripped release produces undebuggable crash dumps --
  # the same reason the on-box delivery build carries it (CLAUDE.md).
  # The public Google OAuth client id, baked so a SHIPPED build can start the
  # relay-brokered sign-in (T795). release.yml's macOS job has passed this from
  # the same GOOGLE_CLIENT_ID secret since T93; the Windows path never did, so
  # every published MSI and portable ZIP shipped with sign-in unavailable while
  # the DMG beside it worked. The confidential client secret lives only on the
  # relay and never here - this id is public and appears in the browser URL.
  #
  # Passed only when non-empty, and that is load-bearing: an explicit
  # `-Dgoogle-client-id=""` SATISFIES the build option and so short-circuits
  # src/build/Config.zig's fallback to a git-ignored google-client-id.txt, which
  # is how a developer's on-box release build gets one (D72). A fork with no
  # secret configured must still build, so an absent id is a loud note rather
  # than an error.
  GOOGLE_CLIENT_ID_ARGS=()
  if [[ -n "${GOOGLE_CLIENT_ID:-}" ]]; then
    GOOGLE_CLIENT_ID_ARGS+=("-Dgoogle-client-id=$GOOGLE_CLIENT_ID")
    echo "    relay sign-in: baking the client id from \$GOOGLE_CLIENT_ID"
  else
    echo "    relay sign-in: NO \$GOOGLE_CLIENT_ID in the environment;" \
      "falling back to google-client-id.txt if this tree has one, else this" \
      "build ships with sign-in unavailable"
  fi
  # The crash collector (T4107): a Sentry-shaped DSN whose key is public by
  # design, so a crash on a user's machine has somewhere to go. The workflow
  # passes the GHOZTTY_CRASH_DSN repo variable as $CRASH_DSN. Same
  # only-when-non-empty rule as the client id above: an absent one builds a
  # release whose `+crash-report --send` says NOT CONFIGURED and keeps every
  # report pending on the machine - a note, never an error.
  CRASH_DSN_ARGS=()
  if [[ -n "${CRASH_DSN:-}" ]]; then
    CRASH_DSN_ARGS+=("-Dcrash-dsn=$CRASH_DSN")
    echo "    crash reports: baking the collector DSN from \$CRASH_DSN"
  else
    echo "    crash reports: NO \$CRASH_DSN in the environment; this build" \
      "keeps crash reports on the machine unless GHOZTTY_CRASH_DSN is set there"
  fi
  zig build "${ZIG_ARGS[@]}" \
    "${GOOGLE_CLIENT_ID_ARGS[@]+"${GOOGLE_CLIENT_ID_ARGS[@]}"}" \
    "${CRASH_DSN_ARGS[@]+"${CRASH_DSN_ARGS[@]}"}"
fi

EXE="$REPO_ROOT/zig-out/bin/ghoztty.exe"
[[ -f "$EXE" ]] || { echo "error: $EXE not found" >&2; exit 1; }

# The exe must carry the release semver: it is what the in-app update check
# compares against the win-v<semver> tag (T24), and under --skip-build it is
# the only thing standing between a stale zig-out and a mislabelled release.
# Scanned out of the binary rather than executed, so this works on a Linux
# CI runner where the exe cannot run at all.
python3 - "$EXE" "$SEMVER+$HASH" <<'PYEOF'
import sys
exe, want = sys.argv[1], sys.argv[2]
data = open(exe, "rb").read()
needle = want.encode("utf-8")
if needle not in data and needle.decode().encode("utf-16-le") not in data:
    sys.exit(f"error: {exe} does not embed version string {want} "
             "(stale zig-out, or the build lost -Dversion-string)")
print(f"==> exe embeds {want}")
PYEOF

# --build-only stops here, with the compile verdict delivered and no
# packaging tool yet consulted. A caller that then installs wixl and re-runs
# this script with --skip-build gets the identical artifacts, because
# everything below reads zig-out rather than rebuilding it.
if [[ "$BUILD_ONLY" -eq 1 ]]; then
  echo "==> --build-only: exe is built and verified; packaging skipped"
  exit 0
fi

# -- 1b. sign the payload ------------------------------------------------
# Before the packages are cut, not after: the MSI and the portable ZIP are
# both built FROM these three files, so signing them here is what makes both
# packages carry signed bits. Signing only the MSI wrapper would leave every
# portable-ZIP user, and every exe the MSI lays down, exactly as unknown to
# SmartScreen as before (T1203).
#
# ghoztty.com carries ghoztty.exe's identity as the console twin, and the
# agent is a required sibling the installer runs on its own, so all three are
# in scope. So are the side-by-side launcher's two links and the uninstaller
# (T4163): the portable ZIP carries them, and a migrated install runs them as
# its root ghoztty.exe / ghoztty.com / uninstall.exe. Absent certificate
# config is a no-op with a banner -- see the script.
bash "$SCRIPT_DIR/sign-artifacts.sh" \
  "$REPO_ROOT/zig-out/bin/ghoztty.exe" \
  "$REPO_ROOT/zig-out/bin/ghoztty.com" \
  "$REPO_ROOT/zig-out/bin/ghoztty-agent.exe" \
  "$REPO_ROOT/zig-out/bin/ghoztty-launcher.exe" \
  "$REPO_ROOT/zig-out/bin/ghoztty-launcher.com" \
  "$REPO_ROOT/zig-out/bin/ghoztty-uninstall.exe" || exit 1

# -- 2. MSI + portable ZIP ----------------------------------------------
echo "==> MSI"
bash "$SCRIPT_DIR/build-msi.sh" --skip-build \
  --semver "$SEMVER" --build-num "$BUILD_NUM" --version "$STAMP" --out "$MSI"

# The MSI is signed as a package in its own right, on top of the signed
# payload above: it is the file the user downloads and double-clicks, so it
# is the one SmartScreen judges. The portable ZIP has no Authenticode
# equivalent -- a zip cannot be signed -- which is why the three binaries
# inside it were signed before it was built.
bash "$SCRIPT_DIR/sign-artifacts.sh" "$MSI" || exit 1

# -- 2a. the portable ZIP ------------------------------------------------
# Before the setup exe, because the setup carries it (step 2b).
echo "==> portable ZIP"
bash "$SCRIPT_DIR/build-portable-zip.sh" \
  --semver "$SEMVER" --stamp "$STAMP" --out "$ZIP"

# -- 2b. the setup exe (T2198, T4162) ------------------------------------
# Ghoztty-Setup-<semver>-x64.exe is the installer's front door (T2197). It
# EMBEDS the portable ZIP and lays it out as the side-by-side install (T4157):
# the stable launchers at the root, app-<semver>\ beside them, current.json,
# the shortcut, the PATH and Apps and Features entries, uninstall.exe. That
# layout updates by unpacking the next version beside the running one, with
# no Windows Installer in the path. Until T4162 the setup embedded the MSI; it
# moved once an MSI-installed copy converts itself on its next update
# (T4164/T4165). A side-by-side setup run over a root the MSI owns refuses it
# and tells the user to update from inside Ghoztty, which does that.
#
# Built from the ZIP exactly as published, which step 2a built from the
# payload signed in step 1b. The MSI stays a release asset: a not-yet-migrated
# MSI install's in-app updater reads this channel, and managed deployment
# (msiexec /i) downloads it.
#
# `zig build setup`, never a bare `zig build`: the named step installs ONLY
# the setup exe. ghoztty.exe, the twin and the agent in zig-out/bin are signed
# by now, and a full install would copy the unsigned cached images back over
# them, under the symbol store built below.
echo "==> setup exe"
command -v zig >/dev/null || { echo "error: zig not found (the setup exe is built after the packages, even under --skip-build)" >&2; exit 1; }
SETUP_BUILT="$REPO_ROOT/zig-out/bin/ghoztty-setup.exe"
rm -f "$SETUP_BUILT"
zig build setup "${ZIG_ARGS[@]}" "-Dsetup-zip=$ZIP"
[[ -f "$SETUP_BUILT" ]] || { echo "error: zig build setup produced no $SETUP_BUILT" >&2; exit 1; }
cp "$SETUP_BUILT" "$SETUP"
# The one assertion that makes the pair one install: the setup carries the
# published ZIP's bytes, unaltered. Checked before the setup is signed, and
# again after (a signature appends to the image and must not touch the
# payload), so the file that ships is the file that was checked.
python3 "$SCRIPT_DIR/verify-setup-embed.py" "$SETUP" "$ZIP"
bash "$SCRIPT_DIR/sign-artifacts.sh" "$SETUP" || exit 1
python3 "$SCRIPT_DIR/verify-setup-embed.py" "$SETUP" "$ZIP"

# -- 2c. symbols --------------------------------------------------------
# The packages above are PDB-free on purpose (D64), which left a shipped
# build with no symbols anywhere: a stack from a user's hot or hung app was
# bare ghoztty+0x... offsets for good (T1936). The PDBs are kept here
# instead, as a third asset laid out as a symbol store. After signing, so the
# images in the store are the exact bytes the packages carry. The script
# refuses a PDB whose GUID/age is not the one the image names, so a stale
# zig-out cannot publish symbols that resolve nothing.
echo "==> symbols"
BIN="$REPO_ROOT/zig-out/bin"
python3 "$SCRIPT_DIR/build-symbols-zip.py" --out "$SYMBOLS"   --semver "$SEMVER" --commit "$HASH"   --pair "$BIN/ghoztty.exe" "$BIN/ghoztty.pdb"   --pair "$BIN/ghoztty.com" "$BIN/ghoztty.pdb"   --pair "$BIN/ghoztty-agent.exe" "$BIN/ghoztty-agent.pdb"

# -- 3. report ------------------------------------------------------------
for f in "$MSI" "$SETUP" "$ZIP" "$SYMBOLS"; do
  [[ -f "$f" ]] || { echo "error: $f missing after build" >&2; exit 1; }
done
echo ""
echo "== windows release artifacts for $SEMVER =="
ls -lh "$MSI" "$SETUP" "$ZIP" "$SYMBOLS" | sed 's/^/    /'
