#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PLATFORM="${1:-all}"
MINIMUM_IOS="${MAGPIE_IOS_MIN_VERSION:-16.0}"
GO="${GO_BINARY:-go}"

if [[ "$(uname -s)" != "Darwin" ]]; then
  printf '%s\n' 'CoreBridge requires macOS, Xcode and Go 1.26.8 or newer' >&2
  exit 1
fi

case "$PLATFORM" in
  all|device|simulator) ;;
  *) printf '%s\n' 'Usage: CoreBridge/build.sh [all|device|simulator]' >&2; exit 1 ;;
esac

export UPSTREAM_DIR="${UPSTREAM_DIR:-$ROOT/build/upstream}"
python3 "$ROOT/CoreBridge/prepare.py"

export GOTOOLCHAIN="${GOTOOLCHAIN:-auto}"
export CGO_ENABLED=1
export GOOS=ios
export GOARCH=arm64
export GOFLAGS="${GOFLAGS:-} -mod=readonly"

build_target() {
  local name="$1"
  local sdk="$2"
  local triple="$3"
  local architecture="$4"
  local sdk_path
  local clang
  local output="$ROOT/build/core/$name"
  sdk_path="$(xcrun --sdk "$sdk" --show-sdk-path)"
  clang="$(xcrun --sdk "$sdk" --find clang)"
  mkdir -p "$output"
  (
    cd "$ROOT/build/core/source"
    export SDKROOT="$sdk_path"
    export GOARCH="$architecture"
    export CC="$clang"
    export CXX="$(xcrun --sdk "$sdk" --find clang++)"
    export CGO_CFLAGS="-target $triple -isysroot $sdk_path"
    export CGO_CXXFLAGS="$CGO_CFLAGS"
    export CGO_LDFLAGS="-target $triple -isysroot $sdk_path -framework Foundation -framework CoreFoundation -framework CoreGraphics -framework Vision -framework CoreML -framework Security -lresolv"
    "$GO" version
    "$GO" build -tags nogui -trimpath -buildvcs=false -buildmode=c-archive -ldflags='-s -w' -o "$output/libMagpieCore.a" ./cmd/magpieios
  )
  test -s "$output/libMagpieCore.a"
  test -s "$output/libMagpieCore.h"
  printf '%s\n' "$output/libMagpieCore.a"
}

if [[ "$PLATFORM" == "all" || "$PLATFORM" == "device" ]]; then
  build_target device iphoneos "arm64-apple-ios${MINIMUM_IOS}" arm64
fi
if [[ "$PLATFORM" == "all" || "$PLATFORM" == "simulator" ]]; then
  SIMULATOR_CPU="$(uname -m)"
  SIMULATOR_GOARCH=arm64
  if [[ "$SIMULATOR_CPU" == "x86_64" ]]; then SIMULATOR_GOARCH=amd64; fi
  build_target simulator iphonesimulator "${SIMULATOR_CPU}-apple-ios${MINIMUM_IOS}-simulator" "$SIMULATOR_GOARCH"
fi

mkdir -p "$ROOT/build/core/include"
cp "$ROOT/CoreBridge/MagpieCore.h" "$ROOT/build/core/include/MagpieCore.h"
if [[ "$PLATFORM" == "all" ]]; then
  if [[ -d "$ROOT/build/core/MagpieCore.xcframework" ]]; then
    rm -rf "$ROOT/build/core/MagpieCore.xcframework"
  fi
  xcodebuild -create-xcframework \
    -library "$ROOT/build/core/device/libMagpieCore.a" -headers "$ROOT/build/core/include" \
    -library "$ROOT/build/core/simulator/libMagpieCore.a" -headers "$ROOT/build/core/include" \
    -output "$ROOT/build/core/MagpieCore.xcframework"
fi
