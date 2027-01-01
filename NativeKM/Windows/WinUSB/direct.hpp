// Lock the locally selected folder and its ancestors against rename until
// commit. No directory or absolute path is accepted from the USB peer.
struct PasteFolder {
    std::wstring path;
    std::vector<std::unique_ptr<Handle>> pins;
    const bool root;
    static void validatePath(const std::wstring &value){
        if(value.size()==3){
            wchar_t volume[MAX_PATH]{};
            require(w5::fixedRoot(value) &&
                    GetVolumeNameForVolumeMountPointW(value.c_str(),volume,MAX_PATH),"driveRoot");
        }else{
            require(value.find(L'\0')==value.npos,"pasteNul");
            w5::local(value);
        }
    }
    void validate()const{validatePath(path);}
    explicit PasteFolder(const std::wstring &folder):path(folder),root(folder.size()==3){
        validate();
        for(size_t pos=3;pos<path.size() || root;){
            auto end=path.find(L'\\',pos);
            auto prefix=path.substr(0,end);
            auto pin=std::make_unique<Handle>(CreateFileW(prefix.c_str(),FILE_READ_ATTRIBUTES,
                FILE_SHARE_READ|FILE_SHARE_WRITE,nullptr,OPEN_EXISTING,
                FILE_FLAG_OPEN_REPARSE_POINT|FILE_FLAG_BACKUP_SEMANTICS,nullptr));
            BY_HANDLE_FILE_INFORMATION info{};
            require(GetFileInformationByHandle(pin->h,&info) &&
                (info.dwFileAttributes&FILE_ATTRIBUTE_DIRECTORY) &&
                !(info.dwFileAttributes&(FILE_ATTRIBUTE_REPARSE_POINT|FILE_ATTRIBUTE_OFFLINE)),"pastePin");
            pins.push_back(std::move(pin));
            if(end==std::wstring::npos)break;
            pos=end+1;
        }
        check();
    }
    void check()const{
        validate();
        require(!pins.empty(),"pasteRoot");
        Handle current(CreateFileW(path.c_str(),FILE_READ_ATTRIBUTES,FILE_SHARE_READ|FILE_SHARE_WRITE,
            nullptr,OPEN_EXISTING,FILE_FLAG_OPEN_REPARSE_POINT|FILE_FLAG_BACKUP_SEMANTICS,nullptr));
        BY_HANDLE_FILE_INFORMATION a{},b{};
        require(GetFileInformationByHandle(pins.back()->h,&a) && GetFileInformationByHandle(current.h,&b) &&
                a.dwVolumeSerialNumber==b.dwVolumeSerialNumber && a.nFileIndexHigh==b.nFileIndexHigh &&
                a.nFileIndexLow==b.nFileIndexLow && !(b.dwFileAttributes&FILE_ATTRIBUTE_REPARSE_POINT),"pasteIdentity");
    }
    std::wstring target(const w5::Offer &offer)const{
        require(w5::safe(offer.name) && offer.count(),"pasteName");
        auto result=path+(root?L"":L"\\")+w5::wideName(offer.name);
        require(result.size()<MAX_PATH,"pasteLength");
        return result;
    }
    // The private staging directory and the final file need different rights.
    enum class Access {ready,child,denied,collision};
    static Access decide(bool volume,bool addFile,bool addDirectory){
        if(!addFile)return volume?Access::child:Access::denied;
        return addDirectory?Access::ready:Access::denied;
    }
    bool permits(DWORD rights)const{
        Handle h(CreateFileW(path.c_str(),rights|FILE_READ_ATTRIBUTES,FILE_SHARE_READ|FILE_SHARE_WRITE,
            nullptr,OPEN_EXISTING,FILE_FLAG_OPEN_REPARSE_POINT|FILE_FLAG_BACKUP_SEMANTICS,nullptr));
        if(h.h==INVALID_HANDLE_VALUE){
            auto err=GetLastError();
            if(err==ERROR_ACCESS_DENIED)return false;
            throw Failure{"pasteAccess",err};
        }
        BY_HANDLE_FILE_INFORMATION a{},b{};
        require(GetFileInformationByHandle(pins.back()->h,&a) && GetFileInformationByHandle(h.h,&b) &&
            a.dwVolumeSerialNumber==b.dwVolumeSerialNumber && a.nFileIndexHigh==b.nFileIndexHigh &&
            a.nFileIndexLow==b.nFileIndexLow,"pasteAccessIdentity");
        return true;
    }
    Access preflight(const w5::Offer &offer)const{
        check();
        const auto name=target(offer);
        if(GetFileAttributesW(name.c_str())!=INVALID_FILE_ATTRIBUTES)return Access::collision;
        if(GetLastError()!=ERROR_FILE_NOT_FOUND)return Access::denied;
        const bool add=permits(FILE_ADD_FILE);
        return decide(root,add,add && permits(FILE_ADD_SUBDIRECTORY));
    }
    std::unique_ptr<PasteFolder> childFolder()const{
        check();
        auto child=path+(root?L"":L"\\")+L"NativeKM";
        if(!CreateDirectoryW(child.c_str(),nullptr)){
            auto err=GetLastError();
            if(err!=ERROR_ALREADY_EXISTS)throw Failure{"pasteChild",err};
        }
        auto result=std::make_unique<PasteFolder>(child);
        check();
        return result;
    }
    // Same-volume rename of the open, verified file. Never request replacement.
    // There is no asynchronous Explorer operation or synthetic second Ctrl+V.
    std::wstring install(w5::Stage &stage,const w5::Offer &offer)const{
        auto finalName=target(offer);
        require(!stage.keep && stage.root.substr(0,stage.root.find_last_of(L'\\')+(root?1:0))==path &&
                w5::regular(stage.h)==offer.size && FlushFileBuffers(stage.h),"pasteSize");
        check();
        auto bytes=DWORD(finalName.size()*sizeof(wchar_t));
        Bytes storage(sizeof(FILE_RENAME_INFO)+bytes,0);
        auto rename=reinterpret_cast<FILE_RENAME_INFO*>(storage.data());
        rename->ReplaceIfExists=FALSE;
        rename->FileNameLength=bytes;
        std::memcpy(rename->FileName,finalName.data(),bytes);
        BY_HANDLE_FILE_INFORMATION before{},after{};
        systemCheck(GetFileInformationByHandle(stage.h,&before),"pasteBefore");
        if(!SetFileInformationByHandle(stage.h,FileRenameInfo,rename,DWORD(storage.size()))){
            auto err=GetLastError();
            throw Failure{err==ERROR_ALREADY_EXISTS || err==ERROR_FILE_EXISTS?"pasteCollision":"pasteRename",err};
        }
        // Ownership has changed. No cleanup path may delete the destination.
        stage.path.clear();
        wchar_t resolved[MAX_PATH+4]{};
        auto n=GetFinalPathNameByHandleW(stage.h,resolved,MAX_PATH+4,FILE_NAME_NORMALIZED|VOLUME_NAME_DOS);
        require(n && n<MAX_PATH+4 && std::wstring(resolved)==L"\\\\?\\"+finalName &&
                GetFileInformationByHandle(stage.h,&after) && before.dwVolumeSerialNumber==after.dwVolumeSerialNumber &&
                before.nFileIndexHigh==after.nFileIndexHigh && before.nFileIndexLow==after.nFileIndexLow &&
                w5::regular(stage.h)==offer.size,"pasteVerify");
        stage.close();
        return finalName;
    }
};

#include "shell_progress.hpp"
#include "shell_move.hpp"

// Included inside km::w6. Only activate paste for an offered file and a
// foreground local Explorer folder. No global hook or background input.
struct ExplorerPaste {
    bool registered=false;
    HWND destination=nullptr;
    std::unique_ptr<PasteFolder> folder,original;
    uint64_t ticket=0,until=0;
    void dismiss(){
        if(ticket){childQuestion=0;ticket=0;}
    }
    bool shellMove=false,overwrite=false;
    enum class Choice {wait,accept,proceed,cancel};
    Choice choice(uint64_t answer,ULONGLONG now,HWND focus)const{
        if(!ticket || now>=until || answer==~ticket || !destination || focus!=destination)return Choice::cancel;
        if(answer==(ticket|128))return Choice::proceed;
        return answer==ticket?Choice::accept:Choice::wait;
    }
    bool prepare(clip::Board &board,const w5::Offer &offer){
        using Access=PasteFolder::Access;
        try{
            board.check();
            require(!quitting && !vendorActive() && board.revision()==board.seen,"pasteRevision");
            if(ticket){
                const auto decision=choice(childAnswer.load(),GetTickCount64(),front());
                if(decision==Choice::cancel){reset();return false;}
                if(decision==Choice::wait)return false;
                dismiss();
                require(folder && folder->root && path(destination)==folder->path &&
                        folder->preflight(offer)==Access::child,"pasteMoved");
                board.check();
                require(!quitting && board.revision()==board.seen && !vendorActive(),"pasteChanged");
                if(decision==Choice::proceed){
                    require(!shellMoveJob::busy(),"shellBusy");
                    shellMove=true;
                    return true;
                }
                original=std::move(folder);
                folder=original->childFolder();
            }
            auto access=folder->preflight(offer);
            if(access==Access::child){
                ticket=(++childSerial<<8)|uint64_t(folder->path[0]);
                until=GetTickCount64()+30000;
                childQuestion=ticket;
                return false;
            }
            if(access==Access::collision){checkDestination();overwrite=true;return true;}
            require(access==Access::ready,"pasteDenied");
            checkDestination();
            return true;
        }catch(const Failure &failure){
            if(!strcmp(failure.where,"desktopChanged") || !strcmp(failure.where,"pasteRevision") ||
               !strcmp(failure.where,"pasteChanged"))throw;
            reset();progressValue=106;++progressGeneration;return false;
        }
    }
    void checkDestination()const{
        if(original)original->check();
        require(folder && path(destination)==(original?original:folder)->path,"pasteMoved");
    }
    static bool logon(HANDLE process,LUID &id){
        HANDLE raw=nullptr;
        if(!OpenProcessToken(process,TOKEN_QUERY,&raw))return false;
        Handle token(raw);
        TOKEN_STATISTICS stats{};
        DWORD n=0;
        if(!GetTokenInformation(token.h,TokenStatistics,&stats,sizeof(stats),&n))return false;
        id=stats.AuthenticationId;
        return true;
    }
    static bool separateExplorer(DWORD owner,DWORD desktop){
        Handle process(OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION|SYNCHRONIZE,FALSE,owner));
        Handle shell(OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION|SYNCHRONIZE,FALSE,desktop));
        if(!process.h || !shell.h)return false;
        DWORD sid=0,other=0;
        if(!ProcessIdToSessionId(owner,&sid) || !ProcessIdToSessionId(desktop,&other) ||
           sid!=other || sid!=WTSGetActiveConsoleSessionId())return false;
        wchar_t expected[MAX_PATH]{};
        auto len=GetSystemWindowsDirectoryW(expected,MAX_PATH);
        if(!len || len>=MAX_PATH-14 || wcscat_s(expected,L"\\explorer.exe"))return false;
        LUID mine{};
        if(!logon(GetCurrentProcess(),mine))return false;
        for(auto h:{process.h,shell.h}){
            wchar_t image[MAX_PATH]{};
            DWORD n=MAX_PATH;
            LUID auth{};
            if(!QueryFullProcessImageNameW(h,0,image,&n) || _wcsicmp(expected,image) ||
               !logon(h,auth) || auth.LowPart!=mine.LowPart || auth.HighPart!=mine.HighPart ||
               WaitForSingleObject(h,0)!=WAIT_TIMEOUT)return false;
        }
        return true;
    }
    static HWND front(shellfile::ExplorerOwners *owners=nullptr,shellfile::Trace *trace=nullptr,
                      PasteProgress *progress=nullptr,bool checkUI=true){
        HWND active=GetForegroundWindow(),desktop=GetShellWindow();
        HWND w=active;
        if(progress && active!=progress->origin){
            if(!progress->accept(active,checkUI)){
                if(trace)trace->reject(shellfile::Refusal::foreground);
                return nullptr;
            }
            w=progress->origin;
        }
        DWORD pid=0,shell=0;
        GetWindowThreadProcessId(w,&pid);
        GetWindowThreadProcessId(desktop,&shell);
        const bool list=w5::desktopFront(w);
        wchar_t name[64]{};
        const bool cabinet=w && IsWindowVisible(w) && GetAncestor(w,GA_ROOT)==w &&
            GetClassNameW(w,name,64) && !wcscmp(name,L"CabinetWClass");
        const bool independent=cabinet && pid && shell && pid!=shell && separateExplorer(pid,shell);
        DWORD after=0;
        if(!shellfile::ExplorerOwners::validWindow(pid,shell,list,cabinet,independent) ||
           active!=GetForegroundWindow() || desktop!=GetShellWindow() || !GetWindowThreadProcessId(w,&after) || after!=pid){
            if(trace)trace->reject(cabinet?shellfile::Refusal::identity:shellfile::Refusal::foreground);
            return nullptr;
        }
        if(owners)*owners={shell,pid};
        return w;
    }
    static std::wstring path(HWND w,PasteProgress *progress=nullptr){
        using Microsoft::WRL::ComPtr;
        require(w && w==front(nullptr,nullptr,progress,false) && SUCCEEDED(CoInitializeEx(nullptr,COINIT_APARTMENTTHREADED)),"pasteFocus");
        struct Apartment {~Apartment(){CoUninitialize();}} apartment;
        if(w5::desktopFront(w)){
            auto desktop=known(FOLDERID_Desktop);
            PasteFolder::validatePath(desktop);
            require(w5::desktopFront(w),"desktopMoved");
            return desktop;
        }
        ComPtr<IShellWindows> windows;
        require(SUCCEEDED(CoCreateInstance(CLSID_ShellWindows,nullptr,CLSCTX_LOCAL_SERVER,
                IID_PPV_ARGS(windows.GetAddressOf()))),"pasteWindows");
        long n=0;
        require(SUCCEEDED(windows->get_Count(&n)) && n>0 && n<=256,"pasteCount");
        std::wstring result;
        for(long i=0;i<n;i++){
            VARIANT index{};index.vt=VT_I4;index.lVal=i;
            ComPtr<IDispatch> view,doc;
            ComPtr<IWebBrowser2> browser;
            SHANDLE_PTR hwnd=0;
            if(FAILED(windows->Item(index,&view)) || !view || FAILED(view.As(&browser)) ||
               FAILED(browser->get_HWND(&hwnd)) || reinterpret_cast<HWND>(hwnd)!=w)continue;
            ComPtr<IShellFolderViewDual> v;
            ComPtr<Folder> base;
            ComPtr<Folder2> f;
            ComPtr<FolderItem> self;
            BSTR value=nullptr;
            require(result.empty() && SUCCEEDED(browser->get_Document(&doc)) && doc &&
                SUCCEEDED(doc.As(&v)) && SUCCEEDED(v->get_Folder(&base)) && base &&
                SUCCEEDED(base.As(&f)) && SUCCEEDED(f->get_Self(&self)) && self &&
                SUCCEEDED(self->get_Path(&value)) && value,"pasteFolder");
            result.assign(value,SysStringLen(value));SysFreeString(value);
        }
        PasteFolder::validatePath(result);
        require(front(nullptr,nullptr,progress,false)==w,"pasteFocus");
        return result;
    }
    void reset(){
        dismiss();shellMove=false;overwrite=false;original.reset();folder.reset();destination=nullptr;
        if(registered)UnregisterHotKey(nullptr,0x4b37);
        registered=false;
        MSG m{};
        while(PeekMessageW(&m,nullptr,WM_HOTKEY,WM_HOTKEY,PM_REMOVE)){}
    }
    ~ExplorerPaste(){reset();}
    // Arming must never consume a WM_HOTKEY: only the pulse that can
    // return a paste request may remove it from the thread's queue.
    HWND arm(){
        HWND w=front();
        if(!w){
            reset();
            pasteStatus=PasteStatus::needFocus;
            return nullptr;
        }
        if(!registered){
            if(!RegisterHotKey(nullptr,0x4b37,MOD_CONTROL|MOD_NOREPEAT,'V')){
                pasteStatus=PasteStatus::busy;
                return nullptr;
            }
            registered=true;
        }
        pasteStatus=w5::desktopFront(w)?PasteStatus::desktop:PasteStatus::folder;
        return w;
    }
    bool requested(){
        HWND w=arm();
        if(!w)return false;
        MSG m{};
        if(!PeekMessageW(&m,nullptr,WM_HOTKEY,WM_HOTKEY,PM_REMOVE))return false;
        require(m.wParam==0x4b37 && HIWORD(m.lParam)=='V' && (LOWORD(m.lParam)&MOD_CONTROL),"pasteKey");
        pasteStatus=PasteStatus::received;
        destination=w;folder=std::make_unique<PasteFolder>(path(w));
        return true;
    }
    void checkCommit(clip::Board &board){
        checkDestination();
        for(int i=0;i<160 && ((GetAsyncKeyState(VK_CONTROL)|GetAsyncKeyState('V'))&0x8000);++i)Sleep(5);
        for(int key:{VK_SHIFT,VK_MENU,VK_LWIN,VK_RWIN,VK_CONTROL,int('V')})
            require(!(GetAsyncKeyState(key)&0x8000),"pasteHeld");
        board.check();
        checkDestination();
        require(board.revision()==board.seen && !quitting &&
                !vendorActive(),"pasteChanged");
    }
    void commit(clip::Board &board,w5::Stage &stage,const w5::Offer &offer){
        checkCommit(board);
        auto finalName=folder->install(stage,offer);
        reset();
        pasteStatus=PasteStatus::sent;
        // A later clipboard change must never invalidate a completed disk write.
        // Do not replace a newer clipboard or synthesize a key into another app.
        if(board.revision()==board.seen){
            try{
                w5::publishPath(board,finalName);
                board.seen=board.revision();
            }catch(const Failure &){pasteStatus=PasteStatus::clipboardBusy;}
        }
    }
};

#include "paste_menu.hpp"
#include "folders.hpp"
#include "tree_receive.hpp"
#include "shell_clipboard.hpp"

// Exercise the actual rename path without a desktop, clipboard, USB or live application.
inline void pasteTests(){
    w5::Stage sandbox;
    PasteFolder folder(sandbox.root);
    const Bytes data{1,7,42,99};
    w5::Offer offer{"Paste+1.bin",data.size()};
    // Read-only pin of the local test volume. Never create a file in its root.
    const auto drivePath=sandbox.root.substr(0,3);
    bool localRejected=false;
    try{w5::local(drivePath);}catch(const Failure &){localRejected=true;}
    require(localRejected,"genericRootStillDenied");
    PasteFolder drive(drivePath);
    require(drive.root && drive.pins.size()==1 && drive.target(offer)==drivePath+L"Paste+1.bin" &&
            !folder.root,"fixedRootPath");
    for(auto suffix:{L"..",L".",L"\\",L"bad:ads",L"trailing."}){
        bool denied=false;
        try{PasteFolder::validatePath(drivePath+suffix);}catch(const Failure &){denied=true;}
        require(denied,"rootEscape");
    }
    puts("PASS fixed volume root pin, single separator and path refusals");
    using Access=PasteFolder::Access;
    require(PasteFolder::decide(true,false,true)==Access::child &&
            PasteFolder::decide(false,false,true)==Access::denied &&
            PasteFolder::decide(true,true,false)==Access::denied &&
            PasteFolder::decide(true,true,true)==Access::ready,"writeRights");
    require(folder.preflight(offer)==Access::ready,"sandboxWrite");
    const auto childPath=sandbox.root+L"\\NativeKM";
    {
        auto child=folder.childFolder();
        auto again=folder.childFolder();
        require(child->path==childPath && again->preflight(offer)==Access::ready,"childReuse");
        w5::Stage staged(childPath);
        staged.append(data);
        auto finalPath=child->install(staged,offer);
        require(again->preflight(offer)==Access::collision && DeleteFileW(finalPath.c_str()),"childCollision");
    }
    require(RemoveDirectoryW(childPath.c_str()),"childCleanup");
    {
        Handle occupied(CreateFileW(childPath.c_str(),GENERIC_WRITE,0,nullptr,CREATE_NEW,FILE_FLAG_DELETE_ON_CLOSE,nullptr));
        require(occupied.h!=INVALID_HANDLE_VALUE,"childOccupied");
        bool refused=false;
        try{folder.childFolder();}catch(const Failure &){refused=true;}
        require(refused,"childNotFolder");
    }
    {
        ExplorerPaste paste;
        using Choice=ExplorerPaste::Choice;
        const auto window=HWND(INT_PTR(42));
        paste.destination=window;paste.ticket=123;paste.until=500;
        require(paste.choice(122,499,window)==Choice::wait &&
                paste.choice(123,499,window)==Choice::accept &&
                paste.choice(123|128,499,window)==Choice::proceed &&
                paste.choice(123,500,window)==Choice::cancel &&
                paste.choice(~uint64_t(123),499,window)==Choice::cancel &&
                paste.choice(123,499,nullptr)==Choice::cancel,"childChoice");
        paste.reset();
        require(!paste.ticket && paste.choice(123,499,window)==Choice::cancel,"childCancelled");
    }
    puts("PASS write preflight, fallback, reuse, collision and non-directory");
    auto target=folder.target(offer);
    struct Cleanup {std::wstring path; ~Cleanup(){DeleteFileW(path.c_str());}} cleanup{target};
    std::wstring staging;
    {
        w5::Stage first(folder.path);
        staging=first.root;
        first.append(data);
        require(GetFileAttributesW(target.c_str())==INVALID_FILE_ATTRIBUTES,"earlyPublish");
        require(folder.install(first,offer)==target,"commitPath");
    }
    require(GetFileAttributesW(staging.c_str())==INVALID_FILE_ATTRIBUTES,"stageCleanup");
    {
        w5::Stage second(folder.path);
        second.append({9,8,7,6});
        bool collision=false;
        try{folder.install(second,offer);}catch(const Failure &e){collision=!strcmp(e.where,"pasteCollision");}
        require(collision,"overwrite");
    }
    {
        Handle file(CreateFileW(target.c_str(),GENERIC_READ,FILE_SHARE_READ,nullptr,OPEN_EXISTING,
            FILE_FLAG_OPEN_REPARSE_POINT,nullptr));
        require(w5::regular(file.h)==data.size() && w5::readAt(file.h,0,data.size())==data,"commitReadback");
    }
    for(auto name:{"..\\other.bin","A:B","A/1.bin","COM1.txt"}){
        bool rejected=false;
        try{folder.target({name,1});}catch(const Failure &){rejected=true;}
        require(rejected,"unsafeDestination");
    }
    {
        w5::Stage partial(folder.path);
        staging=partial.root;
        partial.append({3});
        bool refused=false;
        try{folder.install(partial,{"Incomplete.bin",4});}catch(const Failure &){refused=true;}
        require(refused && GetFileAttributesW((folder.path+L"\\Incomplete.bin").c_str())==INVALID_FILE_ATTRIBUTES,
                "partialCommit");
    }
    require(GetFileAttributesW(staging.c_str())==INVALID_FILE_ATTRIBUTES,"partialCleanup");
    w5::Stage repeated(folder.path);
    repeated.append(data);
    auto second=folder.install(repeated,{"Paste+2.bin",data.size()});
    Cleanup cleanup2{second};
    Handle check(CreateFileW(second.c_str(),GENERIC_READ,FILE_SHARE_READ,nullptr,OPEN_EXISTING,FILE_FLAG_OPEN_REPARSE_POINT,nullptr));
    require(w5::regular(check.h)==data.size() && w5::readAt(check.h,0,data.size())==data,"secondReadback");
    puts("PASS W7 direct disk publish twice, collision, partial cleanup, invalid names");
}

// Unwind the clipboard/OLE, pending file, folder and paste handlers first.
struct LockEdge {uint32_t seq; ULONGLONG received,deadline;};
// A single validated sample decides whether this control boundary can
// touch the clipboard. Never retry a session mismatch or grant on unknown.
template<class Sample,class Pause>
bool lockBoundary(Sample sample,Pause pause,const char *where){
    using D=w3::Desktop;
    using I=w3::SampleIssue;
    for(unsigned attempt=0;;++attempt){
        I issue=I::none;
        const auto current=sample(issue);
        if(current==D::locked)return true;
        if(current==D::unlocked && !attempt)return false;
        if(attempt>=4 || (issue!=I::query && issue!=I::flags)){
            printf("W6 windows desktop site=%s issue=%u attempt=%u\n",where,unsigned(issue),attempt);
            throw Failure{where,0};
        }
        pause();
    }
}
inline bool controlLocked(ULONGLONG deadline,const char *where){
    auto check=[&]{require(!quitting && GetTickCount64()<deadline,"desktopDeadline");};
    auto locked=lockBoundary([&](w3::SampleIssue &issue){
        check();
        return w3::consoleState(true,&issue);
    },[]{Sleep(25);},where);
    check();
    return locked;
}
inline void boundaryTests(){
    using D=w3::Desktop;
    using I=w3::SampleIssue;
    unsigned reads=0,pauses=0;
    bool transient=true;
    auto sample=[&](I &issue){
        ++reads;
        if(reads==1)return D::unlocked;
        if(transient && reads==2){issue=I::query;return D::unavailable;}
        return D::locked;
    };
    auto pause=[&]{++pauses;};
    require(!lockBoundary(sample,pause,"before") && reads==1,"singleSample");
    require(lockBoundary(sample,pause,"after") && reads==3 && pauses==1,"transientLock");
    for(auto cause:{I::query,I::flags,I::session,I::inactive,I::format}){
        pauses=0;
        bool refused=false;
        try{lockBoundary([&](I &issue){issue=cause;return D::unavailable;},pause,"unknown");}
        catch(const Failure &){refused=true;}
        require(refused && pauses==((cause==I::query || cause==I::flags)?4u:0u),"unsafeDesktop");
    }
    reads=0;transient=false;
    require(!lockBoundary(sample,pause,"before") &&
            lockBoundary(sample,pause,"locked") && reads==2,"lockBetweenFrames");
    reads=0;
    bool refused=false;
    try{
        lockBoundary([&](I &issue){
            if(++reads==1){issue=I::flags;return D::unavailable;}
            return D::unlocked;
        },pause,"ambiguous");
    }catch(const Failure &){refused=true;}
    require(refused,"unknownMustNotAuthorize");
    puts("PASS lock boundary single sample, transient query, session and unknown refusal");
}

inline void directLoop(Session &link,uint32_t id,bool test,clip::PendingHello &next,bool aligned=false,clip::PulseProgress *progress=nullptr){
    clip::Board board(test);
    w5::Channel control{link,id,9};
    if(!aligned){control.control(1);control.control(2);}
    shellMoveJob::SessionGuard shellSession;
    ExplorerPaste paste;
    pasteMenu::Receiver menu;
    ShellClipboard ole;
    using Phase=shellfile::Phase;
    bool published=false;
    FolderSession folders(!test);
    state=2;
    std::optional<w5::Deferred> source;
    std::optional<w5::Offer> pending;
    std::optional<w5::Tree> batch;
    const w5::Offer fixture{"Direct+Test.bin",16*1048576+17};
    uint8_t previous=0;
    unsigned files=0,clips=0;
    for(uint32_t seq=1;seq<UINT32_MAX;seq++){
        const bool split=aligned && !test;
        const bool lockedBefore=split && controlLocked(control.deadline,"desktopBeforeRead");
        if(!split)board.check();
        if(!lockedBefore)board.pump();
        require(!quitting,"residentExit");
        Bytes b(63);
        link.transfer(0x8b,b,control.deadline);
        auto received=link.completion();
        require(received<control.deadline,"lateRequest");
        if(!test && next.take(b,id,0xe6,received))return;
        uint8_t route=b[11],action=b[12],answer=0;
        bool edge=route!=previous && route!=2,share=b[13]==1;

        const bool browsing=!test && !edge && !route && !pending && action==5;
        auto expected=packet(id,seq,0xe9,route,action,false);
        expected[13]=share?1:0;
        require(route<=2 && b==expected && (seq!=1 || route==0) && (!share || edge) &&
            (!action || browsing || (share && route==1 && action<=3) ||
             (!edge && route==0 && pending && (action==4 || (!test && action==8 && !batch && source && !source->tree)))),"directRequest");
        if(progress)progress->accept(seq);
        if(!split || route==2)board.check();
        else if(lockedBefore || controlLocked(control.deadline,"desktopAfterRead"))
            throw LockEdge{seq,received,control.deadline};
        if(edge || !allowFolders || GetTickCount64()>=folders.expires)folders.reset();
        std::optional<clip::Item> item;
        if(edge){
            if(!test && !route && pending && paste.registered)pasteStatus=PasteStatus::noGesture;
            menu.reset();ole.reset();published=false;
            pending.reset();batch.reset();source.reset();paste.reset();
            if(test && (seq==3 || seq==5))
                require(board.publish(clip::example(true,seq==5),board.seen,true),"synthetic");
            auto rev=board.revision();
            if(share && !route){
                if(test && seq==9)answer=3;
                else if(rev!=board.seen){
                    try{
                        if(!test && IsClipboardFormatAvailable(CF_HDROP)){
                            source=w5::inspectCopy(board,true);
                            if(!source->tree)source->deferRead();
                            answer=3;
                        }else{
                            item=board.read(rev,test);
                            if(item)answer=item->kind;
                        }
                    }catch(const Failure &){if(test)throw;}
                }
            }
            board.seen=rev;
        }else if(route==1 && pending){
            auto tx=ole.current();
            if(tx && tx->phase==Phase::publishing){
                // Keep exchanging pulses while the STA publishes the virtual descriptor.
                paste.arm();
            }else{
                if(tx && !published){
                    if(tx->phase!=Phase::cancelled)board.seen=tx->revision;
                    published=true;
                }
                const auto rev=board.revision();
                if(rev!=board.seen){
                    if(tx)tx->trace->reject(shellfile::Refusal::changed);
                    menu.reset();ole.reset();pending.reset();batch.reset();paste.reset();pasteStatus=PasteStatus::changed;
                }else if(tx && tx->claim(rev)){
                    tx->trace->step=shellfile::Step::receiving;
                    menu.reset();paste.reset();pasteStatus=PasteStatus::shellPending;
                    answer=6;
                }else if(test ? seq==8 : ((paste.ticket || paste.requested() || menu.requested(paste,rev)) &&
                        (batch || paste.prepare(board,*pending)))){
                    if(!tx || tx->phase==Phase::cancelled || tx->hotkey()){
                        if(tx)tx->trace->step=shellfile::Step::hotkey;
                        menu.reset();answer=(!test && paste.shellMove)?7:4;
                        if(!test && paste.overwrite){batch=w5::Tree::single(*pending);answer=8;}
                    }
                }
            }
        }
        if(!split || route==2)board.check();
        else if(lockedBefore || controlLocked(control.deadline,"desktopBeforeReply"))
            throw LockEdge{seq,received,control.deadline};
        b=packet(id,seq,0xe9,route,answer,true);
        link.transfer(10,b,control.deadline);
        require(link.completion()<control.deadline,"lateDirect");
        if(progress)progress->complete(seq);
        control.deadline=received+10000;
        if(route==2)break;
        if(previous!=route){printf("W6 windows route=%u seq=%u\n",unsigned(route),seq);fflush(stdout);}
        previous=route;
        const bool native=answer==6;
        auto transfer=native?ole.current():nullptr;
        bool shellMove=answer==7;
        if(action==8){
            source->reopen();
            source->tree=std::make_unique<w5::TreeSource>(source->offer,source->path,std::move(source->file),source->identity);
            batch=source->tree->tree;
        }
        auto kind=(native || shellMove || action==8 || answer==8)?uint8_t(4):std::max(action,answer);
        if(!test && preference::safeBoundary(preference::returnRequested(),route,kind,
                pending.has_value() || source.has_value()))return;
        if(!kind)continue;
        bool send=route==0 && !browsing;
        uint32_t key=uint32_t((uint64_t(id)-1+seq)%UINT32_MAX+1);
        w5::Channel c{link,key,uint8_t(send?7:6)};
        c.deadline=control.deadline;
        auto beat=[&]{board.check();require(!quitting,"residentExit");c.beat();};
        const auto revision=browsing?board.revision():board.seen;
        std::unique_ptr<w5::Stage> stage;
        if(browsing){
            w5::Offer selected{};
            auto raw=c.read(5);
            require(raw.size()>32,"folderShort");
            Bytes cmd(raw.begin(),raw.end()-32);
            require(raw==folderFrame(cmd,key,false),"folderIntegrity");
            board.check();
            require(!quitting && !vendorActive(),"folderSession");
            auto reply=folders.request(cmd,seq,selected,stage);
            board.check();
            if(!allowFolders){folders.reset();stage.reset();reply={1};}
            c.send(5,folderFrame(reply,key,true));
            if(!stage && reply!=Bytes{8}){beat();control.deadline=c.deadline;continue;}
            if(reply==Bytes{8}){
                require(folders.batch.has_value(),"treeOffer");
                batch=std::move(folders.batch);
            }
            shellMove=reply==Bytes{7};
            pending=selected;kind=4;
        }
        if(kind==3){
            if(send){
                pending=test?fixture:source->offer;
                if(!test && source->tree)batch=source->tree->tree;
                c.send(5,batch?batch->body:pending->body());
            }else{
                auto metadata=c.read(5);
                if(!test && w5::Tree::tagged(metadata)){
                    batch=w5::Tree::decode(metadata);
                    pending=batch->marker();
                }else pending=w5::Offer::decode(metadata);
                require(!test || pending->body()==fixture.body(),"offerFixture");
                if(!test){
                    board.check();
                    paste.arm();
                    published=false;
                    // Only one Windows paste provider per offer. The dedicated
                    // verb uses the normal direct transfer, never OLE GetData.
                    if(pasteMenu::installed()){
                        std::atomic_store(&lastShellTrace,std::shared_ptr<shellfile::Trace>{});
                        menu.start();
                    }else if(!batch)ole.offer(*pending,board.seen);
                }
            }
            beat();
            puts("W7 offer only");fflush(stdout);
        }else if(batch && kind==4){
            require(!native && !shellMove && pending && !test,"treeMode");
            auto guard=[&](){
                board.check();
                require(!quitting && !vendorActive() && board.revision()==revision &&
                        (!browsing || allowFolders) && GetTickCount64()<c.deadline,"treeChanged");
            };
            auto destination=[&](){
                if(browsing)folders.folder->check();
                else paste.checkCommit(board);
            };
            if(send)require(source && source->tree && source->revision==revision,"treeSource");
            guard();c.beat();beginTransfer(send);
            const bool done=transferTree(*batch,c,send?source->tree.get():nullptr,
                send?nullptr:browsing?folders.folder.get():paste.folder.get(),guard,destination);
            progressValue=done?(send?102:-102):108;
            pasteStatus=done?PasteStatus::sent:PasteStatus::idle;
            menu.reset();ole.reset();paste.reset();folders.reset();pending.reset();batch.reset();source.reset();
        }else{
            w5::Offer offer{};
            if(kind==4){
                require(pending && board.revision()==revision,"pasteRevision");
                if(send && !test){
                    require(source && source->revision==board.seen,"sourceMissing");
                    source->reopen();
                }
                offer=*pending;
                if(!test)beginTransfer(send);
                puts("W7 paste requested");fflush(stdout);
            }else if(send){
                require(item && item->kind==kind,"clipSource");
                offer={"Clipboard",item->bytes.size()};
                c.send(5,offer.body());
            }else{
                offer=w5::Offer::decode(c.read(5));
                require(offer.name=="Clipboard" && clip::sizeOK(kind,offer.size),"clipSize");
            }
            beat();
            if(!send && kind==4 && !browsing){
                require(test || native || paste.folder!=nullptr,"pasteTarget");
                stage=(test || native)?std::make_unique<w5::Stage>():std::make_unique<w5::Stage>(paste.folder->path,paste.folder->root);
            }
            Bytes incoming;
            w5::Hash hash;
            auto count=offer.count();
            for(uint32_t i=0;i<count;i++){
                board.check();
                require(!quitting && board.revision()==revision && (!browsing || allowFolders),"directChanged");
                if(native)require(transfer && transfer->phase==Phase::receiving,"shellCancelled");
                size_t n=offer.length(i),pos=size_t(i)*capacity;
                Bytes chunk;
                if(send){
                    if(item)chunk.assign(item->bytes.begin()+pos,item->bytes.begin()+pos+n);
                    else if(test)chunk.assign(n,uint8_t(i+1));
                    else{
                        require(source && source->revision==board.seen && w5::regular(source->file->h)==offer.size,"fileChanged");
                        chunk=w5::readAt(source->file->h,pos,n);
                    }
                    c.send(6+i,chunk,i,count);
                }else{
                    chunk=c.read(6+i,i,count);
                    require(chunk.size()==n,"directLength");
                    if(stage){
                        stage->append(chunk);
                        chunk=w5::readAt(stage->h,pos,n);
                        require(!test || chunk==Bytes(n,uint8_t(i)),"contentFixture");
                    }else incoming.insert(incoming.end(),chunk.begin(),chunk.end());
                    if((i+1)%8==0 || i+1==count)c.acknowledge(6+i);
                }
                hash.update(chunk);
                if(kind==4 && !test)progressValue=encodeProgress(pos+n,offer.size,send);
                if((i+1)%8==0)beat();
            }
            beat();
            auto proof=offer.body(),digest=hash.finish();
            proof.insert(proof.begin(),shellMove?uint8_t(7):native?uint8_t(6):kind);
            proof.insert(proof.end(),digest.begin(),digest.end());
            if(send){
                c.send(6+count,proof);
                require(c.read(7+count)==proof,"directIntegrity");
            }else{
                require(c.read(6+count)==proof,"directIntegrity");
                if(stage){
                    if(test)stage->finish(offer);
                    else if(native){
                        board.check();
                        require(transfer && !quitting && !vendorActive() && board.revision()==revision &&
                                transfer->offer.body()==offer.body(),"shellChanged");
                        transfer->verify(std::move(stage),revision);
                        pasteStatus=PasteStatus::shellVerified;
                    }else if(shellMove){
                        board.check();
                        require(!quitting && !vendorActive() && board.revision()==revision,"shellChanged");
                        if(browsing){
                            require(allowFolders && folders.folder,"folderChanged");
                            shellSession.submit(std::move(folders.folder),std::move(stage),offer,digest,true,revision);
                            folders.reset();
                        }else{
                            paste.checkCommit(board);
                            shellSession.submit(std::move(paste.folder),std::move(stage),offer,digest,false,revision);
                            paste.reset();
                        }
                        pasteStatus=PasteStatus::shellVerified;
                    }else if(browsing){
                        board.check();
                        require(allowFolders && !quitting && !vendorActive() && board.revision()==revision &&
                                folders.folder!=nullptr,"folderChanged");
                        folders.folder->install(*stage,offer);
                        folders.reset();pasteStatus=PasteStatus::sent;
                    }else paste.commit(board,*stage,offer);
                }else{
                    clip::Item receivedItem{kind,std::move(incoming)};
                    require(board.publish(receivedItem,board.seen),"directPublish");
                    if(test){
                        auto read=board.read(board.seen,true);
                        require(read && read->bytes==clip::example(false,kind==2).bytes,"clipFixture");
                    }
                }
                c.send(7+count,proof);
            }
            beat();
            if(kind==4){
                if(!test && !shellMove)progressValue=native?-105:send?102:-102;
                if(!native)ole.reset();
                ++files;pending.reset();source.reset();
            }
            else ++clips;
        }
        control.deadline=c.deadline;
    }
    control.control(3);control.control(4);
    if(test){require(files==2 && clips==4,"directCounts");puts("PASS W7 windows direct");}
}
