#!/bin/bash
# Builds an unsigned local installer .pkg that installs App Guardian.app into /Applications.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PKG_OUT="${1:-$SCRIPT_DIR/dist/App Guardian.pkg}"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT

if [[ "$PKG_OUT" != *.pkg ]]; then printf 'Output path must end in .pkg\n' >&2; exit 64; fi
if [[ -e "$PKG_OUT" ]]; then printf 'Refusing to overwrite existing package: %s\n' "$PKG_OUT" >&2; exit 73; fi

mkdir -p "$STAGE/root/Applications" "$STAGE/root/Library/LaunchAgents" \
  "$STAGE/root/Library/LaunchDaemons" "$STAGE/root/Library/PrivilegedHelperTools"
bash "$SCRIPT_DIR/Scripts/build-app.sh" "$STAGE/root/Applications/App Guardian.app"
# Root helper (LaunchDaemon): performs verified updates of admin-owned apps over XPC.
swift build --package-path "$SCRIPT_DIR" --configuration release --product AppGuardianHelper
HELPER="$STAGE/root/Library/PrivilegedHelperTools/com.example.appguardian.helper"
cp "$SCRIPT_DIR/.build/release/AppGuardianHelper" "$HELPER"
if [[ -n "${SIGN_IDENTITY:-}" ]]; then
  /usr/bin/codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" --identifier com.example.appguardian.helper "$HELPER"
else
  /usr/bin/codesign --force --sign - --identifier com.example.appguardian.helper "$HELPER"
fi
cp "$SCRIPT_DIR/Deployment/com.example.appguardian.helper.plist" "$STAGE/root/Library/LaunchDaemons/com.example.appguardian.helper.plist"
chmod 755 "$HELPER"; chmod 644 "$STAGE/root/Library/LaunchDaemons/com.example.appguardian.helper.plist"
# LaunchAgent starts the app (menu-bar only) at every login so automatic updates keep running.
cp "$SCRIPT_DIR/Deployment/com.example.appguardian.agent.launchagent.plist" "$STAGE/root/Library/LaunchAgents/com.example.appguardian.agent.plist"
chmod 644 "$STAGE/root/Library/LaunchAgents/com.example.appguardian.agent.plist"

# Non-relocatable and not version-checked so reinstalling always replaces /Applications/App Guardian.app.
pkgbuild --analyze --root "$STAGE/root" "$STAGE/components.plist" >/dev/null
/usr/libexec/PlistBuddy -c "Add :0:BundleIsRelocatable bool false" \
  -c "Set :0:BundleIsVersionChecked false" "$STAGE/components.plist"
pkgbuild --root "$STAGE/root" --component-plist "$STAGE/components.plist" --ownership recommended \
  --scripts "$SCRIPT_DIR/Scripts/pkg-scripts" \
  --identifier com.example.appguardian.agent --version 0.1.0 \
  --install-location / "$PKG_OUT"
# Optional: INSTALLER_IDENTITY="Developer ID Installer: ..." signs the pkg; NOTARY_PROFILE=<keychain profile>
# (from `xcrun notarytool store-credentials`) notarizes and staples it.
if [[ -n "${INSTALLER_IDENTITY:-}" ]]; then
  /usr/bin/productsign --sign "$INSTALLER_IDENTITY" "$PKG_OUT" "$PKG_OUT.signed" && mv "$PKG_OUT.signed" "$PKG_OUT"
  if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    xcrun notarytool submit "$PKG_OUT" --keychain-profile "$NOTARY_PROFILE" --wait && xcrun stapler staple "$PKG_OUT"
  fi
fi
printf 'Built installer: %s\n' "$PKG_OUT"
