#!/bin/zsh
# Builds VVin.app next to this script.
set -euo pipefail
cd "${0:A:h}"

swift build -c release

work=$(mktemp -d)
swiftc -o $work/make-icon Sources/VVin/Style.swift Tools/make-icon/main.swift
$work/make-icon $work/AppIcon.iconset
iconutil -c icns -o $work/AppIcon.icns $work/AppIcon.iconset

# Loaded by /usr/bin/perl, not by VVin, so it's a standalone library rather than a Swift package dependency.
bridge=Vendor/mediaremote-adapter
clang -dynamiclib -fobjc-arc -O2 -framework Foundation -framework AppKit -I $bridge/CIMediaRemote/include $bridge/CIMediaRemote/*.m -o $work/libMediaRemoteAdapter.dylib

# Overwriting the files of a running app breaks its code signature and its keyboard tap, so quit it first and reopen it after.
was_running=false
if pkill -x VVin; then
    was_running=true
    while pgrep -x VVin >/dev/null; do sleep 0.1; done
fi

# -f because vendored files can be read-only, which made a plain cp stop the build after VVin had quit.
# Updated in place rather than deleted and recreated: a recreated bundle leaves Spotlight with a stale duplicate.
app=VVin.app
mkdir -p $app/Contents/MacOS $app/Contents/Frameworks $app/Contents/Resources
cp -f Info.plist $app/Contents/
cp -f $work/AppIcon.icns $bridge/run.pl $app/Contents/Resources/
cp -f $work/libMediaRemoteAdapter.dylib $app/Contents/Frameworks/
cp -f .build/release/VVin $app/Contents/MacOS/
rsync -a --delete Vendor/whisper.xcframework/macos-arm64_x86_64/whisper.framework $app/Contents/Frameworks/
# An ad-hoc signature changes with every build, and macOS then treats each build as a new app whose Accessibility
# and Microphone permission has to be removed and granted again. A local certificate keeps the identity stable;
# make one with ./make-signing-cert.sh. Without it the build is signed ad hoc.
identity="VVin Local Signing"
if security find-identity -p codesigning | grep -q "\"$identity\""; then
    codesign --force --deep --sign "$identity" $app
else
    echo "No \"$identity\" certificate, signing ad hoc: permissions will need granting again after this build"
    codesign --force --deep --sign - $app
fi
rm -rf $work
echo "Built $PWD/$app"

if $was_running; then open $app; fi
