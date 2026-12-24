# Android 构建与 arm64 限定

## 环境

```sh
export ANDROID_HOME=/opt/android-sdk            # 或本机 Android SDK 路径
export ANDROID_SDK_ROOT="$ANDROID_HOME"
export PATH="$HOME/.local/bin:$PATH"            # meson / ninja 包装器（AEC3 host-only 构建需要）
export ANDROID_NDK_HOME="$ANDROID_HOME/ndk/28.2.13676358"
```

若 NDK 缺失：`"$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" "ndk;28.2.13676358"`。`ci/android-core.sh` 在未设 `ANDROID_NDK_HOME` 时默认使用 `$ANDROID_HOME/ndk/28.2.13676358`，并调用 NDK 的 `aarch64-linux-android24-clang`、`llvm-ar`、`llvm-readelf`、`llvm-nm`。

## 为什么只打 arm64-v8a

Rust 核心只交叉编译 `aarch64-linux-android` 一份 `libsoundtitle_core.so`（见 `ci/android-core.sh`）。Flutter 默认 Debug 会同时打包 `arm64-v8a`、`armeabi-v7a`、`x86_64` 三类 Flutter/Dart 库；在 32 位或 x86_64 设备上安装包能装但启动即因缺少对应 ABI 的 Rust 核心库而失败。

因此 `apps/mobile/android/app/build.gradle.kts` 在 `defaultConfig` 中固定 `ndk.abiFilters += listOf("arm64-v8a")`，对 debug 与 release 均生效；`apps/mobile/android/gradle.properties` 设置 `disable-abi-filtering=true`，阻止 Flutter Gradle 插件在配置阶段把 `abiFilters` 覆写为默认三 ABI；`ci/android-core.sh` 同时拒绝 `jniLibs` 下出现非 `arm64-v8a` 目录。CI (`codemagic.yaml` 的 `soundtitle-android`) 另用 `flutter build appbundle --release --target-platform android-arm64` 并断言包内 `base/lib/arm64-v8a/libsoundtitle_core.so`。

## 构建步骤

```sh
cd /srv/parallel/android-package
bash ci/android-core.sh                         # 编译 Rust 核心并安装 arm64-v8a/libsoundtitle_core.so
cd apps/mobile
flutter pub get
flutter build apk --debug                       # 只含 arm64-v8a
flutter build apk --release --target-platform=android-arm64
flutter build appbundle --release --target-platform=android-arm64
```

## 验证 APK 的 ABI 与 Rust 核心

```sh
cd apps/mobile
apk=build/app/outputs/flutter-apk/app-debug.apk
unzip -l "$apk" | rg 'lib/'
# 期望：所有 lib/ 条目都在 lib/arm64-v8a/ 下，且包含
# lib/arm64-v8a/libsoundtitle_core.so、lib/arm64-v8a/libflutter.so、lib/arm64-v8a/libdartjni.so
unzip -Z1 "$apk" | grep -c '^lib/'                     # 条目数
unzip -Z1 "$apk" | grep '^lib/' | grep -v '^lib/arm64-v8a/' || true   # 有输出即混入其他 ABI
unzip -Z1 "$apk" | grep -qx 'lib/arm64-v8a/libsoundtitle_core.so'
```

也可用 `unzip -p "$apk" lib/arm64-v8a/libsoundtitle_core.so | file -` 确认 AArch64 ELF，或用构建机的 `llvm-readelf -h` 校验。

## 静态检查与测试

```sh
cd apps/mobile
flutter analyze
flutter test
cd android && ./gradlew lintDebug               # Android lint；./gradlew 由 Flutter 生成（未入库）
```

仓库根的 `ci/native-probe.sh` 与 `ci/totp-probe.sh` 需要 `ninja`/`meson` 在 `$HOME/.local/bin` 中，并会在临时目录读写测试数据，不影响源码。

## 当前限制

- `apps/mobile/android/app/build.gradle.kts` 的 release 仍用 debug 签名（模板占位），正式上架需配置发布 keystore。
- 本机只做 arm64-v8a 包体静态校验，未在 32 位/x86_64 设备或模拟器上实测启动；限定 ABI 后这两类设备不会收到不兼容的包。
