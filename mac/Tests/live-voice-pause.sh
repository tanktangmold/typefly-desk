#!/bin/zsh
# Standalone (already authorized) macOS cloud diagnostic with non-sensitive synthetic PCM.
# No production app registration; no commands or models are invoked.
set -euo pipefail
cd "${0:A:h}/.."
out=$(mktemp -d "${TMPDIR:-/tmp}/typefly-speech.XXXXXXXX")
src=("$PWD"/Sources/*.swift)
test="$PWD/Tests/LiveVoicePauseProbe.swift"
cd "$out"
src=("${(@)src:#*/main.swift}")
swiftc -parse-as-library -swift-version 5 -target arm64-apple-macos26.4 -j 4 -enable-batch-mode -module-name TypeflyGuide -c "${src[@]}" "$test"
swiftc -target arm64-apple-macos26.4 -framework AppKit -framework ScreenCaptureKit -framework Vision -framework Carbon -framework Speech -framework AVFoundation ./*.o -o "$out/check"
"$out/check" -AppleLanguages '(en-US)'
