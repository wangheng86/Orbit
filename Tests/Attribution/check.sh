#!/bin/zsh
set -eu
cd "${0:A:h}/../.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
umask 077
mkdir -p .build/attr2
work=$(mktemp -d "$PWD/.build/attr2/window.XXXXXXXX")
echo "$work"
xcrun swiftc -target arm64-apple-macos26.0 -O Sources/{AppAttribution,AttributionIndex,DataKnowledge}.swift Tests/Attribution/Checks.swift -o "$work/test"
"$work/test" "$@"
# Use an isolated copy with the test entry point. Never package or install this build.
export ORBIT_SIGN_IDENTITY="${ORBIT_SIGN_IDENTITY:-$(cat .signing-identity)}"
cp -R Sources Bridge Design build-beta.sh "$work/"
mkdir -p "$work/Tests/Alpha" "$work/preview"
cp Tests/Attribution/Window.swift "$work/Tests/Alpha/Checks.swift"
cd "$work"
zsh build-beta.sh --debug
app="$work/.build/orbit-beta/Orbit Beta.app/Contents/MacOS/Orbit"
cd preview
"$app" --alpha-check
