# Third-party parts

| Part | Where | License |
|---|---|---|
| [Freefall](https://github.com/walidboulanouar/freefall) Guide protocol | optional client in `mac/Sources/FreefallGuide.swift`, notice in `mac/FREEFALL.md` | MIT |

The "Sign in with ChatGPT" connection follows OpenAI's published flow for open-source apps. Typefly Desk is not affiliated with OpenAI, Anthropic or Apple.

## whisper.cpp (Windows speech recognition)

`windows/asr/typefly_asr.dll` and `typefly_asr_sse.dll` are built from [whisper.cpp](https://github.com/ggerganov/whisper.cpp) (MIT, © The ggml authors; see `windows/asr/WHISPER_LICENSE.txt`). The model file `ggml-small.bin` (OpenAI Whisper, MIT) is downloaded on first use and is not included.
