#!/bin/bash
# 產生專案、建置兩組測試，再把互不相依的測試類別分成幾個程序同時執行。
# 類別清單直接從原始碼取得，新增的測試類別會自動進到「其餘」那一組，不會漏跑。
# 用法：scripts/test.sh [scene|core]（預設兩組都跑）
set -euo pipefail
cd "$(dirname "$0")/.."
SUITE="${1:-all}"
PRODUCTS=build/DerivedData/Build/Products/Debug
LOGS=build/test-logs
mkdir -p "$LOGS"
rm -f "$LOGS"/*.log

xcodegen generate --quiet
classes() { grep -rhoE "class [A-Za-z0-9_]+: XCTestCase" "$1" | sed -E 's/class ([A-Za-z0-9_]+):.*/\1/' | sort -u; }
methods() { grep -oE "func test[A-Za-z0-9_]*" "PulseFloatSceneTests/$1.swift" | sed "s|func |$1/|"; }
join() { paste -sd, -; }

PIDS=()
run() { # 名稱 bundle 類別清單
  xcrun xctest -XCTest "$3" "$PRODUCTS/$2.xctest" > "$LOGS/$1.log" 2>&1 &
  PIDS+=($!)
}
if [ "$SUITE" != scene ]; then
  xcodebuild build-for-testing -scheme PulseFloatCore -destination 'platform=macOS' -derivedDataPath build/DerivedData -quiet
fi
if [ "$SUITE" != core ]; then
  xcodebuild build-for-testing -scheme PulseFloatScene -destination 'platform=macOS' -derivedDataPath build/DerivedData -quiet
fi
if [ "$SUITE" != scene ]; then
  HEAVY=RenderNewThemeTests
  run core-heavy PulseFloatCoreTests "$HEAVY"
  run core-rest PulseFloatCoreTests "$(classes PulseFloatCoreTests | grep -vx "$HEAVY" | join)"
fi
if [ "$SUITE" != core ]; then
  # 每個主題都要跑過一遍的幾類最久，各自一個程序；最長的兩類再分成三份：一類分測試方法，一類分主題。
  HEAVY=(PipelineCatalogTests PianoThemeTests)
  for class in "${HEAVY[@]}"; do run "scene-$class" PulseFloatSceneTests "$class"; done
  for part in 1 2 3; do PULSEFLOAT_THEMES="$part/3" run "scene-pointer-$part" PulseFloatSceneTests PointerContractTests; done
  for part in 0 1 2; do
    run "scene-contract-$part" PulseFloatSceneTests "$(methods SceneRendererTests | awk "NR % 3 == $part" | join)"
  done
  HEAVY+=(SceneRendererTests PointerContractTests)
  run scene-rest PulseFloatSceneTests "$(classes PulseFloatSceneTests | grep -vxF "$(printf '%s\n' "${HEAVY[@]}")" | join)"
fi
STATUS=0
for pid in "${PIDS[@]}"; do wait "$pid" || STATUS=1; done
grep -hE "error:|failed \(|ms/frame" "$LOGS"/*.log || true
for log in "$LOGS"/*.log; do echo "$(basename "$log" .log): $(grep -E "Executed [0-9]+ tests?" "$log" | tail -1 | sed 's/^[[:space:]]*//')"; done
exit $STATUS
