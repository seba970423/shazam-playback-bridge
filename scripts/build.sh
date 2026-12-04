#!/bin/bash
set -euo pipefail

if [[ "$(uname -s)" != Darwin ]]; then
    printf '%s\n' 'Building the app requires macOS and the Xcode Command Line Tools.' >&2
    exit 1
fi

architectures=("$(uname -m)")
case "$#" in
    0) ;;
    1)
        if [[ "$1" != --universal ]]; then
            printf '%s\n' 'Usage: ./scripts/build.sh [--universal]' >&2
            exit 2
        fi
        architectures=(x86_64 arm64)
        ;;
    *)
        printf '%s\n' 'Usage: ./scripts/build.sh [--universal]' >&2
        exit 2
        ;;
esac

project_dir="$(cd "$(dirname "$0")/.." && pwd)"
output_dir="$project_dir/dist"
app_name='Shazam Playback Bridge.app'
mkdir -p "$output_dir"
stage="$(mktemp -d "$output_dir/.build.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT

app="$stage/$app_name"
executable="$app/Contents/MacOS/ShazamPlaybackBridge"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$project_dir/Resources/Info.plist" "$app/Contents/Info.plist"
cp "$project_dir/LICENSE" "$app/Contents/Resources/LICENSE"
/usr/bin/plutil -lint "$app/Contents/Info.plist"
minimum_macos="$(/usr/libexec/PlistBuddy -c 'Print LSMinimumSystemVersion' "$app/Contents/Info.plist")"

sdk="$(/usr/bin/xcrun --sdk macosx --show-sdk-path)"
binaries=()
for architecture in "${architectures[@]}"; do
    binary="$stage/bridge-$architecture"
    target="$architecture-apple-macos$minimum_macos"
    printf 'Building %s\n' "$architecture"
    /usr/bin/xcrun swiftc -sdk "$sdk" -target "$target" \
        -module-name ShazamPlaybackBridge -swift-version 5 -O \
        "$project_dir/Sources/AudioBridge.swift" "$project_dir/Sources/main.swift" \
        -o "$binary"
    binaries+=("$binary")
done

if [[ "${#binaries[@]}" == 1 ]]; then
    mv "${binaries[0]}" "$executable"
else
    /usr/bin/xcrun lipo -create "${binaries[@]}" -output "$executable"
fi
/usr/bin/codesign --force --sign - "$app"
/usr/bin/codesign --verify --strict "$app"

destination="$output_dir/$app_name"
if [[ -e "$destination" ]]; then
    mv "$destination" "$stage/previous.app"
fi
if ! mv "$app" "$destination"; then
    if [[ -e "$stage/previous.app" ]]; then
        mv "$stage/previous.app" "$destination"
    fi
    exit 1
fi
printf 'Built %s\n' "$destination"
