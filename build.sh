#!/bin/zsh
# Builds "Photo Sort.app" for Intel and Apple silicon Macs (macOS 14 Sonoma or newer), checks the translations,
# runs the tests, then prepares dist/Photo Sort.zip: the app and its help file.
# Xcode isn't needed: the command line tools are enough.
#   ./build.sh            → dist/Photo Sort.zip
#   ./build.sh --quick    → only for this Mac, without tests or archive (to try something)
#   ./build.sh --install  → and copies the app to /Applications (on this Mac)
set -e
cd "${0:A:h}"

rm -rf build
FOLDER="build/Photo Sort"
APP="$FOLDER/Photo Sort.app"
OPTIONS=(-O -wmo -num-threads 8 -parse-as-library -swift-version 5 -Xcc -DACCELERATE_NEW_LAPACK -Xcc -DACCELERATE_LAPACK_ILP64)
ARCHS=(arm64 x86_64)
[[ "$1" == "--quick" ]] && ARCHS=($(uname -m))
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build/strings

# both builds at the same time
PIDS=()
for arch in $ARCHS; do
  mkdir -p "build/strings/$arch"
  (cd "build/strings/$arch" && swiftc $OPTIONS -target $arch-apple-macos14.0 -emit-localized-strings -emit-localized-strings-path . ../../../Sources/*.swift -o "../../PhotoSort-$arch") &
  PIDS+=($!)
done
for p in $PIDS; do wait $p; done
for arch in $ARCHS; do [[ -x "build/PhotoSort-$arch" ]] || { echo "Couldn't build for $arch"; exit 1; }; done
python3 tools/translations.py "build/strings/${ARCHS[1]}" languages/fr.lproj/Localizable.strings

lipo -create build/PhotoSort-* -output "$APP/Contents/MacOS/PhotoSort"
cp Info.plist "$APP/Contents/Info.plist"
# a new number for each build: otherwise macOS thinks nothing changed and keeps the old icon
plutil -replace CFBundleVersion -string "$(date +%Y%m%d.%H%M)" "$APP/Contents/Info.plist"
cp AppIcon.icns "$APP/Contents/Resources/"
cp "READ ME FIRST.txt" languages/en.lproj/Help.txt
cp -R languages/*.lproj "$APP/Contents/Resources/"
codesign --force -s - "$APP"

if [[ "$1" == "--quick" ]]; then echo "Ready: $(pwd)/$APP"; exit 0; fi

./tests/run.sh
rm -rf dist && mkdir -p dist
cp "READ ME FIRST.txt" "$FOLDER/"
ditto -c -k --norsrc --noextattr --keepParent "$FOLDER" "dist/Photo Sort.zip"
echo "Ready: $(pwd)/dist/Photo Sort.zip ($(du -h "dist/Photo Sort.zip" | cut -f1))"

if [[ "$1" == "--install" ]]; then
  # choices are saved as they are made: closing the app loses nothing
  osascript -e 'tell application id "local.photosort" to quit' 2>/dev/null || true
  sleep 1
  rm -rf "/Applications/Photo Sort.app"
  ditto "$APP" "/Applications/Photo Sort.app"
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "/Applications/Photo Sort.app" || true
  echo "Installed: /Applications/Photo Sort.app"
fi
