#pragma once
#include "clipboard.hpp"
#include <shellapi.h>
#include <shlobj.h>
#include <memory>
#include <set>
#include <sddl.h>
#include <exdisp.h>
#include <shlguid.h>
#include <servprov.h>
#include <shldisp.h>
#include <wrl/client.h>

#include <future>
#include <atomic>
namespace km::w6 {
    extern std::atomic<bool> quitting;
    void preparation(Session &,uint32_t,uint8_t,bool,std::atomic<int> &);
}
namespace km::w5 {
inline std::wstring wideName(const std::string &s){
    return clip::unicode(Bytes(s.begin(),s.end()));
}
inline std::string wireName(const std::wstring &leaf){
    auto bytes=clip::utf8(leaf);
    return std::string(bytes.begin(),bytes.end());
}
inline bool safe(const std::string &s){
    if(s.empty() || s.size()>200 || s.front()=='.' || s.front()==' ' ||
       s.back()=='.' || s.back()==' ')return false;
    try{
        for(auto c:wideName(s)){
            if(c==0x3007 || (c>=0x3400 && c<=0x4DBF) || (c>=0x4E00 && c<=0x9FFF))continue;
            if(!wcschr(L"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789 ._-()+",c))return false;
        }
    }catch(const Failure &){return false;}
    auto stem=s.substr(0,s.find('.'));
    while(!stem.empty() && stem.back()==' ')stem.pop_back();
    for(auto &c:stem)if(c>='a' && c<='z')c=char(c-32);
    if(stem=="AUX" || stem=="CON" || stem=="NUL" || stem=="PRN")return false;
    return !(stem.size()==4 && (stem.substr(0,3)=="COM" || stem.substr(0,3)=="LPT")
              && stem[3]>='0' && stem[3]<='9');
}
struct Offer {
    std::string name;
    uint64_t size;
    uint32_t count()const {
        require(size && (size-1)/capacity<UINT32_MAX-7,"fileSize");
        return uint32_t((size-1)/capacity+1);
    }
    size_t length(uint32_t i)const{return std::min(capacity,size_t(size-i*capacity));}
    Bytes body()const{
        require(safe(name) && count(),"fileName");
        Bytes b;
        for(unsigned i=0;i<8;i++)b.push_back(uint8_t(size>>(8*i)));
        b.push_back(uint8_t(name.size()));
        b.insert(b.end(),name.begin(),name.end());
        for(int i=7;i>=0;i--)b.push_back(uint8_t(size>>(8*i)));
        for(auto c:wideName(name)){b.push_back(uint8_t(c));b.push_back(uint8_t(c>>8));}
        return b;
    }
    static Offer decode(const Bytes &b){
        require(b.size()>=20 && b[8] && b[8]<=200 && b.size()>=19u+b[8] && b.size()<=17u+3u*b[8],"metadata");
        Offer o{std::string(b.begin()+9,b.begin()+9+b[8]),word(b.data())|(uint64_t(word(b.data()+4))<<32)};
        require(o.body()==b,"metadataMismatch");
        return o;
    }
};
struct Hash {
    BCRYPT_ALG_HANDLE provider=nullptr;
    BCRYPT_HASH_HANDLE hash=nullptr;
    Hash(){
        require(!BCryptOpenAlgorithmProvider(&provider,BCRYPT_SHA256_ALGORITHM,nullptr,0),"provider");
        if(BCryptCreateHash(provider,&hash,nullptr,0,nullptr,0,0)){
            BCryptCloseAlgorithmProvider(provider,0);throw Failure{"hash",0};
        }
    }
    void update(Bytes &b){require(!BCryptHashData(hash,b.data(),ULONG(b.size()),0),"update");}
    Bytes finish(){
        Bytes result(32);
        require(!BCryptFinishHash(hash,result.data(),32,0),"finish");
        return result;
    }
    ~Hash(){BCryptDestroyHash(hash);BCryptCloseAlgorithmProvider(provider,0);}
};
inline bool fixedRoot(const std::wstring &s){
    return s.size()==3 && s[0]>=L'A' && s[0]<=L'Z' && s[1]==L':' && s[2]==L'\\' &&
           GetDriveTypeW(s.c_str())==DRIVE_FIXED;
}
inline void local(const std::wstring &path){
    require(path.size()>3 && path[1]==':' && path[2]=='\\' &&
            GetDriveTypeW(path.substr(0,3).c_str())==DRIVE_FIXED &&
            path.find_first_of(L":/",2)==std::wstring::npos,"localOnly");
    for(size_t pos=3;pos<path.size();){
        auto end=path.find(L'\\',pos);
        auto part=path.substr(pos,end-pos);
        require(!part.empty() && part.back()!='.' && part.back()!=' ',"pathComponent");
        DWORD attr=GetFileAttributesW(path.substr(0,end).c_str());
        require(attr!=INVALID_FILE_ATTRIBUTES && !(attr&(FILE_ATTRIBUTE_REPARSE_POINT|FILE_ATTRIBUTE_OFFLINE)),"reparse");
        if(end==std::wstring::npos)break;
        pos=end+1;
    }
}
inline uint64_t regular(HANDLE h){
    BY_HANDLE_FILE_INFORMATION info{};
    require(GetFileType(h)==FILE_TYPE_DISK && GetFileInformationByHandle(h,&info) &&
            info.nNumberOfLinks==1 && !(info.dwFileAttributes&(FILE_ATTRIBUTE_DIRECTORY|FILE_ATTRIBUTE_REPARSE_POINT)),"regular");
    return (uint64_t(info.nFileSizeHigh)<<32)|info.nFileSizeLow;
}
inline Bytes readAt(HANDLE h,uint64_t pos,size_t n){
    LARGE_INTEGER offset{};offset.QuadPart=LONGLONG(pos);
    Bytes b(n);DWORD got=0;
    require(SetFilePointerEx(h,offset,nullptr,FILE_BEGIN) && ReadFile(h,b.data(),DWORD(n),&got,nullptr)
            && got==n,"diskRead");
    return b;
}
struct Stage {
    std::wstring root,path;
    HANDLE h=INVALID_HANDLE_VALUE;
    bool keep=false;
    explicit Stage(const std::wstring &parent=L"",bool browserRoot=false){
        wchar_t tmp[MAX_PATH]{};
        if(parent.empty()){
            auto n=GetTempPathW(MAX_PATH,tmp);
            require(n && n<MAX_PATH,"temp");
            local(tmp);
        }else if(browserRoot)require(fixedRoot(parent),"fixedRoot");
        else local(parent);
        GUID id{};wchar_t token[40]{};
        require(SUCCEEDED(CoCreateGuid(&id)) && StringFromGUID2(id,token,40),"unique");
        root=(parent.empty()?std::wstring(tmp):browserRoot?parent:parent+L"\\")+L"NativeKM-"+token;
        path=root+L"\\.part";
        PSECURITY_DESCRIPTOR sd=nullptr;
        systemCheck(ConvertStringSecurityDescriptorToSecurityDescriptorW(
            L"D:P(A;OICI;FA;;;OW)",SDDL_REVISION_1,&sd,nullptr),"privateACL");
        SECURITY_ATTRIBUTES sa{sizeof(SECURITY_ATTRIBUTES),sd,FALSE};
        auto made=CreateDirectoryW(root.c_str(),&sa);
        LocalFree(sd);
        require(made!=FALSE,"directory");
        if(!parent.empty() && !SetFileAttributesW(root.c_str(),FILE_ATTRIBUTE_HIDDEN)){
            RemoveDirectoryW(root.c_str());throw Failure{"stageVisibility",0};
        }
        DWORD access=GENERIC_READ|GENERIC_WRITE;
        if(!parent.empty())access|=DELETE;
        h=CreateFileW(path.c_str(),access,0,nullptr,CREATE_NEW,
                      FILE_ATTRIBUTE_NORMAL|FILE_FLAG_OPEN_REPARSE_POINT,nullptr);
        if(h==INVALID_HANDLE_VALUE){RemoveDirectoryW(root.c_str());throw Failure{"create",0};}
    }
    void close(){if(h!=INVALID_HANDLE_VALUE){CloseHandle(h);h=INVALID_HANDLE_VALUE;}}
    void append(const Bytes &b){
        DWORD n=0;
        require(WriteFile(h,b.data(),DWORD(b.size()),&n,nullptr) && n==b.size(),"diskWrite");
    }
    void finish(const Offer &o){
        require(safe(o.name) && regular(h)==o.size && FlushFileBuffers(h),"size");
        const auto leaf=wideName(o.name);
        auto finalName=root+L"\\"+leaf;
        BY_HANDLE_FILE_INFORMATION before{},after{};
        systemCheck(GetFileInformationByHandle(h,&before),"identity");
        close();
        systemCheck(MoveFileW(path.c_str(),finalName.c_str()),"rename");
        path=finalName;
        h=CreateFileW(path.c_str(),GENERIC_READ,FILE_SHARE_READ,nullptr,OPEN_EXISTING,FILE_FLAG_OPEN_REPARSE_POINT,nullptr);
        require(regular(h)==o.size && GetFileInformationByHandle(h,&after) &&
                before.dwVolumeSerialNumber==after.dwVolumeSerialNumber &&
                before.nFileIndexHigh==after.nFileIndexHigh && before.nFileIndexLow==after.nFileIndexLow,"identity");
        WIN32_FIND_DATAW d{};
        auto find=FindFirstFileW(path.c_str(),&d);
        require(find!=INVALID_HANDLE_VALUE,"diskName");
        FindClose(find);
        require(leaf==d.cFileName,"diskNameMismatch");
    }
    ~Stage(){
        close();
        if(!keep && !path.empty())DeleteFileW(path.c_str());
        if(!keep || path.empty())RemoveDirectoryW(root.c_str());
    }
};
// Only before the first login. Never interpret stale payloads or refresh the deadline.
inline bool discardable(const Bytes &raw,uint32_t id){
    if(raw.size()!=frameSize)return false;
    Header h{};
    if(parse(raw,h))return h.message!=id &&
        std::all_of(raw.begin()+20+h.length,raw.end()-20,[](uint8_t c){return !c;});
    auto zero=[](uint8_t c){return !c;};
    return std::all_of(raw.begin(),raw.begin()+20,zero) && std::all_of(raw.end()-20,raw.end(),zero);
}
inline bool checkFrame(Bytes &raw){
    if(raw.size()!=frameSize+32)return false;
    auto end=raw.end()-32;
    Bytes expected(end,raw.end());
    raw.resize(frameSize);
    Hash h;h.update(raw);
    return h.finish()==expected;
}
// Even an incomplete transfer must have both matching headers for this exact
// session and index before the receiver can request a fresh copy.
inline bool retryable(const Bytes &raw,uint32_t serial,uint32_t id,uint32_t i,uint32_t count){
    if(raw.size()<72 || raw.size()>=frameSize+32 || raw.size()%512!=32)return false;
    auto p=raw.data();
    return std::equal(p,p+20,p+raw.size()-52) && word(p)==serial && word(p+4)==id &&
        word(p+8)==i && word(p+12)==count && word(p+16)>0 && word(p+16)<=capacity;
}
struct Channel {
    Session &usb;
    uint32_t id;
    uint8_t mode;
    ULONGLONG deadline=GetTickCount64()+10000;
    uint32_t seq=0;
    unsigned segmented=0,retries=0;
    void control(unsigned phase){
        Bytes b(frameSize);
        const auto expected=w2::control(id,phase,false);
        for(unsigned attempt=0;;++attempt){
            usb.transfer(0x89,b,deadline);
            if(b==expected)break;
            require(phase==1 && attempt<3 && discardable(b,id),"fileControl");
            Header h{};
            puts(parse(b,h)?"W5 discarded prior session":"W5 discarded zero envelope");
        }
        b=w2::control(id,phase,true);
        usb.transfer(8,b,deadline);
    }
    void beat(){
        ++seq;
        auto make=[&](bool win){
            auto b=w2::pulse(id,seq,win);b[10]=0xd5;b[11]=mode;return b;
        };
        Bytes b(63);
        for(unsigned attempt=0;;++attempt){
            usb.transfer(0x8b,b,deadline);
            if(b==make(false))break;
            auto old=word(&b[2]),num=word(&b[6]);
            require(seq==1 && attempt<3 && old && old!=id && num && b[11]<=10,"filePulse");
            auto prior=w2::pulse(old,num,false);
            prior[10]=0xd5;prior[11]=b[11];
            require(prior==b,"stalePulse");
            puts("W5 discarded prior pulse");
        }
        auto in=GetTickCount64();
        b=make(true);usb.transfer(10,b,deadline);
        require(GetTickCount64()<deadline,"latePulse");
        deadline=in+10000;
    }
    void send(uint32_t serial,const Bytes &b,uint32_t i=0,uint32_t count=1){
        auto raw=encode({serial,id,i,count,uint32_t(b.size())},b);
        usb.transfer(8,raw,deadline);
    }
    // A 511-byte final packet cannot be the digest-bearing end of a frame.
    // Discard it, challenge with a synthetic marker, verify both parts before retry.
    void realign(uint32_t serial,uint8_t attempt){
        auto signal=w2::pulse(id,serial,true);
        signal[10]=0xd8;signal[11]=mode;signal[12]=attempt;
        usb.transfer(10,signal,deadline);
        Bytes raw(frameSize);
        usb.transfer(0x89,raw,deadline);
        auto marker=fixture(id,2,false);
        if(raw==marker)return;
        auto it=std::search(raw.begin(),raw.end(),marker.begin(),marker.begin()+24);
        require(it!=raw.end(),"probeAbsent");
        size_t offset=size_t(it-raw.begin());
        usb.discardMarkerTail(raw,id,offset,deadline);
        if(mode!=6)printf("W5 probe verified offset=%zu\n",offset);
    }
    Bytes read(uint32_t serial,uint32_t i=0,uint32_t count=1){
        Bytes raw(frameSize);Header h{};
        if(i<count && serial==6+i){
            for(uint8_t attempt=1;;++attempt){
                auto ready=w2::pulse(id,serial,true);
                ready[10]=0xd6;ready[11]=mode;ready[12]=attempt;
                raw.resize(frameSize+32);
                auto parts=usb.readFileFrame(raw,deadline,ready);
                if(parts>1)++segmented;
                if(raw.size()==frameSize+32)break;
                bool match=retryable(raw,serial,id,i,count);
                if(mode!=6)printf("W5 short missing=%zu headers=%d attempt=%u\n",frameSize+32-raw.size(),int(match),unsigned(attempt));
                require(attempt<4,"retryLimit");
                if(raw.size()%512==511){
                    auto p=raw.data();
                    require(word(p)==serial && word(p+4)==id && word(p+8)==i &&
                            word(p+12)==count && word(p+16) && word(p+16)<=capacity,"shortIdentity");
                    realign(serial,attempt);
                }else require(match,"shortFrame");
                ++retries;
            }
            require(checkFrame(raw),"frameDigest");
        }else usb.transfer(0x89,raw,deadline);
        require(parse(raw,h) && h.serial==serial && h.message==id && h.index==i && h.count==count,"fileFrame");
        Bytes b(raw.begin()+20,raw.begin()+20+h.length);
        require(raw==encode(h,b),"filePadding");
        return b;
    }
    void acknowledge(uint32_t serial){
        auto reply=w2::pulse(id,serial,true);
        reply[10]=0xd7;reply[11]=mode;
        usb.transfer(10,reply,deadline);
    }
};
// The desktop is a separate shell view, not an Explorer browser tab.
inline bool desktopFront(HWND w){
    DWORD pid=0,shell=0;
    GetWindowThreadProcessId(w,&pid);
    GetWindowThreadProcessId(GetShellWindow(),&shell);
    HWND root=GetAncestor(w,GA_ROOT);
    wchar_t cls[32]{};
    if(!w || w!=GetForegroundWindow() || !pid || pid!=shell ||
       !root || !GetClassNameW(root,cls,32) || (wcscmp(cls,L"Progman") && wcscmp(cls,L"WorkerW")))return false;
    HWND view=FindWindowExW(root,nullptr,L"SHELLDLL_DefView",nullptr);
    HWND list=view?FindWindowExW(view,nullptr,L"SysListView32",nullptr):nullptr;
    GUITHREADINFO info{};info.cbSize=sizeof(info);
    return list && (w==root || w==list || w==view) && IsWindowVisible(list) &&
           GetGUIThreadInfo(0,&info) && info.hwndFocus==list;
}
#include "tree_source.hpp"
inline bool selectedDesktop(IShellWindows *windows,HWND foreground,const std::vector<std::wstring> &paths){
    using Microsoft::WRL::ComPtr;
    VARIANT loc{},root{};
    loc.vt=VT_I4;loc.lVal=CSIDL_DESKTOP;
    long hwnd=0;
    ComPtr<IDispatch> desktop;
    ComPtr<IServiceProvider> service;
    ComPtr<IShellBrowser> browser;
    ComPtr<IShellView> view;
    ComPtr<IFolderView2> folder;
    ComPtr<IShellItemArray> selected;
    ComPtr<IShellItem> item;
    DWORD count=0;
    if(windows->FindWindowSW(&loc,&root,SWC_DESKTOP,&hwnd,SWFO_NEEDDISPATCH,
        desktop.GetAddressOf())!=S_OK || !desktop || FAILED(desktop.As(&service)) ||
        FAILED(service->QueryService(SID_STopLevelBrowser,IID_PPV_ARGS(browser.GetAddressOf()))) ||
        !browser || FAILED(browser->QueryActiveShellView(view.GetAddressOf())) || !view ||
        FAILED(view.As(&folder)) || FAILED(folder->GetSelection(FALSE,selected.GetAddressOf())) ||
        !selected || FAILED(selected->GetCount(&count)) || count!=paths.size())return false;
    std::set<std::wstring> expected(paths.begin(),paths.end());
    for(DWORD i=0;i<count;++i){
        item.Reset();
        if(FAILED(selected->GetItemAt(i,item.GetAddressOf())) || !item)return false;
        PWSTR value=nullptr;
        if(FAILED(item->GetDisplayName(SIGDN_FILESYSPATH,&value)) || !value)return false;
        const bool match=expected.erase(value)==1;
        CoTaskMemFree(value);
        if(!match)return false;
    }
    return expected.empty() && desktopFront(foreground);
}
// Resolve the actual foreground selection independently of any advertised stream.
inline bool selectedLocal(HWND foreground,const std::vector<std::wstring> &paths){
    using Microsoft::WRL::ComPtr;
    require(SUCCEEDED(CoInitializeEx(nullptr,COINIT_APARTMENTTHREADED)),"shellInit");
    struct Apartment {~Apartment(){CoUninitialize();}} apartment;
    ComPtr<IShellWindows> windows;
    require(SUCCEEDED(CoCreateInstance(CLSID_ShellWindows,nullptr,CLSCTX_LOCAL_SERVER,
                                      IID_PPV_ARGS(windows.GetAddressOf()))),"shellWindows");
    if(desktopFront(foreground))return selectedDesktop(windows.Get(),foreground,paths);
    long n=0;
    require(SUCCEEDED(windows->get_Count(&n)) && n>0 && n<=256,"shellCount");
    unsigned matching=0;
    for(long i=0;i<n;i++){
        VARIANT index{};index.vt=VT_I4;index.lVal=i;
        ComPtr<IDispatch> view,doc;
        ComPtr<IWebBrowser2> browser;
        SHANDLE_PTR hwnd=0;
        if(FAILED(windows->Item(index,&view)) || !view || FAILED(view.As(&browser)) ||
           FAILED(browser->get_HWND(&hwnd)) || reinterpret_cast<HWND>(hwnd)!=foreground)continue;
        ComPtr<IShellFolderViewDual> folder;
        ComPtr<FolderItems> items;
        ComPtr<FolderItem> item;
        long count=0;
        index.lVal=0;
        if(FAILED(browser->get_Document(&doc)) || !doc || FAILED(doc.As(&folder)) ||
           FAILED(folder->SelectedItems(&items)) || !items || FAILED(items->get_Count(&count)) ||
           count<=0 || size_t(count)!=paths.size())continue;
        std::set<std::wstring> expected(paths.begin(),paths.end());
        for(long j=0;j<count;++j){
            index.lVal=j;item.Reset();
            VARIANT_BOOL disk=VARIANT_FALSE;
            BSTR value=nullptr;
            if(FAILED(items->Item(index,&item)) || !item || FAILED(item->get_IsFileSystem(&disk)) ||
               disk!=VARIANT_TRUE || FAILED(item->get_Path(&value)) || !value)return false;
            bool same=expected.erase(std::wstring(value,SysStringLen(value)))==1;
            SysFreeString(value);
            if(!same)return false;
        }
        if(expected.empty())++matching;
    }
    return matching==1 && GetForegroundWindow()==foreground;
}
// Explorer advertises COPY | LINK for a normal Ctrl+C. We only copy bytes.
inline bool copyEffect(DWORD mask,bool shellOwner){
    return mask==DROPEFFECT_COPY || (shellOwner && mask==(DROPEFFECT_COPY|DROPEFFECT_LINK));
}
inline bool permittedFormats(bool wide,bool ansi,bool stream,bool explorerOwner){
    return !ansi && ((!wide && !stream) || (wide && stream && explorerOwner));
}
// The desktop path accepts a new local Explorer copy only. No path from argv or USB.
struct Deferred {
    std::unique_ptr<TreeSource> tree;
    std::wstring path;
    Offer offer{};
    std::unique_ptr<Handle> file;
    DWORD revision=0;
    BY_HANDLE_FILE_INFORMATION identity{};
    void deferRead(){
        systemCheck(GetFileInformationByHandle(file->h,&identity),"sourceIdentity");
        file.reset();
    }
    void reopen(){
        local(path);
        file=std::make_unique<Handle>(CreateFileW(path.c_str(),GENERIC_READ,FILE_SHARE_READ,nullptr,
            OPEN_EXISTING,FILE_FLAG_OPEN_REPARSE_POINT,nullptr));
        BY_HANDLE_FILE_INFORMATION current{};
        require(regular(file->h)==offer.size && GetFileInformationByHandle(file->h,&current) &&
            current.dwVolumeSerialNumber==identity.dwVolumeSerialNumber &&
            current.nFileIndexLow==identity.nFileIndexLow && current.nFileIndexHigh==identity.nFileIndexHigh &&
            !CompareFileTime(&identity.ftLastWriteTime,&current.ftLastWriteTime) &&
            !CompareFileTime(&identity.ftCreationTime,&current.ftCreationTime),"sourceChanged");
    }
};
inline Deferred inspectCopy(clip::Board &board,bool batch=false){
    std::vector<std::wstring> paths;
    Deferred result;
    auto &o=result.offer;
    auto rev=board.revision();
    board.check();
    DWORD pid=0;
    HWND foreground=GetForegroundWindow();
    GetWindowThreadProcessId(foreground,&pid);
    DWORD shell=0;GetWindowThreadProcessId(GetShellWindow(),&shell);
    require(pid && pid==shell && rev!=board.seen,"explorer");
    std::wstring path;
    {
        clip::Open lock(nullptr);
        require(lock.ok && rev==board.revision(),"copyChanged");
        DWORD owner=0;
        GetWindowThreadProcessId(GetClipboardOwner(),&owner);
        auto available=[](const wchar_t *tag){return IsClipboardFormatAvailable(clip::format(tag))!=FALSE;};
        require(permittedFormats(available(L"FileGroupDescriptorW"),available(L"FileGroupDescriptor"),
                                 available(L"FileContents"),owner==shell),"streamSource");
        for(auto tag:{L"Bitwarden",L"1Password",
                      L"ExcludeClipboardContentFromMonitorProcessing",L"Clipboard Viewer Ignore",
                      L"org.nspasteboard.ConcealedType",L"org.nspasteboard.TransientType",L"org.nspasteboard.AutoGeneratedType"})
            require(!IsClipboardFormatAvailable(clip::format(tag)),"restricted");
        auto fmt=clip::format(L"Preferred DropEffect");
        clip::Locked effect(fmt);
        require(effect.p && GlobalSize(effect.h)>=4 && copyEffect(word(static_cast<const uint8_t*>(effect.p)),owner==shell),"copyOnly");
        auto data=HDROP(GetClipboardData(CF_HDROP));
        wchar_t buf[MAX_PATH]{};
        UINT count=data?DragQueryFileW(data,0xffffffff,nullptr,0):0;
        require(count && (batch?count<=capacity/25:count==1),"selectionCount");
        for(UINT i=0;i<count;++i){
            auto n=DragQueryFileW(data,i,nullptr,0);
            require(n>0 && n<MAX_PATH && DragQueryFileW(data,i,buf,MAX_PATH)==n,"copyPath");
            paths.emplace_back(buf,n);
        }
    }
    path=paths.front();
    for(const auto &p:paths)local(p);
    require(selectedLocal(foreground,paths) && rev==board.revision(),"selectionMismatch");
    WIN32_FILE_ATTRIBUTE_DATA info{};
    require(GetFileAttributesExW(path.c_str(),GetFileExInfoStandard,&info),"sourceAttributes");
    if(batch && (paths.size()>1 || (info.dwFileAttributes&FILE_ATTRIBUTE_DIRECTORY) ||
        (!info.nFileSizeLow && !info.nFileSizeHigh))){
        result.tree=std::make_unique<TreeSource>(paths);
        require(rev==board.revision() && selectedLocal(foreground,paths) && rev==board.revision(),"selectionChanged");
        result.offer=result.tree->tree.marker();result.revision=rev;
        return result;
    }
    auto leaf=path.substr(path.find_last_of(L'\\')+1);
    o.name=wireName(leaf);
    require(safe(o.name),"fileName");
    result.file=std::make_unique<Handle>(CreateFileW(path.c_str(),GENERIC_READ,FILE_SHARE_READ,nullptr,OPEN_EXISTING,FILE_FLAG_OPEN_REPARSE_POINT,nullptr));
    o.size=regular(result.file->h);
    o.count();
    require(rev==board.revision(),"copyChanged");
    result.path=path;
    result.revision=rev;
    return result;
}
inline void capture(clip::Board &board,Offer &o,Stage &stage){
    auto until=GetTickCount64()+120000;
    puts("Copy one local file in Explorer now.");fflush(stdout);
    while(board.revision()==board.seen && GetTickCount64()<until){board.pump();Sleep(75);}
    require(GetTickCount64()<until,"explorer");
    auto source=inspectCopy(board);
    auto rev=source.revision;
    auto &src=*source.file;
    auto &path=source.path;
    o=source.offer;
    auto count=o.count();
    require(rev==board.revision() && MessageBoxW(nullptr,(L"Send this file to Mac?\n"+path).c_str(),L"NativeKM",
             MB_YESNO|MB_DEFBUTTON2)==IDYES && rev==board.revision(),"consent");
    for(uint32_t i=0;i<count;i++){
        require(rev==board.revision(),"copyChanged");
        stage.append(readAt(src.h,i*capacity,o.length(i)));
    }
    board.check();
    require(rev==board.revision() && regular(src.h)==o.size,"sourceChanged");
    stage.finish(o);
    board.seen=rev;
}
inline void publishPath(clip::Board &board,const std::wstring &path){
    board.check();
    Bytes b(sizeof(DROPFILES)+(path.size()+2)*sizeof(wchar_t));
    DROPFILES df{};df.pFiles=sizeof(df);df.fWide=TRUE;
    memcpy(b.data(),&df,sizeof(df));
    memcpy(b.data()+sizeof(df),path.data(),path.size()*sizeof(wchar_t));
    clip::Block block(b.size());block.fill(b.data(),b.size());
    auto w=CreateWindowExW(0,L"STATIC",L"NativeKM",0,0,0,0,0,HWND_MESSAGE,nullptr,GetModuleHandleW(nullptr),nullptr);
    require(w!=nullptr,"owner");
    struct Window { HWND h; ~Window(){DestroyWindow(h);} } owner{w};
    clip::Open lock(w);
    require(lock.ok && board.revision()==board.seen && EmptyClipboard(),"copyChanged");
    block.publish(CF_HDROP);
}
inline void publish(clip::Board &board,Stage &stage){
    publishPath(board,stage.path);
    stage.keep=true;
}
// Only fixed synthetic markers. Never echo the discarded bytes.
inline void alignChannel(Session &link,uint32_t id,uint8_t mode){
    Channel c{link,id,mode};
    c.beat();
    for(unsigned round=0;round<4;round++){
        unsigned i=round==0?2:round-1;
        auto marker=fixture(id,i,false);
        Bytes raw(frameSize);
        for(unsigned attempt=0;;attempt++){
            link.transfer(0x89,raw,c.deadline);
            if(raw==marker)break;
            auto header=std::search(raw.begin(),raw.end(),marker.begin(),marker.begin()+24);
            Header h{};
            printf("W5 rejected marker round=%u prior=%d headerOffset=%lld\n",
                   i,int(parse(raw,h) && h.message!=id),header==raw.end()?-1LL:static_cast<long long>(header-raw.begin()));
            require(round==0 && attempt<7,"markerRejected");
            if(header!=raw.end()){
                link.discardMarkerTail(raw,id,size_t(header-raw.begin()),c.deadline);
                puts("W5 discarded validated probe tail");
                break;
            }
        }
        auto reply=fixture(id,i,true);
        link.transfer(8,reply,c.deadline);
        c.beat();
    }
}
inline void resync(uint32_t id){
    Session link(locate(),false);
    puts("READY NativeKM USB");fflush(stdout);
    alignChannel(link,id,10);
    puts("PASS W5 windows synchronized");
}
inline int modeOf(const std::string &arg){
    static const std::string names[]={"--file-test","--file-back","--file-large","--file-backlarge",
                                      "--file-drop","--file-backdrop","--file-to-win","--file-to-mac","--file-stress","--file-backstress"};
    for(int i=0;i<10;i++)if(arg==names[i])return i;
    return -1;
}
inline void run(uint32_t id,int mode,Session *resident=nullptr){
    const bool send=mode%2==1,test=mode<6 || mode>=8,drop=mode==4 || mode==5;
    Offer fixture{send?"Win+Test (2).zip":"Mac+Test (1).bin",mode>=8 ? 546485183ULL : uint64_t(mode==2 || mode==3 ? 64:8)*1048576+17};
    auto stage=std::make_unique<Stage>();
    auto root=stage->root;
    std::unique_ptr<clip::Board> board;
    Offer offer{};
    std::atomic<int> readyState{0};
    std::future<void> pump;
    if(resident)pump=std::async(std::launch::async,[&]{
        w6::preparation(*resident,id,uint8_t(mode),test,readyState);
    });
    try{
    if(!test){
        board=std::make_unique<clip::Board>(false);
        if(send)capture(*board,offer,*stage);
        else require(MessageBoxW(nullptr,L"Receive one file from Mac to the clipboard?",L"NativeKM",MB_YESNO|MB_DEFBUTTON2)==IDYES,"consent");
    }else if(send){
        offer=fixture;
        for(uint32_t i=0;i<offer.count();i++){
            Bytes data(offer.length(i));
            require(!BCryptGenRandom(nullptr,data.data(),ULONG(data.size()),BCRYPT_USE_SYSTEM_PREFERRED_RNG),"random");
            stage->append(data);
        }
        stage->finish(offer);
    }
    }catch(...){readyState=-1;throw;}
    if(resident){
        readyState=1;
        pump.get();
        if(board){board->check();require(board->revision()==board->seen,"copyChanged");}
    }else if(!test){
        char tag[32]{};
        sprintf_s(tag,"W5-%08x",id);
        auto ready=std::string(tag)+".ready",go=std::string(tag)+".go";
        puts("Waiting for Mac");fflush(stdout);
        Handle marker(CreateFileA(ready.c_str(),GENERIC_WRITE,FILE_SHARE_READ,nullptr,CREATE_NEW,FILE_ATTRIBUTE_NORMAL,nullptr));
        require(marker.h!=INVALID_HANDLE_VALUE,"oneShot");
        auto until=GetTickCount64()+240000;
        while(GetFileAttributesA(go.c_str())==INVALID_FILE_ATTRIBUTES){
            require(GetTickCount64()<until,"peerWait");
            board->pump();Sleep(100);
        }
        board->check();
        require(board->revision()==board->seen,"copyChanged");
    }
    bool interrupted=false,waitingForData=false;
    unsigned frames=0;
    auto began=GetTickCount64();
    try{
        std::unique_ptr<Session> owned;
        if(!resident)owned=std::make_unique<Session>(locate(),false);
        Channel c{resident?*resident:*owned,id,uint8_t(mode)};
        puts("READY NativeKM USB");fflush(stdout);
        c.beat();
        c.control(1);c.control(2);c.beat();
        if(send)c.send(5,offer.body());
        else{
            offer=Offer::decode(c.read(5));
            require(!test || offer.body()==fixture.body(),"fixture");
        }
        c.beat();
        Hash hash;
        auto count=offer.count();
        for(uint32_t i=0;i<count;i++){
            if(resident){require(!w6::quitting,"residentExit");if(board)board->check();}
            auto n=offer.length(i);
            if(!send){
                waitingForData=true;
                auto b=c.read(6+i,i,count);
                waitingForData=false;
                require(b.size()==n,"chunkLength");
                stage->append(b);
            }
            auto b=readAt(stage->h,i*capacity,n);
            hash.update(b);
            if(send)c.send(6+i,b,i,count);
            else if((i+1)%8==0 || i+1==count)c.acknowledge(6+i);
            ++frames;
            if(frames%8==0)c.beat();
            if(drop && send && frames==8){interrupted=true;break;}
        }
        if(!interrupted){
            c.beat();
            auto proof=offer.body(),digest=hash.finish();
            proof.insert(proof.end(),digest.begin(),digest.end());
            if(send){
                c.send(6+count,proof);
                require(c.read(7+count)==proof,"integrity");
            }else{
                require(c.read(6+count)==proof,"integrity");
                stage->finish(offer);
                c.send(7+count,proof);
            }
            c.beat();c.control(3);c.control(4);
            if(test)printf("W5 segmented=%u retries=%u\n",c.segmented,c.retries);
        }
    }catch(const Failure &e){
        if(test)printf("W5 windows stopped frames=%u receive=%d elapsedMs=%llu\n",
                       frames,int(waitingForData),GetTickCount64()-began);
        if(!drop || send || !waitingForData || frames!=8 || strcmp(e.where,"transferTimeout") || e.code!=WAIT_TIMEOUT)throw;
        interrupted=true;
    }
    if(!test && !send)publish(*board,*stage);
    stage.reset();
    if(test)require(GetFileAttributesW(root.c_str())==INVALID_FILE_ATTRIBUTES && GetLastError()==ERROR_FILE_NOT_FOUND,"cleanup");
    require(interrupted==drop,"injection");
    puts(drop?"PASS W5 windows interrupted cleanup":"PASS W5 windows name size sha256 logout");
}
inline void tests(){
    for(DWORD mask=0;mask<8;mask++){
        require(copyEffect(mask,true)==(mask==1 || mask==5) && copyEffect(mask,false)==(mask==1),"dropEffect");
        require(!copyEffect(mask|DROPEFFECT_SCROLL,true),"extraDropFlags");
    }
    for(unsigned mask=0;mask<16;mask++){
        auto ok=permittedFormats((mask&1)!=0,(mask&2)!=0,(mask&4)!=0,(mask&8)!=0);
        require(ok==(mask==0 || mask==8 || mask==13),"formatGuard");
    }
    auto marker=fixture(31,2,false);
    Hash hash;hash.update(marker);
    auto digest=hash.finish();
    marker.insert(marker.end(),digest.begin(),digest.end());
    Bytes assembled(frameSize+32);
    size_t offset=0;
    auto pieces=collectFrame(assembled,[&](Bytes &dst,bool first){
        require(first==(offset==0),"credit");
        size_t n=offset?65056:197120;
        std::copy_n(marker.begin()+offset,n,dst.begin());
        offset+=n;
        return n;
    });
    require(pieces==2 && assembled==marker,"splitIntegration");
    for(size_t n:{0u,1u,512u,262656u}){
        bool refused=false;
        try{collectFrame(assembled,[&](Bytes &,bool){return n;});}catch(const Failure &){refused=true;}
        require(refused,"invalidPiece");
    }
    auto shortFrame=marker;
    shortFrame.erase(shortFrame.begin()+512,shortFrame.begin()+16384);
    require(retryable(shortFrame,3,31,2,3) && !retryable(shortFrame,3,32,2,3),"lostPackets");
    shortFrame[0]^=1;
    require(!retryable(shortFrame,3,31,2,3),"badShortHeader");
    auto damaged=marker;damaged[20]^=1;
    require(checkFrame(marker) && !checkFrame(damaged),"digestFault");
    auto prior=w2::control(31,1,false);
    require(discardable(prior,32) && !discardable(prior,31) && discardable(Bytes(frameSize),31),"prior");
    prior.back()^=1;
    require(!discardable(prior,32),"badEnvelope");
    const Bytes expectedHan{1,0,0,0,0,0,0,0,3,0xE4,0xB8,0xAD,0,0,0,0,0,0,0,1,0x2D,0x4E};
    require(Offer{"中",1}.body()==expectedHan && Offer::decode(expectedHan).name=="中","hanWire");
    for(size_t i=0;i<expectedHan.size();i++){
        auto bad=expectedHan;bad[i]^=1;
        bool rejected=false;
        try{Offer::decode(bad);}catch(const Failure &){rejected=true;}
        require(rejected,"hanMismatch");
    }
    const auto limitName=wireName(std::wstring(66,L'文')+L"ab");
    require(safe(limitName) && !safe(limitName+"a") && !safe(std::string("a\0b",3)),"hanBounds");
    for(auto s:{"中/文","中\\文","中:文","中\u202E文","CON.中文","中文.","\xC0\xAF"})require(!safe(s),"unsafeHan");
    {
        Stage staged;
        staged.append({1});
        const std::wstring leaf=L"報告+测试 (1).pdf";
        staged.finish(Offer::decode(Offer{wireName(leaf),1}.body()));
        require(staged.path==staged.root+L"\\"+leaf && readAt(staged.h,0,1)==Bytes{1},"hanDisk");
    }
    puts("PASS W5 windows Han filename, dual encoding and disk");
    Offer a{"A+1.exe",4294967313ULL};
    auto b=a.body();
    require(Offer::decode(b).size==a.size,"size64");
    for(size_t i=0;i<b.size();i++){
        auto bad=b;bad[i]^=1;
        bool rejected=false;
        try{Offer::decode(bad);}catch(const Failure &){rejected=true;}
        require(rejected,"metadataFault");
    }
    for(auto s:{"../bad","a:b","CON.bin","LPT1","x.","a\\b",""})require(!safe(s),"unsafeName");
    for(uint64_t n:{0ULL,(uint64_t(UINT32_MAX)-7)*capacity+1}){
        bool rejected=false;
        try{Offer{"A",n}.count();}catch(const Failure &){rejected=true;}
        require(rejected,"sizeBound");
    }
    Stage stage;
    stage.append({1});
    auto path=stage.root+L"\\A.bin";
    Handle existing(CreateFileW(path.c_str(),GENERIC_WRITE|GENERIC_READ,0,nullptr,CREATE_NEW,
                                FILE_FLAG_DELETE_ON_CLOSE,nullptr));
    require(existing.h!=INVALID_HANDLE_VALUE,"collisionSetup");
    bool rejected=false;
    try{stage.finish(Offer{"A.bin",1});}catch(const Failure &e){rejected=!strcmp(e.where,"rename");}
    require(rejected && regular(existing.h)==0,"collision");
    puts("PASS W5 windows metadata");
}
}
