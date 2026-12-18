# NoType

macOS 菜单栏听写工具。按快捷键说话，转写后插入当前光标位置。语音全程不离开本机。
Swift 6.1 + SwiftPM，无 Xcode 工程文件。仓库目录名是 `Typeless`，产品名是 `NoType`。

## 跑起来

```bash
swift build          # 构建
swift test           # 全量测试，约 1 秒
./scripts/build_app.sh   # 打成 dist/NoType.app
```

`swift test --filter` 现在可以用。它以前会弄坏构建（原 known-issues #8），根因是
`Vendor/WhisperKit-main/` 被拉进依赖图；那个目录已随 WhisperKit 一起删除。

## 技术栈与结构

两个转写引擎，`RoutingTranscriptionEngine` 按次路由：

- **R2T2 Streaming**（默认，唯一的本地模型。Confucius4-R2T2 Q4_K_M GGUF + Q8_0 投影器，
  llama.cpp + Metal）：有道在 Qwen3-ASR-1.7B 上训练的流式模型。边录边转，文字只进内部
  缓冲，松手后走同一个插入流程；录音超过 24 秒按停顿切段。见 ADR-010、ADR-011、ADR-012。
- **macOS Speech**（`SpeechTranscriber`，需 macOS 26）：单语言更快、不用下载，但**一个实例
  只能绑一个 locale，无法检测语言**（SDK 硬限制，见 ADR-004）。
- **`Auto (中英混说)` 和 macOS 15 上的所有模式都走 R2T2**，且照样流式。Qwen3-ASR 和
  SenseVoice 已删除，旧偏好值读成 R2T2（ADR-012）。

```
Sources/Typeless/
  Coordinator/    听写状态机
  Transcription/  两个引擎 + 路由 + 模型安装 + 分段拼接 + 后处理
  Audio/          AVAudioRecorder / AVAudioEngine（流式），16kHz 单声道 WAV
  Accessibility/  插入文本，失败退回剪贴板
  Hotkey/         全局快捷键、双击修饰键；录音和转写期间 Esc 取消（CGEventTap）
```

## 约定

- **模型不进仓库，也不进 app bundle。** R2T2 首次使用时下载到
  `~/Documents/huggingface/models/mradermacher/Confucius4-R2T2-GGUF/`（Hugging Face 固定
  revision，校验发布方 SHA-256）。放在 bundle 外是为了让替换 app 不会移动模型路径。
- **删除模型只删除 NoType 自己下载的 R2T2 目录。** 菜单里的模型管理不会调用 macOS Speech
  的系统资产 API，也不会碰 app bundle 或同目录下其他 Hugging Face 模型。
- 覆盖 `/Applications` 前必须用开发证书签名，否则 designated requirement 变化，
  麦克风/辅助功能/语音识别权限全部重置。本机用 YC 自己账号的证书「Apple Development …
  (5AGX9CFNPL)」，团队 BQYHJCCRMP：
  `CODESIGN_IDENTITY=68E2393709CD7141C4791351A029F486D4E7E60E ./scripts/build_app.sh`，
  然后退出 NoType、用 `dist/NoType.app` 替换 `/Applications/NoType.app` 再打开。
- 改动前先读 `docs/known-issues.md`——里面记着已知缺陷和**明确决定不修的理由**，
  别把有意为之的行为当 bug 修掉。
- 决策写成 ADR 放 `docs/decisions/`，用户可见的变更写 `CHANGELOG.md`。

## 当前状态

已发布 0.5.0（2026-11-26，`v0.5.0` 标签）：R2T2 成为唯一本地引擎、热词、Esc 取消、浮窗简化、
分段标点修复、R2T2 启动校验按文件身份缓存，详见 `CHANGELOG.md`。公开发布包是 ad-hoc 签名（开发
证书的签名会带出 YC 的邮箱，所以不用于公开包）；`/Applications` 里装的是同一份代码的开发证书
签名版。

日常听写以中文为主。本机[继续使用 R2T2](docs/decisions/014-keep-r2t2-for-dictation.md)，中文优先、简体，加载 14 个热词。
新安装默认识别模式是 Auto（中英混说）。日常体验可接受，[Auto 空转写](docs/known-issues.md#13-r2t2-can-return-an-empty-transcript-in-auto)
只记录，暂不修复或改默认设置。[Cohere Transcribe 2 完整版](outputs/notype-asr-benchmark.md#cohere-transcribe-2-完整版)与[Fun-ASR-Nano-2512 / GLM-ASR-Nano-2512](outputs/notype-asr-benchmark.md#fun-asr-nano-2512-与-glm-asr-nano-2512-对照)的离线实测仅供对照，均未接入 NoType。

停顿时先解码（[ADR-015](docs/decisions/015-decode-at-pauses.md)）不启用：日常听写是整段解码，插入的文字不依赖
人声判断。机制留在 `R2T2StreamPolicy.decodingAtPauses`，停顿由 `RoomNoiseGate` 按录音自己的底噪判断，回放测量、
测试和影子模式使用。启用要按 ADR-015「启用的条件」的三步来：第 1 步（日志回放）已通过；第 2 步是影子模式，
开关默认关、没有菜单项，命令在 ADR-015「决定」一节，打开后每次听写在调试日志多记一行 `R2T2: shadow`（日志保留
5 天、上限 2 MiB，电脑重启会清空）。第 2 步截至 2026-12-18 10:22 达标：底噪算数的听写 82 次，其中结尾复用 17 次，
`lostEnding` 全是 0；第 3 步没做。

按停止后录音会多收到最后一个字说完，最多 0.3 秒（[ADR-016](docs/decisions/016-keep-recording-after-stop.md)）。
自动测试通过，真人说短句还丢不丢字没有验证，YC 在日常试用。

开发机 `/Applications` 里装的是 `stream-stop-latency` 分支的构建（2026-12-18，含 ADR-016），影子模式开着，带收窄的
实时字幕（ADR-009）。上一版（2026-12-15 的构建，没有 ADR-016）备份在 `dist/NoType-previous.app`，回滚就是退出 NoType、
用它替换 `/Applications/NoType.app` 再打开。

超过 24 秒的听写切段仍用固定阈值找停顿，实测多数切在说话中间（[已知问题 #2](docs/known-issues.md#2-voice-activity-detection-is-only-used-to-trim-the-tail)），
没有改。

改 R2T2 提示词或热词格式时，按[四组对照](outputs/notype-asr-benchmark.md)复核。
热词来自 `~/Library/Application Support/NoType/hotwords.txt`（ADR-013），个人录音在
`~/Documents/NoType/benchmark-recordings/`，不进仓库。文字替换表暂缓，条件及 Q8 对照见
[已知问题 #5](docs/known-issues.md#5-names-and-technical-terms-are-still-misheard)。
苹果系统模型的语义清洗已测，结论见已知问题 #6。
