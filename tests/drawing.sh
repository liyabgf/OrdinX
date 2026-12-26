#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
t=$(mktemp -d "$PWD/drawing.XXXXXXXX")
trap 'rm -rf "$t"' EXIT
mkdir "$t/MacOS"
swiftc -swift-version 5 desktop/worker/main.swift -o "$t/MacOS/ox-program"
mkdir "$t/Resources"
cp desktop/worker/program.sb "$t/Resources/"
build(){
    swiftc -swift-version 5 -parse-as-library desktop/PanelWire.swift desktop/WorkerChannel.swift desktop/panel/Drawing.swift tests/DrawingProbe.swift "$@" -o "$t/MacOS/probe"
}
build desktop/WorkerLaunch.swift
if [ "${1:-}" = --sandbox ]; then
    "$t/MacOS/probe"
else
    mv "$t/Resources/program.sb" "$t/Resources/missing"
    "$t/MacOS/probe" expect-denial
    build -DFIXTURE_WORKER
    "$t/MacOS/probe"
fi
