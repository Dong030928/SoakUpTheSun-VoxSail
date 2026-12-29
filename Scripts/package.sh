#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
[[ "$(uname -s)" == Darwin ]] || { printf '请在 macOS 上构建\n' >&2; exit 1; }
target="universal"
. Scripts/signing.sh
voxsail_select_signer
redraw=0
side=0
for arg in "$@"; do
    case "$arg" in
        --native) target="$(uname -m)" ;;
        --universal) target="universal" ;;
        --redraw-icon) redraw=1 ;;
        --alongside) side=1 ;;
        *) echo "支持 --native、--universal、--alongside 和 --redraw-icon" >&2; exit 2 ;;
    esac
done
app="$PWD/dist/声帆.app"
icon="$PWD/Resources/VoxSail.icns"
version="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
archive="$PWD/dist/VoxSail-$version-$target.zip"
plutil -lint Resources/Info.plist
if [[ "$side" -eq 1 ]]; then
    app="$PWD/dist/声帆 $version.app"
fi
if [[ -e "$app" ]]; then
    if [[ -L "$app" || ! -f "$app/Contents/Info.plist" ]] ||
       [[ "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" != net.voxsail.mac ]]; then
        printf '已有同名目录，不覆盖其他软件。请检查 %s\n' "$app" >&2
        exit 2
    fi
    if pgrep -f "^$app/Contents/MacOS/VoxSail( |$)" >/dev/null 2>&1; then
        printf '声帆正在运行，保留现有应用，副本使用版本号 %s。\n' "$version"
        app="$PWD/dist/声帆 $version.app"
        [[ ! -e "$app" ]] || { echo "目标副本已存在，请先退出应用。" >&2; exit 2; }
    fi
fi

mkdir -p dist artifacts "$(dirname "$app")"
work="$(mktemp -d "$PWD/artifacts/release.XXXXXXXX")"
stage="$work/声帆.app"
mkdir -p "$stage/Contents/MacOS" "$stage/Contents/Resources"
Scripts/swift.sh build -c release --product VoxSail
Scripts/swift.sh build -c release --product VoxSailTarget
bin="$(Scripts/swift.sh build -c release --show-bin-path)/VoxSail"
if [[ ! -f "$icon" || "$redraw" -eq 1 ]]; then
    mkdir -p artifacts/icon
    "$bin" --render-ui "$PWD/artifacts/icon" --icon-only
    iconutil -c icns -o "$icon" artifacts/icon/VoxSail.iconset
fi
program="$stage/Contents/MacOS/VoxSail"
testApp="$stage/Contents/Helpers/声帆试验窗.app"
testBin="$testApp/Contents/MacOS/VoxSailTarget"
mkdir -p "$testApp/Contents/MacOS"
install -m 644 Resources/Target.plist "$testApp/Contents/Info.plist"
if [[ "$target" == "universal" ]]; then
    case "$(uname -m)" in
      arm64) other=x86_64; folder=.build/intel ;;
      x86_64) other=arm64; folder=.build/silicon ;;
      *) echo "不支持的 CPU 架构" >&2; exit 1 ;;
    esac
    cross=(--triple "$other-apple-macosx14.0" --scratch-path "$folder")
    Scripts/swift.sh build -c release --product VoxSail "${cross[@]}"
    Scripts/swift.sh build -c release --product VoxSailTarget "${cross[@]}"
    second="$(Scripts/swift.sh build -c release "${cross[@]}" --show-bin-path)/VoxSail"
    xcrun lipo -create "$bin" "$second" -output "$program"
    xcrun lipo -create "$(dirname "$bin")/VoxSailTarget" "$(dirname "$second")/VoxSailTarget" -output "$testBin"
    archs="$(xcrun lipo -archs "$program")"
    [[ "$archs" == "x86_64 arm64" || "$archs" == "arm64 x86_64" ]] || { echo "通用程序缺少架构" >&2; exit 2; }
    chmod 755 "$program"
else
    install -m 755 "$bin" "$program"
    install -m 755 "$(dirname "$bin")/VoxSailTarget" "$testBin"
fi
chmod 755 "$testBin"
voxsail_sign_bundle "$testApp"
codesign --verify --strict "$testApp"
install -m 644 Resources/Info.plist "$stage/Contents/Info.plist"
install -m 644 "$icon" "$stage/Contents/Resources/VoxSail.icns"
install -m 644 Resources/Apache-2.0.txt "$stage/Contents/Resources/Apache-2.0.txt"
if [[ -f Resources/WebRTC-Notices.txt ]]; then
    install -m 644 Resources/WebRTC-Notices.txt "$stage/Contents/Resources/WebRTC-Notices.txt"
fi
voxsail_sign_bundle "$stage"
codesign --verify --deep --strict --verbose=2 "$stage"
if [[ "$voxsail_local" == 1 ]]; then
    voxsail_check_app "$stage"
    echo '✓ 主程序和试验窗的各个架构都绑定到固定签名。'
fi
ditto -c -k --keepParent --norsrc "$stage" "$work/app.zip"
unzip -tq "$work/app.zip"
if [[ -d "$app" ]]; then mv "$app" "$work/previous-bundle"; fi
if ! mv "$stage" "$app"; then
    if [[ -e "$work/previous-bundle" && ! -e "$app" ]]; then mv "$work/previous-bundle" "$app"; fi
    exit 1
fi
mv "$work/app.zip" "$archive"
xcrun lipo -archs "$app/Contents/MacOS/VoxSail"
cd dist
shasum -a 256 "$(basename "$archive")" > "$(basename "$archive").sha256"
shasum -a 256 -c "$(basename "$archive").sha256"
printf 'App %s\nArchive %s\n' "$app" "$archive"
