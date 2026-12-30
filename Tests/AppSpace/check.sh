#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export ORBIT_SIGN_IDENTITY="${ORBIT_SIGN_IDENTITY:-$(cat .signing-identity)}"
umask 077
mkdir -p .build/attr3
work=$(mktemp -d "$PWD/.build/attr3/window.XXXXXXXX")
echo "$work"
cp -R Sources Bridge Design build-beta.sh "$work/"
mkdir -p "$work/Tests/Alpha" "$work/preview"
cp Tests/AppSpace/Window.swift "$work/Tests/Alpha/Checks.swift"
cd "$work"
if [[ ${1:-} == --local ]]; then
  sed 's/-Onone -whole-module-optimization/-O -whole-module-optimization/' build-beta.sh >build-local.sh
  zsh build-local.sh --debug
else
  zsh build-beta.sh --debug
fi
app="$work/.build/orbit-beta/Orbit Beta.app/Contents/MacOS/Orbit"
cd preview
"$app" --alpha-check
if [[ ${1:-} == --local ]]; then
  "$app" --alpha-check --live | tee "$work/full.log"
  grep -q 'PASS live AppKit limited false' "$work/full.log"
  "$app" --alpha-check --live --limited | tee "$work/limited.log"
  grep -q 'PASS live AppKit limited true' "$work/limited.log"
fi
