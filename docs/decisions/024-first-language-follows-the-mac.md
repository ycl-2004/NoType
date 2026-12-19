# ADR-024  没选过语言时，看 Mac 的首选语言

2026-12-20 · 启用

## 决定

没选过语言的安装，Mac 的首选语言是中文就从中文优先开始，否则从 Auto 开始。只看首选语言列表的第一项。选过的语言不变。

规则在 `DictationRecognitionLanguage.initial(preferredLanguages:)`。

## 依据

**中文优先会把整句英文翻译成中文。** 它告诉 R2T2「这是中文」，夹在中文里的英文词照写，整段都是英文时就可能翻译，例如 “Annie's manner was very mysterious” 写成「安妮的 manner 很神秘」。[LibriSpeech test-other](https://huggingface.co/datasets/AudioLLMs/librispeech_test_other) 的 88 段纯英文，1,487 个词，Apple M4，Q4_K_M：

| 模式 | 热词 | 词错误率 | 出现中文的段数 | 空输出 |
| --- | --- | ---: | ---: | ---: |
| 中文优先 | 无 | 30.80% | 30 | 0 |
| 中文优先 | 22 个 | 15.27% | 10 | 0 |
| Auto | 无 | 4.71% | 0 | 1 |
| Auto | 22 个 | 8.00% | 0 | 2 |
| Auto，空输出[重试](023-retry-auto-as-chinese-first.md) | 22 个 | 4.98% | 0 | 0 |
| English | 22 个 | 3.56% | 0 | 0 |

**中英混说则是中文优先更准**：358 段公开混说，无热词，错误率 9.62%，Auto 是 13.21%（[实测](../../outputs/notype-asr-benchmark.md#四种设置)）。

选错的代价不一样：说中文的人用 Auto，多错几个字；说英文的人用中文优先，约三分之一的句子被翻译。所以只有首选语言是中文时才从中文优先开始。

## 影响

- 首选语言是英文、但主要说中文的人会从 Auto 开始，要自己改成中文优先。
- 用中文优先的人说整段英文之前，要切到 English 或 Auto。菜单里这一项写着 “Chinese with English words, not sentences”。
