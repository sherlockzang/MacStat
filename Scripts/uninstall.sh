#!/usr/bin/env bash
set -euo pipefail

pkill -x MacStat 2>/dev/null || true

if [[ -x "/Library/Application Support/MacStat/macstat-helper" ]]; then
  sudo "/Library/Application Support/MacStat/macstat-helper" auto-all || true
fi

if [[ -f "/Library/LaunchDaemons/local.macstat.helper.plist" ]]; then
  sudo launchctl bootout system/local.macstat.helper 2>/dev/null || true
  sudo rm -f /Library/LaunchDaemons/local.macstat.helper.plist /var/run/local.macstat.helper.sock
  sudo rm -rf "/Library/Application Support/MacStat"
fi

rm -rf "/Applications/MacStat.app"
echo "MacStat uninstalled and fans restored to automatic mode."
