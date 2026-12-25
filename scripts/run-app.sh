#!/usr/bin/env bash
# Builds Alliodesk and opens it in an iPhone simulator, on the hosted Stellar testnet backend. It needs no account, key
# or settings file: only a Mac with Xcode 26 or later, an iPhone simulator on iOS 18 or later, and XcodeGen
# (brew install xcodegen).
#
#   scripts/run-app.sh                   the iPhone simulator that is open, else the first one there is
#   scripts/run-app.sh "iPhone 17 Pro"   the simulator with this name or id
#
# This build has no Apple, Google, email or passkey sign-in: those need credentials that aren't in the repository. Import
# a testnet account or watch an address instead (README, How to run).
set -euo pipefail
cd "$(dirname "$0")/../app/ios"

die() { printf 'run-app: %s\n' "$*" >&2; exit 1; }
for tool in xcodebuild xcrun python3; do command -v "$tool" >/dev/null || die "needs Xcode 26 or later ($tool is missing)"; done
command -v xcodegen >/dev/null || die "needs XcodeGen: brew install xcodegen"

SIM="$(xcrun simctl list devices available -j | python3 -I -c '
import json, re, sys
wanted = sys.argv[1]
phones = []
for runtime, devices in json.load(sys.stdin)["devices"].items():
    version = re.search(r"iOS-(\d+)", runtime)
    if version and int(version.group(1)) >= 18:
        phones += [d for d in devices if d["name"] == wanted or d["udid"] == wanted or (not wanted and "iPhone" in d["name"])]
phones.sort(key=lambda d: d["state"] != "Booted")
print(phones[0]["udid"] if phones else "")
' "${1:-}")"
[ -n "$SIM" ] || die "no iPhone simulator on iOS 18 or later${1:+ called $1} (Xcode > Settings > Components adds one)"

xcodegen generate --quiet --spec project.demo.yml
# The package versions the app is released with (scripts/pin-packages.sh).
PINS=Alliodesk.xcodeproj/project.xcworkspace/xcshareddata/swiftpm
mkdir -p "$PINS"
cp Package.resolved "$PINS/Package.resolved"

LOG="$PWD/DerivedData-demo/build.log"
mkdir -p "$(dirname "$LOG")"
printf 'run-app: building (the first build downloads the packages and takes several minutes); log: %s\n' "$LOG"
xcodebuild -project Alliodesk.xcodeproj -scheme Alliodesk -configuration Debug \
  -destination "id=$SIM" -derivedDataPath DerivedData-demo -skipPackagePluginValidation \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= build >"$LOG" 2>&1 || {
  grep -E '(^|: )error:' "$LOG" | sort -u | head -20 >&2 || true
  die "the build failed; the whole log is $LOG"
}

xcrun simctl boot "$SIM" 2>/dev/null || true
xcrun simctl bootstatus "$SIM" >/dev/null
# Xcode 27 shows simulators in DeviceHub; earlier versions have the Simulator app.
open -a Simulator 2>/dev/null || open "$(xcode-select -p)/../Applications/DeviceHub.app" 2>/dev/null ||
  printf 'run-app: open the simulator yourself from Xcode to see it.\n'
xcrun simctl install "$SIM" DerivedData-demo/Build/Products/Debug-iphonesimulator/Alliodesk.app
xcrun simctl launch "$SIM" fun.dyorhq.app >/dev/null
printf 'run-app: Alliodesk is open in the simulator.\n'
