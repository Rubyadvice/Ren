#!/bin/bash
set -euo pipefail

project="$(cd "$(dirname "$0")" && pwd)"
destination="$project/Ren.app"
publish="$project/.build-lock"
staging="$(mktemp -d)"
if ! mkdir "$publish"; then
    rm -rf "$staging"
    printf 'Could not reserve the build output directory: %s\n' "$publish" >&2
    exit 1
fi
candidate="$publish/Ren.app"
previous="$publish/Previous.app"
installed=false
verified=false

cleanup() {
    rm -rf "$staging"
    if ! "$verified"; then
        if "$installed"; then
            mv "$destination" "$publish/Failed.app" || return 1
        fi
        if [[ -e "$previous" ]]; then
            mv "$previous" "$destination" || return 1
        fi
    fi
    rm -rf "$publish"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

app="$staging/Ren.app"
contents="$app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources" "$staging/Sources"
find "$project/Sources" -name '*.swift' -exec cp -X {} "$staging/Sources/" \;
cp -X "$project"/RenBird/Sources/RenBird/*.swift "$staging/Sources/"
cat > "$staging/Sources/_RenBirdBundleShim.swift" <<'EOF'
import Foundation
extension Bundle { static var module: Bundle { .main } }
EOF
cp -X "$project/Resources/Info.plist" "$contents/Info.plist"
cp -X "$project/Resources/Start.html" "$project/Resources/AppIcon.icns" "$contents/Resources/"
cp -X "$project/RenBird/Sources/RenBird/Resources/RenBird.usdz" \
      "$project/RenBird/Sources/RenBird/Resources/Chirp.wav" \
      "$project/RenBird/Sources/RenBird/Resources/macosx.metallib" "$contents/Resources/"

xcrun swiftc \
    -swift-version 6 -O -j "$(sysctl -n hw.ncpu)" -target "$(uname -m)-apple-macos26.0" \
    -module-cache-path "$staging/swift-cache" \
    "$staging"/Sources/*.swift -o "$contents/MacOS/Ren"
/usr/bin/codesign --force --sign - "$app"
/usr/bin/codesign --verify --strict "$app"
/usr/bin/ditto --norsrc --noextattr "$app" "$candidate"
/usr/bin/codesign --verify "$candidate"

if [[ -e "$destination" ]]; then
    mv "$destination" "$previous"
fi
mv "$candidate" "$destination"
installed=true
/usr/bin/codesign --verify "$destination"
verified=true
printf 'Built %s\n' "$destination"
