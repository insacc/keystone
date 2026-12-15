#!/usr/bin/env bash
# Builds AdblockFFI (Brave's adblock-rust behind a small C interface) as an arm64
# static library and wraps it in Vendor/AdblockFFI.xcframework, which
# Package.swift uses as a binary target. The output is not committed.
#
#   Packages/Protection/scripts/build-adblock.sh               # always rebuild
#   Packages/Protection/scripts/build-adblock.sh --if-needed   # only when missing or sources changed
#
# Needs Rust (https://rustup.rs or `brew install rustup && rustup-init`).
set -euo pipefail

HERE="$(cd "$(dirname "$0")/.." && pwd)"
CRATE="$HERE/AdblockFFI"
OUT="$HERE/Vendor/AdblockFFI.xcframework"
STAMP="$OUT/.sources-stamp"
TARGET=aarch64-apple-darwin
export CARGO_TARGET_DIR="$HERE/.build/cargo"

if [[ "${1:-}" == "--if-needed" && -f "$STAMP" ]]; then
  if [[ -z "$(find "$CRATE/src" "$CRATE/include" "$CRATE/Cargo.toml" "$CRATE/Cargo.lock" -newer "$STAMP" 2>/dev/null)" ]]; then
    echo "AdblockFFI up to date"
    exit 0
  fi
fi

if ! command -v cargo >/dev/null; then
  for candidate in "$HOME/.cargo/bin" /opt/homebrew/opt/rustup/bin; do
    [[ -x "$candidate/cargo" ]] && export PATH="$candidate:$PATH" && break
  done
fi
command -v cargo >/dev/null || { echo "error: Rust is not installed (see https://rustup.rs)" >&2; exit 1; }
if command -v rustup >/dev/null; then
  rustup target list --installed | grep -qx "$TARGET" || rustup target add "$TARGET"
fi

echo "Building AdblockFFI for $TARGET (release)…"
MACOSX_DEPLOYMENT_TARGET=14.0 cargo build --quiet --release --locked --target "$TARGET" \
  --manifest-path "$CRATE/Cargo.toml"

rm -rf "$OUT"
mkdir -p "$(dirname "$OUT")"
xcodebuild -create-xcframework \
  -library "$CARGO_TARGET_DIR/$TARGET/release/libadblock_ffi.a" \
  -headers "$CRATE/include" \
  -output "$OUT" >/dev/null
touch "$STAMP"
echo "AdblockFFI: $OUT"
