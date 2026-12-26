#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d "$PWD/.review.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
app="$work/IndependentProbe.app/Contents"
mkdir -p "$app/MacOS"
cat > "$app/Info.plist" <<'PLIST'
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>IndependentProbe</string><key>CFBundleIdentifier</key><string>local.ordinx.delegateprobe</string><key>CFBundlePackageType</key><string>APPL</string><key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict></dict></plist>
PLIST
cargo build -q --locked --offline --bin ordinx
cp "${CARGO_TARGET_DIR:-target}/debug/ordinx" "$app/MacOS/ox-core"
host_sources=$(sh desktop/host-sources)
set --
while IFS= read -r file; do set -- "$@" "$file"; done <<EOF
$host_sources
EOF
swiftc -swift-version 5 -parse-as-library -DPROBE "$@" tests/IndependentProbe.swift -o "$app/MacOS/IndependentProbe"
if [ "${TEST_AGENT_JS:-0}" = 1 ]; then
    mkdir -p "$app/Resources"
    cp desktop/worker/program.sb "$app/Resources/"
    swiftc desktop/worker/main.swift -o "$app/MacOS/ox-program"
fi
python3 tests/independent.py "$app/MacOS/IndependentProbe"
