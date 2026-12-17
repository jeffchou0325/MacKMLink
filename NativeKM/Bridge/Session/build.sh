#!/bin/sh
set -eu
cd "$(dirname "$0")"
build=$(mktemp -d)
swiftc -warnings-as-errors -module-cache-path "${TMPDIR:-/tmp}/km-swift-cache" ../BridgeWire.swift Session.swift main.swift -o "$build/SessionCheck"
"$build/SessionCheck"
