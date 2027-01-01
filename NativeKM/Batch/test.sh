#!/bin/sh
set -eu
cd "$(dirname "$0")"
mkdir -p ../Windows/WinUSB/.build
out=$(cd ../Windows/WinUSB/.build && pwd -P)
swiftc -swift-version 6 -warnings-as-errors -module-cache-path "$out/swift-cache" ../Bridge/BridgeWire.swift Batch.swift main.swift -o "$out/batch-offline"
"$out/batch-offline"
