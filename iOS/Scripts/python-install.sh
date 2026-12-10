#!/bin/bash
# Puts Python's standard library, yt-dlp and Muskey's Python module into the app, after its resources are copied and
# before it is signed. iOS loads binary code only from frameworks, so each of Python's binary modules becomes a
# framework in Frameworks/, and a `.fwork` file in its place tells Python where it went, as CPython's guide to Python
# on iOS describes (the same steps as `build/utils.sh` in the XCframework). Binary modules that yt-dlp never loads, like
# Python's test modules, are left out.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
VENDOR="${VENDOR:-$ROOT/vendor}"
XCFRAMEWORK="$VENDOR/Python.xcframework"
PREPARED="$VENDOR/python-ios"
MINOR=3.15
DEST="$CODESIGNING_FOLDER_PATH/python"

if [ "$EFFECTIVE_PLATFORM_NAME" = "-iphonesimulator" ]; then
    SLICE="$XCFRAMEWORK/ios-arm64_x86_64-simulator"
else
    SLICE="$XCFRAMEWORK/ios-arm64"
fi

mkdir -p "$DEST/lib/python$MINOR/lib-dynload" "$DEST/app" "$CODESIGNING_FOLDER_PATH/Frameworks"
rsync -a "$PREPARED/python${MINOR/./}.zip" "$DEST/lib/"
rsync -a --delete "$PREPARED/app_packages.zip" "$PREPARED/app/" "$ROOT/iOS/Python/"*.py "$DEST/app/"

ARCH_LIST=($ARCHS)
FIRST="$SLICE/lib-${ARCH_LIST[0]}/python$MINOR"
# The build's settings for sysconfig, which differ for the iPhone and the simulator.
rsync -a --exclude lib-dynload "$FIRST/" "$DEST/lib/python$MINOR/"

# `_hashlib` carries a second static copy of OpenSSL besides the one in `_ssl`. Without it, hashlib and hmac use
# Python's built-in MD5, SHA and HMAC modules, and only `hashlib.pbkdf2_hmac` goes away, which yt-dlp calls only to
# decrypt cookies from a desktop browser. `_zstd` backs `compression.zstd`, which yt-dlp doesn't use.
LEFT_OUT='^(_test|_ctypes_test|xxlimited|xxsubtype|_xxtestfuzz|_remote_debugging|_interp|_dbm|_sqlite3|_lsprof|_hashlib|_zstd)'
INFO_TEMPLATE="$XCFRAMEWORK/build/iOS-dylib-Info-template.plist"
IDENTITY="${EXPANDED_CODE_SIGN_IDENTITY:-}"
[ -n "$IDENTITY" ] || IDENTITY="-"
# Copies of the modules as they were last installed, outside the app.
INSTALLED="$TARGET_TEMP_DIR/python-modules"
mkdir -p "$INSTALLED"
# The identity that signed them. A build that had no identity yet, without an Apple account, signed them ad hoc, and
# a device refuses those, so they are signed again with the identity that this build has.
SIGNED_BY="$INSTALLED/signed-by"
[ "$(cat "$SIGNED_BY" 2>/dev/null)" = "$IDENTITY" ] || rm -f "$INSTALLED/"*.so

for so in "$FIRST/lib-dynload/"*.so; do
    file="$(basename "$so")"
    module="${file%%.*}"
    if [[ "$module" =~ $LEFT_OUT ]]; then
        # An earlier build may have installed it.
        rm -rf "$CODESIGNING_FOLDER_PATH/Frameworks/$module.framework" "$DEST/lib/python$MINOR/lib-dynload/${file%.so}.fwork"
        continue
    fi
    full="$module"
    framework="Frameworks/$full.framework"
    binary="$CODESIGNING_FOLDER_PATH/$framework/$full"
    mkdir -p "$CODESIGNING_FOLDER_PATH/$framework"
    # The simulator's slice keeps one file for each architecture, joined here when the build has several.
    if [ ${#ARCH_LIST[@]} -gt 1 ]; then
        parts=()
        for arch in "${ARCH_LIST[@]}"; do parts+=("$SLICE/lib-$arch/python$MINOR/lib-dynload/$file"); done
        lipo -create "${parts[@]}" -output "$binary.new"
    else
        cp "$so" "$binary.new"
    fi
    # A framework that is already there and the same is left alone, so a build doesn't sign every module again. One
    # without its Info.plist is from a build that stopped halfway, and is made again.
    if [ -f "$binary" ] && [ -f "$CODESIGNING_FOLDER_PATH/$framework/Info.plist" ] && [ -f "$INSTALLED/$file" ] &&
        cmp -s "$binary.new" "$INSTALLED/$file"; then
        rm "$binary.new"
    else
        cp "$binary.new" "$INSTALLED/$file"
        mv "$binary.new" "$binary"
        cp "$INFO_TEMPLATE" "$CODESIGNING_FOLDER_PATH/$framework/Info.plist"
        plutil -replace CFBundleExecutable -string "$full" "$CODESIGNING_FOLDER_PATH/$framework/Info.plist"
        plutil -replace CFBundleIdentifier -string "$(echo "$PRODUCT_BUNDLE_IDENTIFIER.$full" | tr '_' '-')" "$CODESIGNING_FOLDER_PATH/$framework/Info.plist"
        plutil -replace MinimumOSVersion -string "$IPHONEOS_DEPLOYMENT_TARGET" "$CODESIGNING_FOLDER_PATH/$framework/Info.plist"
        if [ -f "$FIRST/lib-dynload/$module.xcprivacy" ]; then
            cp "$FIRST/lib-dynload/$module.xcprivacy" "$CODESIGNING_FOLDER_PATH/$framework/PrivacyInfo.xcprivacy"
        fi
        # Python reads the module's place in the app from this file, as the `.fwork` file points the other way.
        echo "python/lib/python$MINOR/lib-dynload/${file%.so}.fwork" > "$CODESIGNING_FOLDER_PATH/$framework/$full.origin"
        if [ "${CODE_SIGNING_ALLOWED:-YES}" = "YES" ]; then
            /usr/bin/codesign --force --sign "$IDENTITY" ${OTHER_CODE_SIGN_FLAGS:-} -o runtime --timestamp=none \
                --preserve-metadata=identifier,entitlements,flags --generate-entitlement-der "$CODESIGNING_FOLDER_PATH/$framework"
        fi
    fi
    echo "$framework/$full" > "$DEST/lib/python$MINOR/lib-dynload/${file%.so}.fwork"
done
echo "$IDENTITY" > "$SIGNED_BY"

# Python.framework comes without a privacy manifest, and libpython imports APIs that need a reason, so the manifest is
# added after Xcode embeds the framework, and the framework is signed again around it. Xcode copies a fresh framework
# when the XCframework changes, and the manifest is then added again.
PYTHON_FRAMEWORK="$CODESIGNING_FOLDER_PATH/Frameworks/Python.framework"
if [ -d "$PYTHON_FRAMEWORK" ] && ! cmp -s "$ROOT/iOS/Python/Python.xcprivacy" "$PYTHON_FRAMEWORK/PrivacyInfo.xcprivacy"; then
    cp "$ROOT/iOS/Python/Python.xcprivacy" "$PYTHON_FRAMEWORK/PrivacyInfo.xcprivacy"
    if [ "${CODE_SIGNING_ALLOWED:-YES}" = "YES" ]; then
        /usr/bin/codesign --force --sign "$IDENTITY" ${OTHER_CODE_SIGN_FLAGS:-} -o runtime --timestamp=none \
            --preserve-metadata=identifier,entitlements,flags --generate-entitlement-der "$PYTHON_FRAMEWORK"
    fi
fi
