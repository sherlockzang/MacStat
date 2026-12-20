#!/bin/bash
# Run after build-release.sh on the signing Mac. No private keys in the repository.
set -euo pipefail
cd "$(dirname "$0")/.."
app=dist/MacStat.app
bin="$PWD/Vendor/Sparkle/bin"
info="$app/Contents/Info.plist"
version=$(plutil -extract CFBundleShortVersionString raw "$info")
key=$(plutil -extract SUPublicEDKey raw "$info")
[[ "$key" == "$("$bin/generate_keys" --account local.macstat.app -p)" ]] || { echo 'Wrong signing key' >&2; exit 1; }
codesign --verify --deep --strict "$app"
out="$(mktemp -d "$PWD/dist/release.XXXXXXXX")"
name="MacStat-$version.zip"
ditto -c -k --keepParent "$app" "$out/$name"
"$bin/generate_appcast" --account local.macstat.app --maximum-deltas 0 \
    --download-url-prefix "https://github.com/sherlockzang/MacStat/releases/download/v$version/" "$out"
cd "$out"
test -s appcast.xml
shasum -a 256 "$name" > "$name.sha256"
echo "$out"
