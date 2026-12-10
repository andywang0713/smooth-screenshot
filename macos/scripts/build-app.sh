#!/bin/zsh
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
swift build -c release >&2
binary="$(swift build -c release --show-bin-path)/SmoothScreenshot"
output="$root/dist"
mkdir -p "$output"
stage="$(mktemp -d "$output/.build-app.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
name="最丝滑的开源截屏软件.app"
app="$stage/$name"
mkdir -p "$app/Contents/MacOS"
cp "$binary" "$app/Contents/MacOS/SmoothScreenshot"
cp "$root/Support/Info.plist" "$app/Contents/Info.plist"
codesign --force --sign - "$app" >&2
codesign --verify --strict "$app"

backup="$stage/previous.app"
if [[ -d "$output/$name" ]]; then
    mv "$output/$name" "$backup"
fi
if ! mv "$app" "$output/$name"; then
    if [[ -d "$backup" ]]; then mv "$backup" "$output/$name"; fi
    exit 1
fi
printf '%s\n' "$output/$name"
