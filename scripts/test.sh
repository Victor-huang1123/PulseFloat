#!/bin/bash
# 產生專案、建置兩組測試，再同時執行（互不相依的兩個 xctest bundle）。
set -euo pipefail
cd "$(dirname "$0")/.."

xcodegen generate --quiet
xcodebuild build-for-testing -scheme PulseFloatCore -destination 'platform=macOS' -derivedDataPath build/DerivedData -quiet
xcodebuild build-for-testing -scheme PulseFloatScene -destination 'platform=macOS' -derivedDataPath build/DerivedData -quiet

PRODUCTS=build/DerivedData/Build/Products/Debug
xcrun xctest "$PRODUCTS/PulseFloatSceneTests.xctest" > build/scene-tests.log 2>&1 &
SCENE=$!
CORE_STATUS=0
xcrun xctest "$PRODUCTS/PulseFloatCoreTests.xctest" || CORE_STATUS=$?
SCENE_STATUS=0
wait "$SCENE" || SCENE_STATUS=$?
cat build/scene-tests.log
exit $((CORE_STATUS != 0 || SCENE_STATUS != 0))
