#!/usr/bin/env bash
# 编译 moglearn/pronunciada 官方 release 的 C API 动态库 / XCFramework。
#
# 用法:
#   ./tool/build_pronunciada_native.sh --target android-arm64
#   ./tool/build_pronunciada_native.sh --target ios
#   ./tool/build_pronunciada_native.sh --target macos
#   ./tool/build_pronunciada_native.sh --target all
#
# 产物:
#   android-arm64 -> android/src/main/jniLibs/arm64-v8a/
#                    (libpronunciada-c-api.so + libonnxruntime.so)
#   ios           -> ios/Frameworks/
#                    (PronunciadaCApi.xcframework + onnxruntime.xcframework)
#   macos         -> macos/Frameworks/
#                    (PronunciadaCApi.xcframework + onnxruntime.xcframework)
#                    + build/pronunciada-macos/ (host dylibs for quick CLI/test use)
set -euo pipefail

REPO_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
PRONUNCIADA_VERSION="2.0.0"
PRONUNCIADA_TAG="v${PRONUNCIADA_VERSION}"
ORT_VERSION="1.28.2"
TARGET="all"
SRC_DIR="${REPO_DIR}/.cache/pronunciada-${PRONUNCIADA_VERSION}"
ORT_CACHE_DIR="${REPO_DIR}/.cache/onnxruntime"
ANDROID_SDK_DIR="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-/Volumes/DATA/dev/Android/sdk}}"
NDK_DIR="${ANDROID_NDK_HOME:-${ANDROID_SDK_DIR}/ndk/28.2.13676358}"
IOS_MIN_VERSION="15.0"
MACOS_MIN_VERSION="12.0"
CMAKE_BIN="${CMAKE_BIN:-}"
NINJA_BIN="${NINJA_BIN:-}"

usage() {
  cat <<'EOF'
用法:
  ./tool/build_pronunciada_native.sh [--target android-arm64|ios|macos|all]

上游版本:
  moglearn/pronunciada 官方 release tag v2.0.0
  ONNX Runtime prebuilt v1.28.2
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
  if [ -f "${SRC_DIR}/cpp/CMakeLists.txt" ]; then
    log "使用已缓存的 pronunciada release ${PRONUNCIADA_TAG}: ${SRC_DIR}"
    return
  fi
  mkdir -p "${REPO_DIR}/.cache"
  local archive="${REPO_DIR}/.cache/pronunciada-${PRONUNCIADA_TAG}.tar.gz"
  local url="https://github.com/moglearn/pronunciada/archive/refs/tags/${PRONUNCIADA_TAG}.tar.gz"
  if [ ! -f "$archive" ]; then
    log "下载 pronunciada 官方 release 源码包: ${url}"
    curl -fL --retry 3 -o "${archive}.part" "$url"
    mv "${archive}.part" "$archive"
  fi
  log "解压 ${archive} -> ${SRC_DIR}"
  rm -rf "$SRC_DIR"
  mkdir -p "$SRC_DIR"
  tar -xzf "$archive" --strip-components=1 -C "$SRC_DIR"
  [ -f "${SRC_DIR}/cpp/CMakeLists.txt" ] || die "解压后的源码包缺少 cpp/CMakeLists.txt"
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

write_info_plist() {
  local plist_path="$1"
  local name="$2"
  local bundle_id="$3"
  local min_os="$4"
  local platform_name="$5"
  cat > "$plist_path" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleExecutable</key>
  <string>${name}</string>
  <key>CFBundleIdentifier</key>
  <string>${bundle_id}</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>${name}</string>
  <key>CFBundlePackageType</key>
  <string>FMWK</string>
  <key>CFBundleShortVersionString</key>
  <string>${PRONUNCIADA_VERSION}</string>
  <key>CFBundleVersion</key>
  <string>${PRONUNCIADA_VERSION}</string>
  <key>MinimumOSVersion</key>
  <string>${min_os}</string>
  <key>CFBundleSupportedPlatforms</key>
  <array>
    <string>${platform_name}</string>
  </array>
</dict>
</plist>
EOF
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
    local needed
    needed="$("$readelf" -d "${out_dir}/libpronunciada-c-api.so" "${out_dir}/libonnxruntime.so" | grep NEEDED || true)"
    echo "$needed"
    if echo "$needed" | grep -q "libc++_shared.so"; then
      local cxx_so
      cxx_so="$(find "${NDK_DIR}/toolchains/llvm/prebuilt" -path "*aarch64-linux-android*" -name "libc++_shared.so" | head -n 1)"
      [ -n "$cxx_so" ] || die "依赖 libc++_shared.so 但 NDK 中未找到"
      cp -f "$cxx_so" "${out_dir}/libc++_shared.so"
    fi
  fi

  log "Android arm64-v8a 构建完成:"
  ls -lh "$out_dir"
}

build_ios_slice() {
  local sysroot="$1"        # iphoneos | iphonesimulator
  local archs="$2"          # arm64 | "arm64;x86_64"
  local ort_fw="$3"         # path to onnxruntime.framework
  local platform_name="$4"  # iPhoneOS | iPhoneSimulator
  local fw_out="$5"         # output PronunciadaCApi.framework dir

  local stage="${REPO_DIR}/.cache/ort-ios-${sysroot}-stage"
  rm -rf "$stage"
  mkdir -p "${stage}/include" "${stage}/lib"
  cp -R "${ort_fw}/Headers/"* "${stage}/include/"
  cp -f "${ort_fw}/onnxruntime" "${stage}/lib/libonnxruntime.dylib"

  local ort_install_name
  ort_install_name="$(otool -D "${ort_fw}/onnxruntime" | sed -n '2p' | tr -d '[:space:]')"
  [ -n "$ort_install_name" ] || ort_install_name="@rpath/onnxruntime.framework/onnxruntime"

  local build_dir="${REPO_DIR}/build/pronunciada-ios-${sysroot}"
  rm -rf "$build_dir"
  mkdir -p "$build_dir"

  log "配置 iOS (${sysroot}, archs=${archs}) CMake 构建..."
  "$CMAKE_BIN" -S "${SRC_DIR}/cpp" -B "$build_dir" -G Ninja \
    -DCMAKE_MAKE_PROGRAM="$NINJA_BIN" \
    -DCMAKE_SYSTEM_NAME=iOS \
    -DCMAKE_OSX_SYSROOT="$sysroot" \
    -DCMAKE_OSX_ARCHITECTURES="$archs" \
    -DCMAKE_OSX_DEPLOYMENT_TARGET="$IOS_MIN_VERSION" \
    -DCMAKE_BUILD_TYPE=Release \
    -DBUILD_SHARED_LIBS=ON \
    -DPRONUNCIADA_ENABLE_BINARY=OFF \
    -DPRONUNCIADA_ENABLE_C_API=ON \
    -DPRONUNCIADA_ENABLE_TESTS=OFF \
    -DPRONUNCIADA_ENABLE_WASM=OFF \
    -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=BOTH \
    -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=BOTH \
    -DONNXRUNTIME_DIR="$stage"

  log "编译 pronunciada-c-api (iOS ${sysroot})..."
  "$CMAKE_BIN" --build "$build_dir" --target pronunciada-c-api --config Release -j "$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"

  local dylib
  dylib="$(find "$build_dir" -name "libpronunciada-c-api.dylib" -type f | head -n 1)"
  [ -n "$dylib" ] || die "未找到 iOS ${sysroot} 编译产物 libpronunciada-c-api.dylib"

  rm -rf "$fw_out"
  mkdir -p "${fw_out}/Headers"
  cp -f "$dylib" "${fw_out}/PronunciadaCApi"
  cp -f "${SRC_DIR}/cpp/pronunciada/c-api/c-api.h" "${fw_out}/Headers/c-api.h"
  write_info_plist \
    "${fw_out}/Info.plist" \
    "PronunciadaCApi" \
    "com.pronunciada.PronunciadaCApi" \
    "$IOS_MIN_VERSION" \
    "$platform_name"

  # 修正 install_name 与 ORT 依赖为干净的 @rpath
  install_name_tool -id "@rpath/PronunciadaCApi.framework/PronunciadaCApi" "${fw_out}/PronunciadaCApi"
  local old_ort
  old_ort="$(otool -L "${fw_out}/PronunciadaCApi" | awk '/onnxruntime/ {print $1; exit}')"
  if [ -n "$old_ort" ] && [ "$old_ort" != "$ort_install_name" ]; then
    install_name_tool -change "$old_ort" "$ort_install_name" "${fw_out}/PronunciadaCApi"
  fi
  # 移除构建期硬编码 rpath（如 /Volumes/...）
  while read -r rpath; do
    [ -n "$rpath" ] && install_name_tool -delete_rpath "$rpath" "${fw_out}/PronunciadaCApi" 2>/dev/null || true
  done < <(otool -l "${fw_out}/PronunciadaCApi" | awk '/LC_RPATH/{flag=1; next} flag && /path /{print $2; flag=0}')
  install_name_tool -add_rpath "@loader_path/Frameworks" "${fw_out}/PronunciadaCApi" 2>/dev/null || true
  strip -x "${fw_out}/PronunciadaCApi"
  codesign --force --sign - "${fw_out}"

  log "校验 iOS (${sysroot}) framework:"
  lipo -info "${fw_out}/PronunciadaCApi"
  otool -L "${fw_out}/PronunciadaCApi"
}

build_ios() {
  local ort_base="${ORT_CACHE_DIR}/ios-shared-${ORT_VERSION}"
  download_ort_zip "onnxruntime-ios-shared-xcframework-${ORT_VERSION}.xcframework" "$ort_base"

  local ort_xcfw
  ort_xcfw="$(find "$ort_base" -maxdepth 3 -type d -name "onnxruntime.xcframework" | head -n 1)"
  [ -n "$ort_xcfw" ] || die "未在 ${ort_base} 中找到 onnxruntime.xcframework"

  local out_dir="${REPO_DIR}/ios/Frameworks"
  rm -rf "${out_dir}/onnxruntime.xcframework" "${out_dir}/PronunciadaCApi.xcframework"
  mkdir -p "$out_dir"
  cp -R "$ort_xcfw" "${out_dir}/onnxruntime.xcframework"

  local dev_ort_fw sim_ort_fw
  dev_ort_fw="$(find "${out_dir}/onnxruntime.xcframework" -maxdepth 2 -path "*ios-arm64/*" -type d -name "onnxruntime.framework" | head -n 1)"
  sim_ort_fw="$(find "${out_dir}/onnxruntime.xcframework" -maxdepth 2 -path "*simulator/*" -type d -name "onnxruntime.framework" | head -n 1)"
  [ -n "$dev_ort_fw" ] || die "未找到 ios-arm64 onnxruntime.framework"
  [ -n "$sim_ort_fw" ] || die "未找到 simulator onnxruntime.framework"

  local fw_stage="${REPO_DIR}/build/pronunciada-ios-frameworks"
  rm -rf "$fw_stage"
  mkdir -p "$fw_stage"

  build_ios_slice "iphoneos" "arm64" "$dev_ort_fw" "iPhoneOS" "${fw_stage}/device/PronunciadaCApi.framework"
  build_ios_slice "iphonesimulator" "arm64;x86_64" "$sim_ort_fw" "iPhoneSimulator" "${fw_stage}/simulator/PronunciadaCApi.framework"

  log "生成 ios/Frameworks/PronunciadaCApi.xcframework ..."
  xcodebuild -create-xcframework \
    -framework "${fw_stage}/device/PronunciadaCApi.framework" \
    -framework "${fw_stage}/simulator/PronunciadaCApi.framework" \
    -output "${out_dir}/PronunciadaCApi.xcframework"

  log "iOS XCFramework 构建完成:"
  ls -lh "${out_dir}"
}

make_macos_framework() {
  local src_bin="$1"
  local fw_name="$2"
  local bundle_id="$3"
  local headers_dir="$4"
  local fw_out="$5"

  rm -rf "$fw_out"
  mkdir -p "${fw_out}/Versions/A/Resources" "${fw_out}/Versions/A/Headers"
  cp -f "$src_bin" "${fw_out}/Versions/A/${fw_name}"
  if [ -d "$headers_dir" ]; then
    cp -R "${headers_dir}/"* "${fw_out}/Versions/A/Headers/"
  elif [ -f "$headers_dir" ]; then
    cp -f "$headers_dir" "${fw_out}/Versions/A/Headers/"
  fi
  write_info_plist \
    "${fw_out}/Versions/A/Resources/Info.plist" \
    "$fw_name" \
    "$bundle_id" \
    "$MACOS_MIN_VERSION" \
    "MacOSX"
  ln -sfn A "${fw_out}/Versions/Current"
  ln -sfn "Versions/Current/${fw_name}" "${fw_out}/${fw_name}"
  ln -sfn "Versions/Current/Headers" "${fw_out}/Headers"
  ln -sfn "Versions/Current/Resources" "${fw_out}/Resources"
}

build_macos() {
  local ort_name="onnxruntime-osx-universal2-${ORT_VERSION}"
  local ort_base="${ORT_CACHE_DIR}/${ort_name}"
  download_ort_zip "$ort_name" "$ort_base"
  local ort_root
  ort_root="$(find_ort_root "$ort_base")"

  local ort_dylib
  ort_dylib="$(find "${ort_root}/lib" -name "libonnxruntime.dylib" -o -name "libonnxruntime.*.dylib" | grep -v '\.dSYM' | head -n 1)"
  [ -n "$ort_dylib" ] || die "未在 ${ort_root}/lib 中找到 libonnxruntime.dylib"
  # 优先取真实文件（非符号链接）
  if [ -L "$ort_dylib" ]; then
    local resolved
    resolved="$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$ort_dylib")"
    [ -f "$resolved" ] && ort_dylib="$resolved"
  fi

  local build_dir="${REPO_DIR}/build/pronunciada-macos-build"
  rm -rf "$build_dir"
  mkdir -p "$build_dir"

  log "配置 macOS universal2 (arm64;x86_64) CMake 构建..."
  "$CMAKE_BIN" -S "${SRC_DIR}/cpp" -B "$build_dir" -G Ninja \
    -DCMAKE_MAKE_PROGRAM="$NINJA_BIN" \
    -DCMAKE_OSX_ARCHITECTURES="arm64;x86_64" \
    -DCMAKE_OSX_DEPLOYMENT_TARGET="$MACOS_MIN_VERSION" \
    -DCMAKE_BUILD_TYPE=Release \
    -DBUILD_SHARED_LIBS=ON \
    -DPRONUNCIADA_ENABLE_BINARY=OFF \
    -DPRONUNCIADA_ENABLE_C_API=ON \
    -DPRONUNCIADA_ENABLE_TESTS=OFF \
    -DPRONUNCIADA_ENABLE_WASM=OFF \
    -DONNXRUNTIME_DIR="$ort_root"

  log "编译 pronunciada-c-api (macOS universal2)..."
  "$CMAKE_BIN" --build "$build_dir" --target pronunciada-c-api --config Release -j "$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"

  local c_api_dylib
  c_api_dylib="$(find "$build_dir" -name "libpronunciada-c-api.dylib" -type f | head -n 1)"
  [ -n "$c_api_dylib" ] || die "未找到编译产物 libpronunciada-c-api.dylib"

  # 保留一份扁平 dylib 方便本地 CLI / 测试
  local flat_dir="${REPO_DIR}/build/pronunciada-macos"
  rm -rf "$flat_dir"
  mkdir -p "$flat_dir"
  cp -f "$c_api_dylib" "${flat_dir}/libpronunciada-c-api.dylib"
  cp -a "${ort_root}/lib/"libonnxruntime*.dylib "${flat_dir}/"
  install_name_tool -add_rpath "@loader_path" "${flat_dir}/libpronunciada-c-api.dylib" 2>/dev/null || true

  # 封装为标准 macOS Framework + XCFramework（供 CocoaPods vendored_frameworks）
  local fw_stage="${REPO_DIR}/build/pronunciada-macos-frameworks"
  local out_dir="${REPO_DIR}/macos/Frameworks"
  rm -rf "$fw_stage" "${out_dir}/onnxruntime.xcframework" "${out_dir}/PronunciadaCApi.xcframework"
  mkdir -p "$fw_stage" "$out_dir"

  make_macos_framework \
    "$ort_dylib" \
    "onnxruntime" \
    "com.microsoft.onnxruntime" \
    "${ort_root}/include" \
    "${fw_stage}/onnxruntime.framework"
  install_name_tool -id "@rpath/onnxruntime.framework/Versions/A/onnxruntime" \
    "${fw_stage}/onnxruntime.framework/Versions/A/onnxruntime"
  codesign --force --sign - "${fw_stage}/onnxruntime.framework"

  make_macos_framework \
    "$c_api_dylib" \
    "PronunciadaCApi" \
    "com.pronunciada.PronunciadaCApi" \
    "${SRC_DIR}/cpp/pronunciada/c-api/c-api.h" \
    "${fw_stage}/PronunciadaCApi.framework"
  local c_bin="${fw_stage}/PronunciadaCApi.framework/Versions/A/PronunciadaCApi"
  install_name_tool -id "@rpath/PronunciadaCApi.framework/Versions/A/PronunciadaCApi" "$c_bin"
  local old_ort
  old_ort="$(otool -L "$c_bin" | awk '/onnxruntime/ {print $1; exit}')"
  if [ -n "$old_ort" ] && [ "$old_ort" != "@rpath/onnxruntime.framework/Versions/A/onnxruntime" ]; then
    install_name_tool -change "$old_ort" "@rpath/onnxruntime.framework/Versions/A/onnxruntime" "$c_bin"
  fi
  while read -r rpath; do
    [ -n "$rpath" ] && install_name_tool -delete_rpath "$rpath" "$c_bin" 2>/dev/null || true
  done < <(otool -l "$c_bin" | awk '/LC_RPATH/{flag=1; next} flag && /path /{print $2; flag=0}')
  strip -x "$c_bin"
  codesign --force --sign - "${fw_stage}/PronunciadaCApi.framework"

  log "校验 macOS universal2 frameworks:"
  lipo -info "${fw_stage}/onnxruntime.framework/Versions/A/onnxruntime"
  lipo -info "$c_bin"
  otool -L "$c_bin"

  xcodebuild -create-xcframework \
    -framework "${fw_stage}/onnxruntime.framework" \
    -output "${out_dir}/onnxruntime.xcframework"
  xcodebuild -create-xcframework \
    -framework "${fw_stage}/PronunciadaCApi.framework" \
    -output "${out_dir}/PronunciadaCApi.xcframework"

  log "macOS XCFrameworks 构建完成:"
  ls -lh "$out_dir"
}

ensure_pronunciada_src
case "$TARGET" in
  android-arm64) build_android_arm64 ;;
  ios) build_ios ;;
  macos) build_macos ;;
  all)
    build_android_arm64
    build_ios
    build_macos
    ;;
  *) die "不支持的 --target: ${TARGET}（可选: android-arm64 | ios | macos | all）" ;;
esac
