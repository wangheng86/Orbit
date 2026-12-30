#!/bin/zsh
set -euo pipefail
umask 077
cd "${0:A:h}/../.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p .build/attr3
work=$(mktemp -d "$PWD/.build/attr3/live.XXXXXXXX")
echo "$work"
target=arm64-apple-macos26.0
for part in Bulk EventBatch; do
  xcrun clang++ -target "$target" -std=c++20 -O3 -c "Sources/$part.cpp" -o "$work/$part.o"
done
xcrun clang -target "$target" -O2 -fobjc-arc -c Bridge/Peer.m -o "$work/Peer.o"
xcrun swiftc -O -target "$target" -import-objc-header Bridge/App.h Sources/{AppAttribution,AttributionIndex,DataKnowledge,ProjectAttribution,Tree,Scanner,ApplicationSpace,AnalysisJob,RecentJournal}.swift Bridge/Wire.swift Tests/AppSpace/Live.swift "$work/"*.o -lc++ -framework Security -o "$work/live"
"$work/live" "$@" | tee "$work/full.txt"
"$work/live" --limited "$@" | tee "$work/limited.txt"
