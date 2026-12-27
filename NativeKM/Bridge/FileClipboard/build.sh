#!/bin/sh
set -eu
cd "$(dirname "$0")"
work=$(mktemp -d)
cache="${TMPDIR:-/tmp}/km-swift-cache"
swift -warnings-as-errors -module-cache-path "$cache" OfflineCheck.swift
swiftc -warnings-as-errors -O -whole-module-optimization -module-cache-path "$cache" \
    ../BridgeWire.swift ../TextClipboard/PlainText.swift ../ImageClipboard/Bitmap.swift \
    ../ImageClipboard/ImageWire.swift SingleFile.swift main.swift -o "$work/FileCheck"
"$work/FileCheck"
