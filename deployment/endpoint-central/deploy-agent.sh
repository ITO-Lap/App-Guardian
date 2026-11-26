#!/bin/sh
set -eu

PKG_PATH="${1:-}"
EXPECTED_TEAM_ID="${2:-}"

if [ -z "$PKG_PATH" ] || [ -z "$EXPECTED_TEAM_ID" ] || [ ! -f "$PKG_PATH" ]; then
  echo "Usage: deploy-agent.sh /path/to/AppGuardian.pkg EXPECTED_TEAM_ID" >&2
  exit 64
fi

ACTUAL_TEAM_ID=$(/usr/sbin/pkgutil --check-signature "$PKG_PATH" | /usr/bin/awk -F': ' '/Developer ID Installer:/ { print $2; exit }')
if [ "$ACTUAL_TEAM_ID" != "$EXPECTED_TEAM_ID" ]; then
  echo "Package signer does not match the configured Team ID" >&2
  exit 65
fi

/usr/sbin/spctl --assess --type install --verbose=2 "$PKG_PATH"
/usr/sbin/installer -pkg "$PKG_PATH" -target /