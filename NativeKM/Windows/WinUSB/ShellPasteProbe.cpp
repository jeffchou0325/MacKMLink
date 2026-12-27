// Synthetic OLE source only. Run via shell_paste_probe.py, never access USB.
#include "caps.hpp"
#include "cliplink.hpp"
#include "filelink.hpp"
#include "login.hpp"
#include "resident.hpp"
#include "virtual_file.hpp"
#include <fstream>

using namespace km;
int WINAPI wWinMain(HINSTANCE,HINSTANCE,PWSTR arg,int){
    if(wcslen(arg)!=1 || !wcschr(L"123",*arg) || !w3::consoleReady())return 2;
    std::string prefix(1,char(*arg));
    auto flag=[&](const char *tag){return GetFileAttributesA((prefix+tag).c_str())!=INVALID_FILE_ATTRIBUTES;};
    auto mark=[&](const char *tag){std::ofstream(prefix+tag)<<"1";};
    if(FAILED(OleInitialize(nullptr)))return 3;
    struct Done {~Done(){OleUninitialize();}} done;
    try{
        auto obj=shellfile::Make<shellfile::FileObject>();
        require(obj!=nullptr,"object");
        constexpr UINT length=1048593;
        obj->prepare({"KM-Paste+Probe.bin",length},[&](IStream **out)->HRESULT{
            if(!flag(".invoke")){mark(".early");return E_ACCESSDENIED;}
            mark(".requested");
            Bytes data(length);
            for(UINT i=0;i<length;i++)data[i]=uint8_t(i*31+73);
            *out=SHCreateMemStream(data.data(),length);
            return *out?S_OK:E_OUTOFMEMORY;
        });
        if(OleSetClipboard(obj.Get())!=S_OK)return 4;
        mark(".ready");
        auto end=GetTickCount64()+55000;
        while(!flag(".stop") && GetTickCount64()<end && w3::consoleReady()){
            MSG m{};
            for(int i=0;i<64 && PeekMessageW(&m,nullptr,0,0,PM_REMOVE);i++){
                TranslateMessage(&m);DispatchMessageW(&m);
            }
            BOOL active=FALSE;
            if(obj->InOperation(&active)==S_OK && active && !flag(".async"))mark(".async");
            MsgWaitForMultipleObjects(0,nullptr,FALSE,10,QS_ALLINPUT);
        }
        if(OleIsCurrentClipboard(obj.Get())==S_OK && OleSetClipboard(nullptr)!=S_OK)return 5;
        obj->cancel();
        return flag(".stop")?0:6;
    }catch(...){return 7;}
}
