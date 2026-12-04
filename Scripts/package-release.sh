#!/bin/bash
set -euo pipefail

output_dir=$1
version=$(plutil -extract CFBundleShortVersionString raw -o - Info.plist)
name="Lines-v$version-macos-universal"
staging=$(mktemp -d /tmp/lines-release.XXXXXX)
trap 'rm -rf -- "$staging"' EXIT

app="$staging/Lines.app"
intel_app="$staging/intel/Lines.app"
binary="$app/Contents/MacOS/Lines"
make APP="$app" ARCH=arm64
make APP="$intel_app" ARCH=x86_64
xcrun lipo -create "$binary" "$intel_app/Contents/MacOS/Lines" -output "$staging/Lines"
mv "$staging/Lines" "$binary"
architectures=$(xcrun lipo -archs "$binary")
if [[ $architectures != 'arm64 x86_64' && $architectures != 'x86_64 arm64' ]]; then
  printf '유니버설 앱의 아키텍처를 확인하세요 (%s).\n' "$architectures" >&2
  exit 1
fi
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"

zip="$staging/$name.zip"
dmg="$staging/$name.dmg"
ditto -c -k --sequesterRsrc --keepParent "$app" "$zip"
unzip -tq "$zip"

mkdir "$staging/dmg-root"
ditto "$app" "$staging/dmg-root/Lines.app"
ln -s /Applications "$staging/dmg-root/Applications"
hdiutil create -fs HFS+ -format UDZO -volname "Lines $version" -srcfolder "$staging/dmg-root" "$dmg"
hdiutil verify "$dmg"

mkdir -p "$output_dir"
mv "$zip" "$dmg" "$output_dir/"
