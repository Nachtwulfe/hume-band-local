#!/usr/bin/env bash
# Build the Hume app with xcodebuild.
# Usage:
#   bash ios/scripts/build-ios.sh
#   DESTINATION='platform=iOS,id=YOUR_UDID' DEVELOPMENT_TEAM=YOUR_TEAM_ID \
#   PRODUCT_BUNDLE_IDENTIFIER=com.yourname.hume bash ios/scripts/build-ios.sh
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROJECT="$ROOT/Hume.xcodeproj"
SCHEME="${SCHEME:-Hume}"
CONFIG="${CONFIG:-Debug}"
DESTINATION="${DESTINATION:-generic/platform=iOS}"
DERIVED_DATA_PATH="${DERIVED_DATA_PATH:-/tmp/hume-build}"
TEAM="${DEVELOPMENT_TEAM:-}"
BUNDLE_ID="${PRODUCT_BUNDLE_IDENTIFIER:-}"

ARGS=(
  -project "$PROJECT"
  -scheme "$SCHEME"
  -configuration "$CONFIG"
  -destination "$DESTINATION"
  -derivedDataPath "$DERIVED_DATA_PATH"
  build
)

if [ -n "$TEAM" ]; then
  ARGS+=(-DEVELOPMENT_TEAM "$TEAM")
fi
if [ -n "$BUNDLE_ID" ]; then
  ARGS+=(-PRODUCT_BUNDLE_IDENTIFIER "$BUNDLE_ID")
fi

xcodebuild "${ARGS[@]}"
echo
echo "Build output: $DERIVED_DATA_PATH/Build/Products/${CONFIG}-iphoneos/Hume.app"