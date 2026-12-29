#!/bin/bash
# Publish only the build signed by this Mac, at one path for all releases.
set -euo pipefail
cd "$(dirname "$0")/.."
. Scripts/signing.sh
voxsail_local_signer
case "${1:-}" in
    '') Scripts/package.sh --universal --alongside ;;
    --from-package) ;;
    *) echo '用法 Scripts/install-local.sh [--from-package]' >&2; exit 2 ;;
esac
version="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
build="$(plutil -extract CFBundleVersion raw Resources/Info.plist)"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$build" =~ ^[0-9]+$ ]]
archive="VoxSail-$version-universal.zip"
(
    cd dist
    shasum -a 256 -c "$archive.sha256"
)
umask 077
apps="${voxsail_install%/*}"
mkdir -p "$apps"
[[ -O "$apps" && ! -L "$apps" && ! -L "$voxsail_install" ]] ||
    { echo '当前用户的应用程序目录或安装位置异常，未安装。' >&2; exit 1; }
work="$(mktemp -d "$apps/.VoxSail.XXXXXXXX")"
stage="$work/声帆.app"
preserve=0
cleanup_voxsail_stage() {
    # Only clean our private staging directory. Keep both copies for
    # recovery if the final, on-disk check is interrupted or unsuccessful.
    if [[ "$preserve" == 0 && "$work" == "$apps"/.VoxSail.???????? ]]; then
        /bin/rm -rf "$work"
    fi
}
trap cleanup_voxsail_stage EXIT
ditto -x -k "dist/$archive" "$work"
[[ -d "$stage" && ! -L "$stage" ]]
voxsail_check_app "$stage"
for component in "$stage" "$stage/$voxsail_helper"; do
    plist="$component/Contents/Info.plist"
    [[ "$(plutil -extract CFBundleShortVersionString raw "$plist")" == "$version" ]]
    [[ "$(plutil -extract CFBundleVersion raw "$plist")" == "$build" ]]
    bin="$(plutil -extract CFBundleExecutable raw "$plist")"
    archs="$(/usr/bin/lipo -archs "$component/Contents/MacOS/$bin")"
    [[ "$archs" == "arm64 x86_64" || "$archs" == "x86_64 arm64" ]]
done

action=new
if [[ -e "$voxsail_install" ]]; then
    [[ -d "$voxsail_install" && -O "$voxsail_install" ]] ||
        { echo '已有同名文件，不覆盖。' >&2; exit 1; }
    voxsail_check_app "$voxsail_install" ||
        { echo '已有应用的签名与本机身份不一致，请保留原文件并核对来源。' >&2; exit 1; }
    prior="$(plutil -extract CFBundleVersion raw "$voxsail_install/Contents/Info.plist")"
    [[ "$prior" =~ ^[0-9]+$ && "$prior" -le "$build" ]] ||
        { echo '已有更新的版本，未覆盖。' >&2; exit 1; }
    if cmp -s "$stage/Contents/MacOS/VoxSail" "$voxsail_install/Contents/MacOS/VoxSail" &&
       cmp -s "$stage/$voxsail_helper/Contents/MacOS/VoxSailTarget" "$voxsail_install/$voxsail_helper/Contents/MacOS/VoxSailTarget"; then
        printf '已安装相同的声帆 %s，未改动。\n' "$version"
        exit 0
    fi
    backups="${voxsail_sign_dir%/*}/Backups"
    mkdir -p "$backups"
    [[ -O "$backups" && ! -L "$backups" ]]
    backup="$backups/声帆-$prior-${work##*.}.zip"
    [[ ! -e "$backup" && ! -L "$backup" ]]
    ditto -c -k --keepParent --norsrc "$voxsail_install" "$backup"
    unzip -tq "$backup"
    printf '原版已备份到 %s\n' "$backup"
    action=swap
fi
preserve=1
# A swap is atomic on a single volume. Never close an active session.
# A new install uses RENAME_EXCL so another file cannot be overwritten.
if ! /usr/bin/swift -module-cache-path "$PWD/.cache/swift" -e '
    import AppKit
    let args = CommandLine.arguments
    let staged = args[1], target = args[2]
    if NSWorkspace.shared.runningApplications.contains(where: { $0.bundleURL?.path == target }) {
        FileHandle.standardError.write(Data("请先正常退出已安装的声帆再更新。不会中断当前会话。\n".utf8))
        exit(1)
    }
    let flag = args[3] == "swap" ? RENAME_SWAP : RENAME_EXCL
    guard renamex_np(staged, target, UInt32(flag)) == 0 else { perror("安装失败"); exit(1) }
' "$stage" "$voxsail_install" "$action"; then
    preserve=0
    exit 1
fi
voxsail_check_app "$voxsail_install"
preserve=0
printf '声帆 %s 已安装并核对签名 %s\n' "$version" "$voxsail_install"
