#!/bin/bash
# 編譯正式版、簽名，備份舊版與設定，再換到 /Applications 並打開。
# 用法：scripts/install.sh [備份資料夾]（預設 build/backup）
#
# 固定簽章：鑰匙圈裡名為 PulseFloat Local Signing 的自簽憑證，只用來簽這個 App。
# macOS 靠簽章認得 App：同一張憑證簽的新版沿用原本的錄音權限，不會再問。沒有這張憑證時用 ad-hoc 簽章，更新後 macOS 會重新問一次。
set -euo pipefail
cd "$(dirname "$0")/.."
BACKUP="${1:-build/backup}"
APP=/Applications/PulseFloat.app
IDENTITY="PulseFloat Local Signing"

xcodegen generate --quiet
xcodebuild build -scheme PulseFloat -configuration Release -destination 'platform=macOS' -derivedDataPath build/DerivedData -quiet \
  CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO

# 先在暫存資料夾簽好、驗證過，才動到正在用的那一份。
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
NEW="$STAGE/PulseFloat.app"
ditto build/DerivedData/Build/Products/Release/PulseFloat.app "$NEW"
if ! security find-identity -p codesigning | grep -qF "\"$IDENTITY\""; then
  echo "找不到憑證 $IDENTITY，改用 ad-hoc 簽章：更新後 macOS 會再問一次錄音權限。"
  IDENTITY=-
fi
for framework in "$NEW"/Contents/Frameworks/*.framework; do codesign --force --sign "$IDENTITY" "$framework"; done
codesign --force --sign "$IDENTITY" "$NEW"
codesign --verify --deep --strict "$NEW"

version() { /usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$1/Contents/Info.plist"; }
mkdir -p "$BACKUP"
defaults export com.victorhuang.PulseFloat "$BACKUP/settings-before-$(version "$NEW").plist" || true
if pkill -TERM -x PulseFloat; then
  for _ in {1..50}; do pgrep -xq PulseFloat || break; sleep 0.1; done
fi
if [ -e "$APP" ]; then
  OLD="$BACKUP/PulseFloat-$(version "$APP").app.bak"
  [ ! -e "$OLD" ] || OLD="${OLD%.app.bak}-$(date +%Y%m%d-%H%M%S).app.bak"
  mv "$APP" "$OLD"
  echo "舊版備份在 $OLD"
fi
ditto "$NEW" "$APP"
open -g "$APP"
echo "已安裝 $(version "$APP")"
