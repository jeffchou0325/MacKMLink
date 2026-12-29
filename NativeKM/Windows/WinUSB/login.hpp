#pragma once
#include "login_default.hpp"
#include <shlobj.h>
#include <knownfolders.h>
#include <wrl/client.h>
namespace km::w6 {
inline std::wstring exePath(){
    wchar_t buf[MAX_PATH]{};
    auto n=GetModuleFileNameW(nullptr,buf,MAX_PATH);
    require(n && n<MAX_PATH,"modulePath");
    return buf;
}
inline std::wstring known(REFKNOWNFOLDERID key){
    PWSTR p=nullptr;
    require(SUCCEEDED(SHGetKnownFolderPath(key,KF_FLAG_DEFAULT,nullptr,&p)) && p,"knownFolder");
    std::wstring path(p);CoTaskMemFree(p);
    return path;
}
enum class LoginAction { inspect, enable, disable };
enum class LoginState { absent, enabled, conflict };
inline LoginState loginEntry(const std::wstring &dir,const std::wstring &target,LoginAction action){
    w5::local(dir);
    auto path=dir+L"\\NativeKM.lnk";
    w5::local(target);
    require(SUCCEEDED(CoInitializeEx(nullptr,COINIT_APARTMENTTHREADED)),"loginCOM");
    struct End {~End(){CoUninitialize();}} end;
    Microsoft::WRL::ComPtr<IShellLinkW> link;
    Microsoft::WRL::ComPtr<IPersistFile> file;
    require(SUCCEEDED(CoCreateInstance(CLSID_ShellLink,nullptr,CLSCTX_INPROC_SERVER,IID_PPV_ARGS(link.GetAddressOf()))) &&
            SUCCEEDED(link.As(&file)),"shortcut");
    if(action==LoginAction::enable){
        require(SUCCEEDED(link->SetPath(target.c_str())) && SUCCEEDED(link->SetArguments(L"--login-resident")) &&
                SUCCEEDED(link->SetDescription(L"NativeKM W6")),"shortcutTarget");
        GUID id{};wchar_t serial[40]{};
        require(SUCCEEDED(CoCreateGuid(&id)) && StringFromGUID2(id,serial,40),"linkID");
        auto pending=dir+L"\\"+serial+L".tmp";
        require(SUCCEEDED(file->Save(pending.c_str(),TRUE)),"saveLink");
        if(!MoveFileW(pending.c_str(),path.c_str())){
            DeleteFileW(pending.c_str());throw Failure{"loginCollision",0};
        }
        return LoginState::enabled;
    }else{
        if(action==LoginAction::inspect && GetFileAttributesW(path.c_str())==INVALID_FILE_ATTRIBUTES &&
           GetLastError()==ERROR_FILE_NOT_FOUND)return LoginState::absent;
        w5::local(path);
        Handle original(CreateFileW(path.c_str(),GENERIC_READ,FILE_SHARE_READ|FILE_SHARE_DELETE,
            nullptr,OPEN_EXISTING,FILE_FLAG_OPEN_REPARSE_POINT,nullptr));
        w5::regular(original.h);
        wchar_t dest[MAX_PATH]{},args[128]{},description[128]{};
        require(SUCCEEDED(file->Load(path.c_str(),STGM_READ)) &&
                link->GetPath(dest,MAX_PATH,nullptr,SLGP_RAWPATH)==S_OK && target==dest &&
                SUCCEEDED(link->GetArguments(args,128)) && !wcscmp(args,L"--login-resident") &&
                SUCCEEDED(link->GetDescription(description,128)) && !wcscmp(description,L"NativeKM W6"),"foreignShortcut");
        file.Reset();link.Reset();
        if(action==LoginAction::inspect)return LoginState::enabled;
        // Delete by verified handle so a concurrent replacement cannot be removed.
        Handle removal(CreateFileW(path.c_str(),GENERIC_READ|DELETE,FILE_SHARE_READ|FILE_SHARE_DELETE,
            nullptr,OPEN_EXISTING,FILE_FLAG_OPEN_REPARSE_POINT,nullptr));
        w5::regular(removal.h);
        BY_HANDLE_FILE_INFORMATION a{},b{};
        require(GetFileInformationByHandle(original.h,&a) && GetFileInformationByHandle(removal.h,&b) &&
                a.dwVolumeSerialNumber==b.dwVolumeSerialNumber && a.nFileIndexHigh==b.nFileIndexHigh &&
                a.nFileIndexLow==b.nFileIndexLow,"changedLink");
        FILE_DISPOSITION_INFO disposition{TRUE};
        systemCheck(SetFileInformationByHandle(removal.h,FileDispositionInfo,&disposition,sizeof(disposition)),"removeLink");
        return LoginState::absent;
    }
}
inline void loginAt(const std::wstring &dir,bool enable){
    loginEntry(dir,exePath(),enable?LoginAction::enable:LoginAction::disable);
}
inline bool firstLoginRun(const std::wstring &local){
    w5::local(local);
    auto marker=local+L"\\NativeKM.LoginInitialized.v1";
    Handle file(CreateFileW(marker.c_str(),GENERIC_WRITE,0,nullptr,CREATE_NEW,
                            FILE_ATTRIBUTE_NORMAL|FILE_FLAG_OPEN_REPARSE_POINT,nullptr));
    if(file.h!=INVALID_HANDLE_VALUE)return true;
    require(GetLastError()==ERROR_FILE_EXISTS,"loginMarker");
    return false;
}
inline void defaultLoginAt(const std::wstring &local,const std::wstring &dir,const std::wstring &target){
    firstLoginDefault(defaultLoginLocation(target,local),
        [&]{return firstLoginRun(local);},
        [&]{return loginEntry(dir,target,LoginAction::inspect)==LoginState::absent;},
        [&]{loginEntry(dir,target,LoginAction::enable);});
}
inline void initializeLogin() noexcept {
    try{
        if(w3::consoleReady())defaultLoginAt(known(FOLDERID_LocalAppData),known(FOLDERID_Startup),exePath());
    }catch(...){
        // The user can still enable it from the tray if policy allows.
        puts("NativeKM login default unavailable");
    }
}
inline LoginState loginStatus() noexcept {
    try{return loginEntry(known(FOLDERID_Startup),exePath(),LoginAction::inspect);}
    catch(...){return LoginState::conflict;}
}
inline void appendLogin(HMENU menu,LoginState current){
    const bool conflict=current==LoginState::conflict;
    AppendMenuW(menu,MF_STRING|(conflict?MF_GRAYED:0)|(current==LoginState::enabled?MF_CHECKED:0),
                7,conflict?L"登入捷徑不符，已停用變更":L"登入時自動啟動 NativeKM");
}
inline void toggleLogin(HWND window,LoginState before) noexcept {
    try{
        require(before!=LoginState::conflict && loginStatus()==before,"loginChanged");
        bool enable=before==LoginState::absent;
        loginAt(known(FOLDERID_Startup),enable);
        require(loginStatus()==(enable?LoginState::enabled:LoginState::absent),"loginVerify");
    }catch(...){
        MessageBoxW(window,L"無法變更登入捷徑，請重新開啟系統匣選單確認。",L"NativeKM",MB_OK|MB_ICONWARNING);
    }
}
inline void loginUpdateTest(){
    w5::Stage tmp;
    auto target=tmp.root+L"\\NativeKM.exe",next=target+L".new",backup=target+L".bak";
    auto inspect=[&]{return loginEntry(tmp.root,target,LoginAction::inspect);};
    auto writeVersion=[](const std::wstring &path,char version){
        Handle file(CreateFileW(path.c_str(),GENERIC_WRITE,0,nullptr,CREATE_NEW,FILE_ATTRIBUTE_NORMAL,nullptr));
        DWORD written=0;
        require(WriteFile(file.h,&version,1,&written,nullptr) && written==1,"loginFixture");
    };
    writeVersion(target,'A');
    require(inspect()==LoginState::absent,"loginInitiallyOff");
    loginEntry(tmp.root,target,LoginAction::enable);
    require(inspect()==LoginState::enabled,"loginOn");
    writeVersion(next,'B');
    systemCheck(ReplaceFileW(target.c_str(),next.c_str(),backup.c_str(),0,nullptr,nullptr),"loginUpdate");
    require(inspect()==LoginState::enabled,"loginAfterUpdate");
    {
        Handle file(CreateFileW(target.c_str(),GENERIC_READ,FILE_SHARE_READ,nullptr,OPEN_EXISTING,0,nullptr));
        require(w5::readAt(file.h,0,1)==Bytes{'B'},"loginWrongVersion");
    }
    bool refused=false;
    try{loginEntry(tmp.root,backup,LoginAction::disable);}catch(const Failure &e){refused=!strcmp(e.where,"foreignShortcut");}
    require(refused && inspect()==LoginState::enabled,"loginForeignTarget");
    loginEntry(tmp.root,target,LoginAction::disable);
    require(inspect()==LoginState::absent,"loginOff");
    systemCheck(DeleteFileW(target.c_str()) && DeleteFileW(backup.c_str()),"loginFixtureCleanup");
    auto stable=tmp.root+L"\\NativeKM";
    systemCheck(CreateDirectoryW(stable.c_str(),nullptr),"loginDir");
    auto app=stable+L"\\NativeKM.exe";
    writeVersion(app,'C');
    defaultLoginAt(tmp.root,tmp.root,app);
    require(loginEntry(tmp.root,app,LoginAction::inspect)==LoginState::enabled,"loginDefault");
    loginEntry(tmp.root,app,LoginAction::disable);
    defaultLoginAt(tmp.root,tmp.root,app);
    require(loginEntry(tmp.root,app,LoginAction::inspect)==LoginState::absent,"loginOptOut");
    systemCheck(DeleteFileW((tmp.root+L"\\NativeKM.LoginInitialized.v1").c_str()) &&
                DeleteFileW(app.c_str()) && RemoveDirectoryW(stable.c_str()),"loginDefaultCleanup");
    puts("PASS W8 Windows login on, in-place update, foreign target refused, off");
}
inline void loginTests(){
    loginUpdateTest();
    w5::Stage temporary;
    loginAt(temporary.root,true);
    bool refused=false;
    try{loginAt(temporary.root,true);}catch(const Failure &e){refused=!strcmp(e.where,"loginCollision");}
    require(refused,"overwrite");
    loginAt(temporary.root,false);
    auto path=temporary.root+L"\\NativeKM.lnk";
    require(GetFileAttributesW(path.c_str())==INVALID_FILE_ATTRIBUTES,"loginRemoval");
    Handle other(CreateFileW(path.c_str(),GENERIC_READ|GENERIC_WRITE,FILE_SHARE_READ,nullptr,CREATE_NEW,
                             FILE_FLAG_DELETE_ON_CLOSE,nullptr));
    require(other.h!=INVALID_HANDLE_VALUE,"foreignTest");
    try{loginAt(temporary.root,false);}catch(const Failure &){puts("PASS W6 isolated shortcut and collision");return;}
    throw Failure{"foreignRemoval",0};
}
}
