#!/usr/bin/env bash
# MakeiOSDeploy.sh — build this project's iOS app with Development signing and install it on every reachable paired iPhone/iPad via `xcrun devicectl`. No App Store Connect record, no TestFlight — the app never touches the store. Re-running overwrites the installed copy in place (same bundle id).
#
# Generated from ~/Dev/0-Process/MakeiOSDeploy.template.sh — only the "Project config" block differs between projects. To change behaviour for every app, edit the template and re-copy it, keeping each project's config block.
#
# Usage:
#   ./MakeiOSDeploy.sh                   # build, install on every reachable paired device, launch
#   ./MakeiOSDeploy.sh --device <UDID>   # limit install to this device (repeatable)
#   ./MakeiOSDeploy.sh --no-launch       # install, don't launch
#   ./MakeiOSDeploy.sh --build-only      # build + sign, skip install
#   ./MakeiOSDeploy.sh --no-build        # install the last build without rebuilding
#   ./MakeiOSDeploy.sh --print-config    # print BUNDLE_ID etc. and exit (used by dev-updateios.py)
#
# Env: IOS_PROJ_DIR overrides the project root, so /upgrade can build a release-tag worktree with the clone's copy of this script. Logs go to ~/.claude/scripts/logs/ios/{APP_KEY}.log and build output to ~/Library/Developer/Xcode/DerivedData/ios-deploy-{APP_KEY}, so nothing lands in the repo.
#
# Exit codes: 0 all requested installs succeeded · 1 build failed · 2 no reachable device · 3 at least one install failed.
set -euo pipefail

# ── Project config ────────────────────────────────────────────────────────────
APP_KEY="devdata"            # repo name; names the log and DerivedData folder
KIND="xcode"                     # xcode | tauri
PROJECT_REL="App/DevData.xcodeproj"    # .xcodeproj relative to the project root (xcode)
SCHEME="DevData-iOS"              # iOS scheme (xcode); leave empty when TARGET is used
TARGET=""                        # iOS target, for projects with no shared iOS scheme (xcode)
TAURI_APP_REL=""                 # Tauri app folder relative to the project root (tauri)
BUNDLE_ID="com.jsglazer.devdata"        # iOS bundle identifier
TEAM="PWGXN26URQ"                # Apple Development team
CONFIG="Release"
# ──────────────────────────────────────────────────────────────────────────────

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJ_DIR="${IOS_PROJ_DIR:-$SCRIPT_DIR}"
LOG_DIR="$HOME/.claude/scripts/logs/ios"
LOG="$LOG_DIR/$APP_KEY.log"
DERIVED="$HOME/Library/Developer/Xcode/DerivedData/ios-deploy-$APP_KEY"
[[ -n "${IOS_PROJ_DIR:-}" ]] && DERIVED="$DERIVED-tag"
STAGE="$DERIVED/stage"   # the .app that gets installed is copied here after every build

DEVICES=()
LAUNCH=1
INSTALL=1
BUILD=1
while [[ $# -gt 0 ]]; do
  case "$1" in
    --device)       DEVICES+=("${2:?--device needs a UDID}"); shift 2 ;;
    --no-launch)    LAUNCH=0; shift ;;
    --build-only)   INSTALL=0; LAUNCH=0; shift ;;
    --no-build)     BUILD=0; shift ;;
    --print-config) printf 'APP_KEY=%s\nKIND=%s\nBUNDLE_ID=%s\n' "$APP_KEY" "$KIND" "$BUNDLE_ID"; exit 0 ;;
    -h|--help)      sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 64 ;;
  esac
done
mkdir -p "$LOG_DIR" "$DERIVED"

# ── 1. Build ──────────────────────────────────────────────────────────────────
build_xcode() {
  # XcodeGen projects: regenerate from project.yml (it sits next to the .xcodeproj) so the build uses its MARKETING_VERSION.
  local ydir; ydir="$PROJ_DIR/$(dirname "$PROJECT_REL")"
  if command -v xcodegen >/dev/null 2>&1 && [[ -f "$ydir/project.yml" ]]; then
    echo "==> xcodegen generate"
    ( cd "$ydir" && xcodegen generate >/dev/null )
  fi
  local -a sel
  if [[ -n "$TARGET" ]]; then
    sel=(-target "$TARGET" -sdk iphoneos SYMROOT="$DERIVED/Build/Products")
  else
    sel=(-scheme "$SCHEME" -destination "generic/platform=iOS" -derivedDataPath "$DERIVED")
  fi
  echo "==> Building ${SCHEME:-$TARGET} ($CONFIG) for iOS devices..."
  # Generic destination: the build doesn't need a device awake or connected; only the install does.
  xcodebuild -project "$PROJ_DIR/$PROJECT_REL" "${sel[@]}" -configuration "$CONFIG" -allowProvisioningUpdates DEVELOPMENT_TEAM="$TEAM" build >"$LOG" 2>&1 || true
  grep -iE "error:|BUILD (SUCCEEDED|FAILED)" "$LOG" | tail -20 || true
  grep -q "BUILD SUCCEEDED" "$LOG" || { echo "ERROR: build failed — see $LOG" >&2; exit 1; }
  # Pick the .app whose bundle id matches (a scheme can also produce helper apps).
  local app=""
  for cand in "$DERIVED/Build/Products/$CONFIG-iphoneos/"*.app; do
    [[ -d "$cand" ]] || continue
    if [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$cand/Info.plist" 2>/dev/null)" == "$BUNDLE_ID" ]]; then app="$cand"; break; fi
  done
  [[ -n "$app" ]] || { echo "ERROR: no built .app with bundle id $BUNDLE_ID under $DERIVED/Build/Products/$CONFIG-iphoneos" >&2; exit 1; }
  rm -rf "$STAGE" && mkdir -p "$STAGE" && cp -R "$app" "$STAGE/"
}

build_tauri() {
  local appdir="$PROJ_DIR/$TAURI_APP_REL"
  # rustup's bin folder isn't on PATH in every shell (e.g. when /upgrade runs this), and tauri needs cargo.
  command -v cargo >/dev/null 2>&1 || export PATH="$HOME/.cargo/bin:$PATH"
  command -v cargo >/dev/null 2>&1 || { echo "ERROR: cargo not found on PATH or in ~/.cargo/bin — install Rust (rustup) first" >&2; exit 1; }
  [[ -d "$PROJ_DIR/node_modules" ]] || { echo "==> pnpm install"; ( cd "$PROJ_DIR" && pnpm install --frozen-lockfile >>"$LOG" 2>&1 ); }
  echo "==> tauri ios build ($CONFIG, export-method debugging)..."
  ( cd "$appdir" && APPLE_DEVELOPMENT_TEAM="$TEAM" pnpm tauri ios build --export-method debugging ) >"$LOG" 2>&1 || { tail -30 "$LOG" >&2; echo "ERROR: tauri ios build failed — see $LOG" >&2; exit 1; }
  local ipa
  ipa="$(ls -t "$appdir"/src-tauri/gen/apple/build/arm64/*.ipa 2>/dev/null | head -1)"
  [[ -n "$ipa" ]] || { echo "ERROR: no .ipa under $appdir/src-tauri/gen/apple/build/arm64" >&2; exit 1; }
  rm -rf "$STAGE" && mkdir -p "$STAGE"
  ( cd "$STAGE" && unzip -q "$ipa" && mv Payload/*.app . && rm -rf Payload )
}

if [[ $BUILD -eq 1 ]]; then
  if [[ "$KIND" == "tauri" ]]; then build_tauri; else build_xcode; fi
fi
APP="$(ls -d "$STAGE"/*.app 2>/dev/null | head -1)"
[[ -n "$APP" ]] || { echo "ERROR: no staged build in $STAGE — run without --no-build first" >&2; exit 1; }
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Info.plist" 2>/dev/null || echo '?')"
MIN_OS="$(/usr/libexec/PlistBuddy -c 'Print :MinimumOSVersion' "$APP/Info.plist" 2>/dev/null || echo 0)"
echo "==> Built: $(basename "$APP") $VERSION (min iOS $MIN_OS)"
[[ $INSTALL -eq 1 ]] || { echo "Done (build-only)."; exit 0; }

# ── 2. Resolve devices ────────────────────────────────────────────────────────
# Physical, paired iOS devices whose state is "available"/"connected" (an asleep or out-of-range one shows "unavailable"). Prints UDID<TAB>name<TAB>osVersion.
reachable_devices() {
  local tmp; tmp="$(mktemp)"
  xcrun devicectl list devices --json-output "$tmp" >/dev/null 2>&1 || true
  local text; text="$(xcrun devicectl list devices 2>/dev/null || true)"
  /usr/bin/python3 - "$tmp" "$text" <<'PY'
import json, re, sys
try:
    devs = json.load(open(sys.argv[1]))["result"]["devices"]
except Exception:
    sys.exit(0)
text = sys.argv[2]
for d in devs:
    hw, dp, cp = d.get("hardwareProperties", {}), d.get("deviceProperties", {}), d.get("connectionProperties", {})
    if hw.get("platform") != "iOS" or hw.get("reality") != "physical" or cp.get("pairingState") != "paired":
        continue
    udid = hw.get("udid") or d.get("identifier", "")
    line = next((l for l in text.splitlines() if udid in l), "")
    if re.search(r"\bunavailable\b", line) or not re.search(r"\b(available|connected)\b", line):
        continue
    print(f"{udid}\t{dp.get('name', '?')}\t{dp.get('osVersionNumber', '0')}")
PY
  rm -f "$tmp"
}

ver_ge() { [[ "$(printf '%s\n%s\n' "$2" "$1" | sort -V | head -1)" == "$2" ]]; }

echo "==> Looking for reachable paired devices (unlock them / plug them in)..."
FOUND=""
for _ in $(seq 1 12); do
  FOUND="$(reachable_devices)"
  [[ -n "$FOUND" ]] && break
  sleep 5
done
[[ -n "$FOUND" ]] || { echo "No reachable paired iPhone/iPad after ~1 minute. The build is staged; connect and unlock a device, then re-run: $0 --no-build" >&2; exit 2; }

FAILED=0
INSTALLED=0
while IFS=$'\t' read -r udid name os; do
  [[ -n "$udid" ]] || continue
  if [[ ${#DEVICES[@]} -gt 0 ]] && [[ ! " ${DEVICES[*]} " == *" $udid "* ]]; then continue; fi
  if ! ver_ge "$os" "$MIN_OS"; then echo "  SKIPPED $name ($udid): iOS $os < required $MIN_OS"; continue; fi
  echo "==> Installing $VERSION on $name ($udid)..."
  if xcrun devicectl device install app --device "$udid" "$APP" >>"$LOG" 2>&1; then
    echo "  INSTALLED $name"
    INSTALLED=$((INSTALLED + 1))
    if [[ $LAUNCH -eq 1 ]]; then
      xcrun devicectl device process launch --device "$udid" "$BUNDLE_ID" >>"$LOG" 2>&1 || echo "  (launch failed on $name — the device may be locked; the install itself succeeded)"
    fi
  else
    echo "  FAILED $name — see $LOG" >&2
    FAILED=$((FAILED + 1))
  fi
done <<<"$FOUND"

# Requested devices that weren't reachable count as failures.
for want in "${DEVICES[@]+"${DEVICES[@]}"}"; do
  grep -q "^$want" <<<"$FOUND" || { echo "  UNREACHABLE $want" >&2; FAILED=$((FAILED + 1)); }
done

echo ""
echo "Done: $APP_KEY $VERSION installed on $INSTALLED device(s), $FAILED failed."
[[ $FAILED -eq 0 ]] || exit 3
