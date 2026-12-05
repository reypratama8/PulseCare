#!/bin/zsh
set -eu
task_project="${0:A:h:h}"
task_scratch="${PULSE_TEST_DIR:-$task_project/.build-tests}"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$task_scratch/module-cache}"
export SWIFTPM_MODULECACHE_OVERRIDE="$CLANG_MODULE_CACHE_PATH"
swift test --package-path "$task_project" --scratch-path "$task_scratch" --build-system native --disable-sandbox
node --test "$task_project/BrowserCare/tab-model.test.mjs"
node --check "$task_project/BrowserCare/popup.mjs"
