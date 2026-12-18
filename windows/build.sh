#!/bin/zsh
# Typefly Desk（Windows）：在 Mac 上编译成一个独立的 TypeflyGuide.exe（不用装 .NET），打成 zip
#   ./build.sh   → build/Typefly-Desk-Windows-<版本>.zip
set -e
cd "${0:A:h}"
VERSION=0.10.0
OUT=build
NAME=Typefly-Desk-Windows-$VERSION
PKG=$OUT/$NAME
DOTNET=${DOTNET:-$HOME/.dotnet/dotnet}
rm -rf $PKG
mkdir -p $PKG/files $OUT/obj/guide
$DOTNET publish TypeflyGuide.csproj -c Release -nologo -v q -p:Version=$VERSION -o $OUT/obj/guide
cp $OUT/obj/guide/TypeflyGuide.exe $PKG/files/
# 说话提问：和输入法同一个本机识别（whisper.cpp）。放在 exe 旁边；没装进去时向导会去输入法的文件夹里找
cp asr/typefly_asr.dll asr/typefly_asr_sse.dll asr/WHISPER_LICENSE.txt $PKG/files/
cp installer/install-guide.ps1 installer/uninstall-guide.ps1 $PKG/files/
# 试验（12-17 前）：浏览器扩展（Mac 和 Windows 共用），只在向导自己的测试浏览器配置里加载
mkdir -p $PKG/files/extension && cp ../extension/manifest.json ../extension/sw.js ../extension/page.js $PKG/files/extension/
# 浏览器里显示的名字也叫 Typefly Desk（扩展的编号由 key 决定，不变）
perl -pi -e 's/Typefly 屏幕向导/Typefly Desk/g' $PKG/files/extension/*
cp installer/*.cmd installer/*.txt $PKG/
# Windows 的记事本和 cmd 需要 CRLF 换行；PowerShell 5 和记事本要 BOM 才认 UTF-8
for f in $PKG/*.cmd $PKG/*.txt $PKG/files/*.ps1; do
  perl -pi -e 's/\r?\n/\r\n/' "$f"
done
for f in $PKG/files/*.ps1 $PKG/*.txt; do
  printf '\xEF\xBB\xBF' | cat - "$f" > "$f.tmp" && mv "$f.tmp" "$f"
done
python3 - $OUT $NAME <<'PY'
import os, sys, zipfile
out, name = sys.argv[1:3]
with zipfile.ZipFile(os.path.join(out, name + ".zip"), "w", zipfile.ZIP_DEFLATED) as z:
    for root, _, files in os.walk(os.path.join(out, name)):
        for f in sorted(files):
            full = os.path.join(root, f)
            z.write(full, os.path.relpath(full, out))
PY
echo "built $OUT/$NAME.zip"
