# GPU 主題：架構、工具與驗收規則（T07）

T07 把所有主題搬到 GPU，並加入三個新主題（流體極光、液態金屬、封面粒子）、共用的鼓點系統與粒子轉場。
每個主題是一個 `GPUTheme`（`PulseFloatScene/GPU/GPUTheme.swift`，**先讀它的規則**），由 `SceneRenderer` 畫進 `CAMetalLayer`。

## 可用的地基（`PulseFloatScene/GPU/`，不要修改；發現錯誤或缺功能請在回報裡說明）

| 檔案 | 內容 |
|---|---|
| `GPUContext.swift` | shader／pipeline 快取（MSL 字串執行時編譯，自動接 `GPUShaders.common`）、`GPUPass`（目標、pt 尺寸、`fullscreen`）、`GPURing`（每幀上傳）、`setUniforms` |
| `GPUShaders.swift` | 共用 MSL：`fullscreen_vertex`、`GPUAudio`、hash／vnoise／fbm／curl、`palette3`、`softClip`、`dither`、SDF |
| `BeatField.swift` | 清理過的音訊特徵、`kick`、六個 `BeatPulse`、`strike`（這一幀的起音）、`uniforms(…)`、`approach(…)` |
| `Canvas2D.swift` | 向量畫布：矩形、圓、弧、橢圓弧、線、四邊形、網格、帶狀填色、文字、圖片，每個圖形都能發光（真正的 bloom） |
| `GlowPass.swift` | 任何貼圖的 bloom；自訂 shader 的主題也用它 |
| `SparkPool.swift` | 決定性亂數的火花 |
| `ArtworkTexture.swift` | 封面貼圖與換圖淡入 |

注意：
- `GPUContext.library` 失敗時訊息印在 stderr（`PulseFloat GPU: …`）；任何訊息都算沒完成。
- 一幀內 `Canvas2D.begin/end` 可以有多個實例（例如背景層與前景層），第二個用 `end(pass, clear: false)`。
- `SceneSettings.effects.amount`（0.5／1／1.6）要乘在鼓點、火花、光暈的幅度上；柔和模式仍要好看，不能只是變暗。
- 顏色一律是 sRGB 編碼值；配色用 `Palette(settings.palette).simd`。
- 使用者平常的視窗是 402×155 pt（804×310 px，Retina），透明背景、冰川（glacier）配色：**先在這個尺寸好看**，再看 1040×400。
- 閃爍安全：不要整片畫面忽明忽暗；鼓點以位移、波前與局部亮度表現。

## 截圖與效能（Release）

```bash
scripts/shots.sh --build
B=build/DerivedData/Build/Products/Release/PulseFloatShots
$B <out> --themes <id> --strip --styles --reference --perf        # 常用；細節見 Tools/PulseFloatShots/main.swift 開頭
$B <out2> --themes <id> --strip --size 804x310 --palette glacier --effects vivid
```

- `<id>-strip.png`：副歌第一個大鼓起每 50 ms 一格，是判斷動畫好不好的主要依據。
- `<id>-sheet.png`：深色／淺色桌布 × 主歌、副歌拍點、靜音。
- `<id>-reference.png`：舊 CG 版本的樣子（移植時保留它的辨識度，但要更漂亮）。

## 驗收

1. `scripts/test.sh scene` 全過（`SceneRendererTests` 對每個主題檢查：畫得出來、靜音逐像素靜止、異常輸入、CPU 上限）。
2. `scripts/build.sh` 零警告；Swift 6 strict concurrency；沒有 force unwrap、`try!`、私有 API；熱路徑用 `while`。
3. 效能（1040×400、high）：CPU 中位數 < 1 ms、GPU < 3 ms。
4. 靜音畫面是安靜、完整、好看的靜止構圖，不是空白。
5. 深色與淺色桌布都清楚；10 種配色都成立（mono、graphite、lab 這類低彩度配色尤其要看）。
