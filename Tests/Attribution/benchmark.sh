#!/bin/zsh
set -eu
umask 077
cd "${0:A:h}/../.."
# Both builds use the same working tree. Isolate one phase at a time.
phase=${1:-p2}
case "$phase" in
  p2) output=.build/attr2 ;;
  p3) output=.build/attr3 ;;
  p35) output=.build/attr35 ;;
  *) echo "usage: $0 [p2|p3|p35]"; exit 2 ;;
esac
mkdir -p "$output"
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
export ORBIT_SIGN_IDENTITY="${ORBIT_SIGN_IDENTITY:-$(cat .signing-identity)}"
root=$PWD
d=$(mktemp -d "$root/$output/ab.XXXXXXXX")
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
  flags="-D WITH_ATTRIBUTION"
  if [[ $phase != p35 || $mode == before ]]; then
    for file in AppAttribution ApplicationSpace ApplicationSpacePanel RecentBar RankingActions Interactions; do
      git show "98ecc63:Sources/$file.swift" > "$dest/Sources/$file.swift"
    done
    rm "$dest"/Sources/{ProjectEvidence,ProjectSpace,ProjectBindings}.swift
  fi
  if [[ $phase == p2 || ( $phase == p3 && $mode == before ) ]]; then
    for file in RecentBar DataKnowledge AttributionIndex; do
      git show "ef96c23:Sources/$file.swift" > "$dest/Sources/$file.swift"
    done
    rm "$dest"/Sources/{ApplicationSpace,ApplicationSpacePanel}.swift
  else
    flags="$flags -D WITH_OVERVIEW"
  fi
  if [[ $phase == p2 && $mode == before ]]; then
    for file in Interactions AppAttribution; do
      git show "30ecbee:Sources/$file.swift" > "$dest/Sources/$file.swift"
    done
    rm "$dest"/Sources/{DataKnowledge,ProjectAttribution}.swift
  fi
  sed "s/-Onone -whole-module-optimization/-O -whole-module-optimization $flags/" build-beta.sh >"$dest/build.sh"
  cd "$dest"
  sed -i '' 's/^    window.makeKeyAndOrderFront(nil)$/    window.orderOut(nil)/' Sources/main.swift
  zsh build.sh --debug
done
cd "$d"
echo 'build,limited,scan,ready,visited,bytes,rss' > timing.csv
for range in full limited; do
    args=()
    [[ "$range" == limited ]] && args+=(--limited)
    order=(before after after before after before before after)
    if [[ $phase == p3 ]]; then order+=(before after after before); fi
    if [[ ${2:-} == --quick ]]; then order=(before after after before); fi
    if [[ $phase == p35 && ${2:-} == --reverse ]]; then
      order=(after before before after before after after before)
    fi
    for mode in "${order[@]}"; do
        row=$("$mode/.build/orbit-beta/Orbit Beta.app/Contents/MacOS/Orbit" --alpha-check "${args[@]}")
        echo "$mode,$row" >> timing.csv
    done
done
