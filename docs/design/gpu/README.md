# GPU 主題：架構、工具與驗收規則（T07）

T07 把所有主題搬到 GPU，並加入十一個新主題、全主題共用的鼓點偵測與四種轉場。
每個 Metal 主題是一個 `GPUTheme`（`PulseFloatScene/GPU/GPUTheme.swift`，**先讀它的規則**），由 `SceneRenderer` 畫進 `CAMetalLayer`，主題之間的轉場也由它負責。黑洞、粒子球、地形另有雕塑模式與可以轉動的鏡頭（`OrbitCamera`）。

第二批主題（城市煙火、稜鏡、晶片、水墨山水、磁流體、聲紋沙畫、黑膠唱機、時空隧道）與脈動晶片（`board`）的設計見 [new-themes.md](new-themes.md)；
第三批（示波器、雷雲、雨窗、雪夜、錦鯉池、深海水母、彩繪花窗）與全主題的爆點見 [more-themes.md](more-themes.md)；
第四批（合成波公路、演唱會、鳳凰、夜櫻、浮世繪、水舞、鋼琴、機械錶芯）見 [showpieces.md](showpieces.md)；
第五批「故事」（銀河列車、火箭發射、祥龍、星鯨、天燈、立體書、像素冒險、雲霄飛車）見 [stories.md](stories.md)；
琴譜（`roll`）是用來讀的主題，和鋼琴共用 `Support/Keyboard/`：音條的上緣是彈下的那一刻，走到最上面剛好 3 秒，等長就是等久；
平常顯示約四個八度，外面有音就打開；名字在彈下時排一次位置，之後和音條一起走，誰也不壓到誰；大鼓只讓鍵床呼吸，爆點是掃過整排琴鍵的滑奏。

滑鼠碰到每個主題時的反應見 [touch.md](touch.md)，寫法見下面的「碰得到的動畫」。

## 可用的地基（`PulseFloatScene/GPU/`）

| 檔案 | 內容 |
|---|---|
| `GPUContext.swift` | shader／pipeline 快取（混合方式 `none`／`premultiplied`／`additive`／`mask`／`maximum`，可帶深度格式）、`GPUPass`（目標、pt 尺寸、`fullscreen`）、`GPURing`（每幀上傳）、`setUniforms`。著色器宣告成 `static let source = GPUShader("""…""")`：快取以物件識別碼為鍵，不會每幀雜湊原始碼 |
| `GPUShaders.swift` | 共用 MSL：`fullscreen_vertex`、`GPUAudio`、hash／vnoise／fbm／curl、`palette3`、`softClip`、`dither`、SDF、`edge_mask` |
| `BeatField.swift` | 清理過的音訊特徵與鼓點（見下）、`uniforms(…)`、`approach(…)` |
| `Canvas2D.swift` | 向量畫布：矩形、圓、弧、線、四邊形、網格、帶狀填色、文字（`measure` 量寬度）、圖片，每個圖形都能發光；`end(…, edge:)` 讓光暈在視窗邊緣淡出 |
| `GlowPass.swift` | 任何貼圖的 bloom；自訂 shader 的主題也用它。`composite(…, haze:, edge:)` |
| `GlowColors.swift` | `luminous`／`saturated`／`brightened`：把淡色配色整理成適合發光、淺色桌布也看得出色相的版本 |
| `SparkPool.swift` | 決定性亂數的火花（淡入、反彈次數） |
| `PointerField.swift` | 滑鼠碰到畫面時每幀一份的狀態（`PointerTracker` 把原始事件整理成它，主題用不到） |
| `TouchSpring.swift` | 被碰過會晃、會彈回來的東西用的阻尼彈簧：和幀率無關、一定停得下來 |
| `OrbitCamera.swift` | 立體主題的鏡頭：精簡模式固定，雕塑模式環繞並接受 ⌥ 拖曳與滾輪（`setUserCamera`）；算好的 `CameraView` 可以直接放進 uniform |
| `Support/Keyboard/` | 琴鍵類主題共用：`HeardKeys`（哪些鍵按著、哪些剛彈下、左右手的分界；聽音很費力，用到它的主題要列進 `ThemeID.showsNotes`，否則收到空陣列）、`KeyAction`（一個鍵按下與彈回）、`HandColors`（左右手的顏色）、`NoteNames`（88 個音名與任何大小都清楚的距離場小字） |
| `ArtworkTexture.swift` | 封面貼圖與換圖淡入 |
| `SongWavePass.swift`、`SongWaveShaders.swift` | 換歌時掃過整個畫面的玻璃波 |
| `TransitionPass.swift`、`TransitionShaders.swift` | 切換主題的四種轉場（粒子、翻牌、水波、躍遷；`Style.entering` 依主題選）與短淡化 |

`GPUContext.library` 失敗時訊息印在 stderr（`PulseFloat GPU: …`）；任何訊息都算沒完成。
一幀內 `Canvas2D.begin/end` 可以有多個實例（例如背景層與前景層），第二個用 `end(pass, clear: false)`。

容易踩到的地方：

- `GPURing` 輪流使用 4 塊緩衝區：每個 ring 每次 `encode` 只能上傳一次，要傳兩份資料就用兩個 ring。
- MSL 函式裡不要宣告大陣列（例如 `float2 rows[192]`）：執行緒私有記憶體會讓驅動程式替整個行程多保留約 90 MB。中間結果放 `.storageModePrivate` 的緩衝區。
- CPU 會寫入的貼圖用 `context.uploadStorageMode`（Apple 晶片共用、其他顯示卡 managed）。

### 新增一個主題

1. `ThemeID` 加 case、`title`、放進 `ThemeID.groups` 的一組（選單與快速切換都照這個順序）。
2. `PulseFloatScene/Themes/<Name>/` 放主題與著色器，在 `GPUThemeFactory.make` 建立、把 shader 加進 `GPUThemeFactory.shaders`（啟動後在背景先編譯，第一次切過去才不會停頓）。
3. 中央放封面的主題要加進 `ThemeID.showsCenterArtwork`。
4. pipeline 有增減時重新產生背景預先編譯的清單：`scripts/shots.sh --pipelines PulseFloatScene/GPU/PipelineCatalog.swift`（`PipelineCatalogTests` 會檢查）；pipeline 一律用 `GPUContext` 建立，自己建的不會預先編譯，第一次切換會卡 50...100 ms。
5. 一次性的烘焙（底圖、文字、佈局）放在第一次 `encode`：切換主題時主執行緒的停頓控制在兩幀以內（目前最長的是水墨山水，約 29 ms）。

## 鼓點

`DrumDetector`（Core）直接從聲音樣本偵測，延遲約 20...30 ms，貝斯持續時 hi-hat 不會被當成大鼓。主題不必再自己分類：

- `beat.kickHit`／`beat.snapHit`：這一幀剛打下的大鼓、小鼓或 hi-hat（`BeatPulse`：`strength`、`seed`），沒有時為 nil；兩者可以同時發生。
- `beat.kick`（約 0.3 秒）、`beat.snap`（約 0.15 秒）：打下就跳起的包絡。`beat.kicks`／`beat.snaps`：最近六下的脈衝（1.6／0.8 秒），shader 裡是 `audio.kicks[6]`、`audio.snaps[6]`（x 經過秒數、y 強度、w 種子）。
- 真實音樂每秒約 3 下大鼓、最多 6 下；其中約一半是貝斯起音，強度多半在 0.5 以下，真正的大鼓大多是 1。**動作幅度一定要乘上 `strength`**，大動作（拋出水滴、整圈光環）可以只留給 0.5 以上。
- 高頻打擊每秒可能有 8 下：小而快，不能搶過大鼓。

## 爆點與張力

`DropDetector`（Core）聽歌曲的大段落：節奏（低頻）抽掉一段時間之後，整個回來的那一拍就是爆點，一首歌通常只有幾次。

- `beat.tension` 0...1：節奏抽掉越久越高，爆點那一幀起歸零；平常是 0。用來讓畫面收斂、屏息。
- `beat.dropHit`：爆點的那一幀不是 nil（一定同時有 `kickHit`）。`beat.drop`：最近一次爆點，`age` 走到 `BeatField.dropLifetime`（2.4 秒）為止，沒有時 `strength` 為 0；shader 裡是 `audio.drop`（x 經過秒數、y 強度、z 張力、w 種子）。
- 大場面在 2.4 秒內演完並接回平常的樣子；中途靜音也要能收斂、停得下來。
- 「減少動態效果」開啟時 `SceneRenderer` 直接把 `drop` 與 `tension` 清成 0，主題不必自己處理。
- 跳動力度（選單的 0–200% 滑桿，`SceneSettings.force`）也由 `SceneRenderer` 處理：低於 100% 時鼓點與爆點的強度跟著變小，爆點由前一刻的畫面融進來，不在一格之內炸開；
  低於 50% 時不送 `drop` 與 `tension`，爆點只當成最重的一下大鼓；0 是完全不跳。主題只要把鏡頭的震動乘上 `beat.dropPunch`。
- `DropSceneTests` 對每個主題檢查：0.4 秒內明顯不同於一般的大鼓、張力看得到、演到一半靜音 3 秒內停下來。

## 碰得到的動畫

每個主題怎麼反應寫在 [touch.md](touch.md)；參考實作是 `Themes/Bars/BarsTouch.swift`（彈簧與波）和 `Themes/Rain/RainTouch.swift`（疊在原本的模擬上面）。

主題實作 `setPointer(_:)` 記下 `PointerField`，在 `update` 推進反應、在 `encode` 畫出來。`SceneRenderer` 在每次 `update` 之前呼叫；
沒有人碰的時候完全不呼叫，放開之後一定會再收到一次 `isIdle` 的狀態。座標是 pt、左上原點、y 向下，和 `Canvas2D`、`GPUPass.size` 相同；
`update` 裡沒有 `GPUPass`，尺寸用 `pointer.size`；沒有人碰之後它就不再更新，畫的時候一律用 `pass.size`，
會留在畫面上一陣子的東西存成相對的位置，視窗縮放後才不會跑掉。

```swift
private var pointer = PointerField()
private var bend = TouchSpring()

func setPointer(_ pointer: PointerField) { self.pointer = pointer }

func update(frame: SpectrumFrame, dt: Double) {
    beat.update(frame: frame, dt: dt)
    // 沒有人碰、也已經平復：一行都不跑。
    guard !pointer.isIdle || !bend.isStill else { return }
    let near = pointer.influence(at: home, radius: 55)   // 0...1，已乘上 presence
    var target: Float = 0
    if !pointer.calm {
        // 劃過與拖動：移動平衡點，和幀率無關；手指離開後回到 0，自己彈回來。
        target = near * pointer.velocity.x * 0.02 + pointer.sway.x * 6
        // 按下只有一幀：推一下。
        if let press = pointer.press { bend.velocity += (home.x < press.x ? -300 : 300) * exp(-simd_distance(press, home) / 80) }
    }
    bend.advance(dt: beat.dt, to: target, frequency: 3, damping: 0.25, snap: 0.02)
}

var isAtRest: Bool { beat.isAtRest && bend.isStill }
```

- **存在感**：一律乘上 `presence`（或讓它推動彈簧）。滑鼠離開後 `position` 停在最後的地方、`presence` 淡到 0，反應就會原地平復，不會跳走。
- **劃過**：判斷碰到什麼用 `distance(to:)` 或 `influence(at:radius:)`，它們量的是這一幀劃過的整段線；劃得快時一幀就跳過好幾十 pt，只看 `position` 會漏掉中間的東西。
- **留下痕跡**：每一幀只連 `previous` → `position`。滑鼠離開再從別處進來時 `position` 會直接換地方，那一幀兩者相同；自己記上一幀的位置就會拉出一條沒劃過的線。
- **按下**：`press` 只在一幀有值（那一幀的 `dt` 可能是 0，不要因此提早離開），連按兩下會分在兩幀，`pressCount` 每一下都不同，可以當亂數種子。按住拖動是在搬視窗，位置會停住，只有 `sway` 在變。
- **立體主題**：游標換成 NDC 是 `x / size.x * 2 - 1` 與 `1 - y / size.y * 2`，光線方向是 `forward + right * right.w * x + up * up.w * y`（`CameraView`），
  和地面、球面求交點才知道碰到哪裡；雕塑模式的鏡頭會動，用這一幀的鏡頭算。
- **拖動**：`sway` 直接當成鬆的東西的位移（每軸 -1...1，已經會晃、會停），乘上你要的 pt 就好。
- **減少動態效果**：`calm` 是 true 時只留光與顏色，不位移、不噴東西；`sway` 這時一直是 0。它可能在反應進行到一半時切換，
  所以只擋「產生新的」，推進與收尾不能跳過，不然畫面永遠停不下來。
- **爆點**：短片進行中（`beat.drop`、`beat.tension`）把反應乘上 0.3...0.5。
- **回到原樣**：最後一定要剛好是 0（`TouchSpring` 的 `snap`；自己寫的淡出低於看不見的門檻就歸零）。會改變原本模擬的反應（擦掉雨滴、吃掉飼料）疊在上面做，
  不要動原本的狀態與亂數，靜音時才回得到同一個畫面。反應全部平復之後，整個狀態可以丟掉（`RainTouch?` 變回 nil）。
- **shader**：值放進自己的 uniform，沒有共用的 MSL 結構。便宜的影響直接乘上 0 就好；要多取樣、多迴圈時用樣板參數另外編一個 `…_touch` 函式，
  只在反應進行中使用。平常那一條路的算式一個字也不要改：編譯器會重新排列，畫面就差一階。新的貼圖第一次有人碰時才配置。
- **pipeline**：有新的 `…_touch` 函式或混合方式時重新產生 `PipelineCatalog.swift`（調查時會用滑鼠把每個主題碰過一遍）。
- **預算**：有滑鼠時每幀多不到 0.2 ms GPU、0.1 ms CPU（1040×400、high）；沒有滑鼠時是 0。

看樣子：

```bash
A="--no-sheet --audio <歌.wav> --at 15 --size 804x310 --palette glacier --cursor"
$B <out> --themes <id> --pointer sweep $A             # 有音樂；再加 --silence 看靜止時被碰到
$B <out> --themes <id> --pointer press $A --light --cells
$B <out> --themes <id> --pointer demo $A --video 12   # 影片一定畫游標
$B <out> --themes <id> --perf --quick --pointer circle --size 2080x800   # 最後一行是每幀比沒碰時多花多少
$B <out> --themes <id> --no-sheet --pointer-fuzz 24   # 隨機亂碰 24 輪：每次都要停得下來、逐像素還原（每輪約 2.5 秒）
```

- 手勢：`sweep` 由左到右劃過、`circle` 繞一圈半、`press` 走過來按一下、`hold` 停住不動（看 2.5 秒後放手）、`shake` 拖動視窗、`demo` 不斷變化（影片用）。
  加 `--calm` 是「減少動態效果」，`--cursor` 把游標畫進影格（App 自己不畫）。
- 每次都會印一行：靜音時最後一個動作後幾秒回到靜止、是不是和沒碰過的畫面逐像素相同、平復前一幀還差多少（超過 10/255 就會看到跳一下）。
- 實機：`PulseFloatLive "bars:20,sweep:2,press:2,silence:6,sweep:4,shake:2,lock:1,sweep:2"`，走和真正的滑鼠同一條路。

寫好之後把主題從 `PointerContractTests.waiting` 拿掉（只檢查幾個主題：`PULSEFLOAT_THEMES=koi,ink xcrun xctest -XCTest PointerContractTests …`）。這組測試對每個主題檢查：劃過、按下、拖動之後 3 秒內回到逐像素相同的靜止畫面；
已經有反應的主題還要在第一幀就看得到（「減少動態效果」開啟時也是），反應到一半才開啟時也停得下來。

## 節日

- `Occasion`（PulseFloatCore）是純值：12/24–25 是聖誕，12/31–1/1 是跨年並帶著倒數秒數。App 每一幀用 `OccasionClock` 問一次，換日、睡眠、改時間、換時區都會跟上。
- `SceneRenderer.occasion` 交給 `GPUTheme.setOccasion(_:calm:)`（預設不做事）。雪夜的 `SnowSeason`、城市的 `CitySeason` 只在自己的日子建立，平常是 nil，畫面逐像素不變。
- 會動的東西一律由倒數的秒數算出來，不累積狀態；演出中 `isAtRest` 必須是 false，沒有音樂時畫面時鐘才會維持全速。
- 節日的 pipeline 不在 `PipelineCatalog` 裡，節日一開始就一幀建一個；大場面進行中不能才第一次用到。

## 換歌

音樂進行中封面換成另一首歌時（中央沒有封面的主題不讀歌曲資訊，改聽 Music 與 Spotify 自己送出的換歌通知，不需要自動化權限；瀏覽器沒有這種通知），`SceneRenderer` 疊上 `SongWavePass`：一圈厚玻璃的波由中央掃過整個畫面（約 1.4 秒）。封面粒子與黑膠有自己的換歌動畫（`ownsSongChange` 回傳 true），不疊。`PulseFloatShots --song` 看換歌的影格。

## 波形

`frame.wave` 是最近 2048 個立體聲樣本（x 左、y 右，舊到新，約 43 毫秒）；沒有聲音時是空陣列。

## 畫面規則

- `SceneSettings.amount`（跳動力度 100–200% 時是 1...2）要乘在鼓點、火花、光暈的幅度上。
- 顏色一律是 sRGB 編碼值；配色用 `Palette(settings.palette).simd`。
- 使用者平常的視窗是 402×155 pt（804×310 px，Retina），透明背景、冰川（glacier）配色：**先在這個尺寸好看**，再看 1040×400。
- 閃爍安全：不要整片畫面忽明忽暗；鼓點以位移、波前與局部亮度表現。
- 淺色桌布的公式：疊上去的結果是 `c + (1 − a) × 桌布`。`a = max(c)` 時桌布最亮的通道維持不變，看起來是**有色的光**；
  `a` 比 `max(c)` 小很多會洗成白色（光消失），大很多會變成**灰髒的影子**。所以光暈與半透明的雲霧要飽和、而且 `a ≈ max(c)`；
  深色桌布上兩者看起來幾乎一樣。中性配色（mono、graphite、lab）沒有色相可用，才需要刻意稍微壓暗。
- 發光物的芯不要直接用白色：在淺色桌布上白芯等於挖空。

## 截圖與效能（Release）

```bash
scripts/shots.sh --build
B=build/DerivedData/Build/Products/Release/PulseFloatShots
$B <out> --themes <id> --strip --styles --reference --perf        # 常用；細節見 Tools/PulseFloatShots/main.swift 開頭
$B <out> --themes <id> --strip --rest --light --no-sheet --audio <歌.wav> --size 804x310 --palette glacier
```

- `<id>-strip.png`：從一個重的大鼓起每 50 ms 一格，是判斷動畫好不好的主要依據。每格標出偵測到的打擊（K 大鼓、S 高頻，後面是強度）。
- `<id>-rest.png`：音樂停止、完全靜止、再重新開始。
- `<id>-drop.png`（`--drop`）：在 `--at` 之後的大鼓上放一次爆點，從爆點前 1 秒看到後 2.3 秒；不必等音樂裡真的有爆點。
  加 `--cells` 另外把每一格存成原尺寸；`--song` 是換歌的影格；`--perf --perf-drop` 量爆點進行中的耗時。
- `<id>-sheet.png`：深色／淺色桌布 × 主歌、副歌拍點、靜音。
- `--occasion christmas` 或 `--occasion newyear:<第一格在午夜前幾秒>`（負的是之後）：節日的樣子，連續動作、爆點、影片、效能都適用。
  `--step <毫秒>` 改 `--strip` 的格距，`--silence` 全程沒有音樂（跨年的倒數與煙火不需要音樂）。
- `--score prelude|ballad|storm`：打字輸入的樂譜，`notes` 與 `strikes` 一定正確，頻譜由樂譜合成的聲音分析而來；看鋼琴與琴譜時用它，不受音高分析的誤差影響。
- `--audio` 用真實音樂；合成的示範音樂太規律，**兩種都要看**。

## 示範影片

`$B <out> --no-sheet --themes bars --audio <歌.wav> --showcase "bars:5.6:glacier,fluid:7.5:aurora,mobius:5.6::amber"`：
1080p 桌布上的示範影片，每段是 `主題:秒數[:配色[:材質]]`，段落之間是 App 裡真正的轉場。

## 實機檢查（真正的視窗）

截圖工具不經過視窗、CAMetalLayer、FrameClock 與選單列。要看這些，用 `PulseFloatLive`：同一份視窗與選單程式碼，
由示範音樂推動，不收系統音訊（不需要錄音權限），bundle id 不同所以不會動到使用者的設定。

```bash
xcodebuild build -scheme PulseFloatLive -configuration Release -destination 'platform=macOS' -derivedDataPath build/DerivedData -quiet
build/DerivedData/Build/Products/Release/PulseFloatLive.app/Contents/MacOS/PulseFloatLive "bars:4,fluid:4,silence:7,music:3,hide:2,show:2,occlude:3,reveal:2"
```

每一段印出每秒更新次數、最長間隔（掉幀）、每幀 CPU／GPU 時間、整個行程的 CPU 使用率與記憶體。
`occlude` 用不透明視窗把浮動視窗完全蓋住（繪圖應停止，只剩選單列圖示每秒 30 次），`reveal` 拿開。
`drop` 先累積 1.5 秒張力再放一次爆點，`song` 換到下一首歌。
`sweep`、`circle`、`press`、`hold`、`shake` 演一次滑鼠的手勢（不送系統事件，不會動到真正的滑鼠），`lock` 切換位置鎖定，`touch` 切換「滑鼠互動」。
選單預覽：`"bars:2,menu:1,hover-fluid:2,leave:1,hover-orbit:1,click:2"` 打開真的選單、滑過（主題、配色、材質都可以）、離開、選下；`menu-0` 直接彈出第一組主題的子選單，看跟著音樂動的縮圖。
`--mono-icon` 用單色選單列圖示，`--icon out.png` 把圖示畫成 PNG，`--hold` 播完不結束。

## 驗收

1. `scripts/test.sh scene` 全過（`SceneRendererTests` 對每個主題檢查：畫得出來、靜音逐像素靜止、異常輸入、CPU 上限；`PointerContractTests` 檢查滑鼠碰過之後回得到原樣）。
2. `scripts/build.sh` 零警告；Swift 6 strict concurrency；沒有 force unwrap、`try!`、私有 API；熱路徑用 `while`。
3. 效能（1040×400、high）：CPU 中位數 < 1 ms、GPU < 3 ms。
4. 靜音畫面是安靜、完整、好看的靜止構圖，不是空白。
5. 深色與淺色桌布都清楚；10 種配色都成立（mono、graphite、lab 這類低彩度配色尤其要看）。
