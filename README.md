# Typefly Desk

**An open-source alternative to Skydive.** More accurate than Freefall in our test: with the same AI model, 7 of 9 desktop tasks done vs 4 of 9 ([benchmark](BENCHMARK.md)). **57 ms** average on the Human Benchmark reaction test ([results](#57-ms-reaction-time-on-your-own-mac)).

**Website: https://tanktangmold.github.io/typefly-desk/**

**Don't know where to click? Can't read the app's language? Tired of doing the same clicks? Say it once. Typefly does it on your computer.**

[中文说明](README.zh.md)

[▶ **Watch the Dou Dizhu endgame · 57 seconds**](https://tanktangmold.github.io/typefly-desk/#doudizhu)

[![Watch the Dou Dizhu endgame · 57 seconds](docs/doudizhu.jpg)](https://tanktangmold.github.io/typefly-desk/#doudizhu)

> "Hey Typefly, turn the volume down a little."
> It opens Control Center at the top right of your screen, moves the slider, and tells you the new level.

Typefly Desk is an open-source helper for macOS and Windows. You talk to it, it looks at your screen, finds the right button, and clicks, types and scrolls for you. On the Mac you can keep using other windows while it works.

<!-- human-benchmark -->
## 57 ms reaction time, on your own Mac

OpenAI's Skydive put real-time computer use in the news. Typefly Desk has an open-source take on the reflex part. An AI writes a rule once, such as "click as soon as it turns green". Your Mac then watches the window 60 times a second and clicks by itself. While a rule runs, no picture leaves the Mac and no tokens are spent.

We tried it on [Human Benchmark](https://humanbenchmark.com), the site people use to compare reaction time and memory:

![Typefly Desk results on eight Human Benchmark tests](docs/human-benchmark.png)

| Test | Typefly Desk (Mac 0.19.25) |
|---|---|
| Reaction Time | **57 ms** average of 5 (the site's median for people is 273 ms) |
| Aim Trainer | **119 ms** per target, 30 targets |
| Typing | **817 WPM**, 498 characters |
| Chimp Test | **41 points**: every round from 4 to 40 numbers, no mistakes |
| Sequence Memory | **14 levels, no mistakes** |
| Visual Memory | **17 levels, all 3 lives left** |
| Verbal Memory | **144 words, all 3 lives left** |
| Number Memory | **22 digits, no mistakes** |

Every look and every click went through Typefly Desk's own MCP server, so an AI app you connect gets the same tools. These scores show how fast it sees and clicks, not how clever the AI model is: we wrote the rules beforehand. [Method and full details](BENCHMARK.md#human-benchmark).

How it compares with Skydive (December 2026):

| | Typefly Desk | OpenAI Skydive |
|---|---|---|
| Price | Free, open source (MIT); you bring your own AI account | [ChatGPT Pro or Business Premium](https://www.macstories.net/news/openais-skydive-redefines-computer-use-again/) |
| Computer | Mac and Windows (`react` rules: Mac only for now) | [Mac; Windows "coming soon"](https://www.macstories.net/news/openais-skydive-redefines-computer-use-again/) |
| AI model | Yours: ChatGPT plan, Claude, any OpenAI-compatible service, or any AI app over MCP | [GPT-6.1 Terra](https://www.macstories.net/news/openais-skydive-redefines-computer-use-again/) |
| What the AI receives | A text list of the window's controls, and a picture of that window when it needs one | [Live video and audio](https://www.macstories.net/news/openais-skydive-redefines-computer-use-again/) |
| Better at | Fixed rules at reflex speed, private and free to run | Deciding what to do in new situations in real time |

Typefly Desk is an independent project and is not affiliated with OpenAI, Freefall or Human Benchmark. The new rules need Mac 0.19.25 or later; the current download has them.
<!-- /human-benchmark -->

## What it solves

| Your problem | What you say |
|---|---|
| You can't find a setting | "Where do I turn off notification previews?" It circles the place, or does it for you |
| The app or site is in a language you can't read | Ask in your own language. It reads the screen and does the task |
| Form filling and clicking | "Change the stock to 20 and save it." You get a list of what changed, before and after |
| A long brief across several pages | "Join the campaign in this announcement." It reads the page to the end, shows you a checklist, then works through it item by item |
| You do the same thing every week | Do it once yourself, save it as a skill, schedule it |

## How it works with you

- **Hands-free (Mac).** Say "Hey Typefly" (Chinese: 呼叫小飞) and the task in one breath. No key, no Return. Interrupt any time: "stop", "no, the other one".
- **Quiet by default (Mac).** During a task there is no step-by-step narration. If you asked by voice and voice replies are enabled, it reads the result summary once. You can see the same summary, with details underneath, in a black result card. A necessary clarification or a visible safety confirmation can still interrupt a run.
- **A large note when it's done (Mac).** When a task ends or needs you, large white text pops up on a see-through dark panel: the task, the result, and what is left for you to do. Click it to go straight to that window. It stays while something is waiting for you, and fades by itself when nothing is. Turn it off in Settings → General.
- **Spoken results on Windows are optional.** In Settings → Voice, enable reading results for tasks you start by voice. One local Windows voice reads only the same status shown on the black result card; details remain on screen. Typed tasks are silent. This does not enable continuous microphone or screen streaming.
- **You see where it clicks.** A small flying cursor and a ripple show each action. Your own mouse pointer stays yours.
- **Long tasks: read first, then act.** Give it a file, an announcement or a web page to follow: it reads everything, splits it into a checklist (where, what, done when), then does one item at a time. It moves back and forth between pages, carries a copied number from one step into a later form, uploads files, and can resume where it stopped.
- **It answers in the language you ask in.** Even when the page is in Japanese or English, ask in Chinese and every answer and spoken reply stays in Chinese. Button names keep their original text so you can find them, but they are not read aloud in a foreign voice. Switch languages yourself and it follows.
- **It does not stop to ask at every step.** It asks when the decision is really yours.
- **It checks its own work** and shows the changes when it's done.
- **Payments and passwords stay with you.** It leaves them to you.

Press Esc at any time to stop.

## Download

From [Releases](https://github.com/tanktangmold/typefly-desk/releases/latest):

- [Windows 0.10.0 stable](https://github.com/tanktangmold/typefly-desk/releases/download/v2026.12.18/Typefly-Desk-Windows-0.10.0.zip)
- [Windows 0.11.0 RC1](https://github.com/tanktangmold/typefly-desk/releases/tag/v0.11.0-windows-rc.1) — Unsigned preview for isolated testing only. Windows installation and desktop behavior are unverified.
- **Mac** (Apple Silicon, macOS 26.4 or later). Download Typefly-Desk-Installer from the latest release. Quit Typefly Desk, unzip and open **Install Typefly Desk** to update in place.

## Give other AI hands (MCP)

Screenshot-based "computer use" sends picture after picture and guesses pixel coordinates. Typefly Desk is also an MCP server: a desktop AI calls `read_window` and gets a numbered text list of the window's buttons, fields and switches (about 0.05–0.6 s per window), then acts by number with `click`, `set_text`, `choose`, `toggle`, `press_key`, `type_text`, `scroll`, `open` or `menu`. It works with the window in the background and returns the new list after each action. `screenshot` is there for canvases and games. For things that move too fast for screenshots (games, reaction and tracking tests), `react` takes a rule, such as "press the arrow key for the side the ring's gap faces" or "click things of this color as soon as they appear", and the Mac watches the window about 60 times a second and reacts by itself (Mac 0.19.23 and later). Since Mac 0.19.24 this on-device watching is part of everyday work too: after every action it sees what changed and when the window is still, follows a control that moved while the AI was thinking, and passes on messages that were only shown for a moment. `react` also takes several `rules` at once ("press Next until it says Done", "press Skip as soon as it shows", "press the button that looks the same"), and `wait` returns as soon as a text shows or the window has changed. New in Mac 0.19.25: the rule `lights` → `repeat` remembers which parts of the window lit up, and in what order, and clicks them back; `click` also takes a point with `at: [x, y]` for canvases; and a control keeps its number for as long as it is on the screen. The pictures used for watching stay on the Mac and cost no tokens. A web page that is completely covered by other windows cannot be watched; leave a corner visible.

Turn it on in **Settings › Connect other AI**, then:

```sh
claude mcp add typefly-desk -- "/Applications/Typefly Desk.app/Contents/MacOS/TypeflyGuide" --mcp            # Claude Code
codex mcp add typefly-desk -- "/Applications/Typefly Desk.app/Contents/MacOS/TypeflyGuide" --mcp             # ChatGPT desktop app and Codex (shared config)
gemini mcp add -s user typefly-desk "/Applications/Typefly Desk.app/Contents/MacOS/TypeflyGuide" --mcp        # Gemini CLI
qwen mcp add typefly-desk "/Applications/Typefly Desk.app/Contents/MacOS/TypeflyGuide" --mcp                  # Qwen Code
```

- **Claude Desktop**, and **DeepSeek** through Cherry Studio or ChatWise (DeepSeek has no official MCP desktop app): add `{"mcpServers": {"typefly-desk": {"command": "/Applications/Typefly Desk.app/Contents/MacOS/TypeflyGuide", "args": ["--mcp"]}}}`.
- **ChatGPT on the web** cannot reach a local server.
- **Windows**: use `"%LOCALAPPDATA%\Programs\Typefly\Guide\TypeflyGuide.exe" --mcp` instead. The Connect other AI page in Settings has a ready-made command for each app with a Copy button.
- **Any other AI**: give it the command above with `--mcp`, or the URL `http://127.0.0.1:47821/mcp` with the header `Authorization: Bearer <token>` shown in Settings.

The `--mcp` command only relays to the running Typefly Desk, so macOS permissions stay with Typefly Desk. It listens on 127.0.0.1 only, refuses requests from web pages, and still never presses payment, delete or send buttons or fills password fields.

## Privacy

- You choose the AI: your ChatGPT plan (official sign-in), a Claude API key, or any OpenAI-compatible service. To act on your screen the model must be able to read images.
- While working it sends a screenshot of the task window and your request straight from your computer to that AI service. There is no server of ours in between.
- Keys are stored in the macOS Keychain, or encrypted for your Windows account.
- Speech is recognized on your computer (macOS on-device recognition; on Windows the same local whisper model as Typefly AI Keyboard). The wake word is off until you turn it on, and nothing is uploaded or saved while it waits for its name.

## Status

| | macOS | Windows |
|---|---|---|
| Latest download | 0.19.27 | 0.10.0 (0.11.0 RC1 as an unsigned preview) |
| This source | 0.19.27 | 0.10.0 |
| Lets Claude / ChatGPT / Gemini work the computer (MCP) | ✓ | ✓ |
| Long tasks: read first, checklist, item by item, resume | ✓ | ✓ |
| Ask by voice (on-device recognition) | ✓ | ✓ |
| Do it for me / show me where / skills / history | ✓ | ✓ |
| Wake word, spoken answers, drawing on the screen | ✓ | not yet |
| Large note on the screen when a task ends or needs you | ✓ | not yet |
| Interface language | 12 languages (English, Simplified and Traditional Chinese, Japanese, Korean, Vietnamese, Thai, Spanish, French, German, Russian, Portuguese); follows your Mac | the same 12, switchable in Settings |

Needs macOS 26.4 or later on Apple silicon, or Windows 11 x64. This is early software: it can misread a screen. Watch it on anything important.

## Build it

**macOS** (Xcode 26.4 or later)

```sh
cd mac
./build.sh --install     # builds, signs and installs to ~/Applications
```

On first start it asks for Screen Recording, Accessibility and, for voice, Microphone access. Sign with your own Apple Development certificate if you have one, so macOS remembers these permissions between builds.

**Windows** (cross-built on a Mac with the .NET SDK)

```sh
cd windows
./build.sh               # writes build/Typefly-Desk-Windows-<version>.zip
```

## Typefly keyboards

- [Typefly AI Keyboard for Mac & Windows](https://github.com/tanktangmold/typefly-keyboard) (free): type in your own language, press one key, and it goes out translated. A separate tool from Typefly Desk: the keyboard handles typing, Desk clicks through apps for you.
- [Typefly AI Keyboard](https://apps.apple.com/app/apple-store/id6838579900?pt=129798777&ct=github-desk&mt=8) for iPhone: type in your own language and send it in theirs.

## License

MIT. Third-party parts are listed in [THIRD_PARTY.md](THIRD_PARTY.md).
