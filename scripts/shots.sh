#!/bin/bash
# 用 Release build 的 PulseFloatShots 產生主題的截圖、連續動作影格、影片與效能數據。
# 用法：scripts/shots.sh <輸出資料夾> [PulseFloatShots 的其他參數，例如 --themes bars,fluid --strip --perf]
# 只建置：scripts/shots.sh --build。建置後可直接（同時）執行多個 build/DerivedData/Build/Products/Release/PulseFloatShots。
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="${1:?usage: scripts/shots.sh <outDir>|--build [args...]}"
shift
xcodegen generate --quiet
xcodebuild build -scheme PulseFloatShots -configuration Release -destination 'platform=macOS,arch=arm64' -derivedDataPath build/DerivedData -quiet ONLY_ACTIVE_ARCH=YES
[ "$OUT" = "--build" ] || build/DerivedData/Build/Products/Release/PulseFloatShots "$OUT" "$@"
