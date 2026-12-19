<p align="center">
  <img src="App_icon.png" alt="NoType logo" width="120" height="120">
</p>

<h1 align="center">NoType</h1>

<p align="center">
  <strong>Offline speech-to-text dictation for macOS, built for people who mix Chinese and English.</strong>
</p>

<p align="center">
  <a href="https://github.com/ycl-2004/NoType/releases/latest"><img src="https://img.shields.io/github/v/release/ycl-2004/NoType?label=release&color=111111" alt="Latest release"></a>
  <a href="https://github.com/ycl-2004/NoType/releases"><img src="https://img.shields.io/github/downloads/ycl-2004/NoType/total?label=downloads&color=111111" alt="Total downloads"></a>
  <img src="https://img.shields.io/badge/macOS-15.0%2B-111111?logo=apple&logoColor=white" alt="macOS 15.0 or later">
  <img src="https://img.shields.io/badge/Mac-Apple%20Silicon-111111?logo=apple&logoColor=white" alt="Apple Silicon Mac">
  <img src="https://img.shields.io/badge/Swift-llama.cpp%20%C2%B7%20Metal-F05138?logo=swift&logoColor=white" alt="Built with Swift, llama.cpp, and Metal">
</p>

<p align="center">
  <a href="https://github.com/ycl-2004/NoType/releases/latest/download/NoType-0.6.0-arm64.zip"><strong>⬇ Download for macOS</strong></a>
  ·
  <a href="https://github.com/ycl-2004/NoType/releases">Releases</a>
  ·
  <a href="#features">Features</a>
  ·
  <a href="#privacy">Privacy</a>
  ·
  <a href="#faq">FAQ</a>
  ·
  <a href="#build-from-source">Build from source</a>
  ·
  <a href="README.zh-TW.md">繁體中文</a>
</p>

NoType is a native macOS menu-bar app for voice typing. Double-tap **Command**,
speak, and double-tap again: your words are transcribed on your Mac and inserted
into the app you were using. It understands Chinese and English in the same
sentence, needs no account, and never uploads audio.

**中文简介**：NoType 是 macOS 上的本机离线语音输入工具，把语音转成文字并直接插入当前 App，支持中英混说。详见[繁體中文說明](README.zh-TW.md)。

| At a glance | |
| --- | --- |
| What it is | Dictation (speech-to-text, voice typing) that inserts text into other apps |
| Runs on | Apple Silicon Macs with macOS 15.0 or later |
| Languages | Chinese, English, and both mixed in one sentence; Simplified or Traditional output |
| Works offline | Yes, after a one-time 1.5 GB model download |
| Speech models | Confucius4-R2T2 (default), or Apple's on-device recognizer on macOS 26 or later |
| Price and account | Free to download; no account |
| Not included | Audio-file or meeting transcription, AI rewriting, dictation history |

> **Distribution status.** The current release is `0.6.0`. It is ad-hoc signed
> and not notarized by Apple, so macOS asks you to approve the first launch.
> This page describes the code on `main`, which is [ahead of 0.6.0](#not-in-060-yet).

## Quick start

1. **[Download `NoType-0.6.0-arm64.zip`](https://github.com/ycl-2004/NoType/releases/latest/download/NoType-0.6.0-arm64.zip)**, unzip it, and move `NoType.app` to `/Applications`.
2. Open it. When macOS blocks the first launch, close the dialog, open **System Settings → Privacy & Security**, and click **Open Anyway** next to the NoType message.
3. Click the NoType microphone icon in the menu bar, choose **Allow Accessibility Access…**, and turn NoType on. The shortcut and text insertion need it.
4. Wait until the first line of the menu changes from **Preparing model…** to **Ready**. The first launch downloads the 1.5 GB speech model.
5. Click into any text field, double-tap **Command**, speak, and double-tap **Command** again. Allow the microphone when macOS asks.

If **Open Anyway** does not appear, clear the quarantine flag instead:

```bash
xattr -dr com.apple.quarantine /Applications/NoType.app
open /Applications/NoType.app
```

If the shortcut does nothing after you allow Accessibility, quit NoType from its
menu and open it again.

### System requirements

- Apple Silicon Mac (`arm64`); Intel Macs are not supported
- macOS 15.0 or later; macOS 26 or later for the optional macOS Speech engine
- About 2 GB of free space for the app and its speech model
- Microphone and Accessibility permission
- Speech Recognition permission only if you choose the macOS Speech engine

## Why NoType

- **Your voice stays on your Mac.** Recognition runs on-device. The app's own network code only downloads the speech model.
- **Chinese and English can share a sentence.** Say 「今天的 meeting 改到 3 PM」 without switching languages first.
- **The text goes where you started.** NoType remembers the field you were in. If that field is gone or its text changed, the transcript is copied instead of landing in the wrong chat.
- **It works while you speak.** The model transcribes during the recording, so there is less left to do when you stop.
- **It stays out of the way.** There is no main window. Everything is in the menu bar.

**A good fit if** you dictate messages, prompts, notes, or documents on a Mac,
especially in Chinese with English terms, and want it to work without a cloud
service.

**Not a fit if** you need Windows, Intel Mac, or iPhone support, transcription of
existing audio files or meetings, text polished by an AI model, or languages
other than Chinese and English.

## Features

**Dictation**

- Start and stop from any app with a shortcut. The default is Double Command.
- **Esc** cancels while recording or transcribing. Nothing is inserted and the clipboard is left alone.
- Recording continues for up to 0.3 seconds after you stop, so the last word is not cut off.
- A recording stops by itself after five minutes, and what was captured is transcribed. Recordings under 0.3 seconds are ignored.

**Recognition**

- **Language:** `中文优先` (Chinese with some English words), `Auto (中英混说)`, or `English`. NoType starts in `中文优先` if Chinese is your Mac's first language, and in `Auto` otherwise.
- **Chinese Script:** `As Recognized`, `简体`, or `繁體`.
- **Hotwords…** opens a text file with one name or term per line, so R2T2 can spell them your way. The list is limited to about 1,000 characters and applies to the next dictation.
- Filler words and repeated punctuation are cleaned up with fixed rules. No language model rewrites what you said.

**Text output**

- **Output:** `Insert + Copy` (default), `Insert Only`, or `Copy Only`.
- Apps that do not accept direct insertion get a normal paste. `Insert Only` then restores your previous clipboard.
- Terminal, iTerm2, Ghostty, and cmux are always pasted into, because their screen is not an editable text field.
- **Copy Last Transcript** copies the latest dictation again without showing it in the menu.

**Voice overlay**

- A small capsule at the bottom of the screen shows a waveform, the live transcript, and the result. It never takes keyboard focus.
- **Show Overlay** and **Show Live Transcript** are on by default. Live text can still change before the final result.
- **How Long Results Stay** is set separately for success and failure, from hidden to 5 seconds.

## Usage

Click the menu-bar icon to change settings. The first level has the everyday
ones with their current values; the engine, model, permissions, and debug log are
under **Advanced**.

The icon shows the language mode: `A` for Auto, `中`, or `EN`. A small `简` or
`繁` appears when you have picked a script.

**Shortcuts.** Under **Shortcuts**, choose **Add Shortcut…** to record a key, a
combination with Command, Option, Control, Shift, or Fn, or a single modifier such
as right Option. Each shortcut responds to one press or two quick presses, and an
action can have several.

| Action | Default |
| --- | --- |
| Start and Stop Dictation | Double Command |
| Switch Language (Auto → 中文优先 → English) | None |

**Engines.** R2T2 is the default and handles every mode. Under **Advanced** you can
choose macOS Speech, Apple's recognizer, which handles one language at a time:

| Language mode | R2T2 Streaming selected | macOS Speech selected |
| --- | --- | --- |
| `Auto (中英混说)` | R2T2 | R2T2 |
| `中文优先` | R2T2 | macOS Speech |
| `English` | R2T2 | macOS Speech |

## Accuracy and speed

Error rates for R2T2, measured offline on an Apple M4 with 16 GB. Lower is better.

| Test | `中文优先` | `Auto` |
| --- | ---: | ---: |
| Public conversations, mixed Chinese and English: 358 clips, 2 speakers, from [ASCEND](https://huggingface.co/datasets/CAiRE/ASCEND) (errors per Chinese character or English word) | 9.62% | 13.21% |
| Passages read aloud by the maintainer: 5 clips (errors per character) | 3.61% | 4.90% |

These are without hotwords. With 14 hotwords, `中文优先` reached 9.54% and 3.09%, and
`Auto` 10.29% and 3.35%. On `Auto` the model itself often [writes nothing](docs/known-issues.md#13-r2t2-can-return-an-empty-transcript-in-auto)
when there are hotwords; NoType then transcribes the recording again as `中文优先`. **Choose `中文优先` if you mostly speak Chinese.** For speech that is all English, choose `English` or `Auto`: `中文优先` [may translate it](docs/known-issues.md#14-中文优先-can-translate-all-english-speech).

Additional public benchmarks on the same Mac (200 sampled clips per dataset, no hotwords):

| Dataset | Mode | Error rate | Median decode |
| --- | --- | ---: | ---: |
| [AISHELL-1](https://huggingface.co/datasets/AudioLLMs/aishell_1_zh_test) (Mainland Mandarin, CER) | `中文优先` | 2.83% (2.15% non-empty) | 0.30 s |
| [Common Voice 19 zh-TW](https://huggingface.co/datasets/JacobLinCool/common_voice_19_0_zh-TW) (Taiwanese Mandarin, CER) | `中文优先` | 3.96% | 0.24 s |
| [WenetSpeech Meeting](https://huggingface.co/datasets/lmms-lab/WenetSpeech_temp) (multi-speaker Mandarin meetings, CER) | `中文优先` | 6.11% | 0.36 s |
| [LibriSpeech test-other](https://huggingface.co/datasets/AudioLLMs/librispeech_test_other) (accented/noisy English, WER) | `English` | 3.68% | 0.40 s |
| [NTU ML2021](https://huggingface.co/datasets/ky552/ML2021_ASR_ST) (Taiwanese Mandarin + English tech terms, MER) | `中文优先` | 13.55% (6.96% excl. math formulas) | 0.23 s |
| [SEAME dev_man](https://huggingface.co/datasets/AudioLLMs/seame_dev_man) (Singapore/Malaysia fast code-switching, MER) | `中文优先` | 26.24% | 0.26 s |

In 99 everyday dictations on the same Mac, the median wait from stop to inserted
text was about 0.7 seconds for recordings up to 5 seconds and 1.2 to 1.7 seconds
for recordings over 15 seconds. Methods, full breakdowns, and the other models tested are in the
[benchmark](outputs/notype-asr-benchmark.md) and
[ADR-018](docs/decisions/018-r2t2-memory-and-previews.md), both in Chinese.

## Privacy

- Audio is transcribed on your Mac by llama.cpp with Metal, or by the recognizer built into macOS. It is never uploaded.
- NoType has no account, analytics, or telemetry. It connects to Hugging Face to download R2T2. With macOS Speech, macOS may download a language model from Apple.
- R2T2 keeps audio in memory. macOS Speech uses a temporary WAV file, deleted after each attempt.
- A debug log stays on your Mac for up to five days, capped at 2 MiB. It records timings, text lengths, and which app you dictated into. It does not contain what you said. In 0.6.0 it does when you use macOS Speech, so read it before sharing.
- `Insert + Copy`, `Copy Only`, and pasting write to the clipboard, where a clipboard manager may keep a copy.

| Permission | Why it is needed |
| --- | --- |
| Microphone | To record while you dictate |
| Accessibility | For the global shortcut, the field you started in, and text insertion |
| Speech Recognition | Only for the macOS Speech engine; recognition still happens on-device |

## Current release

NoType [`0.6.0`](https://github.com/ycl-2004/NoType/releases/tag/v0.6.0) puts text
in sooner after you stop, splits long recordings at pauses, and has a shorter
menu. See the [release notes](docs/releases/0.6.0.md) and [changelog](CHANGELOG.md).

### Not in 0.6.0 yet

These are on `main` and will be in the next release. Until then, in 0.6.0:

- A new installation always starts in `Auto`.
- `Auto` can finish without any text, mostly with hotwords. Use `中文优先` if that happens.
- A dictation can end with a stray `|` and without its last word.
- A short `谢谢` or `Thank you` at the very end can be removed even when you said it.

The [changelog](CHANGELOG.md#unreleased) has the full list.

| Artifact | Purpose |
| --- | --- |
| `NoType-0.6.0-arm64.zip` | The app (11 MB), without the speech model |
| `NoType-0.6.0-arm64.zip.sha256` | Checksum for verifying the download |

There is no automatic updater. To update, replace the app in `/Applications`; the
speech model is kept. macOS may ask for Microphone and Accessibility again,
because ad-hoc signatures change with every build.

## FAQ

<details>
<summary>Can NoType transcribe Chinese and English in the same sentence?</summary>

Yes. This is what it is built for. `中文优先` suits Chinese sentences
with English terms and made fewer errors in the [tests above](#accuracy-and-speed).
`Auto (中英混说)` detects the language as you speak.

</details>

<details>
<summary>Does NoType work without an internet connection?</summary>

Yes, once the model is downloaded. The first launch needs a connection to fetch
about 1.5 GB from Hugging Face. After that, dictation with R2T2 is fully offline.

</details>

<details>
<summary>Is NoType free? Is it open source?</summary>

It is free to download. The source is public, but no open-source license has been
chosen yet. See [License](#license).

</details>

<details>
<summary>Which apps does it work with?</summary>

Any app with a text field that accepts direct insertion or a normal paste. It
has been used in WeChat, Chrome, and the cmux terminal. If NoType
cannot reach the original field, it copies the text so you can paste it.

</details>

<details>
<summary>Can it transcribe audio files, meetings, or videos?</summary>

No. NoType transcribes what you say into the microphone, for up to five minutes
at a time.

</details>

<details>
<summary>How is it different from the dictation built into macOS?</summary>

NoType detects Chinese and English within one recording, accepts a hotword list,
and inserts text only after you stop, into the field where you started. You can
switch apps while it works. If you dictate in one language, you can still choose
Apple's recognizer under **Advanced → Speech Engine**.

</details>

<details>
<summary>Why does Auto use R2T2 when I selected macOS Speech?</summary>

Apple's recognizer is built for one language at a time and cannot detect which one
is spoken. NoType sends Auto to R2T2 so that mixed speech keeps working.

</details>

<details>
<summary>The speech model failed to prepare. What can I do?</summary>

Open **Advanced → Speech Model** and choose **Try Again**. If it says the files are
incomplete or failed their check, choose **Delete R2T2 Streaming…**, then quit and
reopen NoType to download a fresh copy.

</details>

<details>
<summary>How do I uninstall NoType?</summary>

Choose **Advanced → Delete R2T2 Streaming…** to remove the model, quit NoType, and
move `/Applications/NoType.app` to the Trash. The model is stored in
`~/Documents/huggingface/models/mradermacher/Confucius4-R2T2-GGUF`, and your hotwords in
`~/Library/Application Support/NoType`. To remove the settings as well:

```bash
defaults delete local.yichenlin.noType
```

Language files for macOS Speech belong to macOS and are left alone.

</details>

## Build from source

<details>
<summary>Requirements, tests, and packaging</summary>

You need an Apple Silicon Mac with macOS 15.0 or later and Xcode with Swift 6.1 or
later. Xcode itself is required because the app icon is compiled with `actool`.

```bash
swift test                    # tests that need the real model are skipped
./scripts/build_app.sh        # creates dist/NoType.app
./scripts/build_release.sh    # also creates the ZIP and its checksum
```

Builds are ad-hoc signed by default. To sign with an installed certificate:

```bash
CODESIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./scripts/build_release.sh
```

Notarization is not automated. `./scripts/clean_development.sh` removes build
caches and old ZIPs while keeping `dist/NoType.app` and the speech model.

</details>

## Project layout

- `Sources/Typeless/Coordinator/` — the dictation state machine
- `Sources/Typeless/Transcription/` — both engines, routing, model download, segmenting, and text cleanup
- `Sources/Typeless/Audio/` — microphone capture
- `Sources/Typeless/Accessibility/` — target capture, insertion, and paste
- `Sources/Typeless/Hotkey/` — shortcut recording and monitoring, Esc to cancel
- `Sources/Typeless/App/` — menu bar, voice overlay, and app lifecycle
- `Sources/Typeless/Domain/`, `Permissions/`, `Support/` — shared types, permission checks, and logging
- `Tests/TypelessTests/` — the test suite
- `scripts/` and `Packaging/` — builds, app identity, and version
- `docs/` and `outputs/` — decision records, release notes, known issues, and benchmarks

## Versioning and releases

`Packaging/Info.plist` holds the version and build number. Each release has an
annotated `v<version>` tag, a GitHub Release with the ZIP and its checksum, and
notes in `docs/releases/`.

## Known limitations

- Recognition covers Chinese and English only.
- [Names and technical terms](docs/known-issues.md#5-names-and-technical-terms-are-still-misheard) can be misheard even with hotwords. R2T2 writes `NoType` itself as `no type`.
- Recordings over 24 seconds are transcribed in segments split at pauses. Punctuation at a split is approximate.
- Hotwords apply to R2T2 only.
- The app is not notarized and has no automatic updater.

More detail is in [Known issues](docs/known-issues.md). The reasons behind the
design are in the [decision records](docs/decisions); later ones are in Chinese.

## Credits

NoType runs [Confucius4-R2T2](https://github.com/netease-youdao/Confucius4-R2T2), a
streaming speech model that NetEase Youdao trained from Qwen3-ASR-1.7B, through
[llama.cpp](https://github.com/ggml-org/llama.cpp). It downloads the
[GGUF conversion](https://huggingface.co/mradermacher/Confucius4-R2T2-GGUF)
published by mradermacher, at a pinned revision and checked by SHA-256. The model
weights are under the NetEase Model Use License Agreement.

## License

No open-source license has been selected. Public source availability does not
grant permission to copy, modify, redistribute, rebrand, or sell the project.
