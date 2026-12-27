import AppKit

final class ClipBoard {
    let board:NSPasteboard
    let test:Bool
    var seen:Int
    var revision:Int { board.changeCount }
    private(set) var syntheticRevision:Int
    init(test:Bool,desktop:Bool=false) {
        self.test=test
        board=test && !desktop ? NSPasteboard.withUniqueName() : NSPasteboard.general
        seen=board.changeCount
        syntheticRevision=seen
    }
    deinit {
        if test && board.name != NSPasteboard.Name.general { board.releaseGlobally() }
        else if test && board.changeCount==syntheticRevision && wrote { board.prepareForNewContents(with:.currentHostOnly) }
    }
    private var wrote=false
    func verifyImageReader() throws {
        guard test, revision==syntheticRevision, let image=NSImage(pasteboard:board),
              image.isValid, image.representations.contains(where: { $0.pixelsWide==513 && $0.pixelsHigh==257 }),
              revision==syntheticRevision else {throw ClipError.fixture}
    }
    func read(_ expected:Int) throws -> ClipValue {
        guard (!test || expected==syntheticRevision), expected==revision, let types=board.types, let items=board.pasteboardItems,
              items.count==1 else { throw ClipError.conflict }
        let all=types + items[0].types
        guard !all.contains(.fileURL), !all.contains(.URL) else { throw ClipError.invalid }
        if PlainTextPolicy.permits(types.map(\.rawValue)),PlainTextPolicy.permits(items[0].types.map(\.rawValue)),
           let s=items[0].string(forType:.string), revision==expected {
            return try .text(s)
        }
        guard !all.contains(.string),!all.contains(.rtf),!all.contains(.rtfd),
              !all.contains(.pdf),!all.contains(.html) else { throw ClipError.invalid }
        let raster=try MacScreenshot.read(items,boardTypes:types)
        let b=try Bitmap.encode(raster,topDown:false,dib:true)
        guard revision==expected,b.count<=Transfer.chunkSize else { throw ClipError.conflict }
        return ClipValue(kind:2,bytes:b)
    }
    func publish(_ a:ClipValue,_ expected:Int,source:Bool=false) throws -> Bool {
        let item=NSPasteboardItem()
        if a.kind==1 {
            guard item.setString(try a.decodedText(),forType:.string) else { throw ClipError.invalid }
        } else {
            let png=try a.raster().encoded(as:"public.png")
            guard png.count<=Transfer.chunkSize,item.setData(Data(png),forType:.png) else { throw ClipError.invalid }
        }
        guard revision==expected, !test || expected==syntheticRevision else { return false }
        let own=board.prepareForNewContents(with:.currentHostOnly)
        guard revision==own,board.writeObjects([item]) else { throw ClipError.conflict }
        wrote=true;syntheticRevision=own
        if !source { seen=own }
        return true
    }
}

final class ClipPanel: NSObject, NSWindowDelegate {
    private let window:NSWindow
    private let button=NSButton(title:"開始同步",target:nil,action:nil)
    private let counts=NSTextField(labelWithString:"")
    private(set) var action:UInt8=0
    private(set) var fileMode:UInt8=0
    override convenience init(){ self.init(resident:false) }
    init(resident:Bool){
        _=NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        NSApp.finishLaunching()
        window=NSWindow(contentRect:NSRect(x:0,y:0,width:510,height:170),
            styleMask:[.titled,.closable],backing:.buffered,defer:false)
        super.init()
        window.isReleasedWhenClosed=false
        window.title="NativeKM · Mac ⇄ darkroom-win"
        window.delegate=self
        let text=NSTextField(labelWithString:"只同步開始後新複製的文字及圖片，會取代另一端的剪貼簿。")
        text.frame=NSRect(x:20,y:125,width:470,height:24)
        counts.frame=NSRect(x:20,y:62,width:470,height:60)
        counts.maximumNumberOfLines=3
        button.target=self;button.action=#selector(toggle)
        button.frame=NSRect(x:170,y:17,width:160,height:36)
        for v in [text,counts,button] as [NSView] { window.contentView?.addSubview(v) }
        if resident {
            window.title="NativeKM · 剪貼簿與單檔"
            window.setFrameOrigin(NSPoint(x:0,y:0))
            button.frame=NSRect(x:190,y:17,width:130,height:34)
            for (i,label) in ["送檔至 Windows","從 Windows 收檔"].enumerated(){
                let b=NSButton(title:label,target:self,action:#selector(file(_:)))
                b.tag=i+6
                b.frame=NSRect(x:i==0 ? 8:330,y:17,width:172,height:34)
                window.contentView?.addSubview(b)
            }
        }
        window.center()
        if resident {window.setFrameOrigin(NSPoint(x:window.frame.minX,y:max(10,window.frame.minY-180)))}
        window.level = .floating
        NSApp.activate(ignoringOtherApps:true)
        window.makeKeyAndOrderFront(nil)
    }
    @objc private func file(_ button:NSButton) {
        if action != 2 {fileMode=UInt8(button.tag);action=2}
    }
    @objc func toggle(){ if action != 2 { action = action==1 ? 0 : 1;button.title=action==1 ? "暫停同步":"開始同步" } }
    func windowShouldClose(_ sender:NSWindow)->Bool { action=2;return false }
    func pump(){
        for _ in 0..<32 {
            guard let e=NSApp.nextEvent(matching:.any,until:.distantPast,inMode:.default,dequeue:true) else { break }
            NSApp.sendEvent(e)
        }
        NSApp.updateWindows()
    }
    func update(_ sent:Int,_ received:Int,_ conflicts:Int,_ skipped:Int) {
        counts.stringValue="Mac → Windows 已確認 \(sent)　　Windows → Mac 已套用 \(received)\n衝突 \(conflicts)　略過 \(skipped)　·　關閉視窗結束連線"
    }
    func close(){window.orderOut(nil)}
}
