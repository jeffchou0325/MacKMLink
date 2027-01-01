import AppKit

let sizes = [37,4097,Fragment.capacity]
func fixture(_ seed: UInt32, _ i: Int, reply: Bool) throws -> [UInt8] {
    var p = [UInt8](repeating:0,count:sizes[i])
    p[0] = 0x39
    p[1] = reply ? 0x57 : 0x4d
    for j in 2..<p.count {
        let byte = Int(seed >> (8 * (j % 4)))
        p[j] = UInt8(truncatingIfNeeded: byte + j*31 + i + (reply ? 83 : 0))
    }
    return try Fragment(serial:UInt32(i+1),message:seed,index:UInt32(i),
                        count:UInt32(sizes.count),payload:p).encoded()
}
func verify(_ frame: [UInt8], _ seed: UInt32, _ i: Int) throws {
    let item = try Fragment.parse(frame)
    guard item.message == seed, item.index == i, frame == (try fixture(seed,i,reply:true))
    else { throw TrialError.unexpectedInput }
}
func runUSB(_ link: Transport, _ seed: UInt32) throws {
    let pipes = try link.layout()
    guard pipes.map(\.address) == [8,137,10,139],
          pipes.allSatisfy({ $0.type == 2 && [512,1024].contains($0.maxPacket) })
    else { throw TrialError.unexpectedLayout }
    print("begin heartbeat")
    try exchange(link, report: { print($0) })
    let deadline = link.now + 10
    for i in sizes.indices {
        try link.ensureVendorStopped()
        let expected = try fixture(seed,i,reply:true)
        let tx = try OperationSlot(syncFrame:fixture(seed,i,reply:false))
        for attempt in 0..<8 {
            let rx = OperationSlot(dataRead: ())
            var matched = false
            var discardable = false
            rx.classifyReply = { bytes in
                let frame = Array(bytes)
                if frame != expected {
                    let sample = Data(frame)
                    let offset = sample.range(of: Data(expected.prefix(24)))?.lowerBound ?? -1
                    let nz = frame.indices.filter { frame[$0] != 0 }
                    let mismatches = frame.indices.filter { frame[$0] != expected[$0] }
                    print("mismatch count=\(mismatches.count) nonzero=\(nz.count) span=\(nz.first ?? -1)..\(nz.last ?? -1) headerOffset=\(offset)")
                }
                if i == 0 && frame.prefix(20).allSatisfy({ $0 == 0 }) && frame.suffix(20).allSatisfy({ $0 == 0 }) {
                    discardable = true
                    print("discard invalid zero envelope")
                } else if let item = try? Fragment.parse(frame), item.message != seed,
                          item.index == 0, i == 0,
                          (try? verify(frame,item.message,0)) != nil {
                    discardable = true
                    print("discard prior synthetic reply")
                } else {
                    do {
                        try verify(frame,seed,i)
                        matched = true
                    } catch {
                        print("frame rejected \(error) zeroHeader=\(frame.prefix(20).allSatisfy { $0 == 0 }) allFF=\(frame.allSatisfy { $0 == 255 })")
                    }
                }
                return (nil,"synthetic")
            }
            var pending = [OperationSlot]()
            defer { for op in pending where op.result == nil { link.cancel(op.pipe) } }
            try link.ensureVendorStopped()
            for op in (attempt == 0 ? [rx,tx] : [rx]) {
                guard link.now < deadline else { throw TrialError.timeout }
                try link.submit(op)
                pending.append(op)
            }
            while rx.result == nil || tx.result == nil {
                try rx.check()
                try tx.check()
                guard link.now < deadline else { throw TrialError.timeout }
                link.poll()
            }
            try rx.check()
            try tx.check()
            guard link.now < deadline, rx.result?.1 == Fragment.frameSize else { throw TrialError.shortTransfer }
            if matched { break }
            guard discardable, attempt < 7 else { throw TrialError.unexpectedInput }
        }
        print("USB reply matched index=\(i)")
    }
    try exchange(link, report: { print($0) })
    guard link.now < deadline else { throw TrialError.timeout }
}

do {
    var args = CommandLine.arguments
    // The app is its own main executable. Keep the CLI-only modes out of the
    // LaunchServices entry point, including login configuration and USB probes.
    if Bundle.main.bundleIdentifier=="local.nativekm.w6" && Bundle.main.bundleURL.pathExtension=="app" {
        if args.count==1 {args.append("--resident")}
        guard args.count==2,["--resident","--offline","--status-check","--input-check"].contains(args[1]) else {exit(2)}
    }
    if args.count==2 && ["--enable-login","--disable-login"].contains(args[1]) {
        try LoginItem.apply(args[1]=="--enable-login");exit(0)
    }
    // Use LaunchServices to attribute this preflight to the app, not a terminal.
    // No event subscription, permission request, USB, or resident startup.
    if args.count==2 && args[1]=="--input-check" {
        guard Bundle.main.bundleIdentifier=="local.nativekm.w6",
              Bundle.main.bundleURL.pathExtension=="app" else {exit(2)}
        print("NativeKM input-monitoring="+CapsGesture.accessStatus())
        exit(0)
    }
    if args.count==2 && args[1]=="--status-check" {
        try MainActor.assumeIsolated {
            let original=NSWorkspace.shared.frontmostApplication?.processIdentifier
            let menu=ResidentStatus()
            defer {menu.finish()}
            menu.wait("等待 USB",2.5)
            guard menu.handoff.isHidden,!menu.popover.isShown,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier==original else {throw TrialError.unexpectedInput}
            menu.wait("等待原廠退出",0.1)
            guard !menu.handoff.isHidden,!menu.popover.isShown else {throw TrialError.unexpectedInput}
            try SwitchPanel(menu:menu){_ in throw TrialError.unexpectedInput}.checkMenuMode()
        }
        exit(0)
    }
    if args.count==2 && args[1]=="--resident" {
        try MainActor.assumeIsolated {try residentLoop()}
        exit(0)
    }
    if args.count == 2, args[1] == "--offline" { try simulations(); try switchTests(); try clipTests(); try fileTests();try MainActor.assumeIsolated {try TreeFixture.test()};try LoginItem.test();try FinderService.test()
        guard NSStringFromSelector(#selector(FolderBrowser.sendToWindows(_:userData:error:))) == FinderService.message+":userData:error:"
            else {throw TrialError.unexpectedInput}
        try residentTests();try reconnectTests(); exit(0) }
    if args.count==2 && args[1]=="--caps-preview" {
        try SwitchPanel { _ in throw TrialError.unexpectedInput }.capsPreview()
        exit(0)
    }
    if args.count==2 && args[1]=="--panel-check" {
        try withDataInterface { link,service in
            try validateHeartbeatPipes(link,dataRead:true)
            let hid=try BridgeHID(siblingOf:service)
            try withExtendedLifetime(hid) {
                let panel=SwitchPanel { _ in throw TrialError.unexpectedInput }
                try panel.preview()
            }
        }
        exit(0)
    }
    guard args.count == 3, args[2].count == 8, let seed = UInt32(args[2],radix:16), seed != 0 else { exit(2) }
    switch args[1] {
    case "--direct-test": try MainActor.assumeIsolated {try residentLoop(testSeed:seed,directTest:true)}
    case "--resident-test","--resident-desktop-test":
        try MainActor.assumeIsolated {try residentLoop(testSeed:seed,desktop:args[1]=="--resident-desktop-test")}
    case "--generate":
        var out = Data()
        for i in sizes.indices { out.append(contentsOf:try fixture(seed,i,reply:false)) }
        out.append(try TreeFixture.vector(seed,false))
        try out.write(to:URL(fileURLWithPath:"mac.bin"),options:.withoutOverwriting)
    case "--verify":
        let bytes = try Data(contentsOf:URL(fileURLWithPath:"win.bin"))
        let n = Fragment.frameSize
        let batch=try TreeFixture.vector(seed,true)
        guard bytes.count == n*sizes.count+batch.count,bytes.suffix(batch.count)==batch else { throw TrialError.shortTransfer }
        for i in sizes.indices { try verify(Array(bytes[i*n..<(i+1)*n]),seed,i) }
        try MainActor.assumeIsolated {try TreeFixture.receiveVector(Data(bytes.suffix(batch.count)),seed)}
        print("PASS mac synthetic frames=3")
    case "--file-resync": try fileResync(seed)
    case "--file-stress","--file-backstress","--file-test","--file-back","--file-backlarge","--file-large","--file-drop","--file-backdrop","--file-to-win","--file-to-mac":
        try MainActor.assumeIsolated { try runFiles(args[1],seed) }
    case "--clip-test", "--clipboard", "--clip-desktop-test":
        try withHeartbeatUSB { link in
            try clipLink(link,id:seed,test:args[1] != "--clipboard",desktop:args[1]=="--clip-desktop-test")
        }
    case "--switch":
        try withDataInterface { link,service in
            let hid=try BridgeHID(siblingOf:service)
            let owner=SwitchPanel { try hid.send($0) }
            defer { owner.finish() }
            try lifecycle(link,id:seed,ticks:450,owner:owner) { print($0); fflush(stdout) }
        }
    case "--switch-test", "--switch-guard":
        try withHeartbeatUSB { link in
            let owner=SwitchProbe(simulated:args[1]=="--switch-test")
            try lifecycle(link,id:seed,ticks:8,owner:owner) { print($0); fflush(stdout) }
        }
    case "--session", "--soak":
        try withHeartbeatUSB { link in
            try lifecycle(link,id:seed,ticks:args[1]=="--soak" ? 1500 : 10) {
                print($0)
                fflush(stdout)
            }
        }
    case "--usb":
        try withHeartbeatUSB { link in try runUSB(link,seed) }
        print("PASS mac USB frames=3 heartbeat=2")
    default: exit(2)
    }
} catch {
    if let reason = error as? TrialError { print("FAIL mac \(reason)") }
    else if let reason=error as? W5Error { print("FAIL mac W5 \(reason)") }
    else if let reason=error as? ClipError { print("FAIL mac clipboard \(reason)") }
    else if let reason=error as? WireError { print("FAIL mac wire \(reason)") }
    else if let reason=error as? ScreenshotFailure { print("FAIL mac image \(reason)") }
    else { print("FAIL mac fixture") }
    if (error as? TrialError) == .timeout { exit(21) }
    exit(1)
}
