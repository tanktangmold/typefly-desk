#!/bin/zsh
set -eu
src=${0:A:h}
zip=${1:A}
out=${2:A}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
ditto -x -k "$zip" payload
a="payload/Typefly Desk.app"
spctl -a -t execute "$a"
xcrun stapler validate "$a"
v=$(plutil -extract CFBundleShortVersionString raw "$a/Contents/Info.plist")
b=$(plutil -extract CFBundleVersion raw "$a/Contents/Info.plist")
i="Install Typefly Desk.app"
mkdir -p "$i/Contents/"{MacOS,Resources}
cp "$zip" "$i/Contents/Resources/Desk.zip"
cp "$a/Contents/Resources/AppIcon.icns" "$i/Contents/Resources/"
cat > "$i/Contents/Info.plist" <<PLIST
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.tank.Typefly.DeskInstaller</string>
<key>CFBundleExecutable</key><string>Installer</string>
<key>CFBundleName</key><string>Install Typefly Desk</string>
<key>CFBundleIconFile</key><string>AppIcon.icns</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$v</string>
<key>CFBundleVersion</key><string>$b</string>
<key>LSMinimumSystemVersion</key><string>26.4</string>
</dict></plist>
PLIST
swiftc -O -target arm64-apple-macos26.4 "$src/main.swift" -o "$i/Contents/MacOS/Installer"
codesign --options runtime --timestamp -s "Developer ID Application: TANG JIABING (XQQX5HZGFX)" "$i"
ditto -ck --keepParent "$i" submit.zip
xcrun notarytool submit submit.zip --keychain-profile typefly-notary --wait --output-format json > result.json
cat result.json
[[ $(plutil -extract status raw result.json) == Accepted ]]
xcrun stapler staple "$i"
ditto -ck --sequesterRsrc --keepParent "$i" final.zip
ditto -xk final.zip check
codesign --verify --strict --deep "check/$i"
xcrun stapler validate "check/$i"
spctl -avv "check/$i"
cmp "$zip" "check/$i/Contents/Resources/Desk.zip"
cp final.zip "$out/Typefly-Desk-Installer-$v-$b.zip"
