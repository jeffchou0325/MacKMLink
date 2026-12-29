import AppKit
import Darwin

enum SelectionFailure: Error { case pickerCancelled, pickerTimeout, missingSelection, confirmCancelled, confirmTimeout
    case name, notRegular, size, read }

// Only fixed labels are allowed in the diagnostic. Never include paths or observed values.
enum SelectionChange: String, Error, CustomStringConvertible {
    case clipboardAfterURL, finderNotFrontmost, clipboardBeforeConfirmation
    case clipboardAfterConfirmation, clipboardAfterSnapshot
    case fileStatFailed, fileLinkCount, fileSize, fileModificationTime, fileStatusTime

    var description: String { "changed reason=\(rawValue)" }
}

// No command-line or peer path. Only the dedicated Finder mode accepts a fresh file URL.
struct SelectedFile {
    let name: String
    let size: Int
    private let snapshot: FileHandle

    func read(_ range: Range<Int>) throws -> [UInt8] {
        guard range.lowerBound >= 0, range.upperBound <= size else { throw SelectionFailure.read }
        var buffer = [UInt8](repeating:0,count:range.count)
        try buffer.withUnsafeMutableBytes { raw in
            var pos = 0
            while pos < raw.count {
                let n = pread(snapshot.fileDescriptor,raw.baseAddress!.advanced(by:pos),
                              raw.count-pos,off_t(range.lowerBound+pos))
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw SelectionFailure.read }
                pos += n
            }
        }
        return buffer
    }

    enum NameRefusal: String {
        case length, character, leadingDot, leadingSpace, trailingDot, trailingSpace, reserved
    }

    static func nameRefusal(_ name: String, isDirectory: Bool = false) -> NameRefusal? {
        let allowed = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789 ._-()".utf8
        guard (1...200).contains(name.utf8.count) else { return .length }
        guard name.unicodeScalars.allSatisfy({ scalar in
            let c = scalar.value
            #if NATIVEKM_W5
            if !isDirectory && (c == 0x3007 || (0x3400...0x4DBF).contains(c) || (0x4E00...0x9FFF).contains(c)) {
                return true
            }
            #endif
            return c < 128 && (allowed.contains(UInt8(c)) || (!isDirectory && c == 0x2b))
        }) else { return .character }
        if name.hasPrefix(".") { return .leadingDot }
        if name.hasPrefix(" ") { return .leadingSpace }
        if name.hasSuffix(".") { return .trailingDot }
        if name.hasSuffix(" ") { return .trailingSpace }
        let stem = name.prefix { $0 != "." }.trimmingCharacters(in:.whitespaces).uppercased()
        if ["CON","PRN","AUX","NUL"].contains(stem) { return .reserved }
        if stem.count == 4 && (stem.hasPrefix("COM") || stem.hasPrefix("LPT")) &&
            stem.last?.isNumber == true { return .reserved }
        return nil
    }

    static func validName(_ name: String) -> Bool { nameRefusal(name) == nil }

    fileprivate init(_ url: URL, source: FinderSource? = nil, cancelled: () -> Bool = { false }, beforeRead: (Int32,Int) throws -> Void = { _,_ in }) throws {
        guard url.isFileURL, url.host == nil || url.host == "", !url.hasDirectoryPath,
              Self.validName(url.lastPathComponent) else { throw SelectionFailure.name }
        name = url.lastPathComponent
        let fd = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return Darwin.open(path,O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK | O_NOCTTY)
        }
        guard fd >= 0 else { throw SelectionFailure.notRegular }
        defer { Darwin.close(fd) }
        var before = stat()
        guard fstat(fd,&before) == 0, before.st_mode & S_IFMT == S_IFREG, before.st_nlink == 1
        else { throw SelectionFailure.notRegular }
        #if NATIVEKM_W5
        guard FileOffer.validSize(Int(before.st_size)) else { throw SelectionFailure.size }
        #else
        guard FileLayout.valid(Int(before.st_size)) else { throw SelectionFailure.size }
        #endif
        try source?.verify(fd)
        try beforeRead(fd,Int(before.st_size))
        try source?.verify(fd)
        // An unlinked private snapshot preserves the approved bytes without retaining
        // the entire file in RAM or reopening the source during a remote request.
        var pattern = Array("/private/tmp/NativeKM-send-XXXXXXXX".utf8CString)
        let temp = mkstemp(&pattern)
        guard temp >= 0 else { throw SelectionFailure.read }
        guard unlink(pattern) == 0, fcntl(temp,F_SETFD,FD_CLOEXEC) != -1 else {
            Darwin.close(temp)
            throw SelectionFailure.read
        }
        snapshot = FileHandle(fileDescriptor:temp,closeOnDealloc:true)
        size = Int(before.st_size)
        var buffer = [UInt8](repeating:0,count:min(size,Fragment.capacity))
        try buffer.withUnsafeMutableBytes { raw in
            var remaining = size
            while remaining > 0 {
                guard !cancelled() else { throw SelectionFailure.confirmCancelled }
                let n = Darwin.read(fd,raw.baseAddress!,min(remaining,raw.count))
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw SelectionFailure.read }
                var pos = 0
                while pos < n {
                    let m = Darwin.write(temp,raw.baseAddress!.advanced(by:pos),n-pos)
                    if m < 0 && errno == EINTR { continue }
                    guard m > 0 else { throw SelectionFailure.read }
                    pos += m
                }
                remaining -= n
            }
        }
        var after = stat()
        let status = fstat(fd,&after)
        try Self.verifySnapshot(before, status == 0 ? after : nil)
        try source?.verify(fd)
    }

    static func verifySnapshot(_ before: stat, _ after: stat?) throws {
        guard let after else { throw SelectionChange.fileStatFailed }
        guard after.st_nlink == 1 else { throw SelectionChange.fileLinkCount }
        guard before.st_size == after.st_size else { throw SelectionChange.fileSize }
        guard before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec
        else { throw SelectionChange.fileModificationTime }
        guard before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
              before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec
        else { throw SelectionChange.fileStatusTime }
    }

    @MainActor private static func pick(checkOnly: Bool) throws -> URL {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        app.finishLaunching()
        app.activate(ignoringOtherApps:true)
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        panel.treatsFilePackagesAsDirectories = false
        panel.title = checkOnly ? "NativeKM · 只測試選檔" : "NativeKM · 選取要傳送的檔案"
        panel.prompt = "選取"
        panel.message = "選取一個可分享的本機測試檔，不可為空檔，檔名限英文、數字、空格及 ._-()+。120 秒後取消。"
        if checkOnly {
            panel.message = "只測試能否選取一個檔案。NativeKM 不讀取檔案內容、不傳送、不接管 USB。120 秒後取消。"
        }
        let timer = Timer(timeInterval:120,repeats:false) { _ in
            MainActor.assumeIsolated { panel.cancel(nil) }
        }
        RunLoop.main.add(timer,forMode:.modalPanel)
        print(checkOnly ? "PICKER_CHECK_READY seconds=120" : "FILE_PICK_READY seconds=120")
        fflush(stdout)
        let result = panel.runModal()
        defer { timer.invalidate() }
        guard timer.isValid else { throw SelectionFailure.pickerTimeout }
        guard result == .OK else { throw SelectionFailure.pickerCancelled }
        guard panel.urls.count == 1, let url = panel.url else { throw SelectionFailure.missingSelection }
        return url
    }

    @MainActor static func checkPicker() throws {
        _ = try pick(checkOnly:true)
        print("PICKER_CHECK_SELECTED")
    }

    @MainActor static func choose() throws -> SelectedFile {
        let url = try pick(checkOnly:false)
        let file = try SelectedFile(url)
        try confirm(url,size:file.size,fromFinder:false)
        return file
    }

    @MainActor static func confirm(_ url: URL, size: Int, fromFinder: Bool) throws {
        let alert = NSAlert()
        alert.messageText = "將這個檔案傳送至 Windows 嗎？"
        let action = fromFinder ? "確認後才讀取並傳送這個檔案。" : "只傳送檔名與剛讀取的內容。"
        alert.informativeText = "\(url.path)\n\(size) bytes\n\(action)請確認允許分享，60 秒後取消。"
        alert.addButton(withTitle:"取消")
        alert.addButton(withTitle:"傳送至 Windows")
        let timeout = Timer(timeInterval:60,repeats:false) { _ in
            MainActor.assumeIsolated { NSApp.abortModal() }
        }
        RunLoop.main.add(timeout,forMode:.modalPanel)
        defer { timeout.invalidate() }
        print("Selected file confirmation pending")
        fflush(stdout)
        let response = alert.runModal()
        guard timeout.isValid else { throw SelectionFailure.confirmTimeout }
        guard response == .alertSecondButtonReturn else { throw SelectionFailure.confirmCancelled }
    }

    // Recheck the same clipboard generation around metadata access, confirmation and the read.
    static func copied(baseline: Int, revision: () -> Int, inFinder: () -> Bool,
                       load: () throws -> FinderSource, confirm: (URL,Int) throws -> Void) throws -> SelectedFile {
        let current = revision()
        guard current != baseline, inFinder() else { throw FinderFailure.source }
        let source = try load()
        let url = source.url
        guard revision() == current else { throw SelectionChange.clipboardAfterURL }
        guard inFinder() else { throw SelectionChange.finderNotFrontmost }
        let file = try SelectedFile(url,source:source,beforeRead:{ fd,size in
            var volume = statfs()
            guard fstatfs(fd,&volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0 else {
                throw SelectionFailure.notRegular
            }
            guard revision() == current else { throw SelectionChange.clipboardBeforeConfirmation }
            try confirm(url,size)
            guard revision() == current else { throw SelectionChange.clipboardAfterConfirmation }
        })
        guard revision() == current else { throw SelectionChange.clipboardAfterSnapshot }
        return file
    }
}

#if !NATIVEKM_W5
// Only program-created fixtures inside a unique temporary directory are read here.
private func snapshotChangeTests() throws {
    var before = stat()
    before.st_nlink = 1
    before.st_size = 123456
    try SelectedFile.verifySnapshot(before,before)
    func reject(_ after: stat?, _ reason: SelectionChange) throws {
        do {
            try SelectedFile.verifySnapshot(before,after)
            fatalError("accepted inconsistent snapshot")
        } catch let error as SelectionChange {
            precondition(error == reason && "Stopped: \(error)" == "Stopped: changed reason=\(reason.rawValue)")
        }
    }
    try reject(nil,.fileStatFailed)
    var after = before
    after.st_ctimespec.tv_nsec += 1
    try reject(after,.fileStatusTime)
    after = before
    after.st_ctimespec.tv_sec += 1
    try reject(after,.fileStatusTime)
    // Accumulate simultaneous changes to verify the original guard order.
    after.st_mtimespec.tv_nsec += 1
    try reject(after,.fileModificationTime)
    after.st_mtimespec.tv_nsec = before.st_mtimespec.tv_nsec
    after.st_mtimespec.tv_sec += 1
    try reject(after,.fileModificationTime)
    after.st_size += 1
    try reject(after,.fileSize)
    after.st_nlink = 2
    try reject(after,.fileLinkCount)
    print("PASS selected snapshot change reasons, nanoseconds, first rejection and redaction")
}

func selectedFileTests() throws {
    try snapshotChangeTests()
    let fm = FileManager.default
    // /var and /tmp are symlinks on macOS. Use a physical test root without
    // weakening O_NOFOLLOW_ANY or resolving the user's selection.
    let root = URL(fileURLWithPath:"/private/tmp",isDirectory:true).appendingPathComponent(UUID().uuidString,isDirectory:true)
    try fm.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
    defer { try? fm.removeItem(at:root) }
    func reject(_ url: URL) throws {
        do { _ = try SelectedFile(url); fatalError("unexpected selection") }
        catch is SelectionFailure { }
    }
    for name in ["","../escape","folder/name","a\\b","CON.txt","com1 .tmp","LPT9","x:y","file.",
                 " file","file ",".hidden","x\0y","中文.txt","x\n.txt",String(repeating:"a",count:201)] {
        precondition(!SelectedFile.validName(name))
    }
    let item = root.appendingPathComponent("Demo (1).txt")
    let bytes = Array("PrivateCanary 測試🙂\r\n".utf8)
    try Data(bytes).write(to:item)
    let captured = try SelectedFile(item)
    try Data([1,2]).write(to:item)
    precondition((try? captured.read(0..<captured.size)) == bytes)
    try runSelectedPeer(captured)
    try runSelectedPeer(captured,rejectPath:true)
    print("PASS selected snapshot, single frame, exact reference and privacy")
    for size in [Fragment.capacity-16,Transfer.chunkSize] {
        let file = root.appendingPathComponent(String(repeating:"Z",count:196)+".bin")
        var data = Data(repeating:0x41,count:size)
        data[0] = 0
        data[Fragment.capacity-17] = 0xa7
        data[size-1] = 0xff
        try data.write(to:file)
        let chosen = try SelectedFile(file)
        precondition((try? chosen.read(0..<chosen.size)) == Array(data))
        try runSelectedPeer(chosen)
        print("PASS selected binary bytes",size)
    }
    let link = root.appendingPathComponent("link.txt")
    try fm.createSymbolicLink(at:link,withDestinationURL:item)
    try reject(link)
    let parent = root.appendingPathComponent("folder")
    try fm.createSymbolicLink(at:parent,withDestinationURL:root)
    try reject(parent.appendingPathComponent(item.lastPathComponent))
    let hard = root.appendingPathComponent("hard.txt")
    try fm.linkItem(at:item,to:hard)
    try reject(hard)
    try reject(root)
    let fifo = root.appendingPathComponent("pipe")
    precondition(mkfifo(fifo.path,0o600) == 0)
    try reject(fifo)
    let limit = root.appendingPathComponent("limit.bin")
    try Data().write(to:limit)
    try reject(limit)
    try Data(repeating:0,count:Transfer.chunkSize+1).write(to:limit)
    let crossed = try SelectedFile(limit)
    precondition(crossed.size == Transfer.chunkSize+1)
    try runSelectedPeer(crossed)
    print("PASS selected names, links, directory, FIFO, empty and multi-block")
    let large = root.appendingPathComponent("PrivateCanary+progress.bin")
    try Data(repeating:0x5a,count:3*Transfer.chunkSize+1).write(to:large)
    try fileProgressTests(SelectedFile(large))
    try Data(repeating:0x5a,count:18*Transfer.chunkSize+3).write(to:large)
    try fileGapTests(SelectedFile(large))
    try fileActivityTests(SelectedFile(large))
    try Data(repeating:0x5a,count:164*1024*1024).write(to:large)
    try pendingBeatTests(SelectedFile(large))
    print("Offline selected file: temporary fixtures only. No USB, system clipboard or picker.")
}

// Only called by the offline runners. Keep the exact same snapshot for both modes.
func fileHeartbeatExperimentTests() throws {
    let root = URL(fileURLWithPath:"/private/tmp",isDirectory:true).appendingPathComponent(UUID().uuidString,isDirectory:true)
    try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
    defer { try? FileManager.default.removeItem(at:root) }
    let url = root.appendingPathComponent("PrivateCanary.bin")
    try Data().write(to:url,options:.withoutOverwriting)
    let handle = try FileHandle(forWritingTo:url)
    do {
        defer { try? handle.close() }
        for i in 0..<524 {
            try handle.write(contentsOf:Data(repeating:UInt8(truncatingIfNeeded:i),count:1048576))
        }
    }
    try exerciseFileHeartbeat(SelectedFile(url))
}

// The worker owns the open descriptor across confirmation. Only the monitor
// may approve it after checking the clipboard revision. Never block USB on disk IO.
final class PendingSnapshot: @unchecked Sendable {
    enum State { case opening, asking(Int), reading, done(SelectedFile), cancelled }
    private let condition = NSCondition()
    private var state = State.opening
    let source: FinderSource

    init(_ source: FinderSource) {
        self.source = source
        DispatchQueue.global(qos:.userInitiated).async { self.prepare() }
    }

    func current() -> State {
        condition.lock()
        defer { condition.unlock() }
        return state
    }

    func decide(_ accept: Bool) {
        condition.lock()
        defer { condition.unlock() }
        if !accept { state = .cancelled }
        else if case .asking = state { state = .reading }
        condition.signal()
    }

    private func prepare() {
        do {
            let file = try SelectedFile(source.url,source:source,cancelled:{
                if case .cancelled = self.current() { return true }
                return false
            },beforeRead:{ fd,size in
                var volume = statfs()
                guard fstatfs(fd,&volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0
                else { throw SelectionFailure.notRegular }
                condition.lock()
                defer { condition.unlock() }
                guard case .opening = state else { throw SelectionFailure.confirmCancelled }
                state = .asking(size)
                while case .asking = state { condition.wait() }
                guard case .reading = state else { throw SelectionFailure.confirmCancelled }
            })
            condition.lock()
            if case .reading = state { state = .done(file) }
            condition.unlock()
        } catch { decide(false) }
    }
}

#endif
