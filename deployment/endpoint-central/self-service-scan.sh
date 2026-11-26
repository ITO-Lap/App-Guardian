#!/bin/sh
set -eu

AGENT="/Applications/App Guardian.app/Contents/MacOS/App Guardian"
if [ ! -x "$AGENT" ]; then
  echo "App Guardian agent is not installed" >&2
  exit 69
fi

exec "$AGENT" --request-inventory-scan