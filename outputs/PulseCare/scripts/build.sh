#!/bin/zsh
set -eu
task_project="${0:A:h:h}"
task_scratch="${PULSE_BUILD_DIR:-$task_project/.build}"
task_dist="$task_project/dist"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$task_scratch/module-cache}"
export SWIFTPM_MODULECACHE_OVERRIDE="$CLANG_MODULE_CACHE_PATH"
swift build --package-path "$task_project" --scratch-path "$task_scratch" --build-system native --disable-sandbox -c release
task_bin="$(swift build --package-path "$task_project" --scratch-path "$task_scratch" --build-system native --disable-sandbox -c release --show-bin-path)"
mkdir -p "$task_dist"
task_stage="$(mktemp -d "$task_dist/.pulse-build.XXXXXX")"
trap 'rm -rf "$task_stage"' EXIT
mkdir -p "$task_stage/PulseCare.app/Contents/MacOS" "$task_stage/PulseCare.app/Contents/Resources"
cp "$task_bin/PulseCare" "$task_stage/PulseCare.app/Contents/MacOS/PulseCare"
cp "$task_bin/pulsectl" "$task_stage/pulsectl"
cp -R "$task_project/BrowserCare" "$task_stage/PulseCare.app/Contents/Resources/"
cp "$task_project/scripts/Info.plist" "$task_stage/PulseCare.app/Contents/Info.plist"
codesign --force --sign - --options runtime --entitlements "$task_project/scripts/PulseCare.entitlements" "$task_stage/PulseCare.app"
codesign --verify --deep --strict "$task_stage/PulseCare.app"
python3 - "$task_stage" "$task_dist" "$task_scratch" <<'PYCODE'
import os
import sys
import uuid
from pathlib import Path
stage, destination, scratch = map(Path, sys.argv[1:])
for name in ["PulseCare.app", "pulsectl"]:
    installed = destination / name
    previous = scratch / ("previous-" + str(uuid.uuid4()) + "-" + name)
    existed = installed.exists()
    if existed:
        os.rename(installed, previous)
    try:
        os.rename(stage / name, installed)
    except BaseException:
        if existed:
            os.rename(previous, installed)
        raise
PYCODE
print "Built $task_dist/PulseCare.app and $task_dist/pulsectl"
