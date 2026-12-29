#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
export MACOSX_DEPLOYMENT_TARGET=26.0
target=arm64-apple-macos26.0
identity=${ORBIT_SIGN_IDENTITY:-$(cat .signing-identity)}
[[ ${#identity} == 40 ]]
out=.build/orbit-alpha
app="$out/Orbit Alpha.app"
bin="$app/Contents/MacOS"
mkdir -p "$bin" "$app/Contents/Resources" dist
if [[ ! -f .build/Orbit.icns || ${1:-} != --debug ]]; then
  xcrun swift Design/AppIcon/Render.swift
  iconutil -c icns .build/Orbit.iconset -o .build/Orbit.icns
fi
cp .build/Orbit.icns "$app/Contents/Resources/Orbit.icns"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Orbit</string>
<key>CFBundleIdentifier</key><string>local.orbit.diskprototype.alpha</string>
<key>CFBundleName</key><string>Orbit Alpha</string>
<key>CFBundleIconFile</key><string>Orbit.icns</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>29</string>
<key>CFBundleShortVersionString</key><string>2.0.0</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>NSPrincipalClass</key><string>NSApplication</string>
</dict></plist>
PLIST
flags=(-O)
extra=()
peerflags=()
if [[ ${1:-} == --debug ]]; then flags=(-Onone -whole-module-optimization -D ORBIT_TEST); extra=(Tests/Alpha/Checks.swift); peerflags=(-DORBIT_TEST); fi
xcrun clang $peerflags -target "$target" -Wall -Werror -O2 -fobjc-arc -c Bridge/Peer.m -o "$out/Peer.o"
for part in Bulk EventBatch; do
  xcrun clang++ -target "$target" -std=c++20 -O3 -Wall -c "Sources/$part.cpp" -o "$out/$part.o"
done
xcrun swiftc -target "$target" $flags -import-objc-header Bridge/Peer.h Bridge/*.swift "$out/Peer.o" -framework Security -o "$bin/orbit-cli"
xcrun swiftc -target "$target" $flags -import-objc-header Bridge/App.h Sources/*.swift Bridge/Wire.swift $extra "$out/"{Bulk,EventBatch,Peer}.o -lc++ -framework Security -o "$bin/Orbit"
codesign --force --options runtime --timestamp=none --sign "$identity" -i local.orbit.alpha.bridge "$bin/orbit-cli"
codesign --force --options runtime --timestamp=none --sign "$identity" "$app"
codesign --verify --deep --strict "$app"
if [[ ${1:-} == --debug ]]; then exit 0; fi
xcrun swift Tests/CheckIcon.swift "$app"
for executable in "$bin/"*; do
  [[ $(xcrun lipo -archs "$executable") == arm64 ]]
  [[ $(xcrun vtool -show-build "$executable" | awk '/minos/{print $2}') == 26.0 ]]
done
name=Orbit-2.0.0-alpha.1-macOS-arm64.zip
ditto -ck --sequesterRsrc --keepParent "$app" "$out/$name"
for entry in Info.plist Resources/Orbit.icns; do
  unzip -p "$out/$name" "Orbit Alpha.app/Contents/$entry" | cmp - "$app/Contents/$entry"
done
mv "$out/$name" "dist/$name"
(cd dist && shasum -a 256 "$name" > "$name.sha256")
