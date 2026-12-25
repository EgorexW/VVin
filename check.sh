#!/bin/zsh
# Transcribes the clips in TestAudio with the current code and compares them with TestAudio/expected.txt, so a
# change to the engine that alters what comes out shows up before it is installed. Differences aren't always
# wrong; when they are better, ./check.sh --update keeps them as the new reference.
set -e
cd "$(dirname "$0")"
swift build -c release 2>&1 | grep -E "error|warning: " || true
# Runs from a copy of the bundle, since the binary needs the frameworks next to it.
work=$(mktemp -d)
trap 'rm -rf $work' EXIT
# A worktree has no bundle of its own, so the main checkout's is used.
bundle=VVin.app
[[ -d $bundle ]] || bundle="$(git rev-parse --path-format=absolute --git-common-dir)/../VVin.app"
cp -R $bundle $work/
cp -f .build/release/VVin $work/VVin.app/Contents/MacOS/
codesign --force --deep --sign - $work/VVin.app 2>/dev/null
VVIN_DICTIONARY=TestAudio/Dictionary.txt $work/VVin.app/Contents/MacOS/VVin --transcribe TestAudio/*.wav 2>/dev/null \
    | grep -vE "^model loaded|^confidence|^no switch" \
    | sed -E 's#^(.*/)?TestAudio/([^ ]+) \(([0-9.]+s audio, [a-z+ ]+), transcribed in.*#\2 (\3)#' > $work/now.txt
if [[ "$1" == "--update" ]]; then
    cp $work/now.txt TestAudio/expected.txt
    echo "TestAudio/expected.txt updated"
elif diff -u TestAudio/expected.txt $work/now.txt; then
    echo "All test clips come out as before"
else
    echo "Some test clips come out differently (above)"
    exit 1
fi
