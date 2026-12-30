#!/bin/sh
# Builds the engine and puts it where the page can load it. Needs Rust with the wasm32-unknown-unknown target.
set -e
cd "$(dirname "$0")/engine"
cargo build --release
{ printf 'export default "'; base64 < target/wasm32-unknown-unknown/release/room_engine.wasm | tr -d '\n'; printf '";\n'; } > ../web/engine-wasm.js
ls -la ../web/engine-wasm.js
