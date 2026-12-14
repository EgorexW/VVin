#!/bin/zsh
# Builds VVin.app next to this script.
set -euo pipefail
cd "${0:A:h}"

swift build -c release

work=$(mktemp -d)
swiftc -o $work/make-icon Sources/VVin/Style.swift Tools/make-icon/main.swift
$work/make-icon $work/AppIcon.iconset
iconutil -c icns -o $work/AppIcon.icns $work/AppIcon.iconset

# Overwriting the files of a running app breaks its code signature and its keyboard tap, so quit it first and reopen it after.
was_running=false
if pkill -x VVin; then
    was_running=true
    while pgrep -x VVin >/dev/null; do sleep 0.1; done
fi

# Updated in place rather than deleted and recreated: a recreated bundle leaves Spotlight with a stale duplicate.
app=VVin.app
mkdir -p $app/Contents/MacOS $app/Contents/Frameworks $app/Contents/Resources
cp Info.plist $app/Contents/
cp $work/AppIcon.icns $app/Contents/Resources/
cp .build/release/VVin $app/Contents/MacOS/
rsync -a --delete Vendor/whisper.xcframework/macos-arm64_x86_64/whisper.framework $app/Contents/Frameworks/
codesign --force --deep --sign - $app
rm -rf $work
echo "Built $PWD/$app"

if $was_running; then open $app; fi
