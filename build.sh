#!/usr/bin/env bash
set -euo pipefail

cd -- "$(dirname -- "$0")"

swift build -c release
binary_dir="$(swift build -c release --show-bin-path)"
install_path=/Applications/SwiftLogi.app
staging_dir="$(mktemp -d /Applications/.swiftlogi-install.XXXXXX)"
bundle="$staging_dir/SwiftLogi.app"
backup="$staging_dir/Previous.app"
installed=false

cleanup() {
    if [[ "$installed" == false && -d "$backup" ]]; then
        if [[ -e "$install_path" ]]; then mv "$install_path" "$staging_dir/Failed.app" || return; fi
        mv "$backup" "$install_path" || return
    fi
    rm -rf -- "$staging_dir"
}
trap cleanup EXIT

mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
install -m 755 "$binary_dir/SwiftLogi" "$bundle/Contents/MacOS/SwiftLogi"
install -m 644 Resources/Info.plist "$bundle/Contents/Info.plist"
install -m 644 Resources/AppIcon.icns "$bundle/Contents/Resources/AppIcon.icns"
plutil -lint "$bundle/Contents/Info.plist"

bash ./sign-mac-app.sh "$bundle" "$install_path" --timestamp=none
if [[ -e "$install_path" ]]; then mv "$install_path" "$backup"; fi
mv "$bundle" "$install_path"
if ! codesign --verify --deep --strict --verbose=2 "$install_path"; then
    mv "$install_path" "$bundle"
    exit 1
fi
installed=true
printf 'Installed %s\n' "$install_path"
