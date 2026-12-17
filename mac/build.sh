#!/bin/zsh
# 编译 Typefly Desk（会动手的桌面助手小飞）。
# --install：装到 ~/Applications，并在后台打开
set -e
cd "${0:A:h}"
OUT=build
APP="$OUT/Typefly Desk.app"
mkdir -p $OUT
swiftc -O -swift-version 5 -target arm64-apple-macos26.4 -module-name TypeflyGuide \
  -framework AppKit -framework ScreenCaptureKit -framework Vision -framework Carbon -framework Speech -framework AVFoundation \
  -import-objc-header Vendor/sherpa-onnx/c-api.h -L Vendor/sherpa-onnx -lsherpa-onnx-c-api -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
  Sources/*.swift -o $OUT/TypeflyGuide
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/zh-Hans.lproj" "$APP/Contents/Frameworks"
# 自然声音用的库（Vendor/sherpa-onnx，Apache-2.0）
cp Vendor/sherpa-onnx/*.dylib "$APP/Contents/Frameworks/"
cp $OUT/TypeflyGuide "$APP/Contents/MacOS/"
cp Info.plist "$APP/Contents/"
# 中文系统上显示「Typefly Desk」
printf '"CFBundleDisplayName" = "Typefly Desk";\n"CFBundleName" = "Typefly Desk";\n"NSMicrophoneUsageDescription" = "你和小飞说话时用麦克风；打开了「呼叫小飞」，没叫它的时候也在听有没有人叫它。说的话只在这台 Mac 上转成文字，不上传、不保存。";\n"NSDesktopFolderUsageDescription" = "你把这里的文件放进向导、或者在问题里写了它的路径时，向导在这台 Mac 上读出内容做任务（读出的内容会发给你的 AI 服务）；你点了向导建议的命令的「运行」时也会读。";\n"NSDocumentsFolderUsageDescription" = "你存的做法、任务做出来的文件放在这里的「Typefly 做法」「Typefly 成果」文件夹。别的文件只在你放进向导、在问题里写了路径、或者点了向导建议的命令的「运行」时才读，读出的内容会发给你的 AI 服务来做任务。";\n"NSDownloadsFolderUsageDescription" = "要下载东西的任务做完时，把新下载的文件抄一份进成果文件夹（原来的留在这里）。别的文件只在你放进向导、在问题里写了路径、或者点了向导建议的命令的「运行」时才读，读出的内容会发给你的 AI 服务来做任务。";\n' > "$APP/Contents/Resources/zh-Hans.lproj/InfoPlist.strings"
# 英文界面（Localization/en.json：中文原文 → 英文）；别的语言的系统也显示英文
mkdir -p "$APP/Contents/Resources/en.lproj"
python3 - Localization/en.json "$APP/Contents/Resources/en.lproj/Localizable.strings" "$APP/Contents/Resources/zh-Hans.lproj/Localizable.strings" <<'PY'
import json, sys
q = lambda s: '"' + s.replace('\\', '\\\\').replace('"', '\\"').replace('\n', '\\n') + '"'
d = json.load(open(sys.argv[1], encoding="utf-8"))
open(sys.argv[2], "w", encoding="utf-8").write("".join(f"{q(k)} = {q(v)};\n" for k, v in d.items()))
# 中文也要有一份（原文照抄）：没有的话，系统会拿开发语言的英文来顶
open(sys.argv[3], "w", encoding="utf-8").write("".join(f"{q(k)} = {q(k)};\n" for k in d))
PY
plutil -lint -s "$APP/Contents/Resources/en.lproj/Localizable.strings"
# 图标
cp Resources/Assets.car Resources/AppIcon.icns "$APP/Contents/Resources/"
ID=$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/{print $2; exit}')
codesign --force --sign "${ID:--}" --timestamp=none "$APP"/Contents/Frameworks/*.dylib
codesign --force --sign "${ID:--}" --timestamp=none "$APP"
echo "built $APP"
if [[ "$1" == "--install" ]]; then
  LSREG=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
  DEST="$HOME/Applications/Typefly Desk.app"
  pkill -x TypeflyGuide 2>/dev/null || true
  mkdir -p "$HOME/Applications"
  rm -rf "$DEST"
  # 以前叫 Typefly Guide：同一个 App（权限跟着走），旧名字的那份不留
  rm -rf "$HOME/Applications/Typefly Guide.app"
  ditto "$APP" "$DEST"
  # 只让系统认装好的那份（输入法按 bundle ID 找扩展）
  $LSREG -u "${APP:A}" 2>/dev/null || true
  $LSREG -f "$DEST"
  open -g "$DEST" --args --background
  echo "installed $DEST"
fi
