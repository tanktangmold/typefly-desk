#!/bin/zsh
# 公开发行的 Mac 包：Developer ID 签名 + hardened runtime + Apple 公证 + 钉上公证票据 → build/Typefly-Desk-Installer-<版本>-<构建>.zip
#   ./release_mac.sh            （先 ./build.sh 编好）
# 需要：钥匙串里的「Developer ID Application」证书；notarytool 的钥匙串配置 typefly-notary（用 App Store Connect API 密钥存的）
set -e
cd "${0:A:h}"
SRC="build/Typefly Desk.app"
V=$(plutil -extract CFBundleShortVersionString raw "$SRC/Contents/Info.plist")
ID=$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application: .*XQQX5HZGFX/{print $2; exit}')
[ -n "$ID" ] || { echo "没有 Developer ID Application 证书"; exit 1; }
OUT=build/release; rm -rf $OUT; mkdir -p $OUT
ditto "$SRC" "$OUT/Typefly Desk.app"
codesign --force --options runtime --timestamp --entitlements release.entitlements --sign "$ID" "$OUT/Typefly Desk.app"
(cd $OUT && ditto -c -k --keepParent "Typefly Desk.app" notarize.zip)
xcrun notarytool submit $OUT/notarize.zip --keychain-profile typefly-notary --wait | tail -2
xcrun stapler staple "$OUT/Typefly Desk.app"
spctl --assess --type execute "$OUT/Typefly Desk.app"
(cd $OUT && rm -f notarize.zip && ditto -c -k --keepParent "Typefly Desk.app" ../Typefly-Desk-Mac-$V.zip)
zsh Installer/package.sh "build/Typefly-Desk-Mac-$V.zip" build
echo "发布时只使用 build/Typefly-Desk-Installer-$V-*.zip"
