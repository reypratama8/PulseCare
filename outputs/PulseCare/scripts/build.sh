#!/bin/zsh
set -eu
task_project="${0:A:h:h}"
task_scratch="${PULSE_BUILD_DIR:-$task_project/.build}"
task_dist="$task_project/dist"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$task_scratch/module-cache}"
export SWIFTPM_MODULECACHE_OVERRIDE="$CLANG_MODULE_CACHE_PATH"
swift build --package-path "$task_project" --scratch-path "$task_scratch" --build-system native --disable-sandbox -c release
task_bin="$(swift build --package-path "$task_project" --scratch-path "$task_scratch" --build-system native --disable-sandbox -c release --show-bin-path)"
mkdir -p "$task_dist/PulseCare.app/Contents/MacOS" "$task_dist/PulseCare.app/Contents/Resources"
cp "$task_bin/PulseCare" "$task_dist/PulseCare.app/Contents/MacOS/PulseCare"
cp "$task_bin/pulsectl" "$task_dist/pulsectl"
cp -R "$task_project/BrowserCare" "$task_dist/PulseCare.app/Contents/Resources/"
cp "$task_project/scripts/Info.plist" "$task_dist/PulseCare.app/Contents/Info.plist"
codesign --force --sign - --options runtime "$task_dist/PulseCare.app"
print "Built $task_dist/PulseCare.app and $task_dist/pulsectl"
