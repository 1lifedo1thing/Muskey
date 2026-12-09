#!/bin/bash
# Fetches what the iPhone app's audio engine builds with into ../vendor when it is missing: Rubber Band at the commit
# that the Mac's Makefile uses, and Essentia as a static library for the iPhone and the iOS Simulator. It runs before
# every build of the app and returns at once when everything is there.
set -euo pipefail

# Xcode runs build scripts without Homebrew on the PATH.
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
VENDOR="${VENDOR:-$ROOT/vendor}"
RUBBERBAND_COMMIT=1d95888bec3ae0a17c0c4af791810d5a63f6bc35

mkdir -p "$VENDOR"

if [ ! -f "$VENDOR/rubberband/single/RubberBandSingle.cpp" ]; then
    rm -rf "$VENDOR/rubberband"
    git init -q "$VENDOR/rubberband"
    git -C "$VENDOR/rubberband" fetch -q --depth 1 https://github.com/breakfastquay/rubberband.git "$RUBBERBAND_COMMIT"
    git -C "$VENDOR/rubberband" checkout -q FETCH_HEAD
fi

# Eigen is header-only and comes from Homebrew, as for the Mac build.
if [ ! -e "$VENDOR/eigen3/Eigen" ]; then
    EIGEN="$(brew --prefix eigen 2>/dev/null)/include/eigen3"
    [ -d "$EIGEN" ] || { echo "error: Essentia needs Eigen: brew install eigen"; exit 1; }
    ln -sfn "$EIGEN" "$VENDOR/eigen3"
fi

VENDOR="$VENDOR" "$(dirname "$0")/build-essentia.sh"

# CPython for iOS and yt-dlp, which read links on the iPhone while no Mac answers.
VENDOR="$VENDOR" "$(dirname "$0")/python-vendor.sh"
