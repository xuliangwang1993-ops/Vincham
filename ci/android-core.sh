#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
ndk=${ANDROID_NDK_HOME:-${ANDROID_HOME:?Set ANDROID_HOME}/ndk/28.2.13676358}
bin=$ndk/toolchains/llvm/prebuilt/linux-x86_64/bin
export CC_aarch64_linux_android=$bin/aarch64-linux-android24-clang
export AR_aarch64_linux_android=$bin/llvm-ar
export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER=$CC_aarch64_linux_android
export CARGO_TARGET_AARCH64_LINUX_ANDROID_RUSTFLAGS='-C link-arg=-Wl,-z,max-page-size=16384'
export CARGO_TARGET_DIR=$PWD/target
test -x "$CC_aarch64_linux_android"
# Restricted build: AEC3's bundled Meson build is host-only. No microphone authorization.
cargo build --locked --release --target aarch64-linux-android --no-default-features -p soundtitle-core
so=target/aarch64-linux-android/release/libsoundtitle_core.so
"$bin/llvm-readelf" -h "$so" | rg 'Machine:.*AArch64'
"$bin/llvm-nm" -D --defined-only "$so" | rg 'frb.*(dispatch|content_hash)'
install -Dm755 "$so" apps/mobile/android/app/src/main/jniLibs/arm64-v8a/libsoundtitle_core.so
