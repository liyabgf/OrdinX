#!/bin/sh
set -eu
umask 077
caller="$PWD"
cd "$(dirname "$0")"
command -v cargo >/dev/null || { echo 'OrdinX: Cargo not found. Install current stable Rust and restart Terminal. See README.md.' >&2; exit 2; }
root="$PWD/.local"
export TMPDIR="$root/tmp/" CARGO_TARGET_DIR="$root/target"
mkdir -p "$TMPDIR"
case "${1:-}" in
  test) shift; exec cargo test --offline --locked "$@" ;;
  demo) exec cargo run --offline --locked --quiet --example demo ;;
  *) cargo build --offline --locked --quiet --bin ordinx
     cd "$caller"
     exec "$CARGO_TARGET_DIR/debug/ordinx" "$@" ;;
esac
