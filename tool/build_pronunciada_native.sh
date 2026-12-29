#!/usr/bin/env bash
# 编译 moglearn/pronunciada 的 C API 动态库。
#
# 用法:
#   ./tool/build_pronunciada_native.sh --target android-arm64   # 默认
#   ./tool/build_pronunciada_native.sh --target macos
#
# 产物:
#   android-arm64 -> android/src/main/jniLibs/arm64-v8a/
#                    (libpronunciada-c-api.so + libonnxruntime.so [+ libc++_shared.so if needed])
#   macos         -> build/pronunciada-macos/
#                    (libpronunciada-c-api.dylib + libonnxruntime*.dylib)
set -euo pipefail

REPO_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
PRONUNCIADA_COMMIT="6825999bcb5e98ba801f8f95e4e052b99452a7f8"
ORT_VERSION="1.28.2"
TARGET="android-arm64"
SRC_DIR="${REPO_DIR}/.cache/pronunciada"
ORT_CACHE_DIR="${REPO_DIR}/.cache/onnxruntime"
ANDROID_SDK_DIR="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-/Volumes/DATA/dev/Android/sdk}}"
NDK_DIR="${ANDROID_NDK_HOME:-${ANDROID_SDK_DIR}/ndk/28.2.13676358}"
CMAKE_BIN="${CMAKE_BIN:-}"
NINJA_BIN="${NINJA_BIN:-}"

usage() {
  cat <<'EOF'
用法:
  ./tool/build_pronunciada_native.sh [--target android-arm64|macos]

环境变量（可选）:
  ANDROID_SDK_ROOT / ANDROID_HOME   Android SDK 路径（默认 /Volumes/DATA/dev/Android/sdk）
  ANDROID_NDK_HOME                  Android NDK 路径（默认 <SDK>/ndk/28.2.13676358）
  CMAKE_BIN / NINJA_BIN             指定 cmake / ninja 可执行文件
EOF
}

die() { echo "[build-pronunciada] 错误: $*" >&2; exit 1; }
log() { echo "[build-pronunciada] $*"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --target) [ $# -ge 2 ] || die "--target 需要参数"; TARGET="$2"; shift 2 ;;
    --target=*) TARGET="${1#*=}"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "未知参数: $1" ;;
  esac
done

if [ -z "$CMAKE_BIN" ]; then
  if command -v cmake >/dev/null 2>&1; then
    CMAKE_BIN="$(command -v cmake)"
  elif [ -x "${ANDROID_SDK_DIR}/cmake/3.22.1/bin/cmake" ]; then
    CMAKE_BIN="${ANDROID_SDK_DIR}/cmake/3.22.1/bin/cmake"
  else
    die "未找到 cmake，请安装或设置 CMAKE_BIN"
  fi
fi

if [ -z "$NINJA_BIN" ]; then
  if command -v ninja >/dev/null 2>&1; then
    NINJA_BIN="$(command -v ninja)"
  elif [ -x "${ANDROID_SDK_DIR}/cmake/3.22.1/bin/ninja" ]; then
    NINJA_BIN="${ANDROID_SDK_DIR}/cmake/3.22.1/bin/ninja"
  else
    die "未找到 ninja，请安装或设置 NINJA_BIN"
  fi
fi

ensure_pronunciada_src() {
  if [ ! -d "${SRC_DIR}/.git" ]; then
    log "克隆 pronunciada 到 ${SRC_DIR} ..."
    mkdir -p "$(dirname "$SRC_DIR")"
    git clone --depth 1 https://github.com/moglearn/pronunciada.git "$SRC_DIR"
  fi
  local head
  head="$(git -C "$SRC_DIR" rev-parse HEAD)"
  if [ "$head" != "$PRONUNCIADA_COMMIT" ]; then
    log "切换到锁定提交 ${PRONUNCIADA_COMMIT} ..."
    git -C "$SRC_DIR" fetch --depth 1 origin "$PRONUNCIADA_COMMIT"
    git -C "$SRC_DIR" checkout --detach "$PRONUNCIADA_COMMIT"
  fi
  log "使用 pronunciada @ ${PRONUNCIADA_COMMIT}"
}

download_ort_zip() {
  local archive_name="$1"
  local out_dir="$2"
  local zip_path="${ORT_CACHE_DIR}/${archive_name}.zip"
  local url="https://github.com/csukuangfj/onnxruntime-libs/releases/download/v${ORT_VERSION}/${archive_name}.zip"
  mkdir -p "$ORT_CACHE_DIR"
  if [ ! -f "$zip_path" ]; then
    log "下载 ONNX Runtime: ${url}"
    curl -fL --retry 3 -o "${zip_path}.part" "$url"
    mv "${zip_path}.part" "$zip_path"
  fi
  if [ ! -d "$out_dir" ]; then
    log "解压 ${archive_name}.zip -> ${out_dir}"
    mkdir -p "$out_dir"
    unzip -q -o "$zip_path" -d "$out_dir"
  fi
}

find_ort_root() {
  local base="$1"
  local inc_dir
  inc_dir="$(find "$base" -type d -name include | head -n 1)"
  [ -n "$inc_dir" ] || die "在 ${base} 中未找到 ONNX Runtime include/ 目录"
  dirname "$inc_dir"
}

build_android_arm64() {
  [ -d "$NDK_DIR" ] || die "未找到 Android NDK: ${NDK_DIR}"
  local toolchain="${NDK_DIR}/build/cmake/android.toolchain.cmake"
  [ -f "$toolchain" ] || die "未找到 NDK toolchain: ${toolchain}"

  local ort_base="${ORT_CACHE_DIR}/android-${ORT_VERSION}"
  download_ort_zip "onnxruntime-android-${ORT_VERSION}" "$ort_base"

  local ort_stage="${ORT_CACHE_DIR}/android-arm64-stage-${ORT_VERSION}"
  if [ ! -f "${ort_stage}/lib/libonnxruntime.so" ]; then
    rm -rf "$ort_stage"
    mkdir -p "${ort_stage}/include" "${ort_stage}/lib"
    local ort_so
    ort_so="$(find "$ort_base" -path "*arm64-v8a*" -name "libonnxruntime.so" | head -n 1 || true)"
    if [ -z "$ort_so" ]; then
      ort_so="$(find "$ort_base" -name "libonnxruntime.so" | head -n 1 || true)"
    fi
    [ -n "$ort_so" ] || die "未在 ${ort_base} 中找到 arm64-v8a libonnxruntime.so"
    cp -f "$ort_so" "${ort_stage}/lib/libonnxruntime.so"
    local ort_inc
    ort_inc="$(find "$ort_base" -name "onnxruntime_cxx_api.h" -exec dirname {} \; | head -n 1 || true)"
    [ -n "$ort_inc" ] || die "未在 ${ort_base} 中找到 onnxruntime_cxx_api.h"
    cp -R "${ort_inc}/"* "${ort_stage}/include/"
  fi

  local build_dir="${REPO_DIR}/build/pronunciada-android-arm64"
  local out_dir="${REPO_DIR}/android/src/main/jniLibs/arm64-v8a"
  mkdir -p "$build_dir" "$out_dir"

  log "配置 Android arm64-v8a CMake 构建..."
  "$CMAKE_BIN" -S "${SRC_DIR}/cpp" -B "$build_dir" -G Ninja \
    -DCMAKE_MAKE_PROGRAM="$NINJA_BIN" \
    -DCMAKE_TOOLCHAIN_FILE="$toolchain" \
    -DANDROID_ABI=arm64-v8a \
    -DANDROID_PLATFORM=android-24 \
    -DANDROID_STL=c++_static \
    -DCMAKE_BUILD_TYPE=Release \
    -DBUILD_SHARED_LIBS=ON \
    -DPRONUNCIADA_ENABLE_BINARY=OFF \
    -DPRONUNCIADA_ENABLE_C_API=ON \
    -DPRONUNCIADA_ENABLE_TESTS=OFF \
    -DPRONUNCIADA_ENABLE_WASM=OFF \
    -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=BOTH \
    -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=BOTH \
    -DONNXRUNTIME_DIR="$ort_stage"

  log "编译 pronunciada-c-api (arm64-v8a)..."
  "$CMAKE_BIN" --build "$build_dir" --target pronunciada-c-api --config Release -j "$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"

  local c_api_so
  c_api_so="$(find "$build_dir" -name "libpronunciada-c-api.so" -type f | head -n 1)"
  [ -n "$c_api_so" ] || die "未找到编译产物 libpronunciada-c-api.so"

  cp -f "$c_api_so" "${out_dir}/libpronunciada-c-api.so"
  cp -f "${ort_stage}/lib/libonnxruntime.so" "${out_dir}/libonnxruntime.so"

  local strip_bin
  strip_bin="$(find "${NDK_DIR}/toolchains/llvm/prebuilt" -name "llvm-strip" -type f | head -n 1 || true)"
  if [ -n "$strip_bin" ]; then
    "$strip_bin" --strip-unneeded "${out_dir}/libpronunciada-c-api.so"
  fi

  local readelf
  readelf="$(find "${NDK_DIR}/toolchains/llvm/prebuilt" -name "llvm-readelf" -type f | head -n 1 || true)"
  if [ -n "$readelf" ]; then
    log "检查 DT_NEEDED 依赖..."
    local needed
    needed="$("$readelf" -d "${out_dir}/libpronunciada-c-api.so" "${out_dir}/libonnxruntime.so" | grep NEEDED || true)"
    echo "$needed"
    if echo "$needed" | grep -q "libc++_shared.so"; then
      local cxx_so
      cxx_so="$(find "${NDK_DIR}/toolchains/llvm/prebuilt" -path "*aarch64-linux-android*" -name "libc++_shared.so" | head -n 1)"
      [ -n "$cxx_so" ] || die "依赖 libc++_shared.so 但 NDK 中未找到"
      cp -f "$cxx_so" "${out_dir}/libc++_shared.so"
      log "已复制 libc++_shared.so"
    fi
  fi

  local nm
  nm="$(find "${NDK_DIR}/toolchains/llvm/prebuilt" -name "llvm-nm" -type f | head -n 1 || true)"
  if [ -n "$nm" ]; then
    log "检查导出符号..."
    "$nm" -D --defined-only "${out_dir}/libpronunciada-c-api.so" | grep "Pronunciada" || die "未发现 Pronunciada 导出符号！"
  fi

  log "Android arm64-v8a 构建完成:"
  ls -lh "$out_dir"
}

build_macos() {
  local host_arch
  host_arch="$(uname -m)"
  local ort_name
  if [ "$host_arch" = "arm64" ]; then
    ort_name="onnxruntime-osx-arm64-${ORT_VERSION}"
  else
    ort_name="onnxruntime-osx-x86_64-${ORT_VERSION}"
  fi
  local ort_base="${ORT_CACHE_DIR}/${ort_name}"
  download_ort_zip "$ort_name" "$ort_base"
  local ort_root
  ort_root="$(find_ort_root "$ort_base")"

  local build_dir="${REPO_DIR}/build/pronunciada-macos-build"
  local out_dir="${REPO_DIR}/build/pronunciada-macos"
  mkdir -p "$build_dir" "$out_dir"

  log "配置 macOS (${host_arch}) CMake 构建..."
  "$CMAKE_BIN" -S "${SRC_DIR}/cpp" -B "$build_dir" -G Ninja \
    -DCMAKE_MAKE_PROGRAM="$NINJA_BIN" \
    -DCMAKE_BUILD_TYPE=Release \
    -DBUILD_SHARED_LIBS=ON \
    -DPRONUNCIADA_ENABLE_BINARY=OFF \
    -DPRONUNCIADA_ENABLE_C_API=ON \
    -DPRONUNCIADA_ENABLE_TESTS=OFF \
    -DPRONUNCIADA_ENABLE_WASM=OFF \
    -DONNXRUNTIME_DIR="$ort_root"

  log "编译 pronunciada-c-api (macOS ${host_arch})..."
  "$CMAKE_BIN" --build "$build_dir" --target pronunciada-c-api --config Release -j "$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"

  local c_api_dylib
  c_api_dylib="$(find "$build_dir" -name "libpronunciada-c-api.dylib" -type f | head -n 1)"
  [ -n "$c_api_dylib" ] || die "未找到编译产物 libpronunciada-c-api.dylib"

  cp -f "$c_api_dylib" "${out_dir}/libpronunciada-c-api.dylib"
  cp -a "${ort_root}/lib/"libonnxruntime*.dylib "${out_dir}/"

  install_name_tool -add_rpath "@loader_path" "${out_dir}/libpronunciada-c-api.dylib" 2>/dev/null || true

  log "macOS 构建完成:"
  ls -lh "$out_dir"
}

ensure_pronunciada_src
case "$TARGET" in
  android-arm64) build_android_arm64 ;;
  macos) build_macos ;;
  *) die "不支持的 --target: ${TARGET}（可选: android-arm64 | macos）" ;;
esac
