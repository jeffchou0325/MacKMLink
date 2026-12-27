// Included in km::w6 after ExplorerPaste. No command-line path, key injection,
// or Explorer extension DLL. The receiver always resolves its own destination.
namespace pasteMenu {
inline constexpr wchar_t title[]=L"NativeKM｜從 Mac 貼上檔案";
inline std::wstring key(bool desktop){
    return std::wstring(L"Software\\Classes\\")+(desktop?L"DesktopBackground":L"Directory\\Background")+
           L"\\shell\\NativeKM.PasteFile";
}
inline std::wstring command(const std::wstring &exe,bool desktop){
    require(exe.find_first_of(L"%\"\r\n")==std::wstring::npos,"menuExecutable");
    return L"\""+exe+(desktop?L"\" --paste-desktop":L"\" --paste-folder");
}
// One transaction for both verbs. Never merge, replace or recursively delete
// a pre-existing registration. Only the owning executable can remove it.
struct Reg {
    HKEY h=nullptr;
    ~Reg(){if(h)RegCloseKey(h);}
    void open(HKEY parent,const wchar_t *path,HANDLE tx,bool add){
        DWORD disposition=0;
        auto err=add?RegCreateKeyTransactedW(parent,path,0,nullptr,0,KEY_READ|KEY_WRITE,nullptr,&h,
                                             &disposition,tx,nullptr):
                     RegOpenKeyTransactedW(parent,path,0,KEY_READ|KEY_WRITE,&h,tx,nullptr);
        require(err==ERROR_SUCCESS && (!add || disposition==REG_CREATED_NEW_KEY),"menuOwnership");
    }
    void value(const wchar_t *name,const std::wstring &expected,bool add){
        DWORD bytes=DWORD((expected.size()+1)*sizeof(wchar_t));
        if(add){
            require(RegSetValueExW(h,name,0,REG_SZ,reinterpret_cast<const BYTE*>(expected.c_str()),bytes)==ERROR_SUCCESS,"menuWrite");
        }else{
            wchar_t actual[512]{};DWORD size=sizeof(actual),type=0;
            require(RegQueryValueExW(h,name,nullptr,&type,reinterpret_cast<BYTE*>(actual),&size)==ERROR_SUCCESS &&
                    type==REG_SZ && size==bytes && !memcmp(actual,expected.c_str(),size),"menuMismatch");
        }
    }
    void shape(DWORD children,DWORD values){
        DWORD c=0,v=0;
        require(RegQueryInfoKeyW(h,nullptr,nullptr,nullptr,&c,nullptr,nullptr,&v,nullptr,nullptr,nullptr,nullptr)==ERROR_SUCCESS &&
                c==children && v==values,"menuForeign");
    }
};
inline void verifyEntry(Reg &verb,Reg &action,const std::wstring &exe,bool desktop,bool add){
    verb.value(nullptr,title,add);
    verb.value(L"Icon",L"\""+exe+L"\",0",add);
    action.value(nullptr,command(exe,desktop),add);
    verb.shape(1,2);action.shape(0,1);
}

enum class Registration { absent, owned, conflict };
inline Registration combined(Registration folder,Registration desktop){
    return folder==desktop?folder:Registration::conflict;
}
inline Registration inspectEntry(const std::wstring &exe,bool desktop){
    Reg verb,action;
    auto result=RegOpenKeyExW(HKEY_CURRENT_USER,key(desktop).c_str(),0,KEY_READ,&verb.h);
    if(result==ERROR_FILE_NOT_FOUND || result==ERROR_PATH_NOT_FOUND)return Registration::absent;
    if(result!=ERROR_SUCCESS || RegOpenKeyExW(verb.h,L"command",0,KEY_READ,&action.h)!=ERROR_SUCCESS)
        return Registration::conflict;
    verifyEntry(verb,action,exe,desktop,false);
    return Registration::owned;
}
inline Registration registration(){
    try{
        auto exe=exePath();
        if(exe.find(L'%')!=exe.npos)return Registration::conflict;
        return combined(inspectEntry(exe,false),inspectEntry(exe,true));
    }catch(...){return Registration::conflict;}
}
inline bool installed(){return registration()==Registration::owned;}
inline void appendAction(HMENU menu,Registration current){
    AppendMenuW(menu,MF_SEPARATOR,0,nullptr);
    if(current==Registration::absent)AppendMenuW(menu,MF_STRING,5,L"註冊右鍵選單「從 Mac 貼上檔案」");
    else if(current==Registration::owned)AppendMenuW(menu,MF_STRING,6,L"移除右鍵選單「從 Mac 貼上檔案」");
    else AppendMenuW(menu,MF_STRING|MF_DISABLED,0,L"右鍵選單設定不符，已停用變更");
    AppendMenuW(menu,MF_SEPARATOR,0,nullptr);
}
inline void appendRegistration(HMENU menu){appendAction(menu,registration());}
inline bool permitted(Registration current,int choice){
    return (choice==5 && current==Registration::absent) || (choice==6 && current==Registration::owned);
}
inline void configure(bool add){
    auto exe=exePath();
    w5::local(exe);
    Handle tx(CreateTransaction(nullptr,nullptr,0,0,0,0,nullptr));
    require(tx.h!=INVALID_HANDLE_VALUE,"menuTransaction");
    for(bool desktop:{false,true}){
        auto path=key(desktop);
        Reg verb,action;
        verb.open(HKEY_CURRENT_USER,path.c_str(),tx.h,add);
        action.open(verb.h,L"command",tx.h,add);
        verifyEntry(verb,action,exe,desktop,add);
        if(!add){
            require(RegDeleteKeyTransactedW(verb.h,L"command",0,0,tx.h,nullptr)==ERROR_SUCCESS &&
                    RegDeleteKeyTransactedW(HKEY_CURRENT_USER,path.c_str(),0,0,tx.h,nullptr)==ERROR_SUCCESS,"menuRemove");
        }
    }
    systemCheck(CommitTransaction(tx.h),"menuCommit");
    SHChangeNotify(SHCNE_ASSOCCHANGED,SHCNF_IDLIST,nullptr,nullptr);
}
inline void handleRegistration(HWND window,int choice){
    try{
        require(w3::consoleReady() && permitted(registration(),choice),"menuChanged");
        configure(choice==5);
        require(registration()==(choice==5?Registration::owned:Registration::absent),"menuReadback");
    }catch(...){
        MessageBoxW(window,L"無法確認右鍵選單變更。請重新開啟系統匣選單查看狀態。",L"NativeKM",MB_OK|MB_ICONWARNING);
    }
}
struct Request {
    ULONGLONG tick;
    HWND window;
    DWORD revision,desktop;
    BYTE digest[32];
};
inline Request make(HWND window,DWORD revision,bool desktop,const std::wstring &path){
    Request r{GetTickCount64(),window,revision,DWORD(desktop),{}};
    auto p=reinterpret_cast<const BYTE*>(path.data());
    Bytes bytes(p,p+path.size()*sizeof(wchar_t));
    w5::Hash hash;hash.update(bytes);
    auto sum=hash.finish();
    memcpy(r.digest,sum.data(),sizeof(r.digest));
    return r;
}
inline bool matches(const Request &r,const Request &now){
    return r.window && r.window==now.window && r.revision==now.revision && r.desktop==now.desktop &&
           now.tick>=r.tick && now.tick-r.tick<=2000 && !memcmp(r.digest,now.digest,sizeof(r.digest));
}
inline std::wstring pipeName(DWORD pid){
    return L"\\\\.\\pipe\\NativeKM.Paste."+std::to_wstring(pid);
}
inline bool peer(DWORD pid,HANDLE process){
    DWORD session=0;
    wchar_t path[MAX_PATH]{};DWORD n=MAX_PATH;
    LUID me{},other{};
    return process && ProcessIdToSessionId(pid,&session) && session==WTSGetActiveConsoleSessionId() &&
        QueryFullProcessImageNameW(process,0,path,&n) && !_wcsicmp(path,exePath().c_str()) &&
        ExplorerPaste::logon(process,other) && ExplorerPaste::logon(GetCurrentProcess(),me) &&
        me.LowPart==other.LowPart && me.HighPart==other.HighPart && WaitForSingleObject(process,0)==WAIT_TIMEOUT;
}
inline DWORD parentOf(DWORD child){
    Handle snap(CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS,0));
    PROCESSENTRY32W entry{};entry.dwSize=sizeof(entry);
    if(snap.h!=INVALID_HANDLE_VALUE && Process32FirstW(snap.h,&entry)){
        do{if(entry.th32ProcessID==child)return entry.th32ParentProcessID;}while(Process32NextW(snap.h,&entry));
    }
    return 0;
}
// Only fixed codes cross the process boundary. A diagnostic can never
// authorize a transfer. Exit codes also cover failures before the pipe opens.
enum class Result : BYTE {
    accepted=0, console=30, session, registration, owner, resident, focus, target,
    parent, folder, pipeOpen, server, changed, write, timeout, reply, client,
    stale, explorer, binding, acknowledge, packet, listening
};
inline std::atomic<Result> last{Result::listening};
inline void appendStatus(HMENU menu){
    auto result=last.load();
    if(result==Result::listening)return;
    wchar_t value[80]{};
    if(result==Result::accepted)wcscpy_s(value,L"專用貼上：已接收要求");
    else swprintf_s(value,L"專用貼上：拒收 %u",unsigned(result));
    AppendMenuW(menu,MF_STRING|MF_DISABLED,0,value);
}
inline Result invoke(bool desktop){
    if(GetConsoleWindow())return Result::console;
    DWORD sid=0;
    if(!ProcessIdToSessionId(GetCurrentProcessId(),&sid) || !sid || !w3::consoleReady())return Result::session;
    if(!installed())return Result::registration;
    HWND owner=FindWindowW(L"NativeKM.Resident",L"NativeKM");
    DWORD pid=0;
    if(!owner || !GetWindowThreadProcessId(owner,&pid))return Result::owner;
    Handle process(OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION|SYNCHRONIZE,FALSE,pid));
    if(!peer(pid,process.h))return Result::resident;
    auto rev=GetClipboardSequenceNumber();
    shellfile::ExplorerOwners ids{};
    HWND window=ExplorerPaste::front(&ids);
    if(!window)return Result::focus;
    if(w5::desktopFront(window)!=desktop)return Result::target;
    if(parentOf(GetCurrentProcessId())!=ids.foreground)return Result::parent;
    Request request{};
    try{request=make(window,rev,desktop,ExplorerPaste::path(window));}
    catch(const Failure &){return Result::folder;}
    Handle pipe(CreateFileW(pipeName(pid).c_str(),GENERIC_READ|GENERIC_WRITE,0,nullptr,OPEN_EXISTING,
                             SECURITY_SQOS_PRESENT|SECURITY_IDENTIFICATION,nullptr));
    ULONG server=0;DWORD n=0;
    if(pipe.h==INVALID_HANDLE_VALUE)return Result::pipeOpen;
    if(!GetNamedPipeServerProcessId(pipe.h,&server) || server!=pid || !peer(pid,process.h))return Result::server;
    if(rev!=GetClipboardSequenceNumber() || ExplorerPaste::front()!=window)return Result::changed;
    if(!WriteFile(pipe.h,&request,sizeof(request),&n,nullptr) || n!=sizeof(request))return Result::write;
    for(int i=0;i<200;++i){
        DWORD available=0;
        if(!PeekNamedPipe(pipe.h,nullptr,0,nullptr,&available,nullptr))return Result::reply;
        BYTE ack=0;
        if(available)return ReadFile(pipe.h,&ack,1,&n,nullptr) && n==1 && ack==1?Result::accepted:Result::reply;
        Sleep(10);
    }
    return Result::timeout;
}
// A pipe exists only while an offer is pending. Never wait on a client in
// the USB loop. Closing the instance also discards old/duplicate requests.
struct Receiver {
    std::unique_ptr<Handle> pipe;
    ULONGLONG connected=0;
    FILETIME offered{};
    bool enabled=false;
    void close(){pipe.reset();connected=0;}
    void reset(){close();enabled=false;}
    void start(){
        reset();
        last=Result::listening;enabled=true;GetSystemTimeAsFileTime(&offered);
        listen();
    }
    void listen(){
        auto raw=CreateNamedPipeW(pipeName(GetCurrentProcessId()).c_str(),
            PIPE_ACCESS_DUPLEX|FILE_FLAG_FIRST_PIPE_INSTANCE,
            PIPE_TYPE_MESSAGE|PIPE_READMODE_MESSAGE|PIPE_NOWAIT|PIPE_REJECT_REMOTE_CLIENTS,
            1,64,sizeof(Request),0,nullptr);
        if(raw!=INVALID_HANDLE_VALUE)pipe=std::make_unique<Handle>(raw);
        else last=Result::pipeOpen;
    }
    bool take(Request &r,ULONG &client){
        if(!connected){
            if(!ConnectNamedPipe(pipe->h,nullptr)){
                auto err=GetLastError();
                if(err==ERROR_PIPE_LISTENING)return false;
                if(err!=ERROR_PIPE_CONNECTED){close();return false;}
            }
            connected=GetTickCount64();
        }
        DWORD n=0;
        if(!ReadFile(pipe->h,&r,sizeof(r),&n,nullptr)){
            if(GetLastError()!=ERROR_NO_DATA || GetTickCount64()-connected>2000)close();
            return false;
        }
        if(n!=sizeof(r) || !GetNamedPipeClientProcessId(pipe->h,&client)){last=Result::packet;close();return false;}
        return true;
    }
    bool requested(ExplorerPaste &paste,DWORD revision){
        if(!enabled)return false;
        if(!pipe){listen();return false;}
        Request r{};ULONG client=0;
        if(!take(r,client))return false;
        auto connection=std::move(pipe);connected=0;
        try{
            Handle process(OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION|SYNCHRONIZE,FALSE,client));
            FILETIME born{},end{},kernel{},user{};
            shellfile::ExplorerOwners ids{};
            HWND window=ExplorerPaste::front(&ids);
            auto reject=[](Result why){last=why;return false;};
            if(!peer(client,process.h))return reject(Result::client);
            if(!GetProcessTimes(process.h,&born,&end,&kernel,&user) || CompareFileTime(&born,&offered)<0)
                return reject(Result::stale);
            if(!window || window!=r.window)return reject(Result::focus);
            if(parentOf(client)!=ids.foreground)return reject(Result::parent);
            if(!ExplorerPaste::separateExplorer(ids.foreground,ids.desktop))return reject(Result::explorer);
            auto folder=std::make_unique<PasteFolder>(ExplorerPaste::path(window));
            if(!matches(r,make(window,revision,w5::desktopFront(window),folder->path)))return reject(Result::binding);
            if(revision!=GetClipboardSequenceNumber() || ExplorerPaste::front()!=window ||
               !peer(client,process.h))return reject(Result::changed);
            BYTE ack=1;DWORD n=0;
            if(!WriteFile(connection->h,&ack,1,&n,nullptr) || n!=1)return reject(Result::acknowledge);
            last=Result::accepted;
            enabled=false;paste.destination=window;paste.folder=std::move(folder);
            pasteStatus=PasteStatus::received;
            return true;
        }catch(const Failure &){last=Result::folder;return false;}
    }
};
inline void launchTests(){
    DWORD sid=0;
    systemCheck(ProcessIdToSessionId(GetCurrentProcessId(),&sid),"menuSession");
    if(sid!=0)return; // Never invoke either verb against a real user desktop.
    // Exercise the actual shell arguments without CREATE_NO_WINDOW or SW_HIDE.
    auto exe=exePath();
    for(bool desktop:{false,true}){
        auto cmd=command(exe,desktop);
        STARTUPINFOW startup{};startup.cb=sizeof(startup);
        PROCESS_INFORMATION info{};
        systemCheck(CreateProcessW(exe.c_str(),cmd.data(),nullptr,nullptr,FALSE,0,nullptr,nullptr,
                                   &startup,&info),"menuLaunch");
        Handle process(info.hProcess),thread(info.hThread);
        DWORD code=0;
        require(WaitForSingleObject(process.h,5000)==WAIT_OBJECT_0 &&
                GetExitCodeProcess(process.h,&code) && code==DWORD(Result::session),"menuWindow");
    }
    puts("PASS console-free menu launch and Session 0 refusal for both verbs");
}
inline void tests(){
    launchTests();
    for(auto a:{Registration::absent,Registration::owned,Registration::conflict}){
        for(auto b:{Registration::absent,Registration::owned,Registration::conflict}){
            auto value=combined(a,b);
            auto menu=CreatePopupMenu();
            require(menu!=nullptr,"menuCreate");
            appendAction(menu,value);
            bool add=a==Registration::absent && b==a,remove=a==Registration::owned && b==a;
            bool correct=GetMenuItemCount(menu)==3 &&
                GetMenuItemID(menu,1)==(add?5u:remove?6u:0u) &&
                ((GetMenuState(menu,1,MF_BYPOSITION)&MF_DISABLED)!=0)==(!add && !remove) &&
                permitted(value,5)==add && permitted(value,6)==remove && !permitted(value,0);
            DestroyMenu(menu);
            require(correct,"trayRegistration");
        }
    }
    puts("PASS tray registration actions, stale choice and partial registration refusal");
    auto w=reinterpret_cast<HWND>(UINT_PTR(123));
    auto r=make(w,7,false,L"C:\\Test");
    auto changed=r;changed.tick+=2001;
    require(matches(r,r) && !matches(r,changed) && !matches(r,make(w,7,false,L"C:\\Tests")) &&
            !matches(r,make(w,8,false,L"C:\\Test")) && !matches(r,make(w,7,true,L"C:\\Test")) &&
            !matches(r,make(nullptr,7,false,L"C:\\Test")),"menuBinding");
    require(command(L"C:\\Test App.exe",false)==L"\"C:\\Test App.exe\" --paste-folder" &&
            command(L"C:\\A.exe",true)==L"\"C:\\A.exe\" --paste-desktop" && key(true)!=key(false),"menuVerb");
    Receiver listener;
    listener.start();
    require(bool(listener.pipe),"menuListen");
    ULONG pid=0;Request incoming{};
    require(!listener.take(incoming,pid),"menuIdle");
    Handle client(CreateFileW(pipeName(GetCurrentProcessId()).c_str(),GENERIC_READ|GENERIC_WRITE,
                               0,nullptr,OPEN_EXISTING,0,nullptr));
    DWORD n=0;
    require(client.h!=INVALID_HANDLE_VALUE && WriteFile(client.h,&r,sizeof(r),&n,nullptr) &&
            listener.take(incoming,pid) && pid==GetCurrentProcessId() && matches(incoming,r),"menuIPC");
    ExplorerPaste paste;
    require(!listener.requested(paste,7) && !paste.folder,"menuNoDuplicate");
    listener.reset();
    require(!listener.requested(paste,7) && !listener.pipe,"menuDisabled");
    require(!WriteFile(client.h,&r,sizeof(r),&n,nullptr),"menuExpired");
    puts("PASS file menu verbs, local pipe, binding and stale refusal");
}
} // namespace pasteMenu
