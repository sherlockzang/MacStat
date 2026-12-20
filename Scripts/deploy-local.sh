#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_SRC="$PROJECT_DIR/dist/MacStat.app"
APP_DST="/Applications/MacStat.app"

if [[ ! -d "$APP_SRC" ]]; then
  echo "dist/MacStat.app not found; run Scripts/build-release.sh first." >&2
  exit 1
fi

pkill -x MacStat 2>/dev/null || true
sleep 0.5
rm -rf "$APP_DST"
cp -R "$APP_SRC" "$APP_DST"
open "$APP_DST"
echo "Deployed and launched $APP_DST"
