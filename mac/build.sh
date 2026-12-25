#!/bin/zsh
# 编译 Typefly Desk（会动手的桌面助手小飞）。
# --install：装到 ~/Applications，并在后台打开
# --cloud-test：非优化测试构建，只打包，不安装或打开
# DEVTEST=1 zsh build.sh：带自测命令的版本（--mode-test、--long-test 等），不要拿去发布
set -e
cd "${0:A:h}"
OUT=build
APP="$OUT/Typefly Desk.app"
mkdir -p $OUT
# 没人用到的代码不进程序
flags=(-O -Xlinker -dead_strip)
if [[ "${1:-}" == "--cloud-test" ]]; then flags=(-Onone -j 4 -D DEVTEST); elif [[ -n "${DEVTEST:-}" ]]; then flags+=(-D DEVTEST); fi
swiftc "${flags[@]}" -swift-version 5 -target arm64-apple-macos26.4 -module-name TypeflyGuide \
  -framework AppKit -framework ScreenCaptureKit -framework Vision -framework Carbon -framework Speech -framework AVFoundation \
  Sources/*.swift -o $OUT/TypeflyGuide
# 函数名表不放进正式版（小 3 MB）；带名字的那份留在 build/，看崩溃报告用
if [[ -z "${DEVTEST:-}${1:#--install}" ]]; then cp $OUT/TypeflyGuide $OUT/TypeflyGuide.symbols; strip -x $OUT/TypeflyGuide; fi
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/zh-Hans.lproj"
cp $OUT/TypeflyGuide "$APP/Contents/MacOS/"
cp Info.plist "$APP/Contents/"
# 中文系统上显示「Typefly Desk」
printf '"CFBundleDisplayName" = "Typefly Desk";\n"CFBundleName" = "Typefly Desk";\n"NSMicrophoneUsageDescription" = "你和小飞说话时用麦克风；打开了「呼叫小飞」，没叫它的时候也在听有没有人叫它。说的话只在这台 Mac 上转成文字，不上传、不保存。";\n"NSDesktopFolderUsageDescription" = "你把这里的文件交给小飞、或者在问题里写了它的路径时，小飞在这台 Mac 上读出内容做任务（读出的内容会发给你的 AI 服务）；你点了小飞建议的命令的「运行」时也会读。";\n"NSDocumentsFolderUsageDescription" = "你存的做法、任务做出来的文件放在这里的「Typefly 做法」「Typefly 成果」文件夹。别的文件只在你交给小飞、在问题里写了路径、或者点了小飞建议的命令的「运行」时才读，读出的内容会发给你的 AI 服务来做任务。";\n"NSDownloadsFolderUsageDescription" = "要下载东西的任务做完时，把新下载的文件抄一份进成果文件夹（原来的留在这里）。别的文件只在你交给小飞、在问题里写了路径、或者点了小飞建议的命令的「运行」时才读，读出的内容会发给你的 AI 服务来做任务。";\n' > "$APP/Contents/Resources/zh-Hans.lproj/InfoPlist.strings"
# 界面语言：Localization/<语言>.json（中文原文 → 译文），<语言>.infoplist.json（权限说明）。没有的语言显示英文
python3 - Localization "$APP/Contents/Resources" <<'PY'
import json, sys, os, glob
q = lambda s: '"' + s.replace('\\', '\\\\').replace('"', '\\"').replace('\n', '\\n') + '"'
src, res = sys.argv[1], sys.argv[2]
def write(folder, name, d):
    os.makedirs(f"{res}/{folder}.lproj", exist_ok=True)
    open(f"{res}/{folder}.lproj/{name}", "w", encoding="utf-8").write("".join(f"{q(k)} = {q(v)};\n" for k, v in d.items()))
en = json.load(open(f"{src}/en.json", encoding="utf-8"))
# 中文也要有一份（原文照抄）：没有的话，系统会拿开发语言的英文来顶
write("zh-Hans", "Localizable.strings", {k: k for k in en})
for f in sorted(glob.glob(f"{src}/*.json")):
    lang = os.path.basename(f)[:-5]
    if lang.endswith(".infoplist"): continue
    d = json.load(open(f, encoding="utf-8"))
    p = f"{src}/{lang}.infoplist.json"
    plist = json.load(open(p, encoding="utf-8")) if os.path.exists(p) else {}
    for folder in [lang] + (["pt"] if lang == "pt-BR" else []):
        write(folder, "Localizable.strings", d)
        if plist: write(folder, "InfoPlist.strings", {"CFBundleDisplayName": "Typefly Desk", "CFBundleName": "Typefly Desk", **plist})
PY
for f in "$APP"/Contents/Resources/*.lproj/*.strings; do plutil -lint -s "$f"; done
# 图标
cp Resources/Assets.car Resources/AppIcon.icns "$APP/Contents/Resources/"
cp -R Resources/PhotoEdit "$APP/Contents/Resources/"
ID=$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/{print $2; exit}')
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
