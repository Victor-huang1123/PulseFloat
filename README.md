# PulseFloat

![PulseFloat](docs/design/cover.png)

PulseFloat 是 macOS 選單列頻譜小工具：用 Core Audio Process Tap 擷取系統正在播放的聲音，在桌面浮動視窗裡即時畫出來，選單列圖示本身也是一個迷你頻譜。

## 主題

除了「波形分析」，所有主題都在 GPU（Metal）上繪製，跟著同一套鼓點系統反應。切換時每一組主題有自己的進場方式：頻譜類一格格翻牌、流動類由水波掃過、光與太空類像躍遷一樣迎面而來，其餘是舊畫面碎成粒子飄散。

| 主題 | 樣子 |
|---|---|
| 直條頻譜 | 發光的漸層直條；大鼓送出一道由低音掃向高音的光波，峰值蓋落下時灑出火花 |
| 圓環放射、霓虹光暈、極簡點陣 | 圍繞封面的放射頻譜、真正會溢光的霓虹管、有餘暉的 LED 點陣 |
| 軌道、儀表、星圖、無限 | 行星地平線、儀表板、星座連線、立體無限符號 |
| 流體極光 | GPU 流體模擬：頻譜把彩色墨水推進水裡，大鼓像墨滴落下 |
| 液態金屬 | 水銀隨低音融合、分離，表面反射攝影棚的燈 |
| 封面粒子 | 正在播放的封面化成數萬顆粒子，換歌時散開再重組 |
| 黑洞、粒子球、立體地形 | 可拖曳視角的 3D 雕塑 |

選單裡可以調整配色（10 種）、材質、畫質，以及**動態強度**（柔和／標準／強烈）。滑過選項時，浮動視窗會直接用正在播放的音樂預覽，沒選就換回來。系統的「減少動態效果」開啟時，轉場改成短淡入。

視窗被完全遮住、在別的桌面空間或螢幕睡眠時不會繪製；沒有聲音且畫面靜止後，更新頻率會從 60 降到 10 fps。

## 需求

- macOS 15 或更新版本
- Xcode 26
- XcodeGen

## 建置與測試

```bash
scripts/build.sh
scripts/test.sh
```

腳本可由任意工作目錄執行，會自動以 XcodeGen 產生專案，輸出至 `build/DerivedData`。`scripts/test.sh` 執行 Core 與 Scene 兩組測試（`scripts/test.sh core`／`scene` 只跑一組）。

`scripts/shots.sh <資料夾> --themes fluid --strip --perf` 用真正的 renderer 產生截圖、連續動作影格、影片（`--video 10`）與效能數據；所有選項見 [Tools/PulseFloatShots/main.swift](Tools/PulseFloatShots/main.swift) 開頭。

建置完成後，可開啟 `build/DerivedData/Build/Products/Debug/PulseFloat.app`；選單列提供「關於 PulseFloat」與「結束 PulseFloat」。

產品與技術規格見 [docs/SPEC.md](docs/SPEC.md)，實作任務位於 [docs/tasks/](docs/tasks/)。
GPU 主題的架構與驗收規則見 [docs/design/gpu/README.md](docs/design/gpu/README.md)。
