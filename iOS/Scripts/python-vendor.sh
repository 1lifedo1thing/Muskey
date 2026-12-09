#!/bin/bash
# Fetches what the iPhone app reads links with, into ../vendor when it is missing: CPython's official iOS XCframework
# from python.org, and yt-dlp, yt-dlp-ejs and certifi as wheels from PyPI. Each download is checked against the SHA-256
# written here. The standard library is trimmed to what yt-dlp needs and compiled, with yt-dlp, into zips of .pyc files
# that the app's Python build phase copies into the app. It returns at once when everything is there.
set -euo pipefail

export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SCRIPTS="$ROOT/iOS/Scripts"
VENDOR="${VENDOR:-$ROOT/vendor}"

PYTHON_VERSION=3.15.3
PYTHON_MINOR=3.15
PYTHON_URL="https://www.python.org/ftp/python/$PYTHON_VERSION/python-$PYTHON_VERSION-iOS-XCframework.tar.gz"
# Checked with the release's sigstore bundle, signed by the 3.15 release manager.
PYTHON_SHA256=0b397be1701f9a82169a0105fb726ec094b42cf0c8e8e53a0a23eb459481278e

# name, version, url, sha256
WHEELS=(
    "yt_dlp 2026.12.6 https://files.pythonhosted.org/packages/0c/76/fe095c284a3f5e2e58d13e3df86a9b0469685e1807472d23a3e8891b7ded/yt_dlp-2026.12.6-py3-none-any.whl 68889fa4cd4a5fc89487cd0c53bb7e33ec1ec8213df249604a6a6bb7adde1992"
    "yt_dlp_ejs 0.9.0 https://files.pythonhosted.org/packages/96/5b/283da7401a1450e3da44781dc95c6877ffb66769094e4cccf2a3f5443a66/yt_dlp_ejs-0.9.0-py3-none-any.whl 26645e3c6ef8cf9fe1ecd99fbbc56c4e2571ee00d0e405bf042b8ceeed55659b"
    "certifi 2026.11.20 https://files.pythonhosted.org/packages/6d/39/5eec3296860b94ac20bb8ed807725b88f6adfab3f343df592afd975f5f86/certifi-2026.11.20-py3-none-any.whl 7422df25243767b9877031a2248cb14d09ddac9beee846f4cef3d5c9191d488f"
)

OUT="$VENDOR/python-ios"
STAMP="$OUT/stamp"
WANTED="$PYTHON_VERSION $(printf '%s ' "${WHEELS[@]}" | shasum -a 256 | cut -c1-16) $(cat "$0" "$SCRIPTS/python-zip.py" | shasum -a 256 | cut -c1-16)"
if [ -d "$VENDOR/Python.xcframework" ] && [ -f "$STAMP" ] && [ "$(cat "$STAMP")" = "$WANTED" ]; then
    exit 0
fi

fetch() { # url sha256 target
    local url=$1 sum=$2 target=$3
    if [ -f "$target" ] && [ "$(shasum -a 256 "$target" | cut -d' ' -f1)" = "$sum" ]; then return; fi
    echo "Downloading $url"
    curl -fsSL --retry 3 -o "$target.part" "$url"
    local got
    got="$(shasum -a 256 "$target.part" | cut -d' ' -f1)"
    if [ "$got" != "$sum" ]; then
        rm -f "$target.part"
        echo "error: $url has SHA-256 $got, expected $sum"
        exit 1
    fi
    mv "$target.part" "$target"
}

DOWNLOADS="$VENDOR/downloads"
mkdir -p "$DOWNLOADS"

TARBALL="$DOWNLOADS/python-$PYTHON_VERSION-iOS-XCframework.tar.gz"
fetch "$PYTHON_URL" "$PYTHON_SHA256" "$TARBALL"
if [ ! -f "$VENDOR/Python.xcframework/.version" ] || [ "$(cat "$VENDOR/Python.xcframework/.version")" != "$PYTHON_VERSION" ]; then
    rm -rf "$VENDOR/Python.xcframework" "$DOWNLOADS/python-x"
    mkdir -p "$DOWNLOADS/python-x"
    tar -xzf "$TARBALL" -C "$DOWNLOADS/python-x" Python.xcframework
    mv "$DOWNLOADS/python-x/Python.xcframework" "$VENDOR/Python.xcframework"
    rm -rf "$DOWNLOADS/python-x"
    echo "$PYTHON_VERSION" > "$VENDOR/Python.xcframework/.version"
fi

# .pyc files are compiled by a Python of the same minor version, whose bytecode the iPhone's Python reads.
HOST_PYTHON="$(command -v "python$PYTHON_MINOR" || true)"
[ -n "$HOST_PYTHON" ] || { echo "error: compiling Python $PYTHON_MINOR bytecode needs python$PYTHON_MINOR: brew install python@$PYTHON_MINOR"; exit 1; }

rm -rf "$OUT"
mkdir -p "$OUT/packages" "$OUT/app"
for wheel in "${WHEELS[@]}"; do
    read -r name version url sum <<< "$wheel"
    file="$DOWNLOADS/$(basename "$url")"
    fetch "$url" "$sum" "$file"
    unzip -q -o "$file" -d "$OUT/packages"
done
# certifi's cacert.pem has to be a file that OpenSSL can open, so certifi stays out of the zip.
mv "$OUT/packages/certifi" "$OUT/app/certifi"
rm -rf "$OUT/packages/"*.dist-info "$OUT/packages/"*.data

"$HOST_PYTHON" -I "$SCRIPTS/python-zip.py" stdlib "$VENDOR/Python.xcframework/lib/python$PYTHON_MINOR" "$OUT/python${PYTHON_MINOR/./}.zip"
"$HOST_PYTHON" -I "$SCRIPTS/python-zip.py" packages "$OUT/packages" "$OUT/app_packages.zip"
rm -rf "$OUT/packages"
"$HOST_PYTHON" -I -m compileall -q -b --invalidation-mode unchecked-hash "$OUT/app/certifi" > /dev/null
find "$OUT/app/certifi" -name '*.py' -delete

echo "$WANTED" > "$STAMP"
