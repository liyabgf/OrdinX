#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d "$PWD/webkit.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
sources=$(sh desktop/host-sources)
set --
while IFS= read -r file; do set -- "$@" "$file"; done <<EOF
$sources
EOF
swiftc -whole-module-optimization -Onone -swift-version 5 -parse-as-library -DPROBE "$@" tests/WebKitProbe.swift -o "$work/probe"
CFFIXED_USER_HOME="$work" TMPDIR="$work/" ORDINX_TEST_STORAGE="$work/storage" "$work/probe"
