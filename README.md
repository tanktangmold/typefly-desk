# Typefly Desk

**An open-source alternative to Skydive.** More accurate than Freefall in our test: with the same AI model, 7 of 9 desktop tasks done vs 4 of 9 ([benchmark](BENCHMARK.md)).

**Website: https://tanktangmold.github.io/typefly-desk/**

**Don't know where to click? Can't read the app's language? Tired of doing the same clicks? Say it once. Typefly does it on your computer.**

[中文说明](README.zh.md)

> "Hey Typefly, turn the volume down a little."
> It opens Control Center at the top right of your screen, moves the slider, and tells you the new level.

Typefly Desk is an open-source helper for macOS and Windows. You talk to it, it looks at your screen, finds the right button, and clicks, types and scrolls for you. On the Mac you can keep using other windows while it works.

## What it solves

| Your problem | What you say |
|---|---|
| You can't find a setting | "Where do I turn off notification previews?" It circles the place, or does it for you |
| The app or site is in a language you can't read | Ask in your own language. It reads the screen and does the task |
| Form filling and clicking | "Change the stock to 20 and save it." You get a list of what changed, before and after |
| You do the same thing every week | Do it once yourself, save it as a skill, schedule it |

## How it works with you

- **Hands-free (Mac).** Say "Hey Typefly" (Chinese: 呼叫小飞) and the task in one breath. No key, no Return. Interrupt any time: "stop", "no, the other one".
- **It answers out loud (Mac)** with the voices built into macOS. Pick one per language in Settings, and download the “Premium” ones for the most natural sound.
- **You see where it clicks.** A small flying cursor and a ripple show each action. Your own mouse pointer stays yours.
- **It does not stop to ask at every step.** It asks when the decision is really yours.
- **It checks its own work** and shows the changes when it's done.
- **Payments and passwords stay with you.** It leaves them to you.

Press Esc at any time to stop.

## Give other AI hands (MCP)

Screenshot-based "computer use" sends picture after picture and guesses pixel coordinates. Typefly Desk is also an MCP server: a desktop AI calls `read_window` and gets a numbered text list of the window's buttons, fields and switches (about 0.05–0.6 s per window), then acts by number with `click`, `set_text`, `choose`, `toggle`, `press_key`, `type_text`, `scroll`, `open` or `menu`. It works with the window in the background and returns the new list after each action. `screenshot` is there for canvases and games.

Turn it on in **Settings › Connect other AI**, then:

```sh
claude mcp add typefly-desk -- "/Applications/Typefly Desk.app/Contents/MacOS/TypeflyGuide" --mcp            # Claude Code
codex mcp add typefly-desk -- "/Applications/Typefly Desk.app/Contents/MacOS/TypeflyGuide" --mcp             # ChatGPT desktop app and Codex (shared config)
gemini mcp add -s user typefly-desk "/Applications/Typefly Desk.app/Contents/MacOS/TypeflyGuide" --mcp        # Gemini CLI
qwen mcp add typefly-desk "/Applications/Typefly Desk.app/Contents/MacOS/TypeflyGuide" --mcp                  # Qwen Code
```

- **Claude Desktop**, and **DeepSeek** through Cherry Studio or ChatWise (DeepSeek has no official MCP desktop app): add `{"mcpServers": {"typefly-desk": {"command": "/Applications/Typefly Desk.app/Contents/MacOS/TypeflyGuide", "args": ["--mcp"]}}}`.
- **ChatGPT on the web** cannot reach a local server.
- **Any other AI**: give it the command above with `--mcp`, or the URL `http://127.0.0.1:47821/mcp` with the header `Authorization: Bearer <token>` shown in Settings.

The `--mcp` command only relays to the running Typefly Desk, so macOS permissions stay with Typefly Desk. It listens on 127.0.0.1 only, refuses requests from web pages, and still never presses payment, delete or send buttons or fills password fields.

## Privacy

- You choose the AI: your ChatGPT plan (official sign-in), a Claude API key, or any OpenAI-compatible service. To act on your screen the model must be able to read images.
- While working it sends a screenshot of the task window and your request straight from your computer to that AI service. There is no server of ours in between.
- Keys are stored in the macOS Keychain, or encrypted for your Windows account.
- On the Mac, speech is recognized on the device. The wake word is off until you turn it on, and nothing is uploaded or saved while it waits for its name.

## Status

| | macOS | Windows |
|---|---|---|
| Version | 0.17.0 | 0.8.0 |
| Lets Claude / ChatGPT / Gemini work the computer (MCP) | ✓ | not yet |
| Do it for me / show me where / skills / history | ✓ | ✓ |
| Hands-free conversation, wake word, spoken answers, drawing on the screen | ✓ | not yet |
| Interface language | 12 languages (English, Simplified and Traditional Chinese, Japanese, Korean, Vietnamese, Thai, Spanish, French, German, Russian, Portuguese); follows your Mac | Chinese |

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

## Also on your phone

[Typefly AI Keyboard](https://apps.apple.com/app/apple-store/id6838579900?pt=129798777&ct=github-desk&mt=8) for iPhone: type in your own language and send it in theirs.

## License

MIT. Third-party parts are listed in [THIRD_PARTY.md](THIRD_PARTY.md).
