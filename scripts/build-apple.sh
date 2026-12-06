#!/bin/sh
# Builds the Rust core for Apple devices and writes the Swift package
# apple/MysyncCore around it. Run it on a Mac with Xcode and Rust (rustup)
# after every change to core/ or native/; an app then uses the package as a
# local dependency.
#
#   sh scripts/build-apple.sh        iPhone, the iPhone simulator and the Mac
#   sh scripts/build-apple.sh mac    this Mac only (quick; enough for "swift test")
set -eu
cd "$(dirname "$0")/.."

PACKAGE=apple/MysyncCore
FRAMEWORK=$PACKAGE/MysyncCoreFFI.xcframework
WORK=target/apple
HOST=$(rustc -vV | sed -n 's/^host: //p')

if [ "${1:-}" = mac ]; then
  TARGETS=$HOST
else
  TARGETS="aarch64-apple-ios aarch64-apple-ios-sim $HOST"
fi

export IPHONEOS_DEPLOYMENT_TARGET=16.0
export MACOSX_DEPLOYMENT_TARGET=13.0

# shellcheck disable=SC2086
rustup target add $TARGETS
for target in $TARGETS; do
  cargo build --release -p mysync-native --target "$target"
done

# The Swift code and the C header it talks through, read out of the library.
rm -rf "$WORK" "$FRAMEWORK"
mkdir -p "$WORK/headers"
cargo run -q -p mysync-native --features bindgen --bin uniffi-bindgen -- \
  generate --library "target/$HOST/release/libmysync_native.a" --language swift --out-dir "$WORK/swift"
cp "$WORK/swift/mysync_nativeFFI.h" "$WORK/headers/"
cp "$WORK/swift/mysync_nativeFFI.modulemap" "$WORK/headers/module.modulemap"
cp "$WORK/swift/mysync_native.swift" "$PACKAGE/Sources/MysyncCore/Generated.swift"

set --
for target in $TARGETS; do
  set -- "$@" -library "target/$target/release/libmysync_native.a" -headers "$WORK/headers"
done
xcodebuild -create-xcframework "$@" -output "$FRAMEWORK"
echo "Wrote $PACKAGE"
