import AppKit

// Poll on the monitor thread just like SyncWindow. A blocking alert would stop the USB heartbeats.
@MainActor final class ReverseFileApproval: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var decision = ReverseFileLink.Decision.waiting

    @objc private func decline() { decision = .decline }
    @objc private func approve() { decision = .accept }
    func windowWillClose(_ notification: Notification) { decline() }

    private func show(_ location: String, size: Int, sending: Bool) {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        if !app.isRunning { app.finishLaunching() }
        let panel = NSWindow(contentRect:NSRect(x:0,y:0,width:540,height:380),
                             styleMask:[.titled,.closable],backing:.buffered,defer:false)
        panel.title = sending ? "NativeKM · 傳送單一檔案至 Windows" : "NativeKM · 從 Windows 接收單一檔案"
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        let title = NSTextField(labelWithString:sending ? "將這個檔案傳送至 Windows 嗎？" : "這是你剛在 Windows 複製的檔案嗎？")
        title.font = .systemFont(ofSize:16,weight:.semibold)
        let path = NSTextField(wrappingLabelWithString:location)
        path.font = .monospacedSystemFont(ofSize:13,weight:.regular)
        path.lineBreakMode = .byCharWrapping
        path.maximumNumberOfLines = 0
        path.preferredMaxLayoutWidth = 480
        let info = NSTextField(labelWithString:"\(size) bytes · 原樣傳送，未驗證檔案格式 · 60 秒後取消")
        let note = NSTextField(wrappingLabelWithString:sending ? "請核對完整路徑、檔名和大小。確認後才讀取檔案，並提供給 Windows 貼上。" : "請核對來源、檔名和大小，只接收信任的檔案。下載後會保留 Mac 暫存副本並取代剪貼簿，不會自動開啟、執行或解壓縮。")
        note.preferredMaxLayoutWidth = 480
        let cancel = NSButton(title:"取消",target:self,action:#selector(decline))
        cancel.keyEquivalent = "\u{1b}"
        let accept = NSButton(title:sending ? "傳送至 Windows" : "確認下載",target:self,action:#selector(approve))
        let buttons = NSStackView(views:[cancel,accept])
        let stack = NSStackView(views:[title,path,info,note,buttons])
        stack.orientation = .vertical
        stack.spacing = 16
        stack.alignment = .leading
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = panel.contentView!
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo:content.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo:content.centerYAnchor),
            path.widthAnchor.constraint(equalToConstant:480),
            note.widthAnchor.constraint(equalToConstant:480)
        ])
        window = panel
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps:true)
    }

    // SyncWindow already pumps all AppKit events, including stop and pause.
    func current(_ path: String, size: Int, sending: Bool) -> ReverseFileLink.Decision {
        if window == nil { show(path,size:size,sending:sending) }
        if decision != .waiting { window?.orderOut(nil) }
        return decision
    }

    func poll(_ notice: WindowsFileNotice) -> ReverseFileLink.Decision {
        if window == nil { show(notice.path,size:notice.size,sending:false) }
        for _ in 0..<16 {
            guard let event = NSApp.nextEvent(matching:.any,until:.distantPast,inMode:.default,dequeue:true) else { break }
            NSApp.sendEvent(event)
            if decision != .waiting { break }
        }
        NSApp.updateWindows()
        if decision != .waiting { window?.orderOut(nil) }
        return decision
    }

    func close() { window?.close() }
}
