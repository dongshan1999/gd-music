#!/usr/bin/env bash
# 重建 Android 后台音频插件 AAR（GDMusicBackgroundAudio.aar）
#
# 用法：
#   tools/build_android_plugin_aar.sh
#
# 为什么要这个脚本：插件源码是 android/plugins/GDMusicBackgroundAudio/*.java，
# 但 Godot 导出时打包的是入库的预编译 AAR。改完 Java 必须重跑本脚本，否则
# Java 改动不会进 APK（GDScript 侧调用的方法会静默失效）。
#
# 两个环境依赖：
#   1) compileOnly 需要的 godot-lib.template_debug.aar 不入库。本脚本会从 Gradle
#      的 transform 缓存重新打包一份到 build/libs/debug/；缓存里也没有时需要
#      手动放一份。
#   2) AGP 8.6.1 要求 JDK 17-21。本机默认 JDK 26 会让 jlink 失败，所以优先用
#      Android Studio 自带的 JBR。
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/android/plugins/GDMusicBackgroundAudio/aar-build"
GODOT_LIB="$ROOT_DIR/build/libs/debug/godot-lib.template_debug.aar"
OUTPUT_AAR="$BUILD_DIR/plugin/build/outputs/aar/plugin-release.aar"
TARGET_AAR="$ROOT_DIR/android/plugins/GDMusicBackgroundAudio/GDMusicBackgroundAudio.aar"

if [[ ! -f "$GODOT_LIB" ]]; then
  echo "==> build/libs/debug/godot-lib.template_debug.aar 不存在，尝试从 Gradle 缓存重建"
  GODOT_LIB_SRC="$(find "$HOME/.gradle/caches" -type d -name 'jetified-godot-lib.template_debug' 2>/dev/null | head -n 1)"
  if [[ -z "$GODOT_LIB_SRC" || ! -f "$GODOT_LIB_SRC/jars/classes.jar" ]]; then
    echo "错误：Gradle 缓存里也找不到 godot-lib，请手动放一份到 $GODOT_LIB" >&2
    exit 1
  fi
  TMP_DIR="$(mktemp -d)"
  trap 'rm -rf "$TMP_DIR"' EXIT
  cp -R "$GODOT_LIB_SRC/AndroidManifest.xml" "$GODOT_LIB_SRC/R.txt" \
        "$GODOT_LIB_SRC/res" "$GODOT_LIB_SRC/jni" "$GODOT_LIB_SRC/META-INF" "$TMP_DIR/"
  cp "$GODOT_LIB_SRC/jars/classes.jar" "$TMP_DIR/classes.jar"
  mkdir -p "$(dirname "$GODOT_LIB")"
  ( cd "$TMP_DIR" && zip -qr "$GODOT_LIB" . )
  echo "    已重建 $GODOT_LIB"
fi

if [[ -z "${JAVA_HOME:-}" ]]; then
  for candidate in \
    "/Applications/Android Studio.app/Contents/jbr/Contents/Home" \
    "/Library/Java/JavaVirtualMachines/temurin-17.jdk/Contents/Home" \
    "/Library/Java/JavaVirtualMachines/temurin-21.jdk/Contents/Home"; do
    if [[ -x "$candidate/bin/javac" ]]; then
      export JAVA_HOME="$candidate"
      break
    fi
  done
fi

if [[ -z "${JAVA_HOME:-}" ]]; then
  echo "错误：找不到 JDK 17-21（AGP 8.6.1 不支持更新的 JDK），请设置 JAVA_HOME" >&2
  exit 1
fi

echo "==> JAVA_HOME=$JAVA_HOME"
echo "==> 构建插件 AAR"
( cd "$BUILD_DIR" && ./gradlew --offline --no-daemon :plugin:assembleRelease )

if [[ ! -f "$OUTPUT_AAR" ]]; then
  echo "错误：构建没有产出 $OUTPUT_AAR" >&2
  exit 1
fi

cp "$OUTPUT_AAR" "$TARGET_AAR"
echo "==> 已更新 $TARGET_AAR"
