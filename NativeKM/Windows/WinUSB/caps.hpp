#pragma once
#include "switch.hpp"
#include <ntddkbd.h>
namespace km::caps {
// Query only the bridge keyboard indicator. No keyboard stream or output writes.
inline int indicator() {
    require(w3::consoleReady(),"consoleUnavailable");
    auto t=locate();
    auto cls=GUID_DEVINTERFACE_KEYBOARD;
    ULONG n=0;
    require(CM_Get_Device_Interface_List_SizeW(&n,&cls,nullptr,0)==CR_SUCCESS && n>=2 && n<=65536,"kbdList");
    std::vector<wchar_t> list(n);
    require(CM_Get_Device_Interface_ListW(&cls,nullptr,list.data(),n,0)==CR_SUCCESS &&
            list[n-1]==0 && list[n-2]==0,"kbdPaths");
    std::wstring path;
    constexpr wchar_t prefix[]=LR"(\\?\hid#vid_0ea0&pid_7301&mi_04)";
    for(auto p=list.data(); *p; p+=wcslen(p)+1){
        if(_wcsnicmp(p,prefix,std::size(prefix)-1))continue;
        if(p[std::size(prefix)-1]!=L'#' && p[std::size(prefix)-1]!=L'&')continue;
        require(path.empty(),"keyboardAmbiguous");
        path=p;
    }
    require(!path.empty(),"keyboardNotFound");
    Handle keyboard(CreateFileW(path.c_str(),0,FILE_SHARE_READ|FILE_SHARE_WRITE,nullptr,OPEN_EXISTING,0,nullptr));
    systemCheck(keyboard.h!=INVALID_HANDLE_VALUE,"indicatorHandle");
    KEYBOARD_INDICATOR_PARAMETERS info{};
    DWORD bytes=0;
    systemCheck(DeviceIoControl(keyboard.h,IOCTL_KEYBOARD_QUERY_INDICATORS,nullptr,0,
          &info,sizeof(info),&bytes,nullptr),"indicatorQuery");
    require(bytes==sizeof(info) && locate()==t && w3::consoleReady(),"indicatorChanged");
    return (info.LedFlags & KEYBOARD_CAPS_LOCK_ON)!=0;
}
}
