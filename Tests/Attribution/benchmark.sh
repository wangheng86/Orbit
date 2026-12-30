#!/bin/zsh
set -eu
umask 077
cd "${0:A:h}/../.."
mkdir -p .build/attr2
# Both builds use the same working tree. Only the P2 files and inspector change.
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
export ORBIT_SIGN_IDENTITY="${ORBIT_SIGN_IDENTITY:-$(cat .signing-identity)}"
root=$PWD
d=$(mktemp -d "$root/.build/attr2/ab.XXXXXXXX")
echo "Output: $d/timing.csv"
mkdir -p "$d"/{before,after}
for mode in before after; do
  cd "$root"
  dest="$d/$mode"
  mkdir -p "$dest/Tests/Alpha" "$dest/.build"
  cp -R Sources Bridge "$dest/"
  cp Tests/Attribution/ScanTiming.swift "$dest/Tests/Alpha/Checks.swift"
  if [[ -f .build/Orbit.icns ]]; then
    cp .build/Orbit.icns "$dest/.build/"
  else
    cp -R Design "$dest/"
  fi
  if [[ $mode == before ]]; then
    for file in Interactions AppAttribution; do
      git show "30ecbee:Sources/$file.swift" > "$dest/Sources/$file.swift"
    done
    rm "$dest"/Sources/{DataKnowledge,ProjectAttribution}.swift
  fi
  sed "s/-Onone -whole-module-optimization/-O -whole-module-optimization -D WITH_ATTRIBUTION/" build-beta.sh >"$dest/build.sh"
  cd "$dest"
  sed -i '' 's/^    window.makeKeyAndOrderFront(nil)$/    window.orderOut(nil)/' Sources/main.swift
  zsh build.sh --debug
done
cd "$d"
echo 'build,limited,scan,ready,visited,bytes,rss' > timing.csv
for range in full limited; do
    args=()
    [[ "$range" == limited ]] && args+=(--limited)
    for mode in before after after before after before before after; do
        row=$("$mode/.build/orbit-beta/Orbit Beta.app/Contents/MacOS/Orbit" --alpha-check "${args[@]}")
        echo "$mode,$row" >> timing.csv
    done
done
