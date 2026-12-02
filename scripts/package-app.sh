#!/usr/bin/env bash
# Build a universal QuotaBoard.app, check it, and zip it.
# Usage: scripts/package-app.sh [version]    (version like 0.4.0, default 0.0.0)
set -euo pipefail

version="${1:-0.0.0}"
version="${version#v}"
root="$(cd "$(dirname "$0")/.." && pwd)"
out="$root/dist"
app="$out/QuotaBoard.app"
build=(swift build -c release --arch arm64 --arch x86_64 --disable-sandbox --package-path "$root")

"${build[@]}"
bin_dir="$("${build[@]}" --show-bin-path)"

rm -rf "$app" "$out/QuotaBoard-macos.zip"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin_dir/QuotaBoard" "$app/Contents/MacOS/QuotaBoard"
cp -R "$bin_dir/QuotaBoard_QuotaBoard.bundle" "$app/Contents/Resources/"
sed "s/__VERSION__/$version/g" "$root/packaging/Info.plist" > "$app/Contents/Info.plist"
plutil -lint "$app/Contents/Info.plist" >/dev/null

xattr -cr "$app"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --strict "$app"

"$app/Contents/MacOS/QuotaBoard" --self-test
file "$app/Contents/MacOS/QuotaBoard"

(cd "$out" && COPYFILE_DISABLE=1 ditto -c -k --norsrc --keepParent QuotaBoard.app QuotaBoard-macos.zip)
echo "$out/QuotaBoard-macos.zip"
