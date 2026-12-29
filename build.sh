#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
export MACOSX_DEPLOYMENT_TARGET=26.0
target=arm64-apple-macos26.0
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
<key>CFBundleVersion</key><string>27</string>
<key>CFBundleShortVersionString</key><string>0.14.0</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>NSPrincipalClass</key><string>NSApplication</string>
</dict></plist>
PLIST
xcrun clang++ -target "$target" -std=c++20 -O3 -Wall -c Sources/Bulk.cpp -o .build/Bulk.o
xcrun clang++ -target "$target" -std=c++20 -O3 -Wall -c Sources/EventBatch.cpp -o .build/EventBatch.o
compile_orbit() {
    xcrun swiftc -target "$target" -O -import-objc-header Sources/Bulk.h "$@" .build/Bulk.o -lc++
}
compile_orbit Sources/*.swift .build/EventBatch.o -o Orbit.app/Contents/MacOS/Orbit
compile_orbit Sources/{Tree,Scanner}.swift Tests/main.swift -o .build/test
compile_orbit Sources/{Tree,Scanner,Cleanup}.swift Tests/CleanupChecks.swift -o .build/cleanup-test
codesign --force --options runtime --timestamp=none --sign "$identity" Orbit.app
# A rebuild can otherwise retain the directory date of the first prototype.
touch Orbit.app
codesign --verify --strict Orbit.app
binary=Orbit.app/Contents/MacOS/Orbit
[[ $(xcrun lipo -archs "$binary") == arm64 ]]
[[ $(xcrun vtool -show-build "$binary" | awk '/minos/{print $2}') == 26.0 ]]
xcrun swift Tests/CheckIcon.swift Orbit.app
compile_orbit Sources/{Tree,Scanner}.swift Tests/Compare.swift -o .build/compare
compile_orbit Sources/{Tree,Scanner,Activity}.swift Tests/ActivityChecks.swift -o .build/activity-test
compile_orbit Sources/{Tree,Scanner,RecentJournal}.swift Tests/RecentChecks.swift .build/EventBatch.o -o .build/recent-test

# Publish the ZIP only after verifying its icon and bundle metadata.
version=$(plutil -extract CFBundleShortVersionString raw Orbit.app/Contents/Info.plist)
name="Orbit-$version-macOS-arm64.zip"
mkdir -p dist
ditto -c -k --sequesterRsrc --keepParent Orbit.app ".build/$name"
for entry in Orbit.app/Contents/{Info.plist,Resources/Orbit.icns}; do
    unzip -p ".build/$name" "$entry" | cmp - "$entry"
done
mv -f ".build/$name" "dist/$name"
echo "已验证并打包 dist/$name"
