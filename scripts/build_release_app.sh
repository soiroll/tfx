#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DERIVED_DATA_PATH="${TFX_DERIVED_DATA_PATH:-$ROOT_DIR/artifacts/local-derived}"

# Verify the pinned bundled assets locally before compiling.
python3 "$ROOT_DIR/tools/verify_xterm_assets.py"

# Build a local, ad-hoc signed bundle without contacting a signing or notary service.
xcodebuild \
  -project "$ROOT_DIR/tfx.xcodeproj" \
  -scheme tfx \
  -configuration Release \
  -destination 'platform=macOS' \
  -derivedDataPath "$DERIVED_DATA_PATH" \
  CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= \
  build

APP_PATH="$DERIVED_DATA_PATH/Build/Products/Release/tfx.app"
codesign --verify --deep --strict "$APP_PATH"
ENTITLEMENTS="$(codesign -d --entitlements - --xml "$APP_PATH" 2>/dev/null)"
if [[ "$ENTITLEMENTS" == *"<key>com.apple.security.get-task-allow</key>"* ]]; then
  echo "Release app has the debugging entitlement get-task-allow." >&2
  exit 1
fi
echo "Built local app: $APP_PATH"
