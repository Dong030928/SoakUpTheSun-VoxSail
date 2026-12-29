#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export CLANG_MODULE_CACHE_PATH="$PWD/.cache/clang"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.cache/swift"
mkdir -p .cache/{clang,swift,spm,config,security}
subcommand="$1"
shift
export PATH="$PWD/.cache/rust/prefix/bin:$PATH"
engine="${VOXSAIL_ENGINE:-auto}"
case "$engine" in
    auto) if command -v cargo >/dev/null && command -v rustc >/dev/null; then engine=rust; else engine=swift; fi ;;
    swift|rust) ;;
    *) printf 'VOXSAIL_ENGINE 请用 auto、swift 或 rust。\n' >&2; exit 2 ;;
esac
if [[ "$engine" == rust && ( "$subcommand" == build || "$subcommand" == run || "$subcommand" == test ) ]]; then
    arch="$(uname -m)"
    for item in "$@"; do
        case "$item" in
            *x86_64-apple-macosx*) arch=x86_64 ;;
            *arm64-apple-macosx*) arch=arm64 ;;
        esac
    done
    if [[ "${VOXSAIL_RTC:-1}" == 1 ]]; then
        set -- -Xswiftc -DVOX_RTC "$@"
    fi
    library="$(Scripts/engine.sh "$arch")"
    set -- -Xswiftc -DVOX_ENGINE -Xswiftc -I -Xswiftc "$PWD/RustCore/include" -Xlinker "$library" "$@"
fi
exec /usr/bin/swift "$subcommand" --disable-sandbox --cache-path "$PWD/.cache/spm" --config-path "$PWD/.cache/config" --security-path "$PWD/.cache/security" "$@"
