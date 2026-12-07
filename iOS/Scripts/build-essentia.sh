#!/bin/bash
# Builds Essentia as a static library for the iPhone and the iOS Simulator (arm64 both), from the same commit and with
# the same lightweight configuration as the Mac's Makefile, and packs both into vendor/Essentia.xcframework.
#
# The sources are fetched into a copy of their own, vendor/essentia-ios/source, because waf keeps its configuration in
# the source folder: building the iOS libraries in the Mac's vendor/essentia would change what its next build sees.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
VENDOR="${VENDOR:-$ROOT/vendor}"
COMMIT=66a890f285d0e1988155c12d17a2068e406cdd90
SOURCE="$VENDOR/essentia-ios/source"
OUT="$VENDOR/essentia-ios"
XCFRAMEWORK="$VENDOR/Essentia.xcframework"
MINIMUM=27.0

if [ -d "$XCFRAMEWORK" ] && [ "${1:-}" != "--force" ]; then exit 0; fi

if [ ! -f "$SOURCE/wscript" ]; then
    rm -rf "$SOURCE"
    mkdir -p "$SOURCE"
    git init -q "$SOURCE"
    git -C "$SOURCE" fetch -q --depth 1 https://github.com/MTG/essentia.git "$COMMIT"
    git -C "$SOURCE" checkout -q FETCH_HEAD
fi

# Eigen is header-only, so the Mac's Homebrew copy serves both platforms.
EIGEN="$(brew --prefix eigen)/include/eigen3"
ln -sfn "$EIGEN" "$VENDOR/eigen3"

build() {
    local sdk="$1" target="$2" name="$3"
    local sysroot
    sysroot="$(xcrun --sdk "$sdk" --show-sdk-path)"
    local flags="-target $target -isysroot $sysroot -I$EIGEN -DEIGEN_MPL2_ONLY -w"
    echo "essentia: building for $name"
    (
        cd "$SOURCE"
        export CC="$(xcrun --sdk "$sdk" -f clang)" CXX="$(xcrun --sdk "$sdk" -f clang++)"
        export CFLAGS="$flags" CXXFLAGS="$flags" LINKFLAGS="-target $target -isysroot $sysroot" LDFLAGS="-target $target -isysroot $sysroot"
        export PKG_CONFIG_PATH="$(brew --prefix eigen)/share/pkgconfig"
        python3 waf configure --out="$OUT/$name" --build-static --lightweight= --fft=ACCELERATE --std=c++17 >"$OUT/$name.configure.log" 2>&1 \
            || { tail -30 "$OUT/$name.configure.log"; exit 1; }
        python3 waf build -j8 >"$OUT/$name.build.log" 2>&1 || { tail -30 "$OUT/$name.build.log"; exit 1; }
    )
}

mkdir -p "$OUT"
build iphoneos "arm64-apple-ios$MINIMUM" iphoneos
build iphonesimulator "arm64-apple-ios$MINIMUM-simulator" iphonesimulator

rm -rf "$XCFRAMEWORK"
xcodebuild -create-xcframework \
    -library "$OUT/iphoneos/src/libessentia.a" \
    -library "$OUT/iphonesimulator/src/libessentia.a" \
    -output "$XCFRAMEWORK" >/dev/null
echo "essentia: $XCFRAMEWORK"
