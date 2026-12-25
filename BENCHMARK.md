# Benchmark: Typefly Desk vs Freefall (Mac, 2026-12-18)

Same AI model on both sides (Claude Haiku, `claude-haiku-5-5`, the user's own API key). Three desktop tasks, three runs each. A script checked the real result after every run (volume level, text in the document, window title), not what each app said it did.

| Task | Typefly Desk done | Freefall done |
|---|---|---|
| Turn the system volume down a little | 1/3 | 0/3 |
| Type a sentence into a TextEdit document | 3/3 | 3/3 |
| Open the Keyboard page of System Settings | 3/3 | 1/3 |
| **Total** | **7/9** | **4/9** |

Time: on the typing task both took about 5 seconds (median 5.5 s vs 5.2 s). On the Keyboard task Typefly Desk was slower (median 22 s) because it often scrolled the sidebar first; Freefall's one success took 3.7 s. Most of the time on both sides is spent waiting for the AI. Reading a window as a control list takes Typefly Desk 40–100 ms.

Typefly Desk 0.16.4, Freefall 0.3.0, same Mac mini, display 1920×1080. Small sample: treat it as a first look, not a final verdict. Full details (Chinese): [BENCHMARK.zh.md](BENCHMARK.zh.md).

<!-- human-benchmark -->
## Human Benchmark

Date: 2026-12-25. Typefly Desk for Mac 0.19.25 (test build of this source), Mac mini (Apple M6), 1920×1080 at 60 Hz, Google Chrome, [humanbenchmark.com](https://humanbenchmark.com). Not signed in; no score was saved to the site.

![Results](docs/human-benchmark.png)

| Test | Result | Who decided | Who watched and clicked |
|---|---|---|---|
| Reaction Time | 57 ms, average of 5 | Rule written beforehand: click when the panel turns green | Typefly Desk, by itself |
| Aim Trainer | 119 ms per target, 30 targets | Rule: click the target's color | Typefly Desk, by itself |
| Sequence Memory | 14 levels, no mistakes | Rule: `lights` → `repeat` | Typefly Desk, by itself |
| Visual Memory | 17 levels, all 3 lives left | The same rule, unchanged | Typefly Desk, by itself |
| Chimp Test | 41 points in 26 s | A short script: press the numbers in order | Typefly Desk read the numbers and clicked |
| Verbal Memory | 144 words, all 3 lives left | A short script: seen this word before or not | Typefly Desk read the words and clicked |
| Number Memory | 22 digits, no mistakes | A short script: type the number back | Typefly Desk read and typed |
| Typing | 817 WPM, 498 characters | A short script: type the text on the page | Typefly Desk read the text and typed |

How to read this:

- Every look and every action went through Typefly Desk's MCP server (`read_window`, `click`, `type_text`, `react`). Nothing was injected into the page, and no other tool clicked.
- No AI model was asked during the tests. They measure seeing and acting, not reasoning. A person's score includes deciding what to do; here the rule was given in advance.
- Four tests have no natural end while you keep getting them right, so we stopped them ourselves: Sequence and Visual Memory after 100 seconds, Verbal Memory after 60 seconds, Number Memory after about 4 minutes. None of them ended with a mistake.
- One Mac, one browser. The table shows the last run of each test. Sequence and Visual Memory ran on the final code; the other six ran the same afternoon on builds that differ only in the `lights` rule, which they do not use. Other runs on the same day gave 52 to 61 ms for Reaction Time and 119 to 132 ms for Aim Trainer. Builds before the final one made mistakes in Sequence and Visual Memory; 0.19.25 fixes what caused them.

For comparison: when an AI model looks at a picture and decides every step, it is much slower. On Vals AI's [CUA-bench Game](https://vals.ai/benchmarks/cua_bench) (page updated 2026-10-13), the listed models average 14.7 to 70.5 seconds between two actions. That is a different and harder job, playing full commercial games, so the numbers cannot be compared directly. It shows why Typefly Desk lets the Mac handle the fast part and leaves planning to the AI. OpenAI's Skydive is faster than such step-by-step agents ([up to 17× faster than OpenAI's earlier computer use](https://www.macstories.net/news/openais-skydive-redefines-computer-use-again/)); we found no published reaction-time score for it.

The rules, ready to paste into `react`:

```json
{"rules": [{"when": "#4bdb6a", "do": "at 500x330"}, {"when": "/anywhere to start|keep going/", "do": "at 500x330"}]}
{"rules": [{"when": "#95c3e8", "do": "click it"}]}
{"rules": [{"when": "lights", "do": "repeat"}]}
```
<!-- /human-benchmark -->
