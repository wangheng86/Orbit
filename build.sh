#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
./build-alpha.sh "$@"
if [[ ${1:-} == --debug ]]; then exit 0; fi
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
target=arm64-apple-macos26.0
compile_orbit() {
    xcrun swiftc -target "$target" -O -import-objc-header Sources/Bulk.h "$@" .build/orbit-alpha/Bulk.o -lc++
}
compile_orbit Sources/{Tree,Scanner}.swift Tests/main.swift -o .build/test
compile_orbit Sources/{Tree,Scanner,Cleanup}.swift Tests/CleanupChecks.swift -o .build/cleanup-test
compile_orbit Sources/{Tree,Scanner}.swift Tests/Compare.swift -o .build/compare
compile_orbit Sources/{Tree,Scanner,Activity}.swift Tests/ActivityChecks.swift -o .build/activity-test
compile_orbit Sources/{Tree,Scanner,RecentJournal}.swift Tests/RecentChecks.swift .build/orbit-alpha/EventBatch.o -o .build/recent-test
