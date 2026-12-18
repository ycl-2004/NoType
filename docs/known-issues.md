# Known issues and future directions

Open items are deferred. Each entry records the evidence and limits of the observation.
Resolved items appear at the end.

---

## Open: transcription quality

### 2. Voice-activity detection is only used to trim the tail

The silent-tail case described here is now handled. `TrailingSilenceTrimmer` runs `AudioEnergyVAD`
over the clip and drops everything after the last frame with speech in it, keeping 0.5s
of padding and only acting when at least 1.0s would be removed. Verified on a 34.3s recording
ending in 6s of silence: 5.50s trimmed, 28.8s transcribed, same transcript, and the clip stayed
inside one 30s window instead of spilling into a second. The 30s-window argument was Whisper's;
under R2T2 the saving is simply the decode time the silent tail would have cost. Only R2T2's
non-streaming path trims: a streamed dictation, the normal case, decodes its silent tail.

Three deliberate limits remain:

- **Only the tail.** Trimming the head or the middle risks clipping real speech, and "I spoke and
  nothing happened" is a worse failure than a stray closing phrase.
- **A clip the detector cannot hear is passed through untouched**, not discarded. Quiet speech
  still reaches the model; genuine silence is already handled by the empty-transcript path.
- **The 0.02 energy threshold carried over from WhisperKit's `EnergyVAD` default and is above
  ordinary speech on the built-in microphone.** On 2026-12-14, on a MacBook Pro microphone at input
  volume 30, 3 of 11 dictations (2–6s, 18–52 characters each) had no frame over it. A detector
  that hears only the loudest frames takes the quiet speech after them for silence, so the trimmer
  can cut real speech from a clip that has at least 1s of it after its last loud frame. That has
  not been observed on the non-streaming path; it follows from the rule. Whether the threshold
  treats a noisy room as speech is not measured either. If a user reports a clipped final word
  on this path, this threshold is the first thing to check. Streamed dictation does not trim; there
  the recording itself has to run to the end of the word
  ([ADR-016](decisions/016-keep-recording-after-stop.md)).

**Still uncovered.** Nothing skips transcription outright for a clip with no speech-level audio
anywhere; such a clip is still decoded, and the sign-off hallucination is caught downstream by
post-processing rather than prevented.

**The same detector also picks split points.** `AudioChunker` reuses `AudioEnergyVAD` to find
where to cut a recording over 24s, so the 0.02 threshold above governs both trimming and splitting.
A threshold that treats a noisy room as speech would produce hard cuts at the chunk limit instead of
cuts at pauses — degraded, but not lost audio. A threshold above the speech finds pauses that are
not pauses, and a cut placed in one lands mid-word. That is what happens on the built-in
microphone: in the debug logs of 2026-12-14 and 12-15, 9 of 31 dictations ran over 24s, and of the
11 cuts recoverable from those logs 8 fell on frames more than 10 dB above the room noise, although
every one of those search windows held a pause of at least 0.4s. With almost no frame over the
threshold the whole window counts as one silent run, and its midpoint, 19.2s into the segment, is
where the cut goes. No audio is lost; the words at the cut are decoded in two halves.

**Pauses while streaming are found differently.** `RoomNoiseGate` measures silence against the
recording's own room noise instead of the 0.02 threshold. It decides nothing about what dictation
inserts: decoding at pauses stays off until it has been checked on real dictations
([ADR-015](decisions/015-decode-at-pauses.md)). Every streamed dictation logs what that check
needs: `R2T2: levels` gives the spread of frame levels, the share of frames over 0.02, and the
loudest frame in the first and last 0.3s, where the shortcut's key clicks land. `R2T2: envelope`
gives the level of every frame, `R2T2: progress` how much text there was at each point of the
recording, and `R2T2: stop` gives `quiet=`, the silence believed to precede stop, or `n/a` when
silence could not be told from speech. Trimming and splitting do not use the gate.

### 4. A transcript consisting only of a hallucination is still inserted

`removeTrailingHallucinatedClosers(from:)` intentionally refuses to strip a closer when nothing
would remain (`guard prefix.isEmpty == false`). Observed on 2026-08-15:

```
selected best transcript from 1 attempts using forcedChinese; raw="谢谢大家"
```

Deleting it would produce an empty transcript. That path is now safe — an empty transcript no
longer touches the clipboard — so the guard could be revisited, but the interaction between the two
behaviours needs to be thought through rather than flipped.

**The same rule also removes a thank-you that was said.** It looks only at the text, so a dictation
of "好的，谢谢。" is inserted as "好的". On 2026-12-17 a 1.3s dictation into WeChat decoded to 6
characters and 2 were inserted; that fits this rule, but the log holds no text to confirm it.

**Direction.** Treat a transcript that is *entirely* a known hallucination as "no speech detected"
and report it as such, instead of inserting the phrase.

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

**Deferred as of 2026-12-12.** Everyday dictation remains acceptable to the maintainer.
Keep the current settings and behaviour. The offline results below measure two ASCEND
speakers and do not establish how often this happens during live dictation.

In the [NoType 0.5.0 benchmark](../outputs/notype-asr-benchmark.md#整段返回空文本),
Auto returned no text on 173 of 441 ASCEND clips with 14 hotwords and 4 of 441 with
an empty list. Both 中文优先 settings returned text for all 441 clips. All four settings
returned text for the five personal recordings.

Both independent replays reproduced all 177 empty results. In the instrumented replay,
the [decoder](../Sources/Typeless/Transcription/R2T2TranscriptionEngine.swift#L420)
selected the end token `<|im_end|>` (151645) on its first step, before text cleanup.
Why generation stops immediately remains unknown. When the final transcript is empty,
NoType reports “Nothing to insert” and leaves the clipboard untouched.

For reproduction, use ASCEND test revision `737e980`. Clip `00208` returned no text only
in Auto with the list, and `00249` returned no text in Auto with or without the list.

---

## Open: session behaviour

### 7. No history

- Only `lastTranscriptPreview` survives, truncated to 120 characters. A transcript that is inserted
  into the wrong place or overwritten cannot be recovered.
- In-progress feedback is available through the optional bottom-center voice overlay, with
  a waveform driven by microphone levels, processing status, and configurable result duration.
  R2T2 can also show its newest in-progress text there, but there is no elapsed-time display.
- A session can be abandoned with Esc while recording or transcribing. R2T2 stops at its next
  cancellation check. Whether macOS Speech stops early has not been checked; if it finishes its
  decode, the result is discarded, and the next dictation can start once that decode returns.

**Direction.** History is an independent feature rather than a defect. R2T2 deliberately keeps live
text out of the focused field; all engines still finalize through the same output pipeline.

---

### 11. The local model is not prewarmed when it is only reached through `Auto`

`RoutingTranscriptionEngine.prewarm()` warms the engine the *current* settings resolve to. With
`Engine: macOS Speech` and a single-language recognition mode selected at launch, that is the Apple
engine — but `Auto (中英混说)` overrides the preference and always routes to R2T2, so switching
to `Auto` after launch meets a cold model.

Observed on 2026-09-08 with exactly that configuration, on the Whisper engine this issue was first
found against:

```
02:26:24 Routing.prewarm: preparing macOS on-device speech
02:30:25 Routing: Auto mixed ... resolved to bundled Whisper model
02:30:25 WhisperKit: loading validated local model ...
02:30:27 WhisperKit: pipeline loaded successfully
```

Two seconds there, paid once per launch, by a user whose preference says they want the fast engine.
The lazy load is deliberate — the comment on `prewarm()` says a user who stays on macOS Speech
should never pay for a large local model — but it did not anticipate "prefers macOS Speech *and*
uses Auto", which is a normal combination rather than an edge case.

**Not yet measured under R2T2.** The cold path is a model load of unmeasured length, or a roughly
1.5 GB download if the model is not installed. What that costs on the first `Auto` dictation needs
measuring on the device before this is prioritised.

**Direction.** Warm the local model in the background as well whenever it is reachable from `Auto`,
accepting a second model resident in memory. Alternatively warm it lazily on the first switch to
`Auto` rather than on the first dictation after it.

---

### 12. Segment cuts cost some punctuation

Recordings over 24 seconds are decoded as independent segments (`AudioChunker`), so a segment
cannot see the text that follows it. In an 86s dictation on 2026-11-26 all three cuts landed
mid-sentence and each produced a full stop plus a stray space. `TranscriptSegmentJoiner` now turns a
closing `。` at a cut into `，` and removes the space; a real sentence end at a cut becomes a comma.
The 24s limit was measured on Qwen3-ASR 0.6B (ADR-008) and has not been measured on R2T2; a longer
limit would mean fewer cuts.

---

## Open: engineering hygiene

### Resolved on 2026-09-22: logging and streaming input errors

Tests now use process-specific diagnostic logs. Production logs are capped at 2 MiB and scanned
at most hourly unless size pressure requires maintenance. The streaming recorder validates input
format and propagates capture/write errors on stop, deleting incomplete audio and preventing its
insertion. See [ADR-011](decisions/011-r2t2-resource-and-reliability.md).

---

## Resolved in the same review

Listed only so the open items above are not read as the complete picture.

| Issue | Resolution |
| --- | --- |
| Every dictation ran all three transcription attempts | Attempts stop as soon as a result is conclusive; measured ~5s → ~1s |
| Model loaded lazily on first dictation (~2s stall) | Loaded in the background at launch, with in-flight de-duplication |
| Recorded WAV files were never deleted | Written to a dedicated subdirectory, deleted after use, orphans cleared at launch |
| `like` / `you know` / `i mean` removed unconditionally | Removed only with a pause on both sides, or trailing for the latter two |
| Subtitle sign-off hallucinations survived filtering | Leading-separator requirement dropped and phrase variants covered |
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
