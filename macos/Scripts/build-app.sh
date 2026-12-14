#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_BUNDLE="${1:-$SCRIPT_DIR/dist/App Guardian.app}"
EXECUTABLE="$SCRIPT_DIR/.build/release/AppGuardianAgent"
INFO_TEMPLATE="$SCRIPT_DIR/Resources/AppGuardian-Info.plist"

if [[ "$APP_BUNDLE" != *.app ]]; then
  printf 'Output path must end in .app\n' >&2
  exit 64
fi

if [[ -e "$APP_BUNDLE" ]]; then
  printf 'Refusing to overwrite existing bundle: %s\n' "$APP_BUNDLE" >&2
  printf 'Move or remove it, or provide a different output path.\n' >&2
  exit 73
fi

swift build --package-path "$SCRIPT_DIR" --configuration release --product AppGuardianAgent

if [[ ! -x "$EXECUTABLE" ]]; then
  printf 'SwiftPM did not produce the expected executable: %s\n' "$EXECUTABLE" >&2
  exit 70
fi

mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
cp "$SCRIPT_DIR/Resources/AppGuardian.icns" "$APP_BUNDLE/Contents/Resources/AppGuardian.icns"
cp "$EXECUTABLE" "$APP_BUNDLE/Contents/MacOS/AppGuardianAgent"
cp "$INFO_TEMPLATE" "$APP_BUNDLE/Contents/Info.plist"
printf 'APPL????' > "$APP_BUNDLE/Contents/PkgInfo"

# Set SIGN_IDENTITY="Developer ID Application: Zinnia ... (TEAMID)" for a distributable build;
# without it the bundle is ad-hoc signed, which is good for local testing only.
if [[ -n "${SIGN_IDENTITY:-}" ]]; then
  /usr/bin/codesign --force --deep --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
else
  /usr/bin/codesign --force --deep --sign - "$APP_BUNDLE"
fi
/usr/bin/codesign --verify --deep --strict "$APP_BUNDLE"

printf 'Built local App Guardian app bundle:\n%s\n' "$APP_BUNDLE"
printf 'Launch with: open "%s"\n' "$APP_BUNDLE"
printf 'This ad-hoc signed bundle is not Developer ID signed or notarized.\n'