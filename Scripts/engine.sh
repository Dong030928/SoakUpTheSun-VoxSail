#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$PWD/.cache/rust/prefix/bin:$PATH"
export CARGO_TARGET_DIR="${VOXSAIL_RUST_TARGET:-$PWD/.cache/engine}"
export CARGO_HOME="${VOXSAIL_CARGO_HOME:-$PWD/.cache/cargo}"
export MACOSX_DEPLOYMENT_TARGET=14.0
case "${1:-$(uname -m)}" in
    arm64|aarch64) triple="aarch64-apple-darwin" ;;
    x86_64) triple="x86_64-apple-darwin" ;;
    *) echo "未知的 Mac 架构" >&2; exit 2 ;;
esac
if [[ ! -d "$(rustc --target "$triple" --print target-libdir)" ]]; then
    printf '缺少 Rust 标准库。请先执行 rustup target add %s。也可设置 VOXSAIL_ENGINE=swift 构建纯 Swift 版本。\n' "$triple" >&2
    exit 2
fi
options=(--manifest-path RustCore/Cargo.toml --locked --target "$triple")
features=()
if [[ "${VOXSAIL_RTC:-1}" == 1 ]]; then
    # The image-only crate still builds with its original Rust toolchain.
    # The locked RTC dependency graph has a higher compiler requirement.
    if ! rustc --version | awk -F'[ .]' '$1=="rustc" && ($2>1 || ($2==1 && $3>=95)) {ok=1} END {exit !ok}'; then
        printf '当前版本的原生通话依赖需要 Rust 1.95 或更高版本。可设置 VOXSAIL_RTC=0 使用兼容通道。\n' >&2
        exit 2
    fi
    features=(--features rtc)
    # Use the exact locked sources. Fetch only missing dependencies on a
    # fresh checkout; the compiler and build scripts run offline afterwards.
    if ! cargo fetch --offline "${options[@]}" >/dev/null 2>&1; then
        cargo fetch "${options[@]}"
    fi
fi
cargo build --quiet --release --offline "${options[@]}" ${features[@]+"${features[@]}"}
source_lib="$CARGO_TARGET_DIR/$triple/release/libvoxsail_engine.a"
# SwiftPM cannot infer dependencies from a bare linker argument. Make its path
# change when a new Rust archive is built, even when Swift sources are unchanged.
fingerprint="$(shasum -a 256 "$source_lib" | cut -c1-24)"
stable="$(dirname "$source_lib")/voxsail-$fingerprint.a"
if [[ ! -e "$stable" ]]; then
    ln "$source_lib" "$stable" 2>/dev/null || cp "$source_lib" "$stable"
fi
printf '%s\n' "$stable"
