#pragma once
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
inline void loginAt(const std::wstring &dir,bool enable){
    w5::local(dir);
    auto path=dir+L"\\NativeKM.lnk",target=exePath();
    w5::local(target);
    require(SUCCEEDED(CoInitializeEx(nullptr,COINIT_APARTMENTTHREADED)),"loginCOM");
    struct End {~End(){CoUninitialize();}} end;
    Microsoft::WRL::ComPtr<IShellLinkW> link;
    Microsoft::WRL::ComPtr<IPersistFile> file;
    require(SUCCEEDED(CoCreateInstance(CLSID_ShellLink,nullptr,CLSCTX_INPROC_SERVER,IID_PPV_ARGS(link.GetAddressOf()))) &&
            SUCCEEDED(link.As(&file)),"shortcut");
    if(enable){
        require(SUCCEEDED(link->SetPath(target.c_str())) && SUCCEEDED(link->SetArguments(L"--login-resident")) &&
                SUCCEEDED(link->SetDescription(L"NativeKM W6")),"shortcutTarget");
        GUID id{};wchar_t serial[40]{};
        require(SUCCEEDED(CoCreateGuid(&id)) && StringFromGUID2(id,serial,40),"linkID");
        auto pending=dir+L"\\"+serial+L".tmp";
        require(SUCCEEDED(file->Save(pending.c_str(),TRUE)),"saveLink");
        if(!MoveFileW(pending.c_str(),path.c_str())){
            DeleteFileW(pending.c_str());throw Failure{"loginCollision",0};
        }
    }else{
        w5::local(path);
        wchar_t dest[MAX_PATH]{},args[128]{},description[128]{};
        require(SUCCEEDED(file->Load(path.c_str(),STGM_READ)) &&
                link->GetPath(dest,MAX_PATH,nullptr,SLGP_RAWPATH)==S_OK && target==dest &&
                SUCCEEDED(link->GetArguments(args,128)) && !wcscmp(args,L"--login-resident") &&
                SUCCEEDED(link->GetDescription(description,128)) && !wcscmp(description,L"NativeKM W6"),"foreignShortcut");
        file.Reset();link.Reset();
        systemCheck(DeleteFileW(path.c_str()),"removeLink");
    }
}
inline void loginTests(){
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
