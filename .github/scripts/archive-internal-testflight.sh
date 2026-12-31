#!/usr/bin/env bash
# Prepare a local, ad-hoc-signed device archive. This is NOT a distributable build.
# Apple cloud distribution signing happens only in the guarded TestFlight export.
set -euo pipefail
umask 077
WORK="${1:?Expected temporary work directory}"
BUILD_NUMBER="${2:?Expected numeric build number}"
TEAM="${3:-}"
APP_BUNDLE_ID=com.kaplanmustafa.healthbridge
[[ -d "$WORK" && "$BUILD_NUMBER" =~ ^[1-9][0-9]*$ ]] || { echo "::error::Invalid archive inputs"; exit 1; }
if [[ -n "$TEAM" && ! "$TEAM" =~ ^[A-Z0-9]{10}$ ]]; then
  echo "::error::Invalid archive team"; exit 1
fi
# Never pass -allowProvisioningUpdates or API credentials during archive.
# A GitHub-hosted runner must not allocate a new Apple Development certificate.
xcodebuild -project HealthBridge.xcodeproj -scheme HealthBridge \
  -configuration Release -destination 'generic/platform=iOS' \
  -archivePath "$WORK/HealthBridge.xcarchive" \
  -derivedDataPath "$WORK/DerivedData" \
  CODE_SIGN_STYLE=Automatic CODE_SIGN_IDENTITY=- AD_HOC_CODE_SIGNING_ALLOWED=YES CODE_SIGNING_ALLOWED=YES \
  DEVELOPMENT_TEAM="$TEAM" PRODUCT_BUNDLE_IDENTIFIER="$APP_BUNDLE_ID" CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
  SWIFT_ACTIVE_COMPILATION_CONDITIONS='$(inherited) HEALTHBRIDGE_INTERNAL_TESTFLIGHT' archive
APP="$WORK/HealthBridge.xcarchive/Products/Applications/HealthBridge.app"
[[ -d "$APP" && ! -e "$APP/embedded.mobileprovision" ]] || { echo "::error::Unexpected archive or embedded development profile"; exit 1; }
SIGNATURE_INFO="$(codesign -d --verbose=4 "$APP" 2>&1)"
grep -Fxq "Signature=adhoc" <<< "$SIGNATURE_INFO" || { echo "::error::Expected local ad-hoc archive signature"; exit 1; }
codesign --verify --strict --deep "$APP"
# Check signed entitlements, not merely the source entitlements file.
codesign -d --entitlements :- "$APP" > "$WORK/ArchiveEntitlements.plist"
python3 - "$APP/Info.plist" "$WORK/ArchiveEntitlements.plist" "$APP_BUNDLE_ID" "$BUILD_NUMBER" <<'PY'
import plistlib, sys
with open(sys.argv[1], "rb") as f:
    info = plistlib.load(f)
with open(sys.argv[2], "rb") as f:
    entitlements = plistlib.load(f)
if (info.get("CFBundleIdentifier") != sys.argv[3]
    or info.get("CFBundleVersion") != sys.argv[4]
    or entitlements.get("com.apple.developer.healthkit") is not True):
    raise SystemExit("::error::Archive bundle, build number or signed HealthKit entitlement mismatch")
print("Verified intermediate device archive: bundle, build and signed HealthKit entitlement")
PY
