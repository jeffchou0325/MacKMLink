#pragma once
#include "login.hpp"
#include <ktmw32.h>
#pragma comment(lib,"KtmW32.lib")

namespace km::w6::vendorLogin {
enum class State { missing, registered, paused, conflict };
inline constexpr wchar_t runKey[]=L"Software\\Microsoft\\Windows\\CurrentVersion\\Run";
inline constexpr wchar_t backupKey[]=L"Software\\NativeKM.VendorLogin";
inline constexpr wchar_t valueName[]=L"CS Dispatch";
inline std::wstring executable(){
    return known(FOLDERID_RoamingAppData)+L"\\OTi\\MacKMLink1598\\FunctModules\\{92EEDB7D-755A-4a90-A79D-C0BD0ACF1A7F}\\SmartData.exe";
}
inline std::wstring command(const std::wstring &path){
    require(path.find_first_of(L" \t\r\n\"%")==path.npos,"vendorUnquotedPath");
    return path+L" -GN:RunFromRegistry -GS:HWID:VID_0EA0&PID_7301 -GS:AppLoaderExeName:SmartDataLink.exe";
}
inline void verify(HANDLE h){
    constexpr clip::Digest pinned={0xbc,0x01,0xa7,0xb7,0x5e,0xf7,0xc5,0x99,0xbf,0x98,0x49,0x18,0x26,0xd8,0x28,0x2a,
        0x5e,0x22,0x72,0x5e,0xd4,0xef,0xda,0xf2,0x6e,0xe4,0xe2,0xc2,0x9a,0xe6,0x39,0x1a};
    auto size=w5::regular(h);
    require(size && size<=64*1024*1024 && clip::digest({1,w5::readAt(h,0,size_t(size))})==pinned,"vendorBinary");
}
inline State classify(bool run,bool backup){
    if(run && backup)return State::conflict;
    if(run)return State::registered;
    return backup?State::paused:State::missing;
}
inline State next(State actual,State shown){
    require(actual==shown && (actual==State::registered || actual==State::paused),"vendorChanged");
    return actual==State::registered?State::paused:State::registered;
}
inline bool exact(const std::wstring &expected,DWORD type,const wchar_t *data,DWORD bytes){
    return type==REG_SZ && bytes==(expected.size()+1)*sizeof(wchar_t) && !memcmp(data,expected.c_str(),bytes);
}
inline bool present(HKEY key,const std::wstring &expected){
    wchar_t data[512]{};DWORD bytes=sizeof(data),type=0;
    auto rc=RegQueryValueExW(key,valueName,nullptr,&type,reinterpret_cast<BYTE*>(data),&bytes);
    if(rc==ERROR_FILE_NOT_FOUND)return false;
    require(rc==ERROR_SUCCESS && exact(expected,type,data,bytes),"vendorCommand");
    return true;
}
// An empty or foreign backup key is never ours. Never copy arbitrary Run data.
inline State inspect(HKEY run,HKEY backup,const std::wstring &expected){
    if(backup){
        DWORD sub=0,values=0;
        require(RegQueryInfoKeyW(backup,nullptr,nullptr,nullptr,&sub,nullptr,nullptr,&values,nullptr,nullptr,nullptr,nullptr)==ERROR_SUCCESS &&
                !sub && values==1 && present(backup,expected),"vendorBackup");
    }
    return classify(present(run,expected),backup!=nullptr);
}
inline State status() noexcept {
    try{
        Key run,backup;
        require(RegOpenKeyExW(HKEY_CURRENT_USER,runKey,0,KEY_QUERY_VALUE,&run.h)==ERROR_SUCCESS,"vendorRead");
        auto rc=RegOpenKeyExW(HKEY_CURRENT_USER,backupKey,0,KEY_READ,&backup.h);
        require(rc==ERROR_SUCCESS || rc==ERROR_FILE_NOT_FOUND,"vendorRead");
        return inspect(run.h,backup.h,command(executable()));
    }catch(...){return State::conflict;}
}
inline void moveEntry(State shown){
    auto path=executable(),expected=command(path);
    w5::local(path);
    Handle binary(CreateFileW(path.c_str(),GENERIC_READ,FILE_SHARE_READ,nullptr,OPEN_EXISTING,FILE_FLAG_OPEN_REPARSE_POINT,nullptr));
    verify(binary.h);
    Handle tx(CreateTransaction(nullptr,nullptr,0,0,0,0,nullptr));
    require(tx.h!=INVALID_HANDLE_VALUE,"vendorTransaction");
    Key run,backup;
    require(RegOpenKeyTransactedW(HKEY_CURRENT_USER,runKey,0,KEY_QUERY_VALUE|KEY_SET_VALUE,&run.h,tx.h,nullptr)==ERROR_SUCCESS,"vendorRun");
    auto rc=RegOpenKeyTransactedW(HKEY_CURRENT_USER,backupKey,0,KEY_READ|KEY_WRITE,&backup.h,tx.h,nullptr);
    require(rc==ERROR_SUCCESS || rc==ERROR_FILE_NOT_FOUND,"vendorBackup");
    auto after=next(inspect(run.h,backup.h,expected),shown);
    bool pause=after==State::paused;
    if(pause){
        DWORD how=0;
        require(RegCreateKeyTransactedW(HKEY_CURRENT_USER,backupKey,0,nullptr,0,KEY_READ|KEY_WRITE,nullptr,&backup.h,&how,tx.h,nullptr)==ERROR_SUCCESS &&
                how==REG_CREATED_NEW_KEY,"vendorCollision");
    }
    auto dest=pause?backup.h:run.h;
    auto source=pause?run.h:backup.h;
    require(!present(dest,expected) && RegSetValueExW(dest,valueName,0,REG_SZ,
        reinterpret_cast<const BYTE*>(expected.c_str()),DWORD((expected.size()+1)*sizeof(wchar_t)))==ERROR_SUCCESS &&
        present(dest,expected) && RegDeleteValueW(source,valueName)==ERROR_SUCCESS && !present(source,expected),"vendorMove");
    if(!pause){
        RegCloseKey(backup.h);backup.h=nullptr;
        require(RegDeleteKeyTransactedW(HKEY_CURRENT_USER,backupKey,0,0,tx.h,nullptr)==ERROR_SUCCESS,"vendorBackupRemove");
    }
    require(inspect(run.h,backup.h,expected)==after && w3::consoleReady(),"vendorVerify");
    systemCheck(CommitTransaction(tx.h),"vendorCommit");
    require(status()==after,"vendorReadback");
}
inline void append(HMENU menu,State s){
    if(s==State::missing)return;
    AppendMenuW(menu,MF_STRING|(s==State::conflict?MF_GRAYED:0),8,
        s==State::conflict?L"原廠登入項不符，已停用變更":
        s==State::registered?L"暫停原廠 KMLink 登入啟動…":L"還原原廠 KMLink 登入啟動…");
}
inline void choose(HWND window,State shown){
    if(!w3::consoleReady() || (shown!=State::registered && shown!=State::paused))return;
    auto message=shown==State::registered?
        L"備份並移除目前使用者的原廠 CS Dispatch 登入項？不會退出原廠或變更 USB 插入時的行為。":
        L"還原目前使用者的原廠 CS Dispatch 登入項？下次登入可能與 NativeKM 同時啟動。";
    if(MessageBoxW(window,message,L"NativeKM",MB_YESNO|MB_DEFBUTTON2)!=IDYES)return;
    try{moveEntry(shown);}
    catch(...){MessageBoxW(window,L"無法確認原廠版本或登入項變更，請重新開啟選單查看。",L"NativeKM",MB_OK|MB_ICONWARNING);}
}
inline void tests(){
    auto cmd=command(L"C:\\Synthetic\\SmartData.exe");
    auto bytes=DWORD((cmd.size()+1)*sizeof(wchar_t));
    require(exact(cmd,REG_SZ,cmd.c_str(),bytes) && !exact(cmd,REG_EXPAND_SZ,cmd.c_str(),bytes) &&
            !exact(cmd,REG_SZ,cmd.c_str(),bytes-2) && !exact(cmd,REG_SZ,(cmd+L"x").c_str(),bytes),"vendorFormat");
    auto initial=classify(true,false);
    auto paused=next(initial,State::registered);
    require(paused==classify(false,true) && next(paused,State::paused)==initial,"vendorRestore");
    for(auto actual:{initial,paused,classify(false,false),classify(true,true)}){
        for(auto shown:{initial,paused,State::missing,State::conflict}){
            bool allowed=true;
            try{next(actual,shown);}catch(const Failure &){allowed=false;}
            require(allowed==(actual==shown && (shown==initial || shown==paused)),"vendorStale");
        }
    }
    puts("PASS W8 vendor Run exact command, pause/restore policy, collision and stale menu");
}
}
