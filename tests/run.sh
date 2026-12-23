#!/bin/zsh
# Checks the rules that protect the photos and the choices, without opening the library (made-up pictures, temporary folder).
#   ./tests/run.sh                 → everything, in three parts at the same time
#   ./tests/run.sh choices         → just one part: choices, photos or videos
set -e
cd "${0:A:h}/.."
D=$(mktemp -d)
trap 'rm -rf "$D"' EXIT
sed 's/^@main$//' Sources/PhotoSortApp.swift > "$D/App.swift"
swiftc -O -wmo -num-threads 8 -enforce-exclusivity=checked -swift-version 5 -suppress-warnings -Xcc -DACCELERATE_NEW_LAPACK -Xcc -DACCELERATE_LAPACK_ILP64 -target $(uname -m)-apple-macos14.0 \
  "$D/App.swift" ${(f)"$(ls Sources/*.swift | grep -v PhotoSortApp)"} tests/LivePhotos.swift tests/main.swift -o "$D/tests"

PARTS=(${@:-choices photos videos})
[[ $# -eq 0 ]] && PARTS=(choices photos videos)
PIDS=()
for part in $PARTS; do "$D/tests" --demo $part > "$D/$part.txt" 2>&1 & PIDS+=($!); done
FAILED=0
for i in {1..$#PARTS}; do wait $PIDS[$i] || FAILED=1; cat "$D/$PARTS[$i].txt"; done
[[ $FAILED -eq 0 ]] || { echo "Some checks failed"; exit 1; }
echo "All checks passed"
