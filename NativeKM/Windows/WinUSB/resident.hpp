#pragma once
#include "filelink.hpp"
#include "vendor_login.hpp"
#include "shell_transfer.hpp"
#include "cliplink.hpp"
#include "trusted_mac.hpp"
#include <atomic>
#include <thread>
#include <future>
#include <shellapi.h>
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
    return id && (mode==2 || ((kind==0xe6 || kind==0xf6) && mode==9) || (kind==0xe6 ? mode==6 || mode==7 : mode<=1)) &&
           b==packet(id,0,kind,mode,0,false);
}
inline void tests(){
    trust::tests();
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
inline std::atomic<bool> approved{false};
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
        if(step==104)wcscpy_s(text,L"暫存已驗證，請確認檔案總管結果");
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
// Voluntary close for the verified, same-session OTi application window only.
// Fail closed on an unknown install or a hidden/background-only launcher.
inline BOOL CALLBACK closeOTi(HWND window,LPARAM context){
    if(!IsWindowVisible(window) || GetWindow(window,GW_OWNER))return TRUE;
    DWORD pid=0,sid=0;
    GetWindowThreadProcessId(window,&pid);
    if(!pid || !ProcessIdToSessionId(pid,&sid) || sid!=WTSGetActiveConsoleSessionId())return TRUE;
    Handle process(OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION,FALSE,pid));
    wchar_t path[MAX_PATH]{};DWORD n=MAX_PATH;
    if(!process.h || !QueryFullProcessImageNameW(process.h,0,path,&n))return TRUE;
    if(_wcsicmp(path,reinterpret_cast<const wchar_t*>(context)))return TRUE;
    DWORD current=0;
    GetWindowThreadProcessId(window,&current);
    if(current==pid)PostMessageW(window,WM_CLOSE,0,0);
    return FALSE;
}
inline void requestHandoff(){
    if(!w3::consoleReady() || MessageBoxW(nullptr,L"請先確認原廠未在傳檔。要請原廠正常退出嗎？",
            L"NativeKM",MB_YESNO|MB_DEFBUTTON2)!=IDYES)return;
    try{
        auto expected=vendorLogin::executable();
        w5::local(expected);
        EnumWindows(closeOTi,reinterpret_cast<LPARAM>(expected.c_str()));
    }catch(const Failure &){return;}
}
inline LRESULT CALLBACK trayProc(HWND w,UINT msg,WPARAM a,LPARAM b){
    if(msg==WM_APP+1 && (b==WM_RBUTTONUP || b==WM_LBUTTONUP)){
        auto menu=CreatePopupMenu();
        if(!menu)return 0;
        const wchar_t *labels[]={L"等待 USB 或 Mac",L"請先退出原廠 KMLink",L"已連線",L"單檔傳輸",L"等待本機桌面解鎖"};
        const auto pairing=trust::snapshot();
        const auto hint=pairing.mode==trust::Mode::pinned?L"等待已信任的 Mac 驗證":
            pairing.mode==trust::Mode::confirm?L"請核對兩端配對碼":
            pairing.mode==trust::Mode::pairing?L"正在等待 Mac 配對碼":
            pairing.mode==trust::Mode::blocked?L"配對資料無法讀取":L"尚未允許連線";
        AppendMenuW(menu,MF_STRING|MF_DISABLED,0,approved?labels[state.load()]:hint);
        const wchar_t *pasteLabels[]={L"",L"單檔：等待桌面或資料夾取得焦點",L"單檔：桌面已就緒，請按 Ctrl+V",
            L"單檔：資料夾已就緒，請按 Ctrl+V",L"單檔：Ctrl+V 註冊失敗",L"單檔：剪貼簿已變更，已取消",
            L"單檔：已收到 Ctrl+V",L"單檔：已驗證並寫入目的檔",L"單檔：切回前未收到 Ctrl+V",L"單檔：傳輸中斷",
            L"單檔：已寫入，剪貼簿忙碌",L"單檔：已有同名檔案，未覆寫",
            L"單檔：檔案總管已要求內容",L"單檔：暫存已驗證，請確認檔案總管結果"};
        auto lastPaste=pasteStatus.load();
        if(lastPaste!=PasteStatus::idle)AppendMenuW(menu,MF_STRING|MF_DISABLED,0,pasteLabels[static_cast<unsigned>(lastPaste)]);
        appendShellTrace(menu);
        pasteMenu::appendStatus(menu);
        if(state==2 && approved)AppendMenuW(menu,MF_STRING|(allowFolders?MF_CHECKED:MF_UNCHECKED),
            4,L"允許 Mac 瀏覽本機資料夾及傳入檔案（本次連線）");
        pasteMenu::appendRegistration(menu);
        const auto loginBefore=loginStatus();
        appendLogin(menu,loginBefore);
        const auto vendorBefore=vendorLogin::status();
        vendorLogin::append(menu,vendorBefore);
        trust::append(menu,pairing);
        if(!approved && pairing.mode==trust::Mode::manual)AppendMenuW(menu,MF_STRING,3,L"允許本次登入連線與同步");
        if(state==1)AppendMenuW(menu,MF_STRING,2,L"請原廠正常退出");
        AppendMenuW(menu,MF_STRING,1,L"結束 NativeKM");
        POINT pt{};GetCursorPos(&pt);SetForegroundWindow(w);
        int choice=TrackPopupMenu(menu,TPM_RETURNCMD|TPM_NONOTIFY,pt.x,pt.y,0,w,nullptr);
        DestroyMenu(menu);
        if(choice>=9 && choice<=12)trust::choose(w,choice,pairing);
        if(choice==8)vendorLogin::choose(w,vendorBefore);
        if(choice==7 && w3::consoleReady())toggleLogin(w,loginBefore);
        if(choice==5 || choice==6)pasteMenu::handleRegistration(w,choice);
        if(choice==4 && state==2 && approved && w3::consoleReady())allowFolders=!allowFolders;
        if(choice==3 && w3::consoleReady() && trust::snapshot().mode==trust::Mode::manual)approved=true;
        if(choice==2 && state==1)requestHandoff();
        if(choice==1)quitting=true;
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
    while(!quitting){
        display.tick();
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
inline void run(uint32_t testSeed=0,bool desktop=false,bool directTest=false){
    bool test=testSeed!=0;
    uint8_t kind=test?(desktop?0xf7:0xf6):0xe6;
    Handle mutex(CreateMutexW(nullptr,FALSE,L"Local\\NativeKM.W6"));
    require(mutex.h && GetLastError()!=ERROR_ALREADY_EXISTS,"residentBusy");
    std::thread ui;
    if(!test && approved)initializeLogin();
    if(!test){trust::load();if(trust::snapshot().mode!=trust::Mode::manual)approved=false;ui=std::thread(tray);}
    struct Join {std::thread &t;~Join(){if(t.joinable()){quitting=true;t.join();}}} join{ui};
    uint32_t last=0;
    bool inject=test && !desktop;
    unsigned phase=0;
    clip::PendingHello pending;
    while(!quitting){
        clip::PulseProgress progress;
        auto incoming=std::move(pending);
        pending={};
        const char *stage="open";
        try{
            const auto auth=test?trust::Snapshot{}:trust::snapshot();
            const bool challenge=auth.mode==trust::Mode::pairing || auth.mode==trust::Mode::pinned;
            if(!test && auth.mode!=trust::Mode::manual)approved=false;
            if(!test && !approved && !challenge){Sleep(200);continue;}
            if(!test && !w3::consoleReady()){state=4;Sleep(1000);continue;}
            if(vendorActive()){state=1;Sleep(1000);continue;}
            state=0;
            Session link(locate(),false);
            if(test && !last){puts("READY NativeKM USB");fflush(stdout);}
            auto deadline=GetTickCount64()+10000;
            Bytes b(63);
            stage="hello";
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
                if(challenge){
                    require(!test && mode==9 && kind==0xe6,"trustMode");
                    trust::handshake(link,id,nonce,deadline,auth);
                    approved=true;
                    break;
                }
                b=packet(id,nonce,kind,mode,1,true);
                link.transfer(10,b,deadline);
                link.transfer(0x8b,b,deadline);
                if(b==packet(id,nonce,kind,mode,2,false))break;
            }
            require(!quitting && (test || (approved && w3::consoleReady() &&
                trust::snapshot().mode==auth.mode)),"residentExit");
            last=id;
            if(mode==9){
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
            printf("W6 windows stopped stage=%s pulses=%u reason=%s error=%lu\n",stage,progress.received,error.where,error.code);
            fflush(stdout);
            if(test)throw;
            state=0;
            printf("W6 waiting reason=%s error=%lu\n",error.where,error.code);fflush(stdout);
            Sleep(1000);
        }
    }
}
}
