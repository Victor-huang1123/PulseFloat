#!/bin/bash
# 建置訓練工具；前級、網路與判斷用的是 App 的同一份原始碼。輸出位置可用第一個參數指定。
set -euo pipefail
cd "$(dirname "$0")/../.."
OUT="${1:-build/PianoEars}"
mkdir -p "$(dirname "$OUT")"
swiftc -O -swift-version 5 -Xcc -DACCELERATE_NEW_LAPACK PulseFloatCore/DSP/NoteBank.swift PulseFloatCore/DSP/Notes/*.swift Tools/PianoEars/*.swift -o "$OUT"
