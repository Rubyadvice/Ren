#!/bin/bash
set -eu
mkdir -p Build
if xcrun metal -v >/dev/null 2>&1; then
    bin=$(dirname "$(xcrun -f metal)")
else
    paths=(/var/run/com.apple.security.cryptexd/mnt/com.apple.MobileAsset.Metal*/Metal.xctoolchain/usr/bin)
    bin=${paths[0]}
fi
for sdk in macosx iphoneos iphonesimulator; do
    case "$sdk" in
        macosx) target=air64-apple-macos15.0 ;;
        iphoneos) target=air64-apple-ios18.0 ;;
        iphonesimulator) target=air64-apple-ios18.0-simulator ;;
    esac
    "$bin/metal" -fmodules-cache-path="$PWD/Build/Modules" -isysroot "$(xcrun --sdk "$sdk" --show-sdk-path)" -target "$target" -c Sources/RenBird/FeatherShader.metal -o Build/$sdk.air
    "$bin/metallib" Build/$sdk.air -o Build/$sdk.metallib
done
cp Build/{macosx,iphoneos,iphonesimulator}.metallib Sources/RenBird/Resources/
