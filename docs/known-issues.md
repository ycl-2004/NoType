# Known issues and future directions

Open items are deferred. Each entry records the evidence and limits of the observation.
Resolved items appear at the end.

---

## Open: transcription quality

### 5. Names and technical terms are still misheard

R2T2 reads a user hotword list at the start of each dictation
([ADR-013](decisions/013-r2t2-prompt-and-hotwords.md)). In the 2026-12-12
[four-way comparison](../outputs/notype-asr-benchmark.md), 中文优先 with 14 hotwords
preserved spelling, spaces and case in 6 of 7 occurrences on the five passages below.
Auto with the same list preserved 1 of 7. Both recognised `parser` with the list.
All four settings rendered `NoType` as `no type` and 远场 as 原厂.
Individual terms vary across recordings and lists.

**A higher-precision model is not the fix (measured 2026-11-26).** Five passages read aloud by the
user (8–23 s, Voice Memos, converted to 16 kHz mono), decoded offline through NoType's segment
decoder and post-processor, best of two runs:

| Model | CER (388 chars, punctuation ignored) | Decode time, all 5 |
| --- | --- | --- |
| Q4_K_M (in use) | 4.4% (17) | 6.44 s |
| Q8_0 | 3.9% (15) | 7.83 s |

The two-character gap is noise (Q8 gained on one clip and inserted a word in another), Q8 is about
20% slower and needs about 0.7 GB more memory, so NoType stays on Q4_K_M. Both models made the same
errors, and they are vocabulary errors: Ghostty → ghosty, Claude Code → cloudcall / cloudcode,
parser → parse, NoType → no type, 远场 → 原厂.

Reference texts, kept so the same recordings can judge a vocabulary change:

1. 今天下午三点我们要跟产品团队开会，主要讨论下个月的上线计划，还有用户反馈里提到的几个问题。
2. 我刚刚在 Ghostty 里面用 Claude Code 跑了一下测试，有两个 test 失败了，都是 HTML 解析的问题，你帮我看一下是不是 parser 的 bug。
3. 操作系统这一章主要讲 DMA、中断和虚拟内存，DMA 的作用是让外设直接访问内存，不需要 CPU 一个字节一个字节地搬数据。
4. Can you check whether the API returns a 404 when the token expires, and if so, add a retry with exponential backoff.
5. 我想把 NoType 的识别模型从 Q4 换成 Q8 试试看，因为社区有人测过，Q8 在远场的准确率比 Q4 高不少，而且速度差不多。不过 Q8 的文件大概一点八 GB，内存会多占零点七 GB 左右，所以我想先用几段固定的录音做对比，看看错字率到底差多少，再决定要不要换。如果差别不大，我们就继续用 Q4，省一点内存。

The recordings are the maintainer's voice, so they are kept out of the repository, in
`~/Documents/NoType/benchmark-recordings/` on the development Mac.

**Terms seen in real dictations (2026-12-19).** In three long spoken answers about retrieval systems
(2,842 characters), with none of these terms in the hotword list, 父文档 came out as 副文档 (6 times),
RRF as `rf` (4), BM25 as `bmr五` or `bmr` (3), 长上下文 as 长下文 or 长下上文 (3), 递归 as 底规 and dense as
`stance`. The intended words are inferred from context; no audio was kept. `LLM` is in the list and
was still written `llm` once. The next step is to add the terms as hotwords and see which remain.

**Adding them helps (measured 2026-12-20).** Ten such terms, spoken in 30 sentences by three macOS
voices, came out as listed 40 times out of 60 with the terms added and 21 without. None was inserted
into 24 sentences that lacked them, and 150 mixed public clips kept the same error rate (214 and 216
errors of 2,149). RAG, BM25 and RRF stayed wrong, but these voices do not pronounce them clearly, so
only real speech can judge those three.

**Deferred.** Revisit text replacement only after 3–5 terms repeatedly fail in the same way
despite hotwords. Avoid replacing ordinary words such as `get`, `parse` or 全文. Check any
change against all five recordings.

### 6. No LLM post-processing

Output is cleaned by regular expressions only. There is no punctuation repair, sentence
segmentation, or spoken-to-written conversion.

**Risk.** This is the largest possible quality gain and the largest change in the product's nature:
a remote model breaks the "everything runs locally" property that the README states, and a local
model adds materially to latency and bundle size. Not a change to make casually.

**Apple's on-device model is not good enough (tested 2026-11-26).** The Foundation Models system
model is available on the development Mac and supports Simplified Chinese, so it costs no download
and no NoType memory. On 7 real dictations (20–487 characters), greedy decoding, three prompts:
a plain rule list removed a meaningful opening sentence and changed what 「把它去掉」 referred to; a
"never change meaning" list kept content but left most 然后 and repeats in long dictations; adding
three worked examples improved short inputs only. Every prompt turned 「做做看」 into 「做看」.
Cleanup ran at roughly 60 characters per second (0.7 s for 20 characters, 8 s for 487), on top of
the R2T2 stop latency. Dedicated dictation-cleanup models found at the same time (S1-mini,
Superflow, Rillo, SpeakoFlow Mini) are English-only; Spokenly Cleanup 1 lists Chinese at lower
quality. Cleanup is not being pursued until a Chinese-capable option is cheap in memory and latency.

### 13. R2T2 can return an empty transcript in Auto

**Handled for Auto.** When Auto returns nothing, the same audio is decoded again as 中文优先
([ADR-023](decisions/023-retry-auto-as-chinese-first.md)). All 173 ASCEND clips that came back
empty with 14 hotwords now have text ([results](../outputs/notype-asr-benchmark.md#现在的表现)), and 140
clips of silence and noise still return nothing. The measurements below are of the model itself,
without the retry.

**Still open.** 中文优先 is rarely empty too, or stops mid-sentence, and trying again does not help. Five
public clips where it happened were decoded seven ways on 2026-12-20: with and without hotwords, as
Auto, as English, and with 0.5 s of silence before or after. No way gave the missing words of the
three longer ones; `aishell1/01828` stayed empty in every Chinese setting. In the maintainer's log of 2026-12-17 to 12-19, 5 of about 475
dictations in 中文优先 were empty, and none of the five had speech-level audio.

In the [NoType 0.5.0 benchmark](../outputs/notype-asr-benchmark.md#整段返回空文本),
Auto returned no text on 173 of 441 ASCEND clips with 14 hotwords and 4 of 441 with
an empty list. Both 中文优先 settings returned text for all 441 clips. All four settings
returned text for the five personal recordings.

In the broader 2026-12-19 [six-dataset check](../outputs/notype-asr-benchmark.md#六个公开集)
(1,200 clips, no hotwords), `中文优先` also returned empty transcripts on 3 of 1,000 clips
(`0.3%`, including 6.08 s normal-volume `aishell1/01828`, RMS 0.0577, plus two short SEAME
clips) and stopped mid-sentence on `aishell1/00569` and `aishell1/01741`. A further 14 clips ended
with the model's `|` wait marker, which [ADR-021](decisions/021-finish-the-word-the-model-waits-for.md)
handles. `English` returned text for all 200 `LibriSpeech test-other` clips.
Premature end-of-generation is therefore not strictly confined to `Auto`, though it remains
rare in `中文优先`.

Both independent replays reproduced all 177 empty results. In the instrumented replay,
the [decoder](../Sources/Typeless/Transcription/R2T2TranscriptionEngine.swift)
selected the end token `<|im_end|>` (151645) on its first step, before text cleanup.
In a 2026-12-19 [same-pipeline comparison](../outputs/notype-asr-benchmark.md#qwen3-asr-17b与tea-asr-11同管线对照)
using the identical `llama.cpp` runtime and `Auto` + 14-hotword prompt, base `Qwen3-ASR-1.7B`
returned 0/150 empty results (transcribing both `00208` and `00249`, plus `cv_zh_tw/02171`
without truncation) while R2T2 returned 64/150 empty. This isolates the premature `<|im_end|>`
behaviour to R2T2's streaming post-training rather than `llama.cpp` or the base model (base
`Qwen3-ASR-1.7B` was rejected for hotword-list echoing on quiet segments, greedy repetition
loops). When the final transcript is empty, NoType reports “Nothing to
insert” and leaves the clipboard untouched.

For reproduction, use ASCEND test revision `737e980`. Clip `00208` returned no text only
in Auto with the list, and `00249` returned no text in Auto with or without the list.

### 14. 中文优先 can translate all-English speech

中文优先 tells the model the speech is Chinese. English words inside a Chinese sentence are kept, but a
whole English sentence may come out in Chinese: 30 of 88 LibriSpeech clips without hotwords, 10 of 88
with 22. `English` and `Auto` never did. Use one of them for speech that is all English. The mode a new
installation starts in depends on the Mac's language for this reason
([ADR-024](decisions/024-first-language-follows-the-mac.md)).

---

## Open: session behaviour

### 7. Only the latest dictation can be copied again

- **Copy Last Transcript** copies the latest complete dictation from memory until it is replaced
  or NoType quits. The menu shows no transcript text and offers no older entries.
- In-progress feedback is available through the optional bottom-center voice overlay, with
  a waveform driven by microphone levels, processing status, and configurable result duration.
  R2T2 can also show its newest in-progress text there, but there is no elapsed-time display.

**Direction.** History is an independent feature rather than a defect. R2T2 deliberately keeps live
text out of the focused field; all engines still finalize through the same output pipeline.

---

### 12. Segment cuts cost some punctuation

Recordings over 24 seconds are decoded as independent segments (`AudioChunker`), so a segment
cannot see the text that follows it. In an 86s dictation on 2026-11-26 all three cuts landed
mid-sentence and each produced a full stop plus a stray space. `TranscriptSegmentJoiner` now turns a
closing `。` at a cut into `，` and removes the space; a real sentence end at a cut becomes a comma.
Cuts fall in pauses ([ADR-020](decisions/020-cut-long-recordings-at-pauses.md)), so some of them are
real sentence ends, but most are still commas: of 28 cuts the model closed with `。` in
that measurement, 17 were commas in the reference text.

**Restoring them is not worth it (checked 2026-12-19).** 64 long recordings were joined from natural
conversation, and the 10 s on each side of every cut were decoded again in one piece. Of 72 cuts the
model had closed with `。`, it wrote a sentence end in 30 once it could hear both sides, a comma in
36 and nothing in 6. Getting those 30 back would take a further decode at every cut and add 30
sentence ends to the 156 the 64 texts already have. Long dictations read as one sentence mainly
because the model writes commas inside its segments when the speech itself runs on.

**A different limit is not the fix (measured 2026-12-20).** The same 64 recordings, 63 minutes of natural
conversation, decoded in 中文优先 with each limit:

| Limit | Segments | Error rate | `。` written | Left to decode at stop, mean |
| ---: | ---: | ---: | ---: | ---: |
| 16 s | 316 | 10.15% | 80 | 9.4 s |
| **24 s (in use)** | 216 | 9.62% | 116 | 14.3 s |
| 32 s | 166 | 9.50% | 122 | 18.1 s |
| 40 s | 134 | 9.58% | 137 | 24.3 s |

16 s is worse (95% interval +0.12 to +0.98 points). 32 s and 40 s cannot be told from 24 s, and leave
more to decode after stop.

---

## Open: engineering hygiene

### Resolved on 2026-09-22: logging and streaming input errors

Tests now use process-specific diagnostic logs. Production logs are capped at 2 MiB and scanned
at most hourly unless size pressure requires maintenance. The streaming recorder validates input
format and propagates capture errors on stop. R2T2 streams audio in memory and discards a failed
capture without inserting text. See [ADR-011](decisions/011-r2t2-resource-and-reliability.md).

---

### Resolved on 2026-12-19: a trailing `|`, a lost thank-you and a leading comma

R2T2 ends with `|` when it wants more audio. NoType inserted that character and lost the word the
model was holding back. The cleanup inherited from the Whisper engine also removed a 谢谢 that had
been said. See [ADR-021](decisions/021-finish-the-word-the-model-waits-for.md).

Dropping a filler at the start of a dictation left its comma: "嗯，好的" was inserted as "，好的", in 24
of 783 benchmark decodes. The comma now goes with the filler, and a filler on its own is kept.

### Resolved on 2026-12-20: quiet tails, cold engines and cancelling macOS Speech

- **Quiet speech at the end could be taken for silence (2).** One path trimmed silent tails by a fixed
  level that ordinary speech on the built-in microphone can stay under. Dictation had not used it since
  it began to stream. The trimming is removed, so no path drops recorded audio.
- **Switching to another engine met a cold model (11).** The engine and language the settings need are
  now loaded 1.5 s after they change, not on the next dictation. On the development Mac R2T2 loads in
  1 to 3 s once downloaded. macOS Speech is also prepared for the selected language; it used to be
  prepared for the Mac's own.
- **Esc during a macOS Speech transcription could hang.** The recognizer never returned after being
  cancelled, and NoType ignored its shortcut until it was restarted. Cancelled at 21 moments of a
  10-second recognition, twice, it now returns within 0.7 s each time.
- **The debug log held macOS Speech transcripts.** It now records only their lengths, as for R2T2.

---

## Resolved in the same review

Listed only so the open items above are not read as the complete picture.

| Issue | Resolution |
| --- | --- |
| Every dictation ran all three transcription attempts | Attempts stop as soon as a result is conclusive; measured ~5s → ~1s |
| Model loaded lazily on first dictation (~2s stall) | Loaded in the background at launch, with in-flight de-duplication |
| Recorded WAV files were never deleted | R2T2 streams in memory. macOS Speech WAVs are deleted after use and orphans cleared at launch. |
| `like` / `you know` / `i mean` removed unconditionally | Removed only with a pause on both sides, or trailing for the latter two |
| An empty transcript overwrote the clipboard | Empty transcripts end the session without touching the clipboard |
| Mistriggers and forgotten sessions | Clips under 0.3s skip transcription; recording stops itself after 5 minutes |

---

## Closed by the Qwen3-ASR engine swap

Replacing WhisperKit with the sherpa-onnx Qwen3-ASR 0.6B INT8 offline model deleted the code these
entries described; Qwen3-ASR was later removed in turn (ADR-012). Open items 5 and 12 above keep
their original numbers.

| Issue | Why it is gone |
| --- | --- |
| 1. Decoder prompt written but never reaches the model | Qwen3-ASR takes one decode per clip. `DecodingOptions`, `promptTokens`, and the prompt text are all removed. |
| 3. Repetition detection only sees adjacent single tokens | `repeatedFragmentPenalty`, `selectBestTranscript`, and `canStopAfterAttempt` scored between multiple Whisper attempts. There is now one attempt. |
| 8. `swift test --filter` breaks the build | Caused by the vendored `Vendor/WhisperKit-main/` checkout being pulled into the build graph. That directory is deleted; `swift test --filter` was verified working on 2026-09-09. |
