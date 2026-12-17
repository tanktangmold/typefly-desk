#!/bin/zsh
# Downloads the speech library (sherpa-onnx 2.0.4, macOS arm64) into Vendor/sherpa-onnx and checks it
set -e
cd "${0:A:h}"
NAME=sherpa-onnx-v2.0.4-osx-arm64-shared-lib
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
curl -fL --retry 3 -o "$TMP/lib.tar.bz2" "https://github.com/k2-fsa/sherpa-onnx/releases/download/v2.0.4/$NAME.tar.bz2"
echo "9a4eed2cc5315d1de1edd5bba8c826605f1c2e319410c50c900f1b5df172751c  $TMP/lib.tar.bz2" | shasum -a 256 -c -
tar -xjf "$TMP/lib.tar.bz2" -C "$TMP"
for f in libsherpa-onnx-c-api.dylib libonnxruntime.dylib; do
  cp -L "$(find "$TMP" -name "$f" | head -1)" Vendor/sherpa-onnx/
done
echo "ready"
