#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
app=target/Relay.app
resources="$app/Contents/Resources"
bin="$app/Contents/MacOS"

if [[ ${1:-} != --app-only ]]; then
    docker build -t relay-kafka:local .
fi
cargo build --locked --release
mkdir -p "$bin" "$resources/web" target/Relay.iconset
swiftc -O desktop/main.swift desktop/Updates.swift desktop/UpdateInstaller.swift -o "$bin/Relay"
cp target/release/relay "$bin/relay-kafka"
cp desktop/Info.plist "$app/Contents/"
if [[ ${RELAY_RELEASE_TAG:-} == nightly-* ]]; then
    plutil -insert RelayNightlyTag -string "$RELAY_RELEASE_TAG" "$app/Contents/Info.plist"
fi
cp web/* "$resources/web/"
cp config.example.json "$resources/"
for size in 16 32 128 256 512; do
    for scale in 1 2; do
        suffix=""
        if [[ $scale == 2 ]]; then suffix="@2x"; fi
        sips -s format png -Z "$((size * scale))" web/relay.svg \
            --out "target/Relay.iconset/icon_${size}x${size}${suffix}.png" >/dev/null
    done
done
iconutil -c icns target/Relay.iconset -o "$resources/Relay.icns"
codesign --force --deep --sign - "$app"
