import Foundation

do {
    switch Array(CommandLine.arguments.dropFirst()) {
    case [], ["--offline"]:
        try tests()
        try dataTests()
        try statusTests()
        try activityTests()
        try initializationTests()
        try loginTests()
        try duplexTests()
        try peerFirstTests()
        try holdTests()
        try logoutTests()
        try fixedTextTests()
        try reverseTextTests()
        try syncTests()
        try clipboardSyncTests()
        try clipboardFileTests()
        try sampleFileTests()
        try selectedFileTests()
        try fileHeartbeatExperimentTests()
        try finderCopyTests()
        try imageTrialTests()
        try reverseFileTests()
        try reverseImageTests()
    case ["--test-reverse-image-pasteboard"]: try testReverseImagePasteboard()
    case ["--simulate-reverse-file"]: try reverseFileTests()
    case ["--live-file-notice-only"]:
        try initializedLive(login:true,duplex:true,peerFirst:true,holdAfterLogin:true,noticeOnly:true)
    case ["--live-reverse-file-once"]:
        try initializedLive(login:true,duplex:true,peerFirst:true,holdAfterLogin:true,receiveFile:true)
    case ["--simulate-reverse-image"]: try simulateReverseImage()
    case ["--live-reverse-image-once"]:
        try initializedLive(login:true,duplex:true,peerFirst:true,holdAfterLogin:true,receiveImage:true)
    case ["--simulate-mac-screenshot"]: try simulateMacScreenshot()
    case ["--check-file-picker"]: try MainActor.assumeIsolated { try SelectedFile.checkPicker() }
    case ["--simulate-finder-file"]: try finderCopyTests()
    case ["--live-finder-url-check"]:
        try MainActor.assumeIsolated { try FinderCopy.checkURL() }
    case ["--simulate-file-heartbeat"]: try fileHeartbeatExperimentTests()
    case ["--live-finder-file-once"], ["--live-finder-file-heartbeat-once"]:
        let file = try MainActor.assumeIsolated { try FinderCopy.capture() }
        try initializedLive(login:true,duplex:true,peerFirst:true,holdAfterLogin:true,selectedFile:file)
    case ["--simulate-selected-file"]: try selectedFileTests()
    case ["--live-selected-file-once"]:
        let selected = try MainActor.assumeIsolated { try SelectedFile.choose() }
        try initializedLive(login:true,duplex:true,peerFirst:true,holdAfterLogin:true,selectedFile:selected)
    case ["--simulate-sample-file"]: try sampleFileTests()
    case ["--live-sample-file-once"]:
        try initializedLive(login:true,duplex:true,peerFirst:true,holdAfterLogin:true,sampleFile:true)
    case ["--simulate-image"]: try simulateImageTrial()
    case ["--live-mac-screenshot-once"]:
        let offer = try MainActor.assumeIsolated { try MacScreenshot.capture() }
        defer { offer.close() }
        try initializedLive(login:true,duplex:true,peerFirst:true,holdAfterLogin:true,screenshotOffer:offer)
    case ["--live-fixed-image-once"]:
        try initializedLive(login: true, duplex: true, peerFirst: true, holdAfterLogin: true, fixedImage: true)
    case ["--simulate-clipboard-files"]: try clipboardFileTests()
    case ["--simulate-clipboard-sync"]: try clipboardSyncTests()
    case ["--live-clipboard-files"]: try MainActor.assumeIsolated { try runLiveTextSync(files:true) }
    case ["--live-clipboard-sync-180s"]: try MainActor.assumeIsolated { try runLiveTextSync(images:true) }
    case ["--simulate-text-sync"]: try simulateTextSync()
    case ["--live-sync-text-180s"]: try MainActor.assumeIsolated { try runLiveTextSync() }
    case ["--simulate-reverse-text"]: try simulateReverseText()
    case ["--live-reverse-text-once"]:
        try initializedLive(login: true, duplex: true, peerFirst: true, holdAfterLogin: true, receiveFixedText: true)
    case ["--simulate-fixed-text"]: try simulateFixedText()
    case ["--live-fixed-text-once"]:
        try initializedLive(login: true, duplex: true, peerFirst: true, holdAfterLogin: true, fixedText: true)
    case ["--simulate-hold-60s"]: try simulateHold()
    case ["--live-hold-60s"]:
        try initializedLive(login: true, duplex: true, peerFirst: true, holdAfterLogin: true)
    case ["--live-login-peer-first"]: try initializedLive(login: true, duplex: true, peerFirst: true)
    case ["--simulate-peer-first"]: try simulatePeerFirst()
    case ["--live-login-duplex"]: try initializedLive(login: true, duplex: true)
    case ["--simulate-duplex"]: try simulateDuplex()
    case ["--live-login-once"]: try initializedLive(login: true)
    case ["--simulate-logout"]: try logoutTests()
    case ["--simulate-login"]: try simulateLogin()
    case ["--simulate-init-30s"]: try simulateInitialization()
    case ["--live-heartbeat-init-30s"]: try initializedLive()
    case ["--simulate-activity-30s"]:
        let mock = DataMock(.lostHeartbeat, realtime: true)
        let stats = try monitor(mock, dataRead: true, outStatus: { 0 }, activityMode: true, report: { print($0) })
        precondition(stats.elapsed >= 30000 && stats.maxReceiveGap > 2000 && stats.dataReads > 0 && mock.empty)
        print("Wall-clock activity simulation only. No USB access.")
    case ["--live-heartbeat-activity-30s"]:
        try withHeartbeatUSB { link in
            _ = try monitor(link, dataRead: true, outStatus: link.heartbeatOutStatus,
                            activityMode: true, report: { print($0) })
        }
        print("Activity observation completed. No login attempted.")
    case ["--simulate-status-30s"]:
        let mock = DataMock(.mixed, realtime: true)
        let stats = try monitor(mock, dataRead: true, outStatus: { 0 }, report: { print($0) })
        precondition(stats.elapsed >= 30000 && stats.dataReads == 2 && mock.empty)
        print("Wall-clock status simulation only. No USB access.")
    case ["--live-heartbeat-status-30s"]:
        try withHeartbeatUSB { link in
            _ = try monitor(link, dataRead: true, outStatus: link.heartbeatOutStatus, report: { print($0) })
        }
        print("Heartbeat observation completed with data IN and pipe 3 status checks. No login attempted.")
    case ["--simulate-data-30s"]:
        let mock = DataMock(.mixed, realtime: true)
        let stats = try monitor(mock, dataRead: true, report: { print($0) })
        precondition(stats.elapsed >= 30000 && stats.dataReads == 2 && mock.empty)
        print("Wall-clock data simulation only. No USB access.")
    case ["--live-heartbeat-data-30s"]:
        try withHeartbeatUSB { link in
            _ = try monitor(link, dataRead: true, report: { print($0) })
        }
        print("Heartbeat observation completed with data IN enabled. No login attempted.")
    case ["--simulate-30s"]:
        let mock = Mock(.steady, realtime: true)
        let stats = try monitor(mock, report: { print($0) })
        precondition(stats.elapsed >= 30000 && stats.received > 0 && stats.sent > 0)
        print("Wall-clock simulation only. No USB access.")
    case ["--live-heartbeat-30s"]:
        try withHeartbeatUSB { link in
            _ = try monitor(link, report: { print($0) })
        }
        print("30 s bidirectional USB traffic observed. No login attempted.")
    default: print("Invalid arguments. No device access."); exit(2)
    }
} catch let timeout as PostSendTimeout {
    print("Selected file Mac 寫入完成，Windows 貼上待確認。後續心跳逾時，已停止監測。",timeout.rawValue)
    exit(PostSendTimeout.exitStatus)
} catch {
    print("Stopped:", error)
    exit(1)
}
