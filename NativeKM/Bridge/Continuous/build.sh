#!/bin/sh
set -eu
cd "$(dirname "$0")"
swiftc -D IMAGE_TRIAL -whole-module-optimization -warnings-as-errors -module-cache-path "${TMPDIR:-/tmp}/km-swift-cache" \
    -import-objc-header ../Heartbeat/Interface.h ../BridgeWire.swift ../TextClipboard/PlainText.swift ../TextClipboard/Sync/Sync.swift ../TextClipboard/Sync/Simulator.swift SyncSimulation.swift TextSyncLink.swift MacTextPort.swift ../Heartbeat/Trial.swift \
    ../ImageClipboard/Bitmap.swift ../ImageClipboard/Pattern.swift ../ImageClipboard/ImageWire.swift ../ImageClipboard/FixedOffer.swift FixedImageLink.swift ImageSimulation.swift ../Heartbeat/USBTransport.swift Monitor.swift Simulation.swift DataSimulation.swift StatusSimulation.swift ActivitySimulation.swift Initialization.swift InitSimulation.swift ../Session/Session.swift LoginProbe.swift LoginSimulation.swift PeerCommands.swift DuplexSimulation.swift main.swift -o Heartbeat30
./Heartbeat30 --offline
