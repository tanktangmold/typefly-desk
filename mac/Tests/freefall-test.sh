#!/bin/zsh
# Offline synthetic fixtures. From MacIME/Guide:
#   zsh Tests/freefall-test.sh [--quick] [--skip-vision]
#   zsh Tests/freefall-test.sh --baseline /path/to/0.9.19/Sources [--quick]
# --quick omits the uncalled 4,000-line legacy interactive modeTest in a temporary
# copy. The production OCR, coordinate parser, panel and protocol are identical.
set -euo pipefail
cd "${0:A:h}/.."
sources=Sources
flags=()
if [[ ${1:-} == --baseline ]]; then
  sources=${2:?supply the previous Guide/Sources directory}
  flags=(-D TYPEFLY_BASELINE)
  shift 2
fi
[[ -f "$sources/GuideBrain.swift" && -f "$sources/GuideFlow.swift" ]] || { echo "Guide sources not found: $sources" >&2; exit 2; }
out=$(mktemp -d "${TMPDIR:-/tmp}/typefly-guide-tests.XXXXXXXX")
trap 'rm -rf -- "$out"' EXIT
src=("${sources:A}"/*.swift)
if [[ ${1:-} == --quick ]]; then
  shift
  # Keep the source tree untouched and stop if the old test signature ever changes.
  awk '/^    static func modeTest\(window wid:/ { hiding=1; found++; next }
       /^    }$/ && hiding { hiding=0; next }
       !hiding { print }
       END { if (found != 1 || hiding) exit 1 }' "$sources/GuideFlow.swift" > "$out/GuideFlow.swift"
  src=("${(@)src:#*/GuideFlow.swift}" "$out/GuideFlow.swift")
fi
testFile="$PWD/Tests/FreefallTests.swift"
cd "$out"
# Exclude the app's real entry point: no registration, permissions, UI or running helper.
# Keep compile and link separate. Some Swift drivers use different -1.o/-2.o
# names for the same batch when both phases are requested in one invocation.
swiftc -parse-as-library -swift-version 5 -target arm64-apple-macos26.4 -j 4 -enable-batch-mode \
  -module-name TypeflyGuide "${flags[@]}" -c "${(@)src:#*/main.swift}" "$testFile"
swiftc -target arm64-apple-macos26.4 -framework AppKit -framework ScreenCaptureKit \
  -framework Vision -framework Carbon -framework Speech -framework AVFoundation ./*.o -o "$out/check"
"$out/check" "$@"
