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
