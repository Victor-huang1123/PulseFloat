# PianoEars：訓練聽音網路的工具

產生 `PulseFloatCore/Resources/NoteNet.weights`，也就是 `NoteBank` 用來聽出鋼琴音的小型神經網路的權重。
不屬於任何 App target，平常建置不會編到它。只用系統框架（Accelerate、MetalPerformanceShadersGraph），不需要任何檔案或網路。

**聲音全部是程式自己合成的**：權重會公開，所以訓練不用任何錄音、取樣音色或別人的資料。

| 檔案 | 做什麼 |
| --- | --- |
| `Instrument.swift` | 每次隨機造一架鋼琴（弦的勁度、敲弦點、明暗、雙段衰減、走音、悶響、制音器……）或別的敲擊、撥弦、持續音樂器 |
| `Composer.swift` | 隨機作曲：旋律、音階、和弦、分解和弦、伴奏、琶音、顫音、連彈、八度、完全隨機 |
| `Backing.swift` | 不算音符的鼓、鈸、噪音、哼聲 |
| `Studio.swift` | 彈奏、等化、殘響、壓縮，並記下每個鍵每一刻的答案 |
| `Shelf.swift` | 背景一直寫新曲子，訓練隨機抽段落 |
| `Trainer.swift` | 照 `NoteNet.layers` 用 MPSGraph 建圖與訓練 |
| `Ear.swift` | 網路練好之後，教最後的小分類器（`PianoEar`）分辨「鋼琴或電鋼琴自己在彈」與其他聲音 |
| `Exam.swift` | 用 App 的 `NoteBank` 考沒練過的合成曲子 |

頻譜（`NoteSpectrum`）、網路形狀（`NoteNet`）、判斷（`NoteTracker`）直接編譯 App 的原始碼，訓練與執行因此完全一致；
改了頻譜或網路形狀要重新訓練，改了判斷只要重新挑門檻；網路一動，最後都要重跑一次 `ear`。

```bash
Tools/PianoEars/build.sh                                    # 輸出 build/PianoEars
nice -n 15 build/PianoEars train 60 /tmp/a.weights          # 練 60 分鐘；第三個參數可以接著舊的權重練
nice -n 15 build/PianoEars train 60 /tmp/b.weights /tmp/a.weights
build/PianoEars exam /tmp/b.weights                         # 各種寫法的分數
build/PianoEars tune /tmp/b.weights                         # 挑判斷的門檻，抄進 NoteTracker.Tuning
build/PianoEars ear /tmp/b.weights /tmp/c.weights           # 接上認得出鋼琴的那一段；App 用的是這個檔案
cp /tmp/c.weights PulseFloatCore/Resources/NoteNet.weights
```

現在這份權重前後共練了約七個小時（含試做的幾輪）。

量 CPU 時要照 App 的節奏，每秒叫 60 次，並同時看核心時脈：一樣的運算，電腦閒著、時脈 1.1–1.6 GHz 時佔一顆核心的 3–5%，
時脈 3 GHz 以上時約 1.3%。連續執行只會量到 0.7%，不能代表實際使用。App 只在畫面上有琴鍵（鋼琴、琴譜）時才聽。

拿真的鋼琴音色量分數時，只能量，不能拿來訓練或挑門檻。分數比合成考試差很多時，要做的是讓合成器更多樣。

訓練用兩個 CPU 執行緒、約 1 GB 記憶體；GPU 每次只忙十幾毫秒就休息，總共不超過六成。
