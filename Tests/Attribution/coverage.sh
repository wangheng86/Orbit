#!/bin/zsh
set -eu
umask 077
cd "${0:A:h}/../.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p .build/attr2
work=$(mktemp -d "$PWD/.build/attr2/coverage.XXXXXXXX")
echo "$work"
# Rename the old parser types without changing their matching behavior.
git show 30ecbee:Sources/AppAttribution.swift | sed -e 's/AppAttribution/P1Attribution/g' -e 's/AttributionRequest/P1Request/g' > "$work/P1.swift"
target=arm64-apple-macos26.0
xcrun clang++ -target "$target" -std=c++20 -O3 -c Sources/Bulk.cpp -o "$work/Bulk.o"
xcrun swiftc -O -target "$target" -import-objc-header Sources/Bulk.h Sources/{AppAttribution,AttributionIndex,DataKnowledge,ProjectAttribution,Tree,Scanner}.swift Tests/Attribution/Coverage.swift "$work/P1.swift" "$work/Bulk.o" -lc++ -o "$work/coverage"
"$work/coverage" > "$work/full.json"
"$work/coverage" --limited > "$work/limited.json"
