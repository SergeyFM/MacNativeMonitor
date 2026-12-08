#!/bin/bash
# Build MacNativeMonitor.app without Xcode — Command Line Tools only.
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="MacNativeMonitor"
BUILD_DIR="build"
APP="$BUILD_DIR/$APP_NAME.app"

rm -rf "$BUILD_DIR"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

SDK="$(xcrun --show-sdk-path)"

# Collect sources (sorted for reproducible builds). Bash 3.2 compatible.
SWIFT_FILES=()
while IFS= read -r f; do SWIFT_FILES+=("$f"); done < <(find Sources -name '*.swift' | sort)

swiftc -O -sdk "$SDK" \
  -I Sources/include \
  -Xcc -fmodule-map-file="$PWD/Sources/include/module.modulemap" \
  "${SWIFT_FILES[@]}" \
  -o "$APP/Contents/MacOS/$APP_NAME" \
  -framework AppKit -framework IOKit -framework CoreFoundation -lIOReport

cp Info.plist "$APP/Contents/Info.plist"

# Ad-hoc signature so Gatekeeper lets a locally built app run.
codesign --force --sign - "$APP" >/dev/null 2>&1 || true

echo "built: $APP"
