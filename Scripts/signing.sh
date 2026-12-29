#!/bin/bash
# Source from the release scripts, or run explicitly to provision a local Mac.
# The key never leaves the login keychain after import. The pin is public.
voxsail_label='VoxSail Local Code Signing (net.voxsail.mac)'
voxsail_login="$HOME/Library/Keychains/login.keychain-db"
voxsail_sign_dir="$HOME/Library/Application Support/VoxSail/Signing"
voxsail_pin="$voxsail_sign_dir/identity.pem"
voxsail_install="$HOME/Applications/声帆.app"
voxsail_helper="Contents/Helpers/声帆试验窗.app"

voxsail_sign_error() {
    printf '声帆签名检查未通过。%s\n' "$*" >&2
    return 1
}

voxsail_certificate() {
    /usr/bin/security find-certificate -a -p -c "$voxsail_label" "$voxsail_login"
}

# Select by certificate fingerprint, never by a possibly ambiguous common name.
# A locally issued certificate need not be an Apple-trusted distribution identity.
voxsail_local_signer() {
    [[ -f "$voxsail_pin" && ! -L "$voxsail_pin" && -O "$voxsail_pin" &&
        -d "$voxsail_sign_dir" && ! -L "$voxsail_sign_dir" && -O "$voxsail_sign_dir" ]] ||
        { voxsail_sign_error '本机签名配置缺失或路径异常，已停止。'; return 1; }
    [[ "$(/usr/bin/grep -c 'BEGIN CERTIFICATE' "$voxsail_pin")" == 1 ]] &&
        voxsail_certificate | /usr/bin/cmp -s - "$voxsail_pin" ||
        { voxsail_sign_error '登录钥匙串的声帆证书与首次配置不一致，不会更换身份。'; return 1; }
    /usr/bin/openssl x509 -in "$voxsail_pin" -checkend 0 -noout >/dev/null ||
        { voxsail_sign_error '本机证书已过期或已损坏。'; return 1; }
    voxsail_signer="$(/usr/bin/openssl x509 -in "$voxsail_pin" -outform DER |
        /usr/bin/shasum -a 1 | /usr/bin/awk '{print toupper($1)}')" || return 1
    [[ "$voxsail_signer" =~ ^[0-9A-F]{40}$ ]] &&
        /usr/bin/security find-identity -p codesigning "$voxsail_login" |
        /usr/bin/awk -v h="$voxsail_signer" '$2 == h {seen=1} END {exit !seen}' ||
        { voxsail_sign_error '找不到与固定证书配对的签名密钥，不会改用临时签名。'; return 1; }
    voxsail_local=1
}

voxsail_setup_signing() (
    set -euo pipefail
    umask 077
    if [[ -e "$voxsail_pin" || -L "$voxsail_pin" ]]; then
        voxsail_local_signer
        echo '已核对此前固定的声帆签名身份。没有新建或替换密钥。'
        return
    fi
    [[ ! -L "$voxsail_sign_dir" && ! -L "${voxsail_sign_dir%/*}" && -f "$voxsail_login" ]] ||
        { voxsail_sign_error '请检查声帆数据目录和登录钥匙串。'; return 1; }
    /bin/mkdir -p "$voxsail_sign_dir"
    [[ -O "$voxsail_sign_dir" ]] || { voxsail_sign_error '签名配置目录不属于当前用户。'; return 1; }
    local work cert
    work="$(/usr/bin/mktemp -d "$voxsail_sign_dir/.setup.XXXXXXXX")"
    trap '/bin/rm -f "$work/create" "$work/public.pem"; /bin/rmdir "$work" 2>/dev/null || true' EXIT
    cert="$work/public.pem"
    voxsail_certificate > "$cert"
    if [[ ! -s "$cert" ]]; then
        [[ ! -e "$voxsail_install" ]] ||
            { voxsail_sign_error '已有安装版本，但未能找回原证书。请先核对旧身份。'; return 1; }
        /usr/bin/swiftc -suppress-warnings Scripts/CreateSigningIdentity.swift -o "$work/create"
        "$work/create" --create
        voxsail_certificate > "$cert"
    fi
    [[ "$(/usr/bin/grep -c 'BEGIN CERTIFICATE' "$cert")" == 1 ]] &&
        /usr/bin/openssl x509 -in "$cert" -noout -checkend 0 >/dev/null ||
        { voxsail_sign_error '应当只有一个有效的声帆本机证书。'; return 1; }
    /bin/ln "$cert" "$voxsail_pin"
    voxsail_local_signer
    echo '已固定本机签名。之后直接运行 Scripts/install-local.sh 即可更新。'
)

voxsail_select_signer() {
    voxsail_local=0
    if [[ -e "$voxsail_sign_dir" || -L "$voxsail_sign_dir" ]]; then
        voxsail_local_signer || return 1
        if [[ -n "${VOXSAIL_SIGN_IDENTITY+x}" && "$VOXSAIL_SIGN_IDENTITY" != "$voxsail_signer" ]]; then
            voxsail_sign_error '环境变量与固定签名不符。请先取消 VOXSAIL_SIGN_IDENTITY。'
            return 1
        fi
        echo '使用已固定的本机声帆签名。'
    else
        # Keep a fresh source checkout buildable without provisioning a key.
        # Never let a lost local profile replace an installed persistent build.
        voxsail_signer="${VOXSAIL_SIGN_IDENTITY--}"
        [[ -n "$voxsail_signer" ]] || { voxsail_sign_error '指定的代码签名身份不能为空。'; return 1; }
        if [[ "$voxsail_signer" == - ]]; then
            [[ ! -e "$voxsail_install" ]] ||
                { voxsail_sign_error '检测到已安装的声帆，但固定身份缺失，已拒绝临时签名。'; return 1; }
            echo '未设置长期签名，将生成临时开发包。需要保留权限请先运行 Scripts/signing.sh setup。' >&2
        fi
    fi
}

voxsail_sign_bundle() {
    if [[ "$voxsail_local" == 1 ]]; then
        /usr/bin/codesign --force --sign "$voxsail_signer" --keychain "$voxsail_login" --timestamp=none "$1"
    else
        /usr/bin/codesign --force --sign "$voxsail_signer" --timestamp=none "$1"
    fi
}

voxsail_requirement() {
    /usr/bin/codesign --display --arch "$2" -r- "$1" 2>&1 |
        /usr/bin/sed -n 's/^designated => //p'
}

voxsail_check_component() {
    local component="$1" expected="$2" arch requirement actual executable archs
    actual="$(/usr/bin/plutil -extract CFBundleIdentifier raw "$component/Contents/Info.plist")" || return 1
    [[ "$actual" == "$expected" ]] || { voxsail_sign_error "应用标识异常 $actual"; return 1; }
    executable="$(/usr/bin/plutil -extract CFBundleExecutable raw "$component/Contents/Info.plist")" || return 1
    archs="$(/usr/bin/lipo -archs "$component/Contents/MacOS/$executable")" || return 1
    local hex
    hex="$(printf '%s' "$voxsail_signer" | /usr/bin/tr 'A-F' 'a-f')"
    requirement="identifier \"$expected\" and certificate leaf = H\"$hex\""
    /usr/bin/codesign --verify --strict --all-architectures "-R=$requirement" "$component" || return 1
    for arch in $archs; do
        actual="$(voxsail_requirement "$component" "$arch")" || return 1
        [[ "$actual" == "$requirement" ]] ||
            { voxsail_sign_error "$expected 的 $arch 签名规则发生变化。"; return 1; }
    done
}

voxsail_check_app() {
    /usr/bin/codesign --verify --deep --strict --all-architectures "$1" || return 1
    voxsail_check_component "$1" net.voxsail.mac || return 1
    voxsail_check_component "$1/$voxsail_helper" net.voxsail.mac.trialtarget || return 1
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    set -euo pipefail
    cd "$(dirname "$0")/.."
    case "${1:-status}" in
        setup) voxsail_setup_signing ;;
        status)
            voxsail_local_signer
            /usr/bin/openssl x509 -in "$voxsail_pin" -noout -subject -enddate
            if [[ -e "$voxsail_install" ]]; then
                voxsail_check_app "$voxsail_install"
                printf '已核对安装位置 %s\n' "$voxsail_install"
            fi ;;
        check) voxsail_local_signer; voxsail_check_app "${2:?请传入声帆应用路径}" ;;
        *) echo '用法 Scripts/signing.sh setup | status | check <应用路径>' >&2; exit 2 ;;
    esac
fi
