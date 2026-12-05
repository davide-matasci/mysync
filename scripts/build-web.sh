#!/bin/sh
# Builds the web app into app-web/dist: the Rust core as WebAssembly, then the
# JavaScript bundle. Needs the wasm32-unknown-unknown target, wasm-bindgen-cli
# (same version as the wasm-bindgen crate) and Node.js.
set -eu
cd "$(dirname "$0")/.."
cargo build -p mysync-core --target wasm32-unknown-unknown --release
wasm-bindgen --target web --no-typescript --out-dir app-web/src/core \
  target/wasm32-unknown-unknown/release/mysync_core.wasm
cd app-web
[ -d node_modules ] || npm ci
npm run build
