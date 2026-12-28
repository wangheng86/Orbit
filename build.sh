#!/bin/zsh
set -eu
cd "${0:A:h}"
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
identity=${ORBIT_SIGN_IDENTITY:-$(cat .signing-identity)}
[[ ${#identity} == 40 ]] || { echo '需要固定的签名证书指纹'; exit 1; }
mkdir -p .build Orbit.app/Contents/{MacOS,Resources}
xcrun swift Design/AppIcon/Render.swift
iconutil -c icns .build/Orbit.iconset -o .build/Orbit.icns
cp .build/Orbit.icns Orbit.app/Contents/Resources/Orbit.icns
cat > Orbit.app/Contents/Info.plist <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Orbit</string>
<key>CFBundleIdentifier</key><string>local.orbit.diskprototype</string>
<key>CFBundleName</key><string>Orbit</string>
<key>CFBundleIconFile</key><string>Orbit.icns</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>20</string>
<key>CFBundleShortVersionString</key><string>0.10.2</string>
<key>NSPrincipalClass</key><string>NSApplication</string>
</dict></plist>
PLIST
xcrun clang++ -std=c++20 -O3 -Wall -c Sources/Bulk.cpp -o .build/Bulk.o
compile_orbit() {
    xcrun swiftc -O -import-objc-header Sources/Bulk.h "$@" .build/Bulk.o -lc++
}
compile_orbit Sources/*.swift -o Orbit.app/Contents/MacOS/Orbit
compile_orbit Sources/{Tree,Scanner}.swift Tests/main.swift -o .build/test
codesign --force --options runtime --timestamp=none --sign "$identity" Orbit.app
codesign --verify --strict Orbit.app
compile_orbit Sources/{Tree,Scanner}.swift Tests/Compare.swift -o .build/compare
compile_orbit Sources/{Tree,Scanner,Activity}.swift Tests/ActivityChecks.swift -o .build/activity-test
