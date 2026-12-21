#!/bin/zsh
# Vérifie les règles qui protègent les photos et les choix, sans ouvrir la photothèque (images inventées, dossier temporaire).
#   ./tests/lancer.sh
set -e
cd "${0:A:h}/.."
D=$(mktemp -d)
trap 'rm -rf "$D"' EXIT
sed 's/^@main$//' Sources/PhotoSortApp.swift > "$D/App.swift"
swiftc -O -wmo -enforce-exclusivity=checked -swift-version 5 -suppress-warnings -Xcc -DACCELERATE_NEW_LAPACK -Xcc -DACCELERATE_LAPACK_ILP64 -target $(uname -m)-apple-macos14.0 \
  "$D/App.swift" ${(f)"$(ls Sources/*.swift | grep -v PhotoSortApp)"} tests/main.swift -o "$D/tests"
"$D/tests" --demo
