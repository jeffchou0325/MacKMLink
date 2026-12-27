#!/bin/sh
set -eu
cd "$(dirname "$0")"
swiftc -D IMAGE_TRIAL -whole-module-optimization -warnings-as-errors -module-cache-path "${TMPDIR:-/tmp}/km-swift-cache" \
    -import-objc-header ../Heartbeat/Interface.h ../BridgeWire.swift ../TextClipboard/PlainText.swift ../TextClipboard/Sync/Sync.swift ../TextClipboard/Sync/Simulator.swift SyncSimulation.swift ClipboardSync.swift ClipboardFiles.swift ClipboardSimulation.swift ../FileClipboard/SingleFile.swift SelectedFile.swift FinderCopy.swift FileFrameGuard.swift SampleFileLink.swift SampleFileSimulation.swift TextSyncLink.swift MacTextPort.swift ../Heartbeat/Trial.swift \
    ../ImageClipboard/Bitmap.swift ../ImageClipboard/Pattern.swift ../ImageClipboard/ImageWire.swift ../ImageClipboard/FixedOffer.swift MacScreenshot.swift FixedImageLink.swift ImageSimulation.swift ImageReferenceShape.swift ReverseImageLink.swift ReverseFileLink.swift ReverseFileApproval.swift FileNoticeDiagnostics.swift ReverseFileSimulation.swift ReverseImageSimulation.swift ../Heartbeat/USBTransport.swift Monitor.swift Simulation.swift DataSimulation.swift StatusSimulation.swift ActivitySimulation.swift Initialization.swift InitSimulation.swift ../Session/Session.swift LoginProbe.swift LoginSimulation.swift SessionLogout.swift LogoutSimulation.swift PeerCommands.swift DuplexSimulation.swift main.swift -o Heartbeat30
zsh -f test-vendor-recovery.zsh
zsh -f test-recovery-controller.zsh
zsh -f test-session-history.zsh
zsh -f test-switch-observation.zsh
./Heartbeat30 --offline
