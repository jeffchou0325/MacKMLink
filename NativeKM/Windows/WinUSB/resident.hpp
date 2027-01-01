#pragma once
#include "filelink.hpp"
#include "vendor_login.hpp"
#include "shell_transfer.hpp"
#include "cliplink.hpp"
#include <atomic>
#include <thread>
#include <future>
#include <shellapi.h>
#include <sherrors.h>
#include <commctrl.h>
#include <UIAutomation.h>
#include <ktmw32.h>
#pragma comment(lib,"KtmW32.lib")
namespace km::w6 {
inline Bytes packet(uint32_t id,uint32_t seq,uint8_t kind,uint8_t mode,uint8_t status,bool win){
    auto b=w2::pulse(id,seq,win);
    b[10]=kind;b[11]=mode;b[12]=status;
    return b;
}
inline bool validStart(const Bytes &b,uint8_t kind){
    if(b.size()!=63)return false;
    auto id=word(b.data()+2);
    auto mode=b[11];
    return id && ((kind==0xe6 && mode==11) || mode==2 || ((kind==0xe6 || kind==0xf6) && mode==9) || (kind==0xe6 ? mode==6 || mode==7 : mode<=1)) &&
           b==packet(id,0,kind,mode,0,false);
}
// Local diagnostics only. Never include key material or remote data in tray labels.
enum class LinkStep { idle, open, hello };
inline std::atomic<LinkStep> lastFailure{LinkStep::idle};
// Keep the latest live failure across handshake retries. Only fixed reason codes.
inline std::atomic<const wchar_t*> lastDisconnect{nullptr};
inline void noteDisconnect(const char *stage,const char *why){
    const wchar_t *label=nullptr;
    if(!strcmp(why,"desktopBeforeRead"))label=L"上次中斷：讀取前無法確認桌面";
    else if(!strcmp(why,"desktopAfterRead"))label=L"上次中斷：讀取後無法確認桌面";
    else if(!strcmp(why,"desktopBeforeReply"))label=L"上次中斷：回覆前無法確認桌面";
    else if(!strcmp(why,"desktopChanged"))label=L"上次中斷：資料操作時桌面變更";
    else if(!strcmp(stage,"locked"))label=L"上次中斷：鎖定控制";
    else if(!strcmp(stage,"direct"))label=L"上次中斷：同步連線";
    if(label)lastDisconnect=label;
}
inline const wchar_t *linkLabel(int connection,LinkStep issue){
    const wchar_t *labels[]={L"等待 USB 或 Mac",L"請先退出原廠 KMLink",L"已連線",L"單檔傳輸",L"等待本機桌面解鎖",L"鍵鼠連線中，正在驗證資料通道",L"僅鍵鼠可用，資料通道將自動重試",L"Windows 已鎖定，僅允許 F1 鍵鼠"};
    if(connection==0 && issue==LinkStep::open)return L"無法開啟 USB，請檢查裝置及 WinUSB 權限";
    if(connection==0 && issue==LinkStep::hello)return L"未收到有效的 Mac 連線請求";
    return labels[connection];
}
inline void tests(){
    require(!wcscmp(linkLabel(1,LinkStep::open),L"請先退出原廠 KMLink") &&
            !wcscmp(linkLabel(4,LinkStep::hello),L"等待本機桌面解鎖") &&
            wcscmp(linkLabel(0,LinkStep::hello),linkLabel(0,LinkStep::open))!=0,"linkHint");
    puts("PASS W9 direct USB vendor, desktop and handshake diagnostics");
    vendorLogin::tests();
    for(auto m:{2,6,7}){
        auto b=packet(17,0,0xe6,uint8_t(m),0,false);
        require(validStart(b,0xe6) && !validStart(b,0xf6),"modeIsolation");
        for(size_t i=0;i<63;i++){
            if(i>=2 && i<=5)continue;
            auto bad=b;bad[i]^=0x80;
            require(!validStart(bad,0xe6),"invalidHello");
        }
    }
    require(!validStart(packet(0,0,0xe6,2,0,false),0xe6) &&
            !validStart(packet(12,0,0xe6,0,0,false),0xe6),"liveFixture");
    clip::PulseProgress counts;
    counts.accept(1);
    require(counts.received==1 && counts.sent==0 && counts.confirmed==0,"lostFirstReply");
    counts.complete(1);
    require(counts.confirmed==0,"unconfirmedWrite");
    counts.accept(2);
    require(counts.received==2 && counts.sent==1 && counts.confirmed==1,"missingReply");
    auto hello=packet(55,0,0xe6,2,0,false);
    require(validStart(hello,0xe6) && hello[62]!=0x66,"helloDuringPulse");
    clip::PendingHello pending;
    require(!pending.take(hello,55,0xe6,73) && !pending.take(hello,17,0xf6,73),"restartIsolation");
    for(size_t i=0;i<hello.size();++i){
        if(i>=2 && i<=5)continue;
        auto bad=hello;bad[i]^=1;
        require(!pending.take(bad,17,0xe6,73),"restartCorrupt");
    }
    require(pending.take(hello,17,0xe6,73) && pending.deadline==10073 &&
            pending.bytes==hello && counts.confirmed==1,"restartHandoff");
    puts("PASS W6 progress and restart boundary");
    puts("PASS W6 hello role, mode, isolation and malformed bytes");
}
inline std::atomic<bool> quitting{false};
inline std::atomic<int> state{0};
enum class PasteStatus {idle,needFocus,desktop,folder,busy,changed,received,sent,noGesture,failed,clipboardBusy,collision,shellPending,shellVerified};
inline std::atomic<PasteStatus> pasteStatus{PasteStatus::idle};
// Independent of pasteStatus: a focus poll or return to Mac cannot erase a refusal.
inline std::shared_ptr<shellfile::Trace> lastShellTrace;
namespace pasteMenu {
inline void appendStatus(HMENU menu);
inline void appendRegistration(HMENU menu);
inline void handleRegistration(HWND window,int choice);
}
inline void appendShellTrace(HMENU menu){
    const auto trace=std::atomic_load(&lastShellTrace);
    if(!trace)return;
    static constexpr const wchar_t *steps[]={
        L"準備中",L"已發佈，未要求內容",L"已開始操作",L"已要求內容",L"等待取檔",L"接收中",
        L"暫存已驗證",L"已交付資料流",L"檔案總管已讀取",L"未取內容即結束",L"使用 Ctrl+V"};
    static constexpr const wchar_t *reasons[]={
        L"",L"OLE 初始化",L"剪貼簿發佈",L"剪貼簿變更",L"內容格式",L"檔案索引",L"資料媒介",
        L"尚未開始非同步操作",L"無作用中 RPC 呼叫",L"查詢 RPC 失敗",L"無呼叫程序",
        L"前景視窗",L"檔案總管身分",L"呼叫者不符",L"工作階段",L"取檔狀態",L"目的資料夾",
        L"目的地變更",L"取檔已取消",L"資料流交付",L"暫存讀取"};
    static_assert(std::size(steps)==size_t(shellfile::Step::hotkey)+1);
    static_assert(std::size(reasons)==size_t(shellfile::Refusal::read)+1);
    const auto reason=trace->first.load();
    wchar_t label[100]{};
    swprintf_s(label,L"原生貼上：%s",steps[size_t(trace->step.load())]);
    AppendMenuW(menu,MF_STRING|MF_DISABLED,0,label);
    static constexpr const wchar_t *dialogs[]={
        L"",L"擁有者不符",L"既有或已替換",L"未見標準進度列",L"未見取消按鈕",
        L"有其他控制項",L"DirectUI，未確認用途",L"狀態變更",L"同源進度列與取消按鈕",
        L"無法核對 UI Automation",L"缺少複製提示",L"缺少本次檔案或目的地識別",L"DirectUI 複製進度符合"};
    static_assert(std::size(dialogs)==size_t(shellfile::Dialog::directMatched)+1);
    const auto dialog=trace->dialog.load();
    if(dialog!=shellfile::Dialog::none){
        swprintf_s(label,L"對話框 #32770：%s",dialogs[size_t(dialog)]);
        AppendMenuW(menu,MF_STRING|MF_DISABLED,0,label);
    }
    if(reason!=shellfile::Refusal::none){
        swprintf_s(label,L"首次拒收：%s",reasons[size_t(reason)]);
        AppendMenuW(menu,MF_STRING|MF_DISABLED,0,label);
    }
}
inline std::atomic<bool> allowFolders{false};
// One atomic snapshot: direction and fraction cannot refer to different frames.
// Only the tray thread creates or paints windows. The USB loop never waits on it.
inline std::atomic<int> progressValue{0};
inline std::atomic<unsigned> progressGeneration{0};
inline void beginTransfer(bool sending){
    progressValue=sending?1:-1;
    ++progressGeneration;
}
inline int encodeProgress(uint64_t done,uint64_t total,bool send){
    require(total && done<=total && total<=UINT64_MAX/100,"progressBounds");
    return (send?1:-1)*(1+int(done*100/total));
}
// Low byte identifies the drive. A click is valid for one paste only.
inline std::atomic<uint64_t> childQuestion{0},childAnswer{0},childSerial{0};
struct ChildPrompt {
    HWND box=nullptr;
    uint64_t shown=0;
    static LRESULT CALLBACK proc(HWND w,UINT msg,WPARAM a,LPARAM b){
        if(msg==WM_MOUSEACTIVATE)return MA_NOACTIVATE;
        if(msg==WM_COMMAND && HIWORD(a)==BN_CLICKED && (LOWORD(a)==IDOK || LOWORD(a)==IDCONTINUE || LOWORD(a)==IDCANCEL)){
            auto ticket=uint64_t(GetWindowLongPtrW(w,GWLP_USERDATA));
            if(ticket && childQuestion==ticket && b && HWND(b)==GetDlgItem(w,LOWORD(a))){
                childAnswer=LOWORD(a)==IDOK?ticket:LOWORD(a)==IDCONTINUE?(ticket|128):~ticket;
                ShowWindow(w,SW_HIDE);
            }
            return 0;
        }
        return DefWindowProcW(w,msg,a,b);
    }
    ~ChildPrompt(){if(box)DestroyWindow(box);}
    void tick(){
        auto ticket=childQuestion.load();
        if(ticket==shown)return;
        if(box){DestroyWindow(box);box=nullptr;}
        shown=ticket;
        if(!ticket)return;
        WNDCLASSW wc{};
        wc.hInstance=GetModuleHandleW(nullptr);wc.lpfnWndProc=proc;
        wc.lpszClassName=L"NativeKM.ChildPrompt";wc.hbrBackground=GetSysColorBrush(COLOR_BTNFACE);
        if(!RegisterClassW(&wc) && GetLastError()!=ERROR_CLASS_ALREADY_EXISTS)return;
        RECT r{};
        if(!SystemParametersInfoW(SPI_GETWORKAREA,0,&r,0))return;
        box=CreateWindowExW(WS_EX_NOACTIVATE|WS_EX_TOPMOST|WS_EX_TOOLWINDOW,wc.lpszClassName,L"NativeKM",
            WS_POPUP|WS_BORDER,r.right-458,r.bottom-132,440,110,nullptr,nullptr,wc.hInstance,nullptr);
        if(!box)return;
        SetWindowLongPtrW(box,GWLP_USERDATA,LONG_PTR(ticket));
        wchar_t text[96]{};
        swprintf_s(text,L"%c:\\ 需要權限。繼續或改存 %c:\\NativeKM（若無則建立）？",int(ticket&255),int(ticket&255));
        CreateWindowW(L"STATIC",text,WS_CHILD|WS_VISIBLE|SS_CENTER,6,12,426,42,box,nullptr,wc.hInstance,nullptr);
        CreateWindowW(L"BUTTON",L"繼續",WS_CHILD|WS_VISIBLE,18,59,98,34,box,HMENU(INT_PTR(IDCONTINUE)),wc.hInstance,nullptr);
        CreateWindowW(L"BUTTON",L"改存 NativeKM",WS_CHILD|WS_VISIBLE,126,59,166,34,box,HMENU(INT_PTR(IDOK)),wc.hInstance,nullptr);
        CreateWindowW(L"BUTTON",L"取消",WS_CHILD|WS_VISIBLE,302,59,112,34,box,HMENU(INT_PTR(IDCANCEL)),wc.hInstance,nullptr);
        ShowWindow(box,SW_SHOWNOACTIVATE);
    }
};
struct ProgressView {
    HWND box=nullptr,label=nullptr,bar=nullptr;
    HFONT font=nullptr;
    int last=0;
    unsigned generation=0;
    ULONGLONG hideAt=0;
    ProgressView(){
        INITCOMMONCONTROLSEX init{sizeof(init),ICC_PROGRESS_CLASS};
        if(!InitCommonControlsEx(&init))return;
        RECT r{};
        if(!SystemParametersInfoW(SPI_GETWORKAREA,0,&r,0))return;
        auto instance=GetModuleHandleW(nullptr);
        // A STATIC parent would draw its own caption behind the children.
        WNDCLASSW wc{};
        wc.hInstance=instance;
        wc.lpszClassName=L"NativeKM.Transfer";
        wc.lpfnWndProc=DefWindowProcW;
        wc.hbrBackground=GetSysColorBrush(COLOR_BTNFACE);
        if(!RegisterClassW(&wc) && GetLastError()!=ERROR_CLASS_ALREADY_EXISTS)return;
        NONCLIENTMETRICSW metrics{};metrics.cbSize=sizeof(metrics);
        if(SystemParametersInfoW(SPI_GETNONCLIENTMETRICS,sizeof(metrics),&metrics,0))
            font=CreateFontIndirectW(&metrics.lfMessageFont);
        auto dc=GetDC(nullptr);
        if(!dc)return;
        auto old=font?SelectObject(dc,font):nullptr;
        RECT sample{};
        DrawTextW(dc,L"Windows → Mac    100%   請先不要切換",-1,&sample,DT_CALCRECT|DT_SINGLELINE|DT_NOPREFIX);
        if(old)SelectObject(dc,old);
        ReleaseDC(nullptr,dc);
        const int pad=std::max(16,int(sample.bottom));
        const int width=std::max(340,int(sample.right)+4*pad);
        const int height=5*pad;
        box=CreateWindowExW(WS_EX_TOOLWINDOW|WS_EX_TOPMOST|WS_EX_NOACTIVATE|WS_EX_LAYERED|WS_EX_TRANSPARENT,
            wc.lpszClassName,L"NativeKM.Transfer",WS_POPUP|WS_BORDER|WS_CLIPCHILDREN,
            r.right-width-pad,r.bottom-height-pad,width,height,nullptr,nullptr,instance,nullptr);
        if(!box)return;
        SetLayeredWindowAttributes(box,0,250,LWA_ALPHA);
        label=CreateWindowExW(0,L"STATIC",L"",WS_CHILD|WS_VISIBLE|SS_CENTER|SS_CENTERIMAGE|SS_NOPREFIX,
            pad,pad/2,width-2*pad,2*pad,box,nullptr,instance,nullptr);
        if(font && label)SendMessageW(label,WM_SETFONT,reinterpret_cast<WPARAM>(font),TRUE);
        bar=CreateWindowExW(0,PROGRESS_CLASSW,L"",WS_CHILD|WS_VISIBLE|PBS_SMOOTH,
            pad,3*pad,width-2*pad,pad,box,nullptr,instance,nullptr);
    }
    ~ProgressView(){if(box)DestroyWindow(box);if(font)DeleteObject(font);}
    void tick(){
        if(!box || !label || !bar)return;
        const auto current=progressGeneration.load();
        int value=progressValue.load();
        bool fresh=current!=generation;
        if(!fresh && value==last){
            if(hideAt && GetTickCount64()>=hideAt){ShowWindow(box,SW_HIDE);hideAt=0;}
            return;
        }
        generation=current;
        last=value;
        int step=std::abs(value)-1;
        wchar_t text[100]{};
        if(step==108)wcscpy_s(text,L"Windows 未確認寫入，請檢查目的地");
        else if(step==107)wcscpy_s(text,L"已取消，未寫入目的檔");
        else if(step==106)wcscpy_s(text,L"暫存已驗證，等候 Windows 授權");
        else if(step==105)wcscpy_s(text,L"此位置無法寫入，請另選資料夾");
        else if(step==104)wcscpy_s(text,L"暫存已驗證，請確認檔案總管結果");
        else if(step==103)wcscpy_s(text,L"已有同名檔案，未覆寫");
        else if(step==102)wcscpy_s(text,L"NativeKM   傳輸已中止");
        else if(step==101)wcscpy_s(text,value<0?L"Mac → Windows   已寫入目的檔":L"Windows → Mac   傳輸已驗證");
        else if(step==100)wcscpy_s(text,L"NativeKM   正在核對內容");
        else swprintf_s(text,L"%s    %d%%   請先不要切換",value>0?L"Windows → Mac":L"Mac → Windows",step);
        SetWindowTextW(label,text);
        SendMessageW(bar,PBM_SETPOS,WPARAM(step>=102?0:std::min(step,100)),0);
        if(fresh || !IsWindowVisible(box) || IsIconic(box) || step>=101){
            MONITORINFO monitor{};monitor.cbSize=sizeof(monitor);
            RECT bounds{};
            if(GetMonitorInfoW(MonitorFromWindow(GetForegroundWindow(),MONITOR_DEFAULTTOPRIMARY),&monitor)
                && GetWindowRect(box,&bounds)){
                const auto &area=monitor.rcWork;
                if(IsIconic(box))ShowWindow(box,SW_SHOWNOACTIVATE);
                SetWindowPos(box,HWND_TOPMOST,std::max(area.left,area.right-(bounds.right-bounds.left)-16),
                    std::max(area.top,area.bottom-(bounds.bottom-bounds.top)-16),0,0,
                    SWP_SHOWWINDOW|SWP_NOSIZE|SWP_NOACTIVATE|SWP_NOOWNERZORDER);
                RedrawWindow(box,nullptr,nullptr,RDW_INVALIDATE|RDW_ALLCHILDREN|RDW_UPDATENOW);
            }else ShowWindow(box,SW_SHOWNOACTIVATE);
        }
        hideAt=step>=101?GetTickCount64()+6000:0;
    }
};
// SmartData has a tray command owner even when it has no visible main window.
// Ask only after local consent. The resident loop still waits for vendorActive()==false.
namespace handoff {
constexpr UINT iconId=0x543,exitId=0x8004;
enum class Result { idle, ambiguous, unavailable, changed, denied, pending, stillRunning, released };
inline Result result=Result::idle; // tray thread only
inline ULONGLONG sentAt=0;
struct Search {
    HWND window=nullptr;
    DWORD pid=0;
    unsigned count=0;
};
inline BOOL CALLBACK collect(HWND w,LPARAM param){
    wchar_t cls[128]{};
    if(!GetClassNameW(w,cls,128) || wcscmp(cls,L"SmartKMCCableWinClass"))return TRUE;
    auto &found=*reinterpret_cast<Search*>(param);
    ++found.count;
    found.window=w;
    GetWindowThreadProcessId(w,&found.pid);
    return TRUE;
}
inline bool trayOwner(HWND w,DWORD pid){
    DWORD owner=0,sid=0;
    if(!w || !pid || !GetWindowThreadProcessId(w,&owner) || owner!=pid ||
       !ProcessIdToSessionId(pid,&sid) || sid!=WTSGetActiveConsoleSessionId() ||
       GetWindow(w,GW_OWNER) || !IsWindowEnabled(w))return false;
    NOTIFYICONIDENTIFIER icon{};
    icon.cbSize=sizeof(icon);icon.hWnd=w;icon.uID=iconId;
    RECT rect{};
    return Shell_NotifyIconGetRect(&icon,&rect)==S_OK && !IsRectEmpty(&rect);
}
template<class Check,class Send>
inline Result dispatch(const Search &found,Check check,Send send){
    if(found.count!=1 || !found.pid || !found.window)return Result::ambiguous;
    if(!check())return Result::changed;
    return send(found.window,WM_COMMAND,MAKEWPARAM(exitId,0),0)?Result::pending:Result::denied;
}
inline Result request(){
    Search found;
    if(!EnumWindows(collect,reinterpret_cast<LPARAM>(&found)) || found.count!=1)return Result::ambiguous;
    if(!trayOwner(found.window,found.pid))return Result::unavailable;
    Handle process(OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION|SYNCHRONIZE,FALSE,found.pid));
    wchar_t path[MAX_PATH]{};DWORD n=MAX_PATH;
    auto expected=vendorLogin::executable();
    if(!process.h || !QueryFullProcessImageNameW(process.h,0,path,&n) ||
       _wcsicmp(path,expected.c_str()))return Result::changed;
    w5::local(expected);
    Handle binary(CreateFileW(expected.c_str(),GENERIC_READ,FILE_SHARE_READ,nullptr,OPEN_EXISTING,
                              FILE_FLAG_OPEN_REPARSE_POINT,nullptr));
    vendorLogin::verify(binary.h);
    return dispatch(found,[&]{
        Search again;
        return w3::consoleReady() && state==1 && !quitting &&
            EnumWindows(collect,reinterpret_cast<LPARAM>(&again)) && again.count==1 &&
            again.window==found.window && again.pid==found.pid &&
            WaitForSingleObject(process.h,0)==WAIT_TIMEOUT && trayOwner(found.window,found.pid);
    },PostMessageW);
}
inline Result observe(Result previous,bool active,ULONGLONG elapsed){
    if(previous!=Result::pending && previous!=Result::stillRunning)return previous;
    if(!active)return Result::released;
    return elapsed>=15000?Result::stillRunning:Result::pending;
}
inline void append(HMENU menu){
    if(result==Result::pending || result==Result::stillRunning){
        try{result=observe(result,vendorActive(),GetTickCount64()-sentAt);}
        catch(...){result=Result::unavailable;}
    }
    if(result==Result::released && state==1)result=Result::idle;
    const wchar_t *labels[]={L"",L"找不到唯一的原廠控制視窗",L"無法確認原廠系統匣圖示",
        L"原廠版本、路徑或視窗不符",L"Windows 拒絕退出請求",
        L"已送出退出請求，請查看原廠確認框",L"原廠仍在執行，請檢查原廠系統匣",
        L"原廠已退出，請查看連線狀態"};
    if(result!=Result::idle)AppendMenuW(menu,MF_STRING|MF_DISABLED,0,labels[static_cast<unsigned>(result)]);
    if(state==1 && result!=Result::pending)
        AppendMenuW(menu,MF_STRING,2,L"請原廠正常退出");
}
inline void tests(){
    Search found{reinterpret_cast<HWND>(UINT_PTR(42)),123,1};
    int sent=0;
    auto post=[&](HWND w,UINT msg,WPARAM wp,LPARAM lp){
        require(w==found.window && msg==WM_COMMAND && wp==0x8004 && !lp,"exitCommand");
        return ++sent==1;
    };
    auto ok=[]{return true;};
    for(unsigned count:{0u,2u}){
        found.count=count;
        require(dispatch(found,ok,post)==Result::ambiguous,"exitAmbiguous");
    }
    found.count=1;
    require(dispatch(found,[]{return false;},post)==Result::changed && sent==0,"exitChanged");
    require(dispatch(found,ok,post)==Result::pending && dispatch(found,ok,post)==Result::denied && sent==2,"exitSend");
    require(observe(Result::pending,true,14999)==Result::pending &&
            observe(Result::pending,true,15000)==Result::stillRunning &&
            observe(Result::stillRunning,false,15001)==Result::released && sent==2,"exitWait");
    puts("PASS SmartData synthetic tray exit, identity refusal, failed post, timeout and release");
}
}
inline void requestHandoff(){
    if(!w3::consoleReady() || state!=1 || handoff::result==handoff::Result::pending ||
       MessageBoxW(nullptr,L"請先確認原廠未在傳檔。要請原廠正常退出嗎？",
                   L"NativeKM",MB_YESNO|MB_DEFBUTTON2)!=IDYES)return;
    try{handoff::result=handoff::request();handoff::sentAt=GetTickCount64();}
    catch(...){handoff::result=handoff::Result::changed;}
}
namespace preference {
inline std::atomic<ULONGLONG> returnUntil{0};
inline bool returnRequested(){return GetTickCount64()<returnUntil.load();}
struct Notice {
    bool shown=false;
    bool due(bool blocked,bool unlocked){
        if(!blocked || !unlocked || shown)return false;
        shown=true;
        return true;
    }
};
inline bool safeBoundary(bool requested,unsigned route,unsigned action,bool pending){
    return requested && !route && !action && !pending;
}
inline void tests(){
    Notice n;
    require(!n.due(true,false) && !n.due(false,true) &&
            n.due(true,true) && !n.due(true,true),"priorityNotice");
    require(safeBoundary(true,0,0,false) && !safeBoundary(false,0,0,false) &&
            !safeBoundary(true,1,0,false) && !safeBoundary(true,0,4,false) &&
            !safeBoundary(true,0,0,true),"vendorBoundary");
    puts("PASS W9 one-shot notice and idle return gate");
}

}
namespace shellMoveJob {inline void appendTrace(HMENU);}
inline LRESULT CALLBACK trayProc(HWND w,UINT msg,WPARAM a,LPARAM b){
    if(msg==WM_APP+1 && (b==WM_RBUTTONUP || b==WM_LBUTTONUP)){
        auto menu=CreatePopupMenu();
        if(!menu)return 0;
        const auto connection=state.load();
        AppendMenuW(menu,MF_STRING|MF_DISABLED,0,linkLabel(connection,lastFailure.load()));
        if(auto message=lastDisconnect.load())AppendMenuW(menu,MF_STRING|MF_DISABLED,0,message);
        const wchar_t *pasteLabels[]={L"",L"單檔：等待桌面或資料夾取得焦點",L"單檔：桌面已就緒，請按 Ctrl+V",
            L"單檔：資料夾已就緒，請按 Ctrl+V",L"單檔：Ctrl+V 註冊失敗",L"單檔：剪貼簿已變更，已取消",
            L"單檔：已收到 Ctrl+V",L"單檔：已驗證並寫入目的檔",L"單檔：切回前未收到 Ctrl+V",L"單檔：傳輸中斷",
            L"單檔：已寫入，剪貼簿忙碌",L"單檔：已有同名檔案，未覆寫",
            L"單檔：檔案總管已要求內容",L"單檔：暫存已驗證，請確認檔案總管結果"};
        auto lastPaste=pasteStatus.load();
        if(lastPaste!=PasteStatus::idle)AppendMenuW(menu,MF_STRING|MF_DISABLED,0,pasteLabels[static_cast<unsigned>(lastPaste)]);
        appendShellTrace(menu);
        shellMoveJob::appendTrace(menu);
        pasteMenu::appendStatus(menu);
        if(state==2)AppendMenuW(menu,MF_STRING|(allowFolders?MF_CHECKED:MF_UNCHECKED),
            4,L"允許 Mac 瀏覽本機資料夾及傳入檔案（本次連線）");
        pasteMenu::appendRegistration(menu);
        const auto loginBefore=loginStatus();
        appendLogin(menu,loginBefore);
        const auto vendorBefore=vendorLogin::status();
        vendorLogin::append(menu,vendorBefore);
        handoff::append(menu);
        if(preference::returnRequested())AppendMenuW(menu,MF_STRING,14,L"取消等待釋放 USB");
        if(connection!=3 && !preference::returnRequested())
            AppendMenuW(menu,MF_STRING,13,L"閒置時釋放 USB 並結束 NativeKM…");
        AppendMenuW(menu,MF_STRING,1,L"結束 NativeKM");
        POINT pt{};GetCursorPos(&pt);SetForegroundWindow(w);
        int choice=TrackPopupMenu(menu,TPM_RETURNCMD|TPM_NONOTIFY,pt.x,pt.y,0,w,nullptr);
        DestroyMenu(menu);
        if(choice==8)vendorLogin::choose(w,vendorBefore);
        if(choice==7 && w3::consoleReady())toggleLogin(w,loginBefore);
        if(choice==5 || choice==6)pasteMenu::handleRegistration(w,choice);
        if(choice==4 && state==2 && w3::consoleReady())allowFolders=!allowFolders;
        if(choice==2 && state==1)requestHandoff();
        if(choice==14)preference::returnUntil=0;
        if(choice==13 && state!=3 && w3::consoleReady() &&
           MessageBoxW(w,L"請先完成傳輸並將控制權切回 Mac。要在閒置時釋放 USB 並結束 NativeKM 嗎？最多等候 30 秒。不會自動開啟原廠程式。",
              L"NativeKM",MB_YESNO|MB_DEFBUTTON2)==IDYES && w3::consoleReady() && state!=3)
            preference::returnUntil=GetTickCount64()+30000;
        if(choice==1){preference::returnUntil=0;quitting=true;}
        return 0;
    }
    if(msg==WM_CLOSE){quitting=true;return 0;}
    return DefWindowProcW(w,msg,a,b);
}
inline HICON appIcon(int pixels){
    return static_cast<HICON>(LoadImageW(GetModuleHandleW(nullptr),MAKEINTRESOURCEW(101),
                                         IMAGE_ICON,pixels,pixels,LR_SHARED));
}
inline void tray(){
    WNDCLASSW wc{};wc.hInstance=GetModuleHandleW(nullptr);wc.lpfnWndProc=trayProc;wc.lpszClassName=L"NativeKM.Resident";
    wc.hIcon=appIcon(GetSystemMetrics(SM_CXICON));
    HWND window=RegisterClassW(&wc)?CreateWindowExW(0,wc.lpszClassName,L"NativeKM",0,0,0,0,0,nullptr,nullptr,wc.hInstance,nullptr):nullptr;
    NOTIFYICONDATAW icon{};icon.cbSize=sizeof(icon);icon.hWnd=window;icon.uID=1;
    icon.uFlags=NIF_MESSAGE|NIF_ICON|NIF_TIP;icon.uCallbackMessage=WM_APP+1;
    icon.hIcon=appIcon(GetSystemMetrics(SM_CXSMICON));
    wcscpy_s(icon.szTip,L"NativeKM");
    if(!window || !icon.hIcon || !Shell_NotifyIconW(NIM_ADD,&icon)){quitting=true;return;}
    if(auto console=GetConsoleWindow()){
        DWORD pid=0;GetWindowThreadProcessId(console,&pid);
        DWORD processes[2]{};
        if(GetConsoleProcessList(processes,2)==1 && processes[0]==GetCurrentProcessId())ShowWindow(console,SW_HIDE);
    }
    MSG msg{};
    ProgressView display;
    ChildPrompt prompt;
    preference::Notice notice;
    ULONGLONG pollAt=0;
    while(!quitting){
        display.tick();prompt.tick();
        if(!notice.shown && state==1 && GetTickCount64()>=pollAt){
            pollAt=GetTickCount64()+1500;
            if(notice.due(true,w3::consoleReady())){
                auto alert=icon;
                alert.uFlags=NIF_INFO;alert.dwInfoFlags=NIIF_INFO;
                wcscpy_s(alert.szInfoTitle,L"NativeKM 正在等待原廠退出");
                wcscpy_s(alert.szInfo,L"請確認沒有傳檔，再從系統匣選「請原廠正常退出」。");
                Shell_NotifyIconW(NIM_MODIFY,&alert);
            }
        }
        if(PeekMessageW(&msg,nullptr,0,0,PM_REMOVE)){TranslateMessage(&msg);DispatchMessageW(&msg);}
        else Sleep(40);
    }
    Shell_NotifyIconW(NIM_DELETE,&icon);DestroyWindow(window);
}

// This worker is the sole USB owner during the Windows confirmation dialog.
// No transfer is started until both sides have returned control to the Mac.
inline void preparation(Session &link,uint32_t id,uint8_t mode,bool test,std::atomic<int> &ready){
    auto start=GetTickCount64(),deadline=start+10000;
    for(uint32_t seq=1;seq<=3000;seq++){
        Bytes b(63);
        link.transfer(0x8b,b,deadline);
        auto received=GetTickCount64();
        auto request=b[12];
        require(request<=1 && b==packet(id,seq,0xe7,mode,request,false),"prepareRequest");
        require(received-start<240000 && !quitting && (test || w3::consoleReady()),"prepareDesktop");
        int progress=ready.load();
        uint8_t answer=progress==1?4:progress<0?3:request;
        b=packet(id,seq,0xe7,mode,answer,true);
        link.transfer(10,b,deadline);
        deadline=received+10000;
        if(progress)return;
    }
    throw Failure{"prepareTimeout",0};
}
#include "direct.hpp"
// 0xea is a route-only exchange. No clipboard, OLE or folder permissions
// are constructed before both sides finish their independent data probes.
inline bool splitDesktop(){
    DWORD sid=0;
    return !quitting && ProcessIdToSessionId(GetCurrentProcessId(),&sid) && sid &&
           sid==WTSGetActiveConsoleSessionId() && w3::consoleReady();
}
inline uint8_t splitRequest(const Bytes &b,uint32_t id,uint32_t seq,uint8_t previous){
    require(b.size()==63 && b[11]<=2 && b[12]<=2 && (!previous || previous==b[12]) &&
            b==packet(id,seq,0xea,b[11],b[12],false),"splitRequest");
    return b[12];
}
template<class Transfer>
uint8_t splitProbe(uint32_t id,Transfer transfer){
    try{
        for(unsigned round=0;round<6;++round){
            Bytes raw(frameSize);
            const unsigned i=round==0?2:round-1;
            auto marker=[&](bool win){
                return round<4?fixture(id,i,win):w2::control(id,round-3,win);
            };
            transfer(0x89,raw);
            require(raw==marker(false),"splitMarker");
            auto reply=marker(true);
            transfer(8,reply);
        }
        return 1;
    }catch(const Failure &e){
        if((!strcmp(e.where,"transferTimeout") && e.code==WAIT_TIMEOUT) ||
           ((!strcmp(e.where,"complete") || !strcmp(e.where,"submit")) &&
            (e.code==ERROR_SEM_TIMEOUT || e.code==ERROR_DEVICE_NOT_CONNECTED ||
             e.code==ERROR_GEN_FAILURE || e.code==ERROR_OPERATION_ABORTED)))return 2;
        throw;
    }
}
inline void splitTests(){
    constexpr uint32_t id=57;
    require(validStart(packet(id,0,0xe6,11,0,false),0xe6) &&
            !validStart(packet(id,0,0xf6,11,0,false),0xf6),"splitMode");
    auto r=packet(id,2,0xea,1,2,false);
    require(splitRequest(r,id,2,0)==2,"splitHID");
    for(size_t i=0;i<r.size();++i){
        auto bad=r;bad[i]^=0x80;
        bool rejected=false;
        try{splitRequest(bad,id,2,0);}catch(const Failure &){rejected=true;}
        require(rejected,"splitCorruption");
    }
    unsigned n=0;
    auto ok=splitProbe(id,[&](uint8_t ep,Bytes &b){
        const auto round=n/2;
        bool win=n%2!=0;
        require(ep==(win?8:0x89),"splitEndpoint");
        auto expected=round<4?fixture(id,round?round-1:2,win):w2::control(id,round-3,win);
        if(win)require(b==expected,"splitReply");else b=expected;
        ++n;
    });
    require(ok==1 && n==12,"splitReady");
    require(splitProbe(id,[](uint8_t,Bytes &){throw Failure{"transferTimeout",WAIT_TIMEOUT};})==2,"splitTimeout");
    bool rejected=false;
    try{splitProbe(id,[](uint8_t,Bytes &){});}catch(const Failure &){rejected=true;}
    require(rejected,"splitMarkerCheck");
    puts("PASS 9.1 Windows split startup and control frame validation");
}
template<class Link,class Desktop>
bool splitExchange(Link &link,uint32_t id,clip::PendingHello &pending,Desktop ready,bool live=false){
    auto deadline=GetTickCount64()+10000;
    std::atomic<bool> stop{false};
    auto launch=[&](uint32_t probeID){
        const auto bulkDeadline=GetTickCount64()+10000;
        return std::async(std::launch::async,[&,probeID,bulkDeadline]{
            return splitProbe(probeID,[&](uint8_t ep,Bytes &b){
                require(!stop && ready(),"probeDesktop");
                if(GetTickCount64()>=bulkDeadline)throw Failure{"transferTimeout",WAIT_TIMEOUT};
                link.probeTransfer(ep,b,bulkDeadline);
                require(!stop && ready(),"probeDesktop");
            });
        });
    };
    uint32_t probeID=id;
    auto worker=launch(probeID);
    struct Stop {std::atomic<bool> &flag; ~Stop(){flag=true;}} cleanup{stop};
    uint8_t local=0,remote=0;
    state=5;
    for(uint32_t seq=1;seq<UINT32_MAX;++seq){
        auto permitted=[&]{return ready() || (live && !quitting && !worker.valid() &&
            w3::consoleState(true)==w3::Desktop::locked);};
        require(permitted(),"splitDesktop");
        Bytes b(63);
        link.transfer(0x8b,b,deadline);
        auto received=link.completion();
        require(received<deadline && permitted(),"splitReceive");
        if(pending.take(b,id,0xe6,received))return false;
        if(b[12]==3){
            require(local && remote && (local==2 || remote==2) && !worker.valid() &&
                    b[11]<=2 && b==packet(id,seq,0xea,b[11],3,false),"retryBarrier");
            if(live && b[11]!=2 && w3::consoleState(true)==w3::Desktop::locked)
                throw LockEdge{seq,received,deadline};
            auto ack=packet(id,seq,0xea,b[11],3,true);
            require(ready(),"retryDesktop");
            link.transfer(10,ack,deadline);
            require(link.completion()<deadline && ready(),"retryReply");
            deadline=received+10000;
            if(b[11]==2)return false;
            local=remote=0;
            probeID=probeID==UINT32_MAX?1:probeID+1;
            worker=launch(probeID);
            state=5;
            continue;
        }
        remote=splitRequest(b,id,seq,remote);
        if(!local && worker.wait_for(std::chrono::milliseconds(0))==std::future_status::ready)
            local=worker.get();
        if(local==2 || remote==2)state=6;
        if(live && !worker.valid() && b[11]!=2 && w3::consoleState(true)==w3::Desktop::locked)
            throw LockEdge{seq,received,deadline};
        auto reply=packet(id,seq,0xea,b[11],local,true);
        require(ready(),"splitGrant");
        link.transfer(10,reply,deadline);
        require(link.completion()<deadline && ready(),"splitReply");
        deadline=received+10000;
        if(b[11]==2 || (!b[11] && preference::returnRequested()))return false;
        if(!b[11] && remote==1 && local==1)return true;
    }
    throw Failure{"splitSequence",0};
}


inline bool splitStartup(Session &link,uint32_t id,clip::PendingHello &pending){
    return splitExchange(link,id,pending,splitDesktop,true);
}

// Hold the bulk read until the real control loop has granted and returned HID.
inline void splitConcurrentTest(){
    struct Stalled {
        std::atomic<bool> entered{false},released{false};
        uint32_t seq=1;
        ULONGLONG completion()const{return GetTickCount64();}
        void probeTransfer(uint8_t ep,Bytes &,ULONGLONG until){
            require(ep==0x89,"splitTestRead");
            entered=true;
            while(!released && GetTickCount64()<until)Sleep(1);
            require(released,"splitTestDeadlock");
            throw Failure{"transferTimeout",WAIT_TIMEOUT};
        }
        void transfer(uint8_t ep,Bytes &b,ULONGLONG until){
            uint8_t route=seq==2?1:seq==4?2:0;
            if(ep==0x8b){
                while(!entered && GetTickCount64()<until)Sleep(1);
                require(entered && seq<=4,"splitTestStart");
                b=packet(57,seq,0xea,route,seq==1?0:2,false);
            }else{
                require(ep==10 && b==packet(57,seq,0xea,route,0,true),"splitTestGrant");
                if(seq==4)released=true;
                ++seq;
            }
        }
    } link;
    clip::PendingHello pending;
    const auto prior=state.load();
    require(!splitExchange(link,57,pending,[]{return true;}) && link.seq==5 &&
            state==6,"splitTestExit");
    state=prior;
    struct Recovery {
        unsigned transfers=0;
        uint32_t seq=1;
        uint8_t phase=0;
        bool retry=false,early=false;
        ULONGLONG completion()const{return GetTickCount64();}
        void probeTransfer(uint8_t ep,Bytes &b,ULONGLONG){
            if(!transfers++)throw Failure{"transferTimeout",WAIT_TIMEOUT};
            unsigned round=(transfers-2)/2;
            bool win=ep==8;
            auto expected=round<4?fixture(58,round?round-1:2,win):w2::control(58,round-3,win);
            if(win)require(b==expected,"retryPayload");else b=expected;
        }
        void transfer(uint8_t ep,Bytes &b,ULONGLONG){
            if(ep==0x8b){
                require(seq<2000,"retryStalled");
                Sleep(1);
                b=packet(57,seq,0xea,retry?0:1,early?3:phase,false);
            }else{
                require(ep==10 && b==packet(57,seq,0xea,retry?0:1,b[12],true),"retryControl");
                if(phase==3){
                    require(b[12]==3,"retryAck");
                    retry=true;phase=1;
                }else if(!retry)phase=(phase==2 && b[12]==2)?3:2;
                ++seq;
            }
        }
    } recovery;
    require(splitExchange(recovery,57,pending,[]{return true;}) &&
            recovery.retry && recovery.transfers==13,"retryRestore");
    Recovery invalid;
    invalid.early=true;
    bool refused=false;
    try{splitExchange(invalid,57,pending,[]{return true;});}
    catch(const Failure &e){refused=!strcmp(e.where,"retryBarrier");}
    require(refused,"earlyRetry");
    state=prior;
    puts("PASS 9.1 Windows recovery, fresh probe ID and early retry refusal");
    puts("PASS 9.1 Windows F1 round trip with blocked bulk read");
}

// Only an established, previously unlocked session can reach this loop.
// No new hello, clipboard actions, probe retries or data endpoints here.
template<class Link,class DesktopState>
void lockedHID(Link &link,uint32_t id,LockEdge edge,DesktopState desktop){
    using D=w3::Desktop;
    require(desktop()==D::locked,"lockEntry");
    auto notice=packet(id,edge.seq,0xeb,0,0,true);
    link.transfer(10,notice,edge.deadline);
    require(link.completion()<edge.deadline,"lateLock");
    auto deadline=edge.received+10000;
    bool initial=true;
    for(auto seq=edge.seq+1;seq && seq<UINT32_MAX;++seq){
        require(!quitting && desktop()!=D::unavailable,"lockSession");
        Bytes b(63);
        link.transfer(0x8b,b,deadline);
        const auto received=link.completion();
        require(received<deadline && b.size()==63 && b[11]<=2 &&
                (!initial || b[11]!=1) && b==packet(id,seq,0xeb,b[11],0,false),"lockFrame");
        const auto current=desktop();
        require(!quitting && current!=D::unavailable,"lockIdentity");
        const bool unlocked=current==D::unlocked;
        auto reply=packet(id,seq,0xeb,unlocked?0:b[11],unlocked?1:0,true);
        link.transfer(10,reply,deadline);
        require(link.completion()<deadline,"lateLockReply");
        if(unlocked || b[11]==2)return;
        initial=false;
        deadline=received+10000;
    }
    throw Failure{"lockSequence",0};
}

inline void lockedTests(){
    using D=w3::Desktop;
    require(w3::classifyDesktop(2,2,2,WTSActive,WTS_SESSIONSTATE_LOCK)==D::locked &&
            w3::classifyDesktop(2,2,2,WTSActive,WTS_SESSIONSTATE_UNLOCK)==D::unlocked &&
            w3::classifyDesktop(2,2,3,WTSActive,WTS_SESSIONSTATE_LOCK)==D::unavailable &&
            w3::classifyDesktop(2,2,2,WTSDisconnected,WTS_SESSIONSTATE_LOCK)==D::unavailable &&
            w3::classifyDesktop(2,2,2,WTSActive,-1)==D::unavailable,"lockClassify");
    struct MockLock {
        uint32_t seq=9;
        int fault=-1;
        bool unlocking=false;
        ULONGLONG completion()const{return GetTickCount64();}
        void transfer(uint8_t ep,Bytes &b,ULONGLONG until){
            require(seq<=13 && until>completion() && b.size()==63,"lockTestDeadline");
            uint8_t route=seq<=10?0:1;
            if(ep==0x8b){
                b=packet(71,seq,0xeb,route,0,false);
                if(seq==10 && fault==63)b[11]=1;
                if(seq==11 && fault>=0 && fault<63)b[size_t(fault)]^=0x80;
                unlocking=seq==13;
            }else{
                require(ep==10 && b==packet(71,seq,0xeb,unlocking?0:route,unlocking?1:0,true),"lockTestReply");
                ++seq;
            }
        }
    };
    for(int i=-1;i<=63;++i){
        MockLock link;
        link.fault=i;
        auto now=GetTickCount64();
        bool rejected=false;
        try{lockedHID(link,71,{9,now,now+10000},[&]{return link.unlocking?D::unlocked:D::locked;});}
        catch(const Failure &e){require(!strcmp(e.where,"lockFrame"),"lockFault");rejected=true;}
        require(i<0?(!rejected && link.seq==14):(rejected && link.seq<=11),"lockTest");
    }
    puts("PASS locked Windows HID only, neutral first, session change and 63 frame faults");
}

inline void run(uint32_t testSeed=0,bool desktop=false,bool directTest=false,bool configureLogin=false){
    bool test=testSeed!=0;
    uint8_t kind=test?(desktop?0xf7:0xf6):0xe6;
    Handle mutex(CreateMutexW(nullptr,FALSE,L"Local\\NativeKM.W6"));
    require(mutex.h && GetLastError()!=ERROR_ALREADY_EXISTS,"residentBusy");
    std::thread ui;
    if(!test && configureLogin)initializeLogin();
    if(!test)ui=std::thread(tray);
    struct Join {std::thread &t;~Join(){if(t.joinable()){quitting=true;t.join();}}} join{ui};
    uint32_t last=0;
    bool inject=test && !desktop;
    unsigned phase=0;
    clip::PendingHello pending;
    while(!quitting){
        if(!test && preference::returnRequested())break;
        clip::PulseProgress progress;
        auto incoming=std::move(pending);
        pending={};
        const char *stage="open";
        auto step=LinkStep::open;
        try{
            if(!test && !w3::consoleReady()){lastFailure=LinkStep::idle;state=4;Sleep(1000);continue;}
            if(vendorActive()){lastFailure=LinkStep::idle;state=1;Sleep(1000);continue;}
            state=0;
            Session link(locate(),false);
            if(test && !last){puts("READY NativeKM USB");fflush(stdout);}
            auto deadline=GetTickCount64()+10000;
            Bytes b(63);
            stage="hello";
            step=LinkStep::hello;
            if(!test && !incoming.bytes.empty() && GetTickCount64()<incoming.deadline){
                b=std::move(incoming.bytes);
                deadline=incoming.deadline;
            }else for(unsigned attempt=0;;++attempt){
                link.transfer(0x8b,b,deadline);
                if(validStart(b,kind))break;
                require(attempt<3 && clip::staleRequest(b,0),"residentHello");
            }
            uint32_t id=0;
            uint8_t mode=0;
            // A later hello supersedes an unanswered challenge. No deadline extension.
            for(unsigned attempt=0;;++attempt){
                require(attempt<4 && validStart(b,kind),"helloLimit");
                auto candidate=word(&b[2]);
                require(candidate!=id && last!=candidate && (!test || last || candidate==testSeed),"residentSession");
                id=candidate;mode=b[11];
                if(directTest)require(mode==9,"directMode");
                else if(test)require(mode==std::array<uint8_t,4>{2,0,1,2}[phase],"residentPhase");
                uint32_t nonce=0;
                require(!BCryptGenRandom(nullptr,reinterpret_cast<PUCHAR>(&nonce),4,BCRYPT_USE_SYSTEM_PREFERRED_RNG) && nonce,"nonce");
                b=packet(id,nonce,kind,mode,1,true);
                link.transfer(10,b,deadline);
                link.transfer(0x8b,b,deadline);
                if(b==packet(id,nonce,kind,mode,2,false))break;
            }
            require(!quitting && (test || w3::consoleReady()),"residentExit");
            lastFailure=step=LinkStep::idle;
            last=id;
            if(mode==11){
                require(!test,"splitMode");
                link.guardBulk(splitDesktop);
                try{
                    stage="split";
                    if(splitStartup(link,id,pending)){
                        stage="direct";
                        directLoop(link,id,false,pending,true,&progress);
                    }
                }catch(const LockEdge &edge){
                    stage="locked";
                    state=7;
                    lockedHID(link,id,edge,[]{return w3::consoleState(true);});
                }
            }else if(mode==9){
                w5::alignChannel(link,id,9);
                directLoop(link,id,test,pending);
                if(test)return;
            }else if(mode==2){
                stage="align";
                w5::alignChannel(link,id,2);
                state=2;
                clip::run(link,id,test,false,true,desktop,&progress,&stage,test?nullptr:&pending);
                require(!inject,"missingDrop");
            }else{
                state=3;
                w5::run(id,mode,&link);
            }
            if(test && ++phase==4){puts("PASS W6 windows cycles=4 files=2");return;}
        }catch(const Failure &error){
            pending={};
            if(!strcmp(error.where,"pasteCollision")){
                pasteStatus=PasteStatus::collision;
                progressValue=104;
            }else if(std::abs(progressValue.load())<=101 && progressValue.load()!=0)progressValue=103;
            if(pasteStatus==PasteStatus::received || pasteStatus==PasteStatus::shellPending)pasteStatus=PasteStatus::failed;
            progress.report();
            if(inject && progress.sent==5 && !strcmp(error.where,"transferTimeout") && error.code==WAIT_TIMEOUT){
                inject=false;
                puts("W6 Windows timeout after 5 pulses, reopening");
                continue;
            }
            if(!test)noteDisconnect(stage,error.where);
            printf("W6 windows stopped stage=%s pulses=%u reason=%s error=%lu\n",stage,progress.received,error.where,error.code);
            fflush(stdout);
            if(test)throw;
            if(preference::returnRequested())break;
            lastFailure=step;
            state=0;
            printf("W6 waiting reason=%s error=%lu\n",error.where,error.code);fflush(stdout);
            Sleep(1000);
        }
    }
    // Join stops the tray after Session has released WinUSB. Never launch
    // SmartData here: its watchdog can repeatedly request elevation.

}
}
