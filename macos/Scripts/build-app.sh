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

mkdir -p "$APP_BUNDLE/Contents/MacOS"
cp "$EXECUTABLE" "$APP_BUNDLE/Contents/MacOS/AppGuardianAgent"
cp "$INFO_TEMPLATE" "$APP_BUNDLE/Contents/Info.plist"
printf 'APPL????' > "$APP_BUNDLE/Contents/PkgInfo"

# Ad-hoc signing makes this bundle verifiable for local testing only.
/usr/bin/codesign --force --deep --sign - "$APP_BUNDLE"
/usr/bin/codesign --verify --deep --strict "$APP_BUNDLE"

printf 'Built local App Guardian app bundle:\n%s\n' "$APP_BUNDLE"
printf 'Launch with: open "%s"\n' "$APP_BUNDLE"
printf 'This ad-hoc signed bundle is not Developer ID signed or notarized.\n'