#!/bin/zsh
# Compile « Photo Sort.app » pour Mac Intel et Apple Silicon (macOS 14 Sonoma ou plus récent), vérifie les traductions,
# lance les tests, puis prépare dist/Photo Sort.zip : l'app et la notice.
# Pas besoin de Xcode : les outils en ligne de commande suffisent.
#   ./construire.sh              → dist/Photo Sort.zip
#   ./construire.sh --rapide     → seulement pour ce Mac, sans tests ni archive (pour essayer)
#   ./construire.sh --installer  → et copie l'app dans /Applications (pour ce Mac)
set -e
cd "${0:A:h}"

rm -rf build
DOSSIER="build/Photo Sort"
APP="$DOSSIER/Photo Sort.app"
OPTIONS=(-O -wmo -parse-as-library -swift-version 5 -Xcc -DACCELERATE_NEW_LAPACK -Xcc -DACCELERATE_LAPACK_ILP64)
ARCHS=(arm64 x86_64)
[[ "$1" == "--rapide" ]] && ARCHS=($(uname -m))
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build/textes

# les deux compilations en même temps
PIDS=()
for arch in $ARCHS; do
  mkdir -p "build/textes/$arch"
  (cd "build/textes/$arch" && swiftc $OPTIONS -target $arch-apple-macos14.0 -emit-localized-strings -emit-localized-strings-path . ../../../Sources/*.swift -o "../../PhotoSort-$arch") &
  PIDS+=($!)
done
for p in $PIDS; do wait $p; done
for arch in $ARCHS; do [[ -x "build/PhotoSort-$arch" ]] || { echo "Compilation $arch impossible"; exit 1; }; done
python3 outils/traductions.py "build/textes/${ARCHS[1]}" langues/fr.lproj/Localizable.strings

lipo -create build/PhotoSort-* -output "$APP/Contents/MacOS/PhotoSort"
cp Info.plist "$APP/Contents/Info.plist"
# un numéro par compilation : sinon macOS croit que rien n'a changé et garde l'ancienne icône
plutil -replace CFBundleVersion -string "$(date +%Y%m%d.%H%M)" "$APP/Contents/Info.plist"
cp AppIcon.icns "$APP/Contents/Resources/"
cp "READ ME FIRST.txt" langues/en.lproj/Help.txt
cp -R langues/*.lproj "$APP/Contents/Resources/"
codesign --force -s - "$APP"

if [[ "$1" == "--rapide" ]]; then echo "Prêt : $(pwd)/$APP"; exit 0; fi

./tests/lancer.sh
rm -rf dist && mkdir -p dist
cp "READ ME FIRST.txt" "$DOSSIER/"
ditto -c -k --norsrc --noextattr --keepParent "$DOSSIER" "dist/Photo Sort.zip"
echo "Prêt : $(pwd)/dist/Photo Sort.zip ($(du -h "dist/Photo Sort.zip" | cut -f1))"

if [[ "$1" == "--installer" ]]; then
  # les choix sont enregistrés au fur et à mesure : fermer l'app ne perd rien
  osascript -e 'tell application id "local.photosort" to quit' 2>/dev/null || true
  sleep 1
  rm -rf "/Applications/Photo Sort.app"
  ditto "$APP" "/Applications/Photo Sort.app"
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "/Applications/Photo Sort.app" || true
  echo "Installée : /Applications/Photo Sort.app"
fi
