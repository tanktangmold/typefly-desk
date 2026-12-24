#!/bin/zsh
# Cross-build Windows x64. The reviewed NSIS source is kept in private release storage.
set -euo pipefail
cd "${0:A:h}"
: "${TYPEFLY_NSI:?Set TYPEFLY_NSI to the approved native installer source}"
nsi=${TYPEFLY_NSI:A}
[[ $(shasum -a 256 "$nsi" | cut -d' ' -f1) == c31a6c3588747a63780ba5b53ffa103122a1ff4bb72330df93b542798e719663 ]] || { echo 'Unexpected native installer source' >&2; exit 1; }
version=$(sed -n 's@.*<Version>\([^<]*\)</Version>.*@\1@p' TypeflyGuide.csproj)
[[ -n "$version" ]] && grep -Fq "const string Version = \"$version\";" Program.cs || { echo 'Version mismatch' >&2; exit 1; }
base="Typefly-Desk-Windows-$version"
mkdir -p build
out=$(mktemp -d "$PWD/build/rc.XXXXXXXX")
mkdir -p "$out/payload/extension"
"${DOTNET:-$HOME/.dotnet/dotnet}" publish TypeflyGuide.csproj -c Release -o "$out/publish"
cp "$out/publish/TypeflyGuide.exe" asr/typefly_asr{,_sse}.dll asr/WHISPER_LICENSE.txt "$out/payload/"
cp ../extension/{manifest.json,sw.js,page.js} "$out/payload/extension/"
cd "$out"
makensis -NOCONFIG -INPUTCHARSET UTF8 -V3 -WX "-DAPP_VERSION=$version" "-DPAYLOAD_DIR=$out/payload" "-DOUTPUT_FILE=$out/$base-Setup.exe" "$nsi"
zip -q -0 "$base-RC.zip" "$base-Setup.exe"
unzip -t "$base-RC.zip"
shasum -a 256 "$out/$base-RC.zip"
