#pragma once
#include "filelink.hpp"
#include "cliplink.hpp"
#include <atomic>
#include <thread>
#include <future>
#include <shellapi.h>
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
    return id && (mode==2 || (kind==0xe6 ? mode==6 || mode==7 : mode<=1)) &&
           b==packet(id,0,kind,mode,0,false);
}
inline void tests(){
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
inline std::atomic<bool> approved{false};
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
        auto expected=known(FOLDERID_RoamingAppData)+L"\\OTi\\MacKMLink1598\\FunctModules\\{92EEDB7D-755A-4a90-A79D-C0BD0ACF1A7F}\\SmartData.exe";
        w5::local(expected);
        EnumWindows(closeOTi,reinterpret_cast<LPARAM>(expected.c_str()));
    }catch(const Failure &){return;}
}
inline LRESULT CALLBACK trayProc(HWND w,UINT msg,WPARAM a,LPARAM b){
    if(msg==WM_APP+1 && (b==WM_RBUTTONUP || b==WM_LBUTTONUP)){
        auto menu=CreatePopupMenu();
        if(!menu)return 0;
        const wchar_t *labels[]={L"等待 USB 或 Mac",L"請先退出原廠 KMLink",L"已連線",L"單檔傳輸",L"等待本機桌面解鎖"};
        AppendMenuW(menu,MF_STRING|MF_DISABLED,0,approved?labels[state.load()]:L"登入啟動 · 尚未允許連線");
        if(!approved)AppendMenuW(menu,MF_STRING,3,L"允許本次登入連線與同步");
        if(state==1)AppendMenuW(menu,MF_STRING,2,L"請原廠正常退出");
        AppendMenuW(menu,MF_STRING,1,L"結束 NativeKM");
        POINT pt{};GetCursorPos(&pt);SetForegroundWindow(w);
        int choice=TrackPopupMenu(menu,TPM_RETURNCMD|TPM_NONOTIFY,pt.x,pt.y,0,w,nullptr);
        DestroyMenu(menu);
        if(choice==3 && w3::consoleReady())approved=true;
        if(choice==2 && state==1)requestHandoff();
        if(choice==1)quitting=true;
        return 0;
    }
    if(msg==WM_CLOSE){quitting=true;return 0;}
    return DefWindowProcW(w,msg,a,b);
}
inline void tray(){
    WNDCLASSW wc{};wc.hInstance=GetModuleHandleW(nullptr);wc.lpfnWndProc=trayProc;wc.lpszClassName=L"NativeKM.Resident";
    HWND window=RegisterClassW(&wc)?CreateWindowExW(0,wc.lpszClassName,L"NativeKM",0,0,0,0,0,nullptr,nullptr,wc.hInstance,nullptr):nullptr;
    NOTIFYICONDATAW icon{};icon.cbSize=sizeof(icon);icon.hWnd=window;icon.uID=1;
    icon.uFlags=NIF_MESSAGE|NIF_ICON|NIF_TIP;icon.uCallbackMessage=WM_APP+1;
    icon.hIcon=LoadIconW(nullptr,IDI_APPLICATION);
    wcscpy_s(icon.szTip,L"NativeKM");
    if(!window || !Shell_NotifyIconW(NIM_ADD,&icon)){quitting=true;return;}
    if(auto console=GetConsoleWindow()){
        DWORD pid=0;GetWindowThreadProcessId(console,&pid);
        DWORD processes[2]{};
        if(GetConsoleProcessList(processes,2)==1 && processes[0]==GetCurrentProcessId())ShowWindow(console,SW_HIDE);
    }
    MSG msg{};
    while(!quitting){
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
inline void run(uint32_t testSeed=0,bool desktop=false){
    bool test=testSeed!=0;
    uint8_t kind=test?(desktop?0xf7:0xf6):0xe6;
    Handle mutex(CreateMutexW(nullptr,FALSE,L"Local\\NativeKM.W6"));
    require(mutex.h && GetLastError()!=ERROR_ALREADY_EXISTS,"residentBusy");
    std::thread ui;
    if(!test)ui=std::thread(tray);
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
            if(!test && !approved){Sleep(200);continue;}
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
                if(test)require(mode==std::array<uint8_t,4>{2,0,1,2}[phase],"residentPhase");
                uint32_t nonce=0;
                require(!BCryptGenRandom(nullptr,reinterpret_cast<PUCHAR>(&nonce),4,BCRYPT_USE_SYSTEM_PREFERRED_RNG) && nonce,"nonce");
                b=packet(id,nonce,kind,mode,1,true);
                link.transfer(10,b,deadline);
                link.transfer(0x8b,b,deadline);
                if(b==packet(id,nonce,kind,mode,2,false))break;
            }
            require(!quitting,"residentExit");
            last=id;
            if(mode==2){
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
