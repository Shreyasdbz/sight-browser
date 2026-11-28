#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
set -eu
if [ "$#" -ne 3 ]; then
  echo "Usage: build.sh SDK_DIR cefclient.app NEW_BUNDLE.app" >&2
  exit 2
fi
source_dir=$(cd "$(dirname "$0")" && pwd)
sdk=$1
client=$2
bundle=$3
test -f "$sdk/include/capi/cef_request_context_capi.h"
test -x "$client/Contents/MacOS/cefclient"
# Refuse to replace an existing application.
mkdir "$bundle"
ditto "$client/Contents" "$bundle/Contents"
rm "$bundle/Contents/MacOS/cefclient"
plist="$bundle/Contents/Info.plist"
plutil -replace CFBundleExecutable -string SightGrantStudy "$plist"
plutil -replace CFBundleName -string 'Sight Grant Study' "$plist"
plutil -replace CFBundleIdentifier -string org.sightbrowser.GrantStudy "$plist"
clang++ -std=c++20 -fobjc-arc -DCEF_API_VERSION=15800 -I"$sdk" "$source_dir/main.mm" \
  -framework Cocoa "$bundle/Contents/Frameworks/Chromium Embedded Framework.framework/Chromium Embedded Framework" \
  -o "$bundle/Contents/MacOS/SightGrantStudy"
codesign --force --sign - "$bundle"
