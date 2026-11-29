#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
set -eu
unset CDPATH
usage() {
  echo "Usage: build.sh [--storage-qualification TEAM_ID] SDK_DIR cefclient.app NEW_BUILD_DIRECTORY" >&2
  exit 2
}
team_id=''
if [ "${1-}" = --storage-qualification ]; then
  [ "$#" -eq 5 ] || usage
  team_id=$2
  case "$team_id" in
    *[!ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789]*) usage ;;
  esac
  [ "${#team_id}" -eq 10 ] || usage
  shift 2
fi
if [ "$#" -ne 3 ]; then
  usage
fi
repo=$(cd "$(dirname "$0")/../../.." && pwd)
sdk=$(cd "$1" && pwd)
client=$(cd "$2" && pwd)
if ! grep -Fqx '#define CEF_VERSION "158.0.6+g23f1736+chromium-158.0.8127.89"' "$sdk/include/cef_version.h"; then
  echo "The study requires the pinned CEF 158.0.6 arm64 SDK." >&2
  exit 1
fi
framework="Chromium Embedded Framework.framework"
binary="$framework/Chromium Embedded Framework"
test -x "$client/Contents/MacOS/cefclient"
if ! lipo -verify_arch arm64 "$sdk/Release/$binary" || ! cmp -s "$sdk/Release/$binary" "$client/Contents/Frameworks/$binary"; then
  echo "Use the matching arm64 CEF SDK and cefclient.app distributions." >&2
  exit 1
fi
mkdir "$3"
study=$(cd "$3" && pwd)
source_dir="$repo/apps/macos/Chromium"
cmake -S "$sdk" -B "$study/wrapper" -G "Unix Makefiles" \
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES=arm64 -Dapi_version=15800
cmake --build "$study/wrapper" --target libcef_dll_wrapper --parallel 6
product=ChromiumStudy
set -- -DCEF_API_VERSION=15800
if [ -n "$team_id" ]; then
  product=StorageQualification
  set -- "$@" -DSIGHT_CEF_STORAGE_QUALIFICATION=1 "-DSIGHT_CEF_TEAM_ID=\"$team_id\""
fi
for unit in ChromiumStorageInspection ChromiumCookieDomains ChromiumDownloadScratch ChromiumDownloads ChromiumStorage ChromiumPaletteText SightCEF; do
  xcrun clang++ -arch arm64 -std=c++20 -fobjc-arc -mmacosx-version-min=15.4 "$@" \
    -I"$sdk" -c "$source_dir/$unit.mm" -o "$study/$unit.o"
done
xcrun libtool -static -o "$study/libSightCEF.a" "$study/ChromiumStorageInspection.o" "$study/ChromiumCookieDomains.o" "$study/ChromiumDownloadScratch.o" "$study/ChromiumDownloads.o" "$study/ChromiumStorage.o" "$study/ChromiumPaletteText.o" "$study/SightCEF.o" \
  "$study/wrapper/libcef_dll_wrapper/libcef_dll_wrapper.a"

# Test bundles do not register Sight's file and URL handlers.
plist="$study/Info.plist"
cp "$repo/apps/macos/Sight/Info.plist" "$plist"
for key in CFBundleURLTypes CFBundleDocumentTypes UTImportedTypeDeclarations; do
  plutil -remove "$key" "$plist"
done
"$repo/tools/xcodebuild-sight" -derivedDataPath "$study/DerivedData" -configuration Debug \
  -destination 'platform=macOS,arch=arm64' CODE_SIGN_IDENTITY=- ENABLE_DEBUG_DYLIB=NO \
  SIGHT_BUNDLE_IDENTIFIER=org.sightbrowser.ChromiumStudy SIGHT_INFO_PLIST="$plist" \
  "SIGHT_DEVELOPMENT_SWIFT_FLAGS=-I \"$source_dir\" -DSIGHT_CHROMIUM_STUDY" \
  "SIGHT_DEVELOPMENT_LINK_FLAGS=-L \"$study\" -lSightCEF -lc++ -framework Security" build
app="$study/$product.app"
ditto "$study/DerivedData/Build/Products/Debug/Sight.app" "$app"
if [ -n "$team_id" ]; then
  # Xcode registers its build product with LaunchServices. Give only the assembled
  # qualification copy the shipping identity, before sealing it for external signing.
  plutil -replace CFBundleIdentifier -string com.sightbrowser.Sight "$app/Contents/Info.plist"
fi
ditto "$client/Contents/Frameworks" "$app/Contents/Frameworks"
notices="$app/Contents/Resources/Chromium Notices"
mkdir "$notices"
cp "$sdk/LICENSE.txt" "$sdk/CREDITS.html" "$notices/"
# The upstream binaries are linker-signed. Seal the copied bundles inside out for local development.
for nested in "$app/Contents/Frameworks/$framework" "$app/Contents/Frameworks"/cefclient\ Helper*.app; do
  codesign --force --sign - --preserve-metadata=entitlements,flags,runtime "$nested"
done
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
if [ -n "$team_id" ]; then
  printf 'Assembled %s for external Developer ID signing on the qualification host.\n' "$app"
fi
