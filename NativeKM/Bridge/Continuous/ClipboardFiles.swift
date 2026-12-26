import Foundation

// Everything except snapshot preparation runs on the same loop as the USB callbacks.
protocol FileSyncPort: ImageClipboardPort {
    func beginCopy(revision: UInt64) throws -> Bool
    func pollCopy() throws -> SelectedFile?
    func approveDownload(_ notice: WindowsFileNotice) -> ReverseFileLink.Decision
    func publishFile(_ url: URL, revision: Int) throws -> UInt64
    func closeOffer()
    func checkFrame() throws
}

struct FileClock {
    let start: TimeInterval
    let watch: HeartbeatWatch
    let submitted: Int?
    let ready: Bool
}

final class ClipboardFiles {
    private let port: FileSyncPort
    private let status: () -> Int32
    private let sequence: ClipboardSequence
    private var preparing = false
    private var receiver: ReverseFileLink?
    private(set) var sender: SampleFileLink?
    private(set) var sent = 0, applied = 0
    var busy: Bool { preparing || sender != nil || receiver != nil }
    var activity: String {
        if preparing { return "等待傳送確認或準備檔案" }
        if let sender {
            if sender.localWriteComplete { return "已寫完，確認連線中" }
            return sender.transferring ? "傳送中，請等候完成" : "等待 Windows 貼上提示"
        }
        if let receiver { return receiver.transferring ? "下載中，請等候完成" : "等待下載確認" }
        return "檔案閒置"
    }

    init(port: FileSyncPort, status: @escaping () -> Int32, sequence: ClipboardSequence) {
        self.port = port
        self.status = status
        self.sequence = sequence
    }

    func checkFrame() throws { try port.checkFrame() }

    func finish(_ link: Transport) {
        port.closeOffer()
        preparing = false
        sender?.finish(link)
        receiver?.finish(link)
        sender = nil
        receiver = nil
    }

    func local(_ revision: UInt64) -> Bool {
        guard port.revision == revision else { return true }
        do { preparing = try port.beginCopy(revision:revision) }
        catch { port.closeOffer(); return true }
        return preparing
    }

    func beginRemote(_ slot: OperationSlot, endpoint: SyncEndpoint, canStart: Bool) -> Bool {
        guard slot.buffer[20] == 0x39,
              let frame = try? Fragment.parse(Array(UnsafeBufferPointer(start:slot.buffer,count:slot.capacity))),
              frame.index == 0, Data(frame.payload.dropFirst(5)).range(of:Data("CB_Format_File".utf8)) != nil
        else { return false }
        // Never fall through to another clipboard codec for a malformed file offer.
        guard let arrival = slot.callbackTime, canStart, port.revision == endpoint.observed,
              (try? WindowsFileNotice.parse(frame)) != nil else { return true }
        let rx = ReverseFileLink(status:status,revision:{ [port] in Int(port.revision) },
                                 approval:port.approveDownload)
        rx.syncSequence = sequence
        rx.armSync(at:arrival,revision:Int(endpoint.observed))
        receiver = rx
        return true
    }

    // This filter cannot authorize any write. Only the request validator
    // can start sending the immutable snapshot. Leave the original timers running.
    private func waitingXML(_ slot: OperationSlot) -> String {
        guard let f = try? Fragment.parse(Array(UnsafeBufferPointer(start:slot.buffer,count:slot.capacity))),
              f.count == 1, f.payload.count <= 8197 else { return "invalid" }
        let result = f.payload.withUnsafeBufferPointer(FixedImageXML.offerDisposition)
        switch result {
        case "control", "status", "clipboard", "ambiguous": return result
        default: return "invalid"
        }
    }

    func advance(_ link: Transport, incoming: OperationSlot?, endpoint: SyncEndpoint, clock: FileClock,
                 report: (String)->Void) throws {
        if let (_,length) = incoming?.result, length != Fragment.frameSize { throw TrialError.shortTransfer }
        let frame = incoming?.receivedGeneration == endpoint.generation ? incoming : nil
        defer { frame?.discardFrame() }
        var slot = frame
        if receiver == nil, sender?.transferring != true {
            let stage = preparing ? "preparing" : "waiting"
            let clear: String?
            if preparing && port.revision != endpoint.observed {
                clear = "localChange"
            } else if let frame, frame.buffer[20] == 0x39 {
                let kind = waitingXML(frame)
                if kind == "status" || (!preparing && kind == "control") {
                    report("Clipboard file stage=\(stage) keep=\(kind)")
                    slot = nil
                    clear = nil
                } else {
                    clear = kind
                }
            } else {
                clear = preparing && frame != nil ? "incoming" : nil
            }
            if let clear {
                report("Clipboard file stage=\(stage) clear=\(clear)")
                fflush(stdout)
                guard sender?.writeInFlight != true else { throw SyncFailure.unfinished }
                finish(link)
                return
            }
            if let slot, slot.downloadReady {
                report("Clipboard file stage=\(stage) opcode=\(slot.buffer[20])")
            }
            if frame != nil { fflush(stdout) }
        }
        if preparing {
            do {
                guard let file = try port.pollCopy() else { return }
                guard port.revision == endpoint.observed else {
                    report("Clipboard file stage=preparing clear=localChange")
                    finish(link)
                    return
                }
                try sequence.requireRoom(for:FileLayout(size:file.size).frames + 3)
                let tx = SampleFileLink(status:status,selected:file,frameGuard:port.checkFrame)
                tx.syncSequence = sequence
                sender = tx
                preparing = false
                port.closeOffer()
            } catch {
                report("Clipboard local file skipped")
                finish(link)
                return
            }
        }
        if let sender {
            // Closing the confirmation window can itself deliver a clipboard change.
            if !sender.transferring && port.revision != endpoint.observed {
                report("Clipboard file stage=waiting clear=localChange")
                guard !sender.writeInFlight else { throw SyncFailure.unfinished }
                finish(link)
                return
            }
            do {
                if try sender.step(link,incoming:slot,ready:clock.ready,start:clock.start,
                                   watch:clock.watch,beatSubmitted:clock.submitted,report:report) {
                    try link.ensureVendorStopped()
                    sent += 1
                    finish(link)
                }
            } catch FileStop.expired where !sender.transferring && !sender.writeInFlight {
                report("Clipboard file paste expired")
                finish(link)
            }
            return
        }
        guard let receiver else { return }
        slot?.reverseImageRead = true
        do {
            guard try receiver.step(link,incoming:slot,ready:clock.ready,report:report) else { return }
            defer { finish(link) }
            try link.ensureVendorStopped()
            try receiver.publish { url, revision in
                let own = try port.publishFile(url,revision:revision)
                endpoint.observeImageWrite(own)
                applied += 1
            }
            report("WINDOWS_FILE_WRITTEN")
            fflush(stdout)
        } catch let failure as ReverseFileFailure where !receiver.transferring &&
            [.declined,.approvalTimeout,.changed].contains(failure) {
            finish(link)
        }
    }
}
