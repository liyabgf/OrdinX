#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
t=$(mktemp -d "$PWD/.probe.XXXXXXXX")
trap 'rm -rf "$t"' EXIT
swiftc -swift-version 5 -DPROBE -parse-as-library desktop/Core.swift desktop/ProjectIO.swift desktop/ComputerUI.swift tests/ComputerUIProbe.swift -o "$t/probe"
"$t/probe" "$@"
