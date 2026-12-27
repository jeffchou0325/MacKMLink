#pragma once
#define NOMINMAX
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <setupapi.h>
#include <cfgmgr32.h>
#include <winioctl.h>
#include <initguid.h>
#include <usbioctl.h>
#include <winusb.h>
#include <usbiodef.h>
#include <tlhelp32.h>
#include <objbase.h>
#include <algorithm>
#include <array>
#include <cstdio>
#include <cstdint>
#include <string>
#include <vector>

namespace km {
struct Failure { const char *where; DWORD code; };
inline void require(bool ok,const char *where) { if (!ok) throw Failure{where,0}; }
inline void systemCheck(BOOL ok,const char *where) { if (!ok) throw Failure{where,GetLastError()}; }
struct Handle {
    HANDLE h;
    explicit Handle(HANDLE raw):h(raw) {}
    Handle(const Handle&)=delete;
    ~Handle(){if(h && h!=INVALID_HANDLE_VALUE) CloseHandle(h);}
};
struct DeviceSet {
    HDEVINFO h=SetupDiGetClassDevsW(nullptr,L"USB",nullptr,DIGCF_PRESENT|DIGCF_ALLCLASSES);
    ~DeviceSet(){if(h!=INVALID_HANDLE_VALUE) SetupDiDestroyDeviceInfoList(h);}
};
struct Key {
    HKEY h;
    ~Key(){if(h!=INVALID_HANDLE_VALUE) RegCloseKey(h);}
};
inline std::wstring pathFor(const GUID &cls,DEVINST id){
    wchar_t name[MAX_DEVICE_ID_LEN]{};
    require(CM_Get_Device_IDW(id,name,MAX_DEVICE_ID_LEN,0)==CR_SUCCESS,"instance");
    ULONG size=0;
    require(CM_Get_Device_Interface_List_SizeW(&size,const_cast<GUID*>(&cls),name,0)==CR_SUCCESS &&
            size>2 && size<=32768,"interfaceSize");
    std::vector<wchar_t> paths(size);
    require(CM_Get_Device_Interface_ListW(const_cast<GUID*>(&cls),name,paths.data(),size,0)==CR_SUCCESS &&
            paths[0] && paths[size-1]==0 && wcslen(paths.data())+2==size,"uniquePath");
    return paths.data();
}
struct Target {
    DEVINST node, parent;
    DWORD port;
    std::wstring path, hub;
    bool operator==(const Target &o)const{
        return node==o.node && parent==o.parent && port==o.port && path==o.path && hub==o.hub;
    }
};
inline Target targetFor(DEVINST node,HKEY key){
    DWORD type=0;
    wchar_t guidText[128]{};
    DWORD bytes=sizeof guidText;
    GUID guid{};
    require(RegQueryValueExW(key,L"DeviceInterfaceGUIDs",nullptr,&type,
            reinterpret_cast<BYTE*>(guidText),&bytes)==ERROR_SUCCESS && type==REG_MULTI_SZ &&
            bytes==40*sizeof(wchar_t) && guidText[38]==0 && guidText[39]==0 &&
            CLSIDFromString(guidText,&guid)==S_OK,"interfaceGuid");
    DEVINST parent=0,hub=0;
    require(CM_Get_Parent(&parent,node,0)==CR_SUCCESS &&
            CM_Get_Parent(&hub,parent,0)==CR_SUCCESS,"parent");
    DWORD port=0;
    ULONG len=sizeof port;
    require(CM_Get_DevNode_Registry_PropertyW(parent,CM_DRP_ADDRESS,&type,&port,&len,0)==CR_SUCCESS &&
            type==REG_DWORD && len==sizeof port && port && port<=255,"port");
    return {node,parent,port,pathFor(guid,node),pathFor(GUID_DEVINTERFACE_USB_HUB,hub)};
}

inline Target locate(){
    DeviceSet s;
    systemCheck(s.h!=INVALID_HANDLE_VALUE,"deviceSet");
    SP_DEVINFO_DATA item{},match{};
    item.cbSize=sizeof item;
    unsigned count=0;
    for(DWORD i=0; ;++i){
        if(!SetupDiEnumDeviceInfo(s.h,i,&item)){
            systemCheck(GetLastError()==ERROR_NO_MORE_ITEMS,"enum"); break;
        }
        wchar_t id[MAX_DEVICE_ID_LEN]{};
        systemCheck(SetupDiGetDeviceInstanceIdW(s.h,&item,id,MAX_DEVICE_ID_LEN,nullptr),"id");
        constexpr wchar_t prefix[]=L"USB\\VID_0EA0&PID_7301&MI_05\\";
        if(!_wcsnicmp(id,prefix,std::size(prefix)-1)){match=item;++count;}
    }
    require(count==1,"uniqueMI05");
    wchar_t ids[1024]{},service[64]{};
    DWORD type=0;
    systemCheck(SetupDiGetDeviceRegistryPropertyW(s.h,&match,SPDRP_HARDWAREID,&type,
        reinterpret_cast<BYTE*>(ids),sizeof(ids)-sizeof(wchar_t),nullptr),"hardware");
    require(type==REG_MULTI_SZ && !_wcsicmp(ids,L"USB\\VID_0EA0&PID_7301&REV_0100&MI_05"),"revision");
    systemCheck(SetupDiGetDeviceRegistryPropertyW(s.h,&match,SPDRP_SERVICE,&type,
        reinterpret_cast<BYTE*>(service),sizeof(service)-sizeof(wchar_t),nullptr),"service");
    require(type==REG_SZ && !_wcsicmp(service,L"WinUSB"),"notWinUSB");
    ULONG status=0,problem=0;
    require(CM_Get_DevNode_Status(&status,&problem,match.DevInst,0)==CR_SUCCESS &&
        !problem && (status&DN_STARTED),"notStarted");
    Key key{SetupDiOpenDevRegKey(s.h,&match,DICS_FLAG_GLOBAL,0,DIREG_DEV,KEY_QUERY_VALUE)};
    systemCheck(key.h!=INVALID_HANDLE_VALUE,"deviceKey");
    return targetFor(match.DevInst,key.h);
}

// Re-enumerate on every check, without building a SetupAPI device information
// set for all USB devices on every packet. Keep the full open-time comparison.
inline Target currentTarget(){
    constexpr ULONG flags=CM_GETIDLIST_FILTER_ENUMERATOR|CM_GETIDLIST_FILTER_PRESENT;
    ULONG size=0;
    wchar_t filter[]=L"USB";
    require(CM_Get_Device_ID_List_SizeW(&size,filter,flags)==CR_SUCCESS &&
            size>=2 && size<=1024*1024,"presentSize");
    std::vector<wchar_t> ids(size);
    require(CM_Get_Device_ID_ListW(filter,ids.data(),size,flags)==CR_SUCCESS &&
            ids.back()==0,"presentList");
    wchar_t *match=nullptr;
    constexpr wchar_t prefix[]=L"USB\\VID_0EA0&PID_7301&MI_05\\";
    for(auto cursor=ids.data();*cursor;){
        auto n=wcslen(cursor);
        require(cursor+n+1<ids.data()+size,"presentEnd");
        if(!_wcsnicmp(cursor,prefix,std::size(prefix)-1)){
            require(!match,"duplicateMI05");
            match=cursor;
        }
        cursor+=n+1;
    }
    DEVINST node=0;
    require(match && CM_Locate_DevNodeW(&node,match,CM_LOCATE_DEVNODE_NORMAL)==CR_SUCCESS,"presentMI05");
    wchar_t actual[MAX_DEVICE_ID_LEN]{};
    require(CM_Get_Device_IDW(node,actual,MAX_DEVICE_ID_LEN,0)==CR_SUCCESS && !_wcsicmp(actual,match),"instanceChanged");
    wchar_t hw[1024]{},service[64]{};
    ULONG type=0,n=sizeof(hw)-sizeof(wchar_t);
    require(CM_Get_DevNode_Registry_PropertyW(node,CM_DRP_HARDWAREID,&type,hw,&n,0)==CR_SUCCESS &&
            type==REG_MULTI_SZ && !_wcsicmp(hw,L"USB\\VID_0EA0&PID_7301&REV_0100&MI_05"),"revision");
    n=sizeof(service)-sizeof(wchar_t);
    require(CM_Get_DevNode_Registry_PropertyW(node,CM_DRP_SERVICE,&type,service,&n,0)==CR_SUCCESS &&
            type==REG_SZ && !_wcsicmp(service,L"WinUSB"),"notWinUSB");
    ULONG status=0,problem=0;
    require(CM_Get_DevNode_Status(&status,&problem,node,0)==CR_SUCCESS && !problem && (status&DN_STARTED),"notStarted");
    Key key{static_cast<HKEY>(INVALID_HANDLE_VALUE)};
    require(CM_Open_DevNode_Key(node,KEY_QUERY_VALUE,0,RegDisposition_OpenExisting,&key.h,
                                CM_REGISTRY_HARDWARE)==CR_SUCCESS,"deviceKey");
    return targetFor(node,key.h);
}

inline bool vendorActive(){
    Handle snap(CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS,0));
    systemCheck(snap.h!=INVALID_HANDLE_VALUE,"processSnapshot");
    PROCESSENTRY32W p{};
    p.dwSize=sizeof p;
    systemCheck(Process32FirstW(snap.h,&p),"processFirst");
    do {
        for(auto name:{L"LinkEngKM.exe",L"SmartData.exe",L"SmartDataLink.exe",L"LEWD.exe",
                       L"SDLStarter.exe",L"SSInstLaunch.exe",L"GO!Bridge.exe"})
            if(!_wcsicmp(name,p.szExeFile))return true;
    } while(Process32NextW(snap.h,&p));
    systemCheck(GetLastError()==ERROR_NO_MORE_FILES,"processNext");
    return false;
}

struct Pipe { uint8_t address,type; uint16_t packet; };
using Layout=std::array<Pipe,4>;
inline bool valid(const Layout &pipes){
    constexpr uint8_t addr[]={8,0x89,10,0x8b};
    for(unsigned i=0;i<4;i++){
        const auto &p=pipes[i];
        if(p.address!=addr[i] || p.type!=2 || (p.packet!=512 && p.packet!=1024))return false;
    }
    return true;
}
inline void describe(const Layout &pipes){
    for(auto p:pipes)printf("pipe=%02X type=%u packet=%u\n",p.address,p.type,p.packet);
    require(valid(pipes),"layout");
}

// Read only the attached device's configuration. Never issue a hub power request.
inline Layout parseConfig(const uint8_t *b,size_t n){
    require(n>=9 && b[0]==9 && b[1]==2 && size_t(b[2]+256*b[3])==n,"config");
    Layout pipes{};
    bool selected=false,seen=false;
    unsigned used=0;
    for(size_t i=9;i<n;i+=b[i]){
        require(n-i>=2 && b[i]>=2 && b[i]<=n-i,"descriptorLength");
        if(b[i+1]==4){
            require(b[i]>=9,"interfaceLength");
            selected=b[i+2]==5 && b[i+3]==0;
            if(selected){
                require(!seen && b[i+4]==4 && b[i+5]==255,"interfaceShape");
                seen=true;
            }
        }else if(selected && b[i+1]==5){
            require(b[i]>=7 && used<4,"endpointLength");
            pipes[used++]={b[i+2],b[i+3],uint16_t(b[i+4]+256*b[i+5])};
        }
    }
    require(seen && used==4,"endpointCount");
    return pipes;
}
inline Layout inspect(const Target &t){
    Handle hub(CreateFileW(t.hub.c_str(),GENERIC_WRITE,FILE_SHARE_READ|FILE_SHARE_WRITE,nullptr,
        OPEN_EXISTING,0,nullptr));
    systemCheck(hub.h!=INVALID_HANDLE_VALUE,"hubHandle");
    alignas(USB_NODE_CONNECTION_INFORMATION_EX) BYTE info[4096]{};
    auto c=reinterpret_cast<USB_NODE_CONNECTION_INFORMATION_EX*>(info);
    c->ConnectionIndex=t.port;
    DWORD got=0;
    systemCheck(DeviceIoControl(hub.h,IOCTL_USB_GET_NODE_CONNECTION_INFORMATION_EX,info,sizeof info,
        info,sizeof info,&got,nullptr),"connectionInfo");
    require(got>=offsetof(USB_NODE_CONNECTION_INFORMATION_EX,PipeList) &&
        c->ConnectionStatus==DeviceConnected && c->DeviceDescriptor.idVendor==0xea0 &&
        c->DeviceDescriptor.idProduct==0x7301 && c->DeviceDescriptor.bcdDevice==0x100,"portIdentity");
    constexpr DWORD limit=4096;
    alignas(USB_DESCRIPTOR_REQUEST) BYTE data[sizeof(USB_DESCRIPTOR_REQUEST)+limit]{};
    auto r=reinterpret_cast<USB_DESCRIPTOR_REQUEST*>(data);
    r->ConnectionIndex=t.port;
    r->SetupPacket.bmRequest=0x80; r->SetupPacket.bRequest=6;
    r->SetupPacket.wValue=0x0200; r->SetupPacket.wLength=limit;
    systemCheck(DeviceIoControl(hub.h,IOCTL_USB_GET_DESCRIPTOR_FROM_NODE_CONNECTION,data,sizeof data,
        data,sizeof data,&got,nullptr),"configRead");
    require(got>=sizeof *r && got<=sizeof data && locate()==t,"changed");
    return parseConfig(data+sizeof *r,got-sizeof *r);
}
}
