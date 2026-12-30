#!/bin/zsh
set -euo pipefail
umask 077
cd "${0:A:h}/../.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p .build/attr35
work=$(mktemp -d "$PWD/.build/attr35/test.XXXXXXXX")
echo "$work"
target=arm64-apple-macos26.0
for part in Bulk EventBatch; do
  xcrun clang++ -target "$target" -std=c++20 -O3 -c "Sources/$part.cpp" -o "$work/$part.o"
done
xcrun clang -target "$target" -O2 -fobjc-arc -c Bridge/Peer.m -o "$work/Peer.o"
xcrun swiftc -O -g -target "$target" -import-objc-header Bridge/App.h Sources/{AppAttribution,AttributionIndex,DataKnowledge,ProjectAttribution,Tree,Scanner,ApplicationSpace,ProjectEvidence,ProjectSpace,AnalysisJob,RecentJournal}.swift Bridge/Wire.swift Tests/ProjectSpace/Probe.swift "$work/"*.o -lc++ -framework Security -o "$work/probe"
cd "$work"
./probe
if [[ ${1:-} == --local ]]; then
  ./probe --volume > full.json
  ./probe --volume --limited > limited.json
fi
