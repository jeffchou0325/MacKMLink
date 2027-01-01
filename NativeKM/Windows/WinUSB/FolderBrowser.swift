import AppKit
import CryptoKit

enum FolderFrame {
    static func seal(_ payload:[UInt8],_ key:UInt32,_ reply:Bool)->[UInt8] {
        let prefix:[UInt8]=[reply ? 1:0]+(0..<4).map{UInt8(truncatingIfNeeded:key >> ($0*8))}
        return payload+Array(SHA256.hash(data:Data(prefix+payload)))
    }
    static func open(_ raw:[UInt8],_ key:UInt32,_ reply:Bool)throws->[UInt8] {
        let body=Array(raw.dropLast(32))
        guard !body.isEmpty,raw==seal(body,key,reply) else {throw W5Error.integrity}
        return body
    }
}

// Commands carry a listing generation and row, never a path supplied by the Mac.
struct FolderPage {
    let path:String
    let names:[String]
    let more:Bool
    init(_ bytes:[UInt8]) throws {
        guard bytes.count>=3,bytes.count<=Fragment.capacity,bytes[0]==0,bytes[1]<=1,
              bytes.last==0,let text=String(bytes:bytes.dropFirst(2).dropLast(),encoding:.utf8),
              !text.unicodeScalars.contains(where:{$0.value != 0 && (CharacterSet.controlCharacters.contains($0) || (0x202a...0x202e).contains($0.value) || (0x2066...0x2069).contains($0.value))})
        else {throw W5Error.frame}
        let fields=text.components(separatedBy:"\0")
        let current=fields[0]
        func drive(_ s:String)->Bool {
            s.utf8.count==3 && (65...90).contains(s.utf8.first ?? 0) && s.hasSuffix(":\\")
        }
        func leaf(_ s:String)->Bool {
            !s.isEmpty && !s.hasSuffix(".") && !s.hasSuffix(" ") && s.rangeOfCharacter(from:CharacterSet(charactersIn:"\\/:*?\"<>|"))==nil
        }
        guard fields.count<=129, current.isEmpty || (drive(String(current.prefix(3))) &&
              (current.count==3 || current.dropFirst(3).split(separator:"\\",omittingEmptySubsequences:false).allSatisfy{leaf(String($0))})),
              fields.dropFirst().allSatisfy({current.isEmpty ? drive($0):leaf($0)}) else {throw W5Error.frame}
        path=current;names=Array(fields.dropFirst());more=bytes[1]==1
    }
    func canOfferChild(_ request:[UInt8])->Bool {
        path.utf8.count==3 && request.prefix(2)==[4,0]
    }
    static func test() throws {
        let valid=[UInt8(0),0]+Array("C:\\資料\0子目錄\0".utf8)
        let sealed=FolderFrame.seal(valid,55,true)
        var altered=sealed;altered[1]^=1
        guard try FolderFrame.open(sealed,55,true)==valid,
              (try? FolderFrame.open(sealed,56,true))==nil,
              (try? FolderFrame.open(sealed,55,false))==nil,
              (try? FolderFrame.open(altered,55,true))==nil else {throw W5Error.fixture}
        let page=try FolderPage(valid)
        guard page.names==["子目錄"],page.path=="C:\\資料",!page.more else {throw W5Error.fixture}
        let root=try FolderPage([0,0]+Array("D:\\\0".utf8))
        guard root.canOfferChild([4,0]), !root.canOfferChild([4,1]),
              !root.canOfferChild([1,0]), !page.canOfferChild([4,0]) else {throw W5Error.fixture}
        print("PASS root fallback only on initial file request")
        for invalid in [Array(valid.dropLast()),[0,2,0],[0,0,255,0],[0,0]+Array("C:\\\0..\0".utf8),[0,0]+Array("\0\\\\host\0".utf8)] {
            if (try? FolderPage(invalid)) != nil {throw W5Error.fixture}
        }
        print("PASS Windows folder page Unicode and invalid entries")
    }
}

@MainActor final class FolderBrowser:NSObject,NSTableViewDataSource,NSTableViewDelegate,NSWindowDelegate {
    private let window=NSWindow(contentRect:NSRect(x:0,y:0,width:580,height:400),styleMask:[.titled,.closable],backing:.buffered,defer:false)
    private let path=NSTextField(labelWithString:""),status=NSTextField(labelWithString:"")
    private let list=NSTableView()
    private let up=NSButton(),more=NSButton(),send=NSButton(),roots=NSButton()
    private var page:FolderPage?
    private let proceed=NSButton(),decline=NSButton()
    private var useChild=false {
        didSet {
            proceed.isHidden = !useChild;decline.isHidden = !useChild
            more.isHidden=useChild
        }
    }
    private var generation:UInt32=0
    private var command:[UInt8]?
    private(set) var source:DirectSource?
    var available=false
    var busy=false
    override init(){
        super.init()
        window.isReleasedWhenClosed=false;window.delegate=self
        let view=window.contentView!
        func button(_ b:NSButton,_ text:String,_ action:Selector,_ x:CGFloat,_ width:CGFloat){
            b.frame=NSRect(x:x,y:12,width:width,height:32);b.bezelStyle = .rounded
            b.title=text;b.target=self;b.action=action;view.addSubview(b)
        }
        button(roots,"所有磁碟",#selector(home),12,100)
        button(up,"上一層",#selector(parent),114,95)
        button(more,"下一頁",#selector(nextPage),211,95)
        button(send,"傳送到此資料夾",#selector(confirm),396,170)
        button(proceed,"繼續",#selector(requestPermission),212,86)
        button(decline,"取消",#selector(closePicker),300,88)
        proceed.isHidden=true;decline.isHidden=true
        path.frame=NSRect(x:18,y:358,width:544,height:26);path.lineBreakMode = .byTruncatingMiddle
        status.frame=NSRect(x:18,y:49,width:544,height:24)
        view.addSubview(path);view.addSubview(status)
        let scroll=NSScrollView(frame:NSRect(x:18,y:79,width:544,height:270))
        scroll.hasVerticalScroller=true;scroll.borderType = .bezelBorder
        let col=NSTableColumn(identifier:NSUserInterfaceItemIdentifier("folder"))
        col.width=515;list.addTableColumn(col);list.headerView=nil;list.rowHeight=23
        list.dataSource=self;list.delegate=self;list.target=self;list.doubleAction=#selector(enter)
        scroll.documentView=list;view.addSubview(scroll);window.center()
    }
    @objc func sendToWindows(_ board:NSPasteboard,userData:String?,error failure:AutoreleasingUnsafeMutablePointer<NSString?>){
        guard available,!busy,command==nil,source==nil else {failure.pointee="請回到 Mac 並等候目前操作完成";return}
        do {
            let (selected,count)=try FinderAccess.service(board)
            source=selected
            window.title="傳送到 Windows · "+(selected.tree.map{"已選 \(count) 項，共 \($0.nodes.count) 項"} ?? selected.offer.name)
            window.makeKeyAndOrderFront(nil);NSApp.activate(ignoringOtherApps:true)
            home()
        } catch FinderAccess.Issue.permission {
            MacPermissionReminder.shared.check()
            failure.pointee="請在 KM 檢查 Finder 自動化權限，再重新選取"
        } catch is FinderAccess.Issue {
            failure.pointee="無法核對 Finder 選取項目，請重新選取後再試"
        } catch {failure.pointee="請選擇可讀取且名稱符合限制的本機檔案或資料夾"}
    }
    func numberOfRows(in tableView:NSTableView)->Int {page?.names.count ?? 0}
    func tableView(_ tableView:NSTableView,objectValueFor column:NSTableColumn?,row:Int)->Any? {page?.names[row]}
    func windowWillClose(_ notification:Notification){
        clear()
        command=[5,0,0,0,0,0]
    }
    private func clear(){
        useChild=false;busy=false;source=nil;command=nil;page=nil;generation=0;list.reloadData()
        window.title="傳送到 Windows";path.stringValue="";path.toolTip=nil
    }
    func cancel(){window.orderOut(nil);clear()}
    private func queue(_ op:UInt8,_ row:UInt8=0){
        guard source != nil,!busy,command==nil else {return}
        useChild=false;send.title="傳送到此資料夾"
        let id=op==0 ? 0:generation
        command=[op,row]+(0..<4).map{UInt8(truncatingIfNeeded:id >> ($0*8))}
        for b in [up,more,send,roots]{b.isEnabled=false}
        status.stringValue="正在查詢 Windows…"
    }
    @objc private func home(){queue(0)}
    @objc private func parent(){queue(2)}
    @objc private func nextPage(){queue(3)}
    @objc private func enter(){
        let row=list.clickedRow
        if let page,page.names.indices.contains(row){queue(1,UInt8(row))}
    }
    @objc private func requestPermission(){if useChild && send.isEnabled {queue(4,2)}}
    @objc private func closePicker(){if useChild {window.performClose(nil)}}
    @objc private func confirm(){if send.isEnabled {queue(4,useChild ? 1:0)}}
    func take()->[UInt8]? {
        guard let cmd=command else {return nil}
        command=nil;busy=true
        return cmd
    }
    func display(_ bytes:[UInt8],_ seq:UInt32,_ request:[UInt8])throws {
        busy=false
        guard source != nil else {return};roots.isEnabled=true
        if bytes==[5] {
            guard let current=page, current.canOfferChild(request) else {throw W5Error.frame}
            page=nil;list.reloadData();generation=seq;useChild=true;send.title="改存 NativeKM";send.isEnabled=true
            status.stringValue="「繼續」需在 Windows 確認權限，或改存 "+current.path+"NativeKM（若無則建立）。"
            up.isEnabled=true
            return
        }
        if bytes==[6] || (bytes.count==1 && (1...3).contains(bytes[0])){
            page=nil;list.reloadData();path.stringValue="Windows";path.toolTip=nil
            status.stringValue=bytes==[6] ? "沒有寫入權限，請選擇其他資料夾":["","請在 Windows 系統匣允許 Mac 瀏覽，再按「所有磁碟」","無法存取或資料夾已變更，請重新選擇","已有同名檔案，未覆寫"][Int(bytes[0])]
            return
        }
        let value=try FolderPage(bytes)
        generation=seq;page=value;list.reloadData();list.deselectAll(nil)
        if !value.names.isEmpty {list.scrollRowToVisible(0)}
        path.stringValue=value.path.isEmpty ? "Windows 本機磁碟":value.path;path.toolTip=value.path
        up.isEnabled = !value.path.isEmpty;more.isEnabled=value.more;send.isEnabled=up.isEnabled
        status.stringValue=value.names.isEmpty ? "這一頁沒有可顯示的資料夾":"按兩下開啟資料夾，確認上方路徑後傳送"
    }
}
