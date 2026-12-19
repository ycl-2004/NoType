<p align="center">
  <img src="App_icon.png" alt="NoType 圖示" width="120" height="120">
</p>

<h1 align="center">NoType</h1>

<p align="center">
  <strong>macOS 上的離線語音輸入工具，為中英混說而做。</strong>
</p>

<p align="center">
  <a href="https://github.com/ycl-2004/NoType/releases/latest"><img src="https://img.shields.io/github/v/release/ycl-2004/NoType?label=release&amp;color=111111" alt="最新版本"></a>
  <a href="https://github.com/ycl-2004/NoType/releases"><img src="https://img.shields.io/github/downloads/ycl-2004/NoType/total?label=downloads&amp;color=111111" alt="累計下載"></a>
  <img src="https://img.shields.io/badge/macOS-15.0%2B-111111?logo=apple&amp;logoColor=white" alt="macOS 15.0 或更高版本">
  <img src="https://img.shields.io/badge/Mac-Apple%20Silicon-111111?logo=apple&amp;logoColor=white" alt="Apple Silicon Mac">
  <img src="https://img.shields.io/badge/Swift-llama.cpp%20%C2%B7%20Metal-F05138?logo=swift&amp;logoColor=white" alt="使用 Swift、llama.cpp 與 Metal 建構">
</p>

<p align="center">
  <a href="https://github.com/ycl-2004/NoType/releases/latest/download/NoType-0.6.0-arm64.zip"><strong>⬇ 下載 macOS 版</strong></a>
  ·
  <a href="https://github.com/ycl-2004/NoType/releases">版本發佈</a>
  ·
  <a href="#功能">功能</a>
  ·
  <a href="#隱私">隱私</a>
  ·
  <a href="#常見問題">常見問題</a>
  ·
  <a href="#從原始碼建構">從原始碼建構</a>
  ·
  <a href="README.md">English</a>
</p>

NoType 是原生的 macOS 選單列語音輸入工具。連按兩下 **Command**，說話，再連按兩下，語音就會在你的 Mac 上轉成文字，並插入你正在使用的 App。同一句話裡可以混用中文和英文，不需要帳號，也不會上傳音訊。

| 一覽 | |
| --- | --- |
| 這是什麼 | 語音輸入（語音轉文字、聽寫）工具，把文字直接插入其他 App |
| 執行環境 | Apple Silicon Mac，macOS 15.0 或更高版本 |
| 語言 | 中文、英文，以及同一句話裡的中英混說；可輸出簡體或繁體 |
| 離線使用 | 可以，只需先下載一次約 1.5 GB 的模型 |
| 語音模型 | Confucius4-R2T2（預設），或 macOS 26 以上內建的裝置端辨識器 |
| 價格與帳號 | 免費下載，不需要帳號 |
| 不包含 | 音檔或會議轉寫、AI 改寫、聽寫歷史記錄 |

> **發佈狀態。** 目前版本是 `0.6.0`，採用 ad-hoc 簽名，尚未經 Apple 公證，所以第一次開啟時 macOS 會要求你確認。
> 本頁說明的是 `main` 上的程式碼，[比 0.6.0 新](#060-還沒有的改動)。

## 快速開始

1. **[下載 `NoType-0.6.0-arm64.zip`](https://github.com/ycl-2004/NoType/releases/latest/download/NoType-0.6.0-arm64.zip)**，解壓縮後把 `NoType.app` 移到 `/Applications`。
2. 開啟 App。macOS 第一次會擋下來：關掉提示，到**系統設定 → 隱私權與安全性**，在 NoType 的訊息旁按**強制打開**（Open Anyway）。
3. 點選單列上的 NoType 麥克風圖示，選擇 **Allow Accessibility Access…**，並開啟 NoType。快捷鍵和插入文字都需要這項權限。
4. 等選單第一行從 **Preparing model…** 變成 **Ready**。第一次啟動會下載約 1.5 GB 的語音模型。
5. 點進任意文字欄位，連按兩下 **Command**，說話，再連按兩下 **Command**。macOS 詢問麥克風權限時請允許。

如果沒有出現**強制打開**，可以改為清除隔離標記：

```bash
xattr -dr com.apple.quarantine /Applications/NoType.app
open /Applications/NoType.app
```

如果允許輔助使用後快捷鍵仍沒有反應，請從選單退出 NoType 再重新開啟。

### 系統需求

- Apple Silicon Mac（`arm64`），不支援 Intel Mac
- macOS 15.0 或更高版本；選用的 macOS Speech 引擎需要 macOS 26 或更高版本
- 約 2 GB 可用空間，用於 App 與語音模型
- 麥克風與輔助使用權限
- 只有選擇 macOS Speech 引擎時才需要語音辨識權限

## 為什麼是 NoType

- **語音留在你的 Mac 上。** 辨識在裝置端進行，App 自己的網路程式碼只用來下載語音模型。
- **中文和英文可以出現在同一句話裡。** 直接說「今天的 meeting 改到 3 PM」，不必先切換語言。
- **文字回到你開始的地方。** NoType 會記住開始時的欄位。如果欄位已經不在，或裡面的文字變了，就改為複製，不會貼進錯誤的對話。
- **邊說邊轉寫。** 錄音期間模型就在工作，停止後要做的事更少。
- **不打擾工作。** 沒有主視窗，所有設定都在選單列。

**適合你，如果**你在 Mac 上口述訊息、AI 提示詞、筆記或文件，特別是中文裡夾著英文術語，而且希望不依賴雲端服務。

**不適合你，如果**你需要 Windows、Intel Mac 或 iPhone 版本，需要轉寫現成的音檔或會議，需要 AI 潤飾文字，或使用中文和英文以外的語言。

## 功能

**聽寫**

- 在任何 App 用快捷鍵開始和停止，預設是連按兩下 Command。
- 錄音或轉寫時按 **Esc** 取消：不插入任何文字，剪貼簿也不變。
- 按下停止後最多再收音 0.3 秒，避免切掉最後一個字。
- 錄音滿五分鐘會自動停止，並轉寫已錄下的內容。不到 0.3 秒的錄音會忽略。

**辨識**

- **Language：** `中文优先`（以中文為主，夾少量英文）、`Auto (中英混说)` 或 `English`。Mac 的第一語言是中文時，預設是 `中文优先`，否則是 `Auto`。
- **Chinese Script：** `As Recognized`（跟隨模型）、`简体` 或 `繁體`。
- **Hotwords…** 會開啟一個文字檔，每行一個人名或術語，讓 R2T2 照你的寫法輸出。清單上限約 1,000 個字元，下一次聽寫就生效。
- 語助詞和重複標點以固定規則清理，不會用語言模型改寫你說的話。

**文字輸出**

- **Output：** `Insert + Copy`（插入並複製，預設）、`Insert Only`（只插入）或 `Copy Only`（只複製）。
- 不接受直接插入的 App 會改用一般貼上。使用 `Insert Only` 時，貼上後會還原原本的剪貼簿。
- Terminal、iTerm2、Ghostty 和 cmux 一律用貼上，因為它們的畫面不是可編輯的文字欄位。
- **Copy Last Transcript** 可再次複製上一段聽寫，選單上不會顯示內容。

**語音浮層**

- 螢幕底部的小膠囊會顯示波形、即時字幕和結果，不會搶走鍵盤焦點。
- **Show Overlay** 與 **Show Live Transcript** 預設開啟。即時字幕在最終結果出來前仍可能改變。
- **How Long Results Stay** 可分別設定成功和失敗提示的停留時間，從隱藏到 5 秒。

## 使用方式

點選單列圖示即可變更設定。第一層是每天會用到的項目和目前的值；引擎、模型、權限和除錯日誌在 **Advanced** 下。

圖示會顯示語言模式：`A` 代表 Auto，另有 `中` 和 `EN`。指定字形後，會再顯示小小的 `简` 或 `繁`。

**快捷鍵。** 在 **Shortcuts** 下選擇 **Add Shortcut…**，可錄製單一按鍵、搭配 Command、Option、Control、Shift 或 Fn 的組合，或單獨一個修飾鍵（例如右側 Option）。每個快捷鍵可設為按一下或快速按兩下，同一個動作可以有多個快捷鍵。

| 動作 | 預設值 |
| --- | --- |
| 開始／停止聽寫（Start and Stop Dictation） | 連按兩下 Command |
| 切換語言（Switch Language：Auto → 中文优先 → English） | 無 |

**引擎。** 預設的 R2T2 支援所有模式。在 **Advanced** 下可改選 macOS Speech，也就是 Apple 的辨識器，它一次只處理一種語言：

| 語言模式 | 選擇 R2T2 Streaming | 選擇 macOS Speech |
| --- | --- | --- |
| `Auto (中英混说)` | R2T2 | R2T2 |
| `中文优先` | R2T2 | macOS Speech |
| `English` | R2T2 | macOS Speech |

## 準確率與速度

以下是 R2T2 的錯誤率，在 Apple M4、16 GB 上離線測得，越低越好。

| 測試 | `中文优先` | `Auto` |
| --- | ---: | ---: |
| 公開對話的中英混說：[ASCEND](https://huggingface.co/datasets/CAiRE/ASCEND) 的 358 段、2 位說話者（每個漢字或英文單詞算一個單位） | 9.62% | 13.21% |
| 作者照稿朗讀：5 段（按字元計） | 3.61% | 4.90% |

上表沒有使用熱詞。加入 14 個熱詞後，`中文优先` 是 9.54% 和 3.09%，`Auto` 是 10.29% 和 3.35%。有熱詞時，模型在 `Auto` 下常常[沒有寫出任何文字](docs/known-issues.md#13-r2t2-can-return-an-empty-transcript-in-auto)，NoType 會改用 `中文优先` 再轉寫一次。**以中文為主時請用 `中文优先`。** 整段都說英文時請改用 `English` 或 `Auto`，因為 `中文优先` [可能會翻譯成中文](docs/known-issues.md#14-中文优先-can-translate-all-english-speech)。

同一台Mac上另以6個公開測試集各固定抽樣200段（關熱詞）覆測不同口音與語境。

| 測試集 | 模式 | 錯誤率 | 單段解碼中位數 |
| --- | --- | ---: | ---: |
| [AISHELL-1](https://huggingface.co/datasets/AudioLLMs/aishell_1_zh_test)（大陸標準普通話，CER） | `中文优先` | 2.83%（非空2.15%） | 0.30秒 |
| [Common Voice 19 zh-TW](https://huggingface.co/datasets/JacobLinCool/common_voice_19_0_zh-TW)（台灣華語，CER） | `中文优先` | 3.96% | 0.24秒 |
| [WenetSpeech Meeting](https://huggingface.co/datasets/lmms-lab/WenetSpeech_temp)（多人會議與遠場雜訊，CER） | `中文优先` | 6.11% | 0.36秒 |
| [LibriSpeech test-other](https://huggingface.co/datasets/AudioLLMs/librispeech_test_other)（口音與雜訊純英文，WER） | `English` | 3.68% | 0.40秒 |
| [NTU ML2021](https://huggingface.co/datasets/ky552/ML2021_ASR_ST)（台灣華語＋英文技術詞混說，MER） | `中文优先` | 13.55%（不含數學公式6.96%） | 0.23秒 |
| [SEAME dev_man](https://huggingface.co/datasets/AudioLLMs/seame_dev_man)（新馬華語高速混說，MER） | `中文优先` | 26.24% | 0.26秒 |

同一台 Mac 上的 99 次日常聽寫，從停止到文字插入的等待中位數：5 秒以內的錄音約 0.7 秒，超過 15 秒的錄音為 1.2 至 1.7 秒。測試方法、細項拆解和其他模型的結果見[實測記錄](outputs/notype-asr-benchmark.md)與 [ADR-018](docs/decisions/018-r2t2-memory-and-previews.md)。

## 隱私

- 音訊由 llama.cpp 與 Metal，或 macOS 內建的辨識器在你的 Mac 上轉寫，不會上傳。
- NoType 沒有帳號、分析或遙測。它只會連線到 Hugging Face 下載 R2T2；使用 macOS Speech 時，macOS 可能向 Apple 下載語言模型。
- R2T2 的音訊只放在記憶體。macOS Speech 使用暫存 WAV 檔，每次嘗試後都會刪除。
- 除錯日誌只留在你的 Mac，最多保留五天，上限 2 MiB。內容包括耗時、文字長度，以及你在哪個 App 聽寫。不包含你說的話。0.6.0 使用 macOS Speech 時仍會包含轉寫文字，分享前請先檢查。
- `Insert + Copy`、`Copy Only` 和貼上都會寫入剪貼簿，剪貼簿管理工具可能保留副本。

| 權限 | 用途 |
| --- | --- |
| 麥克風 | 聽寫時錄音 |
| 輔助使用 | 全域快捷鍵、記住開始時的欄位、插入文字 |
| 語音辨識 | 只有 macOS Speech 引擎需要；辨識仍在裝置端進行 |

## 目前版本

NoType [`0.6.0`](https://github.com/ycl-2004/NoType/releases/tag/v0.6.0) 縮短了停止後的等待，長錄音改在停頓處分段，選單也更精簡。詳見[發佈說明](docs/releases/0.6.0.md)與[變更記錄](CHANGELOG.md)（英文）。

### 0.6.0 還沒有的改動

以下已在 `main`，會隨下一版發佈。在那之前，0.6.0 的情況是：

- 新安裝一律從 `Auto` 開始。
- `Auto` 可能沒有輸出任何文字，多半發生在使用熱詞時。遇到時請改用 `中文优先`。
- 聽寫結尾可能多出一個 `|`，並少掉最後一個詞。
- 句末簡短的「谢谢」或「Thank you」，即使你真的說了也可能被刪掉。

完整清單見[變更記錄](CHANGELOG.md#unreleased)。

| 檔案 | 用途 |
| --- | --- |
| `NoType-0.6.0-arm64.zip` | App 本體（11 MB），不含語音模型 |
| `NoType-0.6.0-arm64.zip.sha256` | 驗證下載內容的校驗檔 |

App 沒有自動更新。更新時直接替換 `/Applications` 裡的 App，語音模型會保留。因為 ad-hoc 簽名每次建構都不同，macOS 可能再次要求麥克風和輔助使用權限。

## 常見問題

<details>
<summary>NoType 能在同一句話裡辨識中文和英文嗎？</summary>

可以，這正是它的用途。`中文优先` 適合夾著英文術語的中文句子，在[上面的測試](#準確率與速度)中錯誤更少；`Auto (中英混说)` 會自動判斷語言。

</details>

<details>
<summary>沒有網路也能用嗎？</summary>

模型下載完成後就可以。第一次啟動需要網路，從 Hugging Face 下載約 1.5 GB；之後用 R2T2 聽寫完全離線。

</details>

<details>
<summary>NoType 免費嗎？是開源的嗎？</summary>

可以免費下載。原始碼是公開的，但尚未選定開源授權，請見[授權](#授權)。

</details>

<details>
<summary>可以搭配哪些 App 使用？</summary>

只要文字欄位接受直接插入或一般貼上就可以。實際用過的有微信、Chrome 和 cmux 終端機。如果 NoType 無法回到原本的欄位，會改為複製，由你自行貼上。

</details>

<details>
<summary>能轉寫音檔、會議或影片嗎？</summary>

不能。NoType 只轉寫你對麥克風說的話，每次最長五分鐘。

</details>

<details>
<summary>和 macOS 內建的聽寫有什麼不同？</summary>

NoType 會在同一段錄音裡分辨中文和英文，支援熱詞清單，並且只在你停止後，把文字插入開始時的欄位，期間可以切換 App。如果你只說一種語言，仍可在 **Advanced → Speech Engine** 選用 Apple 的辨識器。

</details>

<details>
<summary>選了 macOS Speech，為什麼 Auto 仍使用 R2T2？</summary>

Apple 的辨識器一次只針對一種語言，無法判斷你在說哪一種。NoType 把 Auto 交給 R2T2，中英混說才能正常運作。

</details>

<details>
<summary>語音模型準備失敗怎麼辦？</summary>

打開 **Advanced → Speech Model**，選擇 **Try Again**。如果訊息說檔案不完整或校驗失敗，請選擇 **Delete R2T2 Streaming…**，再退出並重新開啟 NoType，就會重新下載。

</details>

<details>
<summary>如何解除安裝 NoType？</summary>

先用 **Advanced → Delete R2T2 Streaming…** 移除模型，退出 NoType，再把 `/Applications/NoType.app` 移到垃圾桶。模型放在 `~/Documents/huggingface/models/mradermacher/Confucius4-R2T2-GGUF`，熱詞放在 `~/Library/Application Support/NoType`。如果也要移除設定：

```bash
defaults delete local.yichenlin.noType
```

macOS Speech 的語言檔由 macOS 管理，不會受影響。

</details>

## 從原始碼建構

<details>
<summary>需求、測試與封裝</summary>

需要 macOS 15.0 或更高版本的 Apple Silicon Mac，以及包含 Swift 6.1 或更高版本的 Xcode。App 圖示用 `actool` 編譯，所以必須安裝完整的 Xcode。

```bash
swift test                    # 需要真實模型的測試會略過
./scripts/build_app.sh        # 建立 dist/NoType.app
./scripts/build_release.sh    # 另外建立 ZIP 與校驗檔
```

預設使用 ad-hoc 簽名。若要使用已安裝的憑證：

```bash
CODESIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./scripts/build_release.sh
```

公證流程尚未自動化。`./scripts/clean_development.sh` 會清除建構快取和舊的 ZIP，並保留 `dist/NoType.app` 與語音模型。

</details>

## 專案結構

- `Sources/Typeless/Coordinator/` — 聽寫狀態機
- `Sources/Typeless/Transcription/` — 兩個引擎、路由、模型下載、分段與文字清理
- `Sources/Typeless/Audio/` — 麥克風收音
- `Sources/Typeless/Accessibility/` — 記住目標欄位、插入與貼上
- `Sources/Typeless/Hotkey/` — 快捷鍵的錄製與監聽、Esc 取消
- `Sources/Typeless/App/` — 選單列、語音浮層與 App 生命週期
- `Sources/Typeless/Domain/`、`Permissions/`、`Support/` — 共用型別、權限檢查與日誌
- `Tests/TypelessTests/` — 測試
- `scripts/` 與 `Packaging/` — 建構、App 身分與版本
- `docs/` 與 `outputs/` — 決策記錄、發佈說明、已知問題與實測記錄

## 版本與發佈

版本號和建構號以 `Packaging/Info.plist` 為準。每個版本都有附註標籤 `v<版本號>`、附上 ZIP 與校驗檔的 GitHub Release，以及 `docs/releases/` 裡的發佈說明。

## 已知限制

- 只支援中文和英文。
- [人名和術語](docs/known-issues.md#5-names-and-technical-terms-are-still-misheard)即使加了熱詞仍可能聽錯。R2T2 會把 `NoType` 寫成 `no type`。
- 超過 24 秒的錄音會在停頓處分段轉寫，分段處的標點是近似的。
- 熱詞只對 R2T2 有效。
- App 尚未公證，也沒有自動更新。

更多細節見[已知問題](docs/known-issues.md)（英文），設計理由見[決策記錄](docs/decisions)。

## 致謝

NoType 透過 [llama.cpp](https://github.com/ggml-org/llama.cpp) 執行 [Confucius4-R2T2](https://github.com/netease-youdao/Confucius4-R2T2)，這是網易有道以 Qwen3-ASR-1.7B 訓練的串流語音模型。App 下載的是 mradermacher 發佈的 [GGUF 轉換檔](https://huggingface.co/mradermacher/Confucius4-R2T2-GGUF)，固定版本並以 SHA-256 校驗。模型權重採用 NetEase Model Use License Agreement。

## 授權

此專案尚未選定開源授權。公開原始碼不代表允許複製、修改、再發佈、更名或販售。
