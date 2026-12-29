#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
version="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
name="VoxSail-$version-universal"
archive="$PWD/dist/$name.zip"
mkdir -p artifacts
work="$(mktemp -d "$PWD/artifacts/image.XXXXXXXX")"
stage="$work/volume"
mkdir -p "$stage"
(
    cd dist
    shasum -a 256 -c "$name.zip.sha256"
)
app="$stage/声帆.app"
finish_staging() {
    if [[ -d "$app" ]]; then mv "$app" "$work/image-bundle"; fi
    if [[ -L "$stage/Applications" ]]; then unlink "$stage/Applications"; fi
}
trap finish_staging EXIT
ditto -x -k "$archive" "$stage"
codesign --verify --deep --strict --verbose=2 "$app"
test "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" = net.voxsail.mac
test "$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")" = "$version"
archs="$(xcrun lipo -archs "$app/Contents/MacOS/VoxSail")"
[[ "$archs" == "x86_64 arm64" || "$archs" == "arm64 x86_64" ]]
ln -s /Applications "$stage/Applications"
cat > "$stage/第一次使用.txt" <<'GUIDE'
声帆 VoxSail    macOS 14 或更高版本

1. 将「声帆」拖入 Applications 文件夹。请从固定的安装位置启动应用。
2. 在「模型与用量」中选择实时对话与任务规划 API，配置并保存密钥。
3. 在「实时对话」中选择共享范围，点击「开始对话」。请避开敏感内容。
4. 首次使用建议选择逐步确认。按 Control + Option + 句号可以随时停止。
5. 镜像不包含模型、登录信息或签名私钥。
   在同一台 Mac 上从源码长期使用时，请用 Scripts/install-local.sh 更新固定位置的应用。

此开发包未经过 Apple 公证。
如果系统无法验证来源，可以选择在本机构建源码。请保持系统安全防护开启。
GUIDE
hdiutil create -volname "声帆 VoxSail" -srcfolder "$stage" -fs HFS+ -format UDZO "$work/$name.dmg"
hdiutil verify "$work/$name.dmg"
mv "$work/$name.dmg" "dist/$name.dmg"
cd dist
shasum -a 256 "$name.dmg" > "$name.dmg.sha256"
shasum -a 256 -c "$name.dmg.sha256"
printf 'Disk image %s\n' "$PWD/$name.dmg"
