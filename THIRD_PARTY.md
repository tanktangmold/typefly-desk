# Third-party parts

| Part | Where | License |
|---|---|---|
| [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) 2.0.4 | `mac/Vendor/sherpa-onnx` (downloaded by `fetch-deps.sh`, `c-api.h` included) | Apache-2.0 |
| [ONNX Runtime](https://github.com/microsoft/onnxruntime) | shipped with sherpa-onnx | MIT |
| [Kokoro-82M-v1.1-zh](https://huggingface.co/hexgrad/Kokoro-82M-v1.1-zh) voices | not included; the app downloads them when you ask | Apache-2.0 |
| [Freefall](https://github.com/walidboulanouar/freefall) Guide protocol | optional client in `mac/Sources/FreefallGuide.swift`, notice in `mac/FREEFALL.md` | MIT |

The "Sign in with ChatGPT" connection follows OpenAI's published flow for open-source apps. Typefly Desk is not affiliated with OpenAI, Anthropic or Apple.
