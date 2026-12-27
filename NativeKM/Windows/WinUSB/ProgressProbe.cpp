// Standalone interactive diagnostic. Never enters the USB or clipboard code.
// Report window state and wait types only. Do not read window captions or object names.
#include "caps.hpp"
#include "cliplink.hpp"
#include "filelink.hpp"
#include "login.hpp"
#include "resident.hpp"
#include <wct.h>
#include <fstream>

namespace {
struct Observation {
    std::ofstream &out;
    DWORD shell=0;
    unsigned operations=0,dialogs=0;
};
BOOL CALLBACK inspect(HWND w,LPARAM arg){
    auto &s=*reinterpret_cast<Observation*>(arg);
    DWORD pid=0;
    auto tid=GetWindowThreadProcessId(w,&pid);
    if(pid!=s.shell || !IsWindowVisible(w))return TRUE;
    wchar_t cls[64]{};
    GetClassNameW(w,cls,64);
    if(!wcscmp(cls,L"#32770"))++s.dialogs;
    if(wcscmp(cls,L"OperationStatusWindow"))return TRUE;
    ++s.operations;
    DWORD_PTR unused=0;
    s.out<<" operationResponding="<<bool(SendMessageTimeoutW(w,WM_NULL,0,0,SMTO_ABORTIFHUNG,400,&unused));
    auto session=OpenThreadWaitChainSession(0,nullptr);
    if(session){
        DWORD count=WCT_MAX_NODE_COUNT;
        WAITCHAIN_NODE_INFO nodes[WCT_MAX_NODE_COUNT]{};
        BOOL cycle=FALSE;
        if(GetThreadWaitChain(session,0,0,tid,&count,nodes,&cycle)){
            s.out<<" cycle="<<cycle<<" nodes="<<count<<" types=";
            for(DWORD i=0;i<count && i<WCT_MAX_NODE_COUNT;++i)s.out<<int(nodes[i].ObjectType)<<",";
        }else s.out<<" waitQueryError="<<GetLastError();
        CloseThreadWaitChainSession(session);
    }
    return TRUE;
}
void snapshot(std::ofstream &out){
    Observation s{out};
    GetWindowThreadProcessId(GetShellWindow(),&s.shell);
    CURSORINFO ci{};ci.cbSize=sizeof(ci);
    out<<"cursor=";
    if(!GetCursorInfo(&ci))out<<"unknown";
    else out<<(ci.hCursor==LoadCursorW(nullptr,IDC_APPSTARTING)?"appStarting":
                ci.hCursor==LoadCursorW(nullptr,IDC_WAIT)?"wait":"other");
    EnumWindows(inspect,reinterpret_cast<LPARAM>(&s));
    out<<" operations="<<s.operations<<" dialogs="<<s.dialogs<<"\n";
}
void pump(unsigned ms){
    auto until=GetTickCount64()+ms;
    while(GetTickCount64()<until){
        MSG m{};
        while(PeekMessageW(&m,nullptr,0,0,PM_REMOVE)){TranslateMessage(&m);DispatchMessageW(&m);}
        Sleep(10);
    }
}
}
int WINAPI wWinMain(HINSTANCE,HINSTANCE,PWSTR,int){
    using namespace km;
    using namespace km::w6;
    std::ofstream out("Preview.result",std::ios::out);
    if(!out || !w3::consoleReady())return 2;
    snapshot(out);
    pump(1000);
    snapshot(out);
    auto front=GetForegroundWindow();
    ProgressView view;
    if(!view.box || !view.bar || !view.label)return 3;
    auto show=[&](int value,int pos){
        progressValue=value;
        view.tick();
        SetWindowTextW(view.label,L"NativeKM   進度顯示測試（無傳輸）");
        pump(400);
        RECT bounds{};
        bool visible=IsWindowVisible(view.box) && IsWindowVisible(view.bar) &&
            GetWindowRect(view.box,&bounds) && MonitorFromRect(&bounds,MONITOR_DEFAULTTONULL);
        auto actual=SendMessageW(view.bar,PBM_GETPOS,0,0);
        bool kept=GetForegroundWindow()==front;
        out<<"visible="<<visible<<" percent="<<actual<<" focusKept="<<kept<<"\n";
        return visible && kept && actual==pos;
    };
    beginTransfer(false);
    if(!show(-1,0) || !show(-51,50) || !show(-102,100))return 4;
    view.hideAt=GetTickCount64();
    view.tick();
    if(IsWindowVisible(view.box))return 5;
    // A very small second file can start and finish between tray ticks.
    beginTransfer(false);
    if(!show(-102,100))return 6;
    out<<"PASS consecutive progress\n";
    return 0;
}
