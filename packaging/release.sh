#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$HOME/.cargo/bin:$PATH"
export CARGO_TARGET_AARCH64_UNKNOWN_LINUX_MUSL_LINKER="$(rustc --print sysroot)/lib/rustlib/aarch64-apple-darwin/bin/rust-lld"
for project in pen-daemon pen-mouse; do
    (cd "$project" && cargo test --offline && cargo build --offline --release --target aarch64-unknown-linux-musl)
done
(cd host-bridge && ../.venv/bin/python -m unittest test_mic_relay test_draft_control test_pen_label test_pairing test_mac_spp)
recovery_test=$(mktemp -d)
swiftc -parse-as-library packaging/mac/BridgeRecovery.swift packaging/tests/BridgeRecoveryTests.swift -o "$recovery_test/check"
"$recovery_test/check"
rm -f "$recovery_test/check"
rmdir "$recovery_test"
python3 packaging/mac/build.py "$@"
python3 packaging/test_update.py
python3 packaging/test_flash.py
python3 packaging/test_runtime.py
codesign --verify --deep --strict dist/VibeWand.app
cp packaging/快速开始.txt dist/
cd dist
tmp=$(mktemp -d "$PWD/.release.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/macos"
ditto VibeWand.app "$tmp/macos/VibeWand.app"
cp 快速开始.txt "$tmp/macos/"
ln -s /Applications "$tmp/macos/Applications"
ditto VibeWand.app/Contents/Resources/Pen "$tmp/TR205-USB"
ditto -c -k --norsrc --keepParent "$tmp/TR205-USB" "$tmp/TR205-USB.zip"
unzip -tq "$tmp/TR205-USB.zip"
mv "$tmp/TR205-USB.zip" .
hdiutil create -quiet -volname VibeWand -srcfolder "$tmp/macos" -format UDZO "$tmp/VibeWand-Mac.dmg"
hdiutil verify -quiet "$tmp/VibeWand-Mac.dmg"
mv "$tmp/VibeWand-Mac.dmg" .
shasum -a 256 TR205-USB.zip VibeWand-Mac.dmg > SHA256SUMS
