// Included in km::w6 after PasteFolder. Shell authorization never runs on
// the USB worker. The peer cannot specify a target directory or an executable.
namespace shellMoveJob {
using Microsoft::WRL::ComPtr;
// Only fixed labels and numeric results cross from the STA to the tray.
// A later PerformOperations result must not mask an earlier sink refusal.
struct Trace {
    const wchar_t *first=nullptr;
    std::optional<HRESULT> error,post,finish,perform,query;
    std::optional<bool> aborted;
    bool pre=false;
    unsigned preCount=0,postCount=0;
    const wchar_t *sinkRefusal=nullptr;
    std::optional<HRESULT> firstPost;
    // Fixed-size history: P=pre, E=needs elevation, A=abort, O=other
    // post, D=duplicate refusal, X=other local callback refusal.
    wchar_t events[17]{};
    unsigned used=0;
    void record(wchar_t event){
        if(used<16)events[used++]=event;
        else events[15]=L'+';
    }
    void refused(const wchar_t *where){
        if(!sinkRefusal)sinkRefusal=where;
        record(!wcscmp(where,L"preDuplicate")?L'D':L'X');
    }
    void reject(const wchar_t *where,std::optional<HRESULT> code={}){
        if(!first){first=where;error=code;}
    }
    void observe(const wchar_t *where,HRESULT hr){
        if(FAILED(hr))reject(where,hr);
    }
    void check(const wchar_t *where,HRESULT hr){
        observe(where,hr);
        if(FAILED(hr))throw Failure{"shellCOM",DWORD(hr)};
    }
    void local(const Failure &e){
        // Do not format arbitrary exception text or paths.
        const wchar_t *label=L"localCheck";
        if(!strcmp(e.where,"shellDigest"))label=L"digest";
        else if(!strcmp(e.where,"shellStage"))label=L"stage";
        else if(!strcmp(e.where,"shellPin"))label=L"pin";
        else if(!strcmp(e.where,"shellSource"))label=L"source";
        else if(!strcmp(e.where,"shellCollision"))label=L"collision";
        else if(!strcmp(e.where,"shellIdentity"))label=L"finalIdentity";
        else if(!strcmp(e.where,"shellFinal"))label=L"finalPath";
        else if(!strcmp(e.where,"shellMove"))label=L"moveIncomplete";
        else if(!strcmp(e.where,"pasteIdentity"))label=L"folderIdentity";
        if(e.code)reject(label,HRESULT_FROM_WIN32(e.code));else reject(label);
    }
};
inline std::mutex traceMutex;
inline std::optional<Trace> last;
inline void publish(const Trace &trace){
    std::lock_guard<std::mutex> lock(traceMutex);
    last=trace;
}
inline std::wstring code(const std::optional<HRESULT> &value){
    if(!value)return L"—";
    wchar_t buf[16]{};
    swprintf_s(buf,L"0x%08X",unsigned(*value));
    return buf;
}
inline void appendTrace(HMENU menu){
    Trace t;
    {
        std::lock_guard<std::mutex> lock(traceMutex);
        if(!last)return;
        t=*last;
    }
    auto row=[&](const std::wstring &text){AppendMenuW(menu,MF_STRING|MF_DISABLED,0,text.c_str());};
    row(std::wstring(L"繼續：")+(t.first?t.first:L"已驗證寫入")+L" "+code(t.error));
    row(std::wstring(L"Pre=")+(t.pre?L"1":L"0")+L" Post="+code(t.post)+L" Finish="+code(t.finish));
    row(L"Callbacks="+std::to_wstring(t.preCount)+L"/"+std::to_wstring(t.postCount)+
        L" Order="+t.events+L" Refusal="+(t.sinkRefusal?t.sinkRefusal:L"—")+L" Post1="+code(t.firstPost));
    row(L"Perform="+code(t.perform)+L" Query="+code(t.query)+L" Aborted="+
        (!t.aborted?L"—":*t.aborted?L"1":L"0"));
}
inline bool sameFile(HANDLE h,const BY_HANDLE_FILE_INFORMATION &expected){
    BY_HANDLE_FILE_INFORMATION current{};
    return GetFileInformationByHandle(h,&current) &&
        current.dwVolumeSerialNumber==expected.dwVolumeSerialNumber &&
        current.nFileIndexHigh==expected.nFileIndexHigh && current.nFileIndexLow==expected.nFileIndexLow;
}
inline bool matches(IShellItem *item,const std::wstring &path,Trace &trace){
    PWSTR actual=nullptr;
    if(!item)return false;
    auto hr=item->GetDisplayName(SIGDN_FILESYSPATH,&actual);
    trace.observe(L"GetDisplayName",hr);
    if(FAILED(hr))return false;
    bool ok=actual && path==actual;
    CoTaskMemFree(actual);
    return ok;
}
struct MoveSink final : Microsoft::WRL::RuntimeClass<Microsoft::WRL::RuntimeClassFlags<Microsoft::WRL::ClassicCom>,IFileOperationProgressSink> {
    std::wstring source,parent,leaf,target;
    std::function<bool()> valid;
    Trace *trace=nullptr;
    static constexpr unsigned maxAttempts=3;
    enum class Phase {initial,moving,awaitRetry,closed};
    Phase phase=Phase::initial;
    bool permitRetry=false,finished=false;
    HRESULT refuse(const wchar_t *why){
        phase=Phase::closed;finished=false;
        trace->refused(why);trace->reject(why);return E_ABORT;
    }
    HRESULT STDMETHODCALLTYPE PreMoveItem(DWORD,IShellItem *src,IShellItem *dst,LPCWSTR name) override {
        trace->pre=true;
        ++trace->preCount;
        trace->record(L'P');
        try{
            const bool initial=phase==Phase::initial && trace->preCount==1;
            const bool retry=phase==Phase::awaitRetry && permitRetry &&
                trace->post==COPYENGINE_E_REQUIRES_ELEVATION;
            if((!initial && !retry) || trace->first || trace->finish ||
               trace->preCount>maxAttempts || trace->preCount!=trace->postCount+1)
                return refuse(L"preDuplicate");
            // Consume the opportunity before calling COM or opening files.
            phase=Phase::closed;
            if(!name || name!=leaf)return refuse(L"preLeaf");
            if(!matches(src,source,*trace))return refuse(L"preSource");
            if(!matches(dst,parent,*trace))return refuse(L"preFolder");
            if(!valid())return refuse(L"preGuard");
            if(GetFileAttributesW(target.c_str())!=INVALID_FILE_ATTRIBUTES)return refuse(L"preCollision");
            auto err=GetLastError();
            if(err!=ERROR_FILE_NOT_FOUND){trace->reject(L"preTarget",HRESULT_FROM_WIN32(err));return refuse(L"preTarget");}
            if(trace->first || trace->finish)return refuse(L"preChanged");
            phase=Phase::moving;
            return S_OK;
        }catch(const Failure &e){trace->local(e);return refuse(L"preCheck");}catch(...){return refuse(L"preException");}
    }
    HRESULT STDMETHODCALLTYPE PostMoveItem(DWORD,IShellItem *src,IShellItem *dst,LPCWSTR name,HRESULT hr,IShellItem *out) override {
        ++trace->postCount;
        if(!trace->firstPost)trace->firstPost=hr;
        trace->record(hr==COPYENGINE_E_REQUIRES_ELEVATION?L'E':hr==E_ABORT?L'A':L'O');
        trace->post=hr;
        const auto prior=phase;
        phase=Phase::closed;
        finished=false;
        // Only a matching elevation response grants the next Shell callback.
        // After the third attempt the same HRESULT is a terminal failure.
        if(permitRetry && prior==Phase::moving && hr==COPYENGINE_E_REQUIRES_ELEVATION &&
           trace->preCount==trace->postCount && trace->preCount<maxAttempts && !trace->first && !trace->finish){
            if(out || !name || name!=leaf || !matches(src,source,*trace) || !matches(dst,parent,*trace))
                return refuse(L"retryBinding");
            phase=Phase::awaitRetry;
            return S_OK;
        }
        trace->observe(L"PostMoveItem",hr);
        if(prior!=Phase::moving){
            trace->reject(L"postOrder");
            return E_ABORT;
        }
        finished=!trace->first && SUCCEEDED(hr) && matches(out,target,*trace);
        if(!finished)trace->reject(L"postTarget");
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE StartOperations() override {return S_OK;}
    HRESULT STDMETHODCALLTYPE FinishOperations(HRESULT hr) override {trace->finish=hr;trace->observe(L"FinishOperations",hr);return S_OK;}
    HRESULT STDMETHODCALLTYPE PreRenameItem(DWORD,IShellItem*,LPCWSTR) override {return refuse(L"preRename");}
    HRESULT STDMETHODCALLTYPE PostRenameItem(DWORD,IShellItem*,LPCWSTR,HRESULT,IShellItem*) override {return S_OK;}
    HRESULT STDMETHODCALLTYPE PreCopyItem(DWORD,IShellItem*,IShellItem*,LPCWSTR) override {return refuse(L"preCopy");}
    HRESULT STDMETHODCALLTYPE PostCopyItem(DWORD,IShellItem*,IShellItem*,LPCWSTR,HRESULT,IShellItem*) override {return S_OK;}
    HRESULT STDMETHODCALLTYPE PreDeleteItem(DWORD,IShellItem*) override {return refuse(L"preDelete");}
    HRESULT STDMETHODCALLTYPE PostDeleteItem(DWORD,IShellItem*,HRESULT,IShellItem*) override {return S_OK;}
    HRESULT STDMETHODCALLTYPE PreNewItem(DWORD,IShellItem*,LPCWSTR) override {return refuse(L"preNew");}
    HRESULT STDMETHODCALLTYPE PostNewItem(DWORD,IShellItem*,LPCWSTR,LPCWSTR,DWORD,HRESULT,IShellItem*) override {return S_OK;}
    HRESULT STDMETHODCALLTYPE UpdateProgress(UINT,UINT) override {return S_OK;}
    HRESULT STDMETHODCALLTYPE ResetTimer() override {return S_OK;}
    HRESULT STDMETHODCALLTYPE PauseTimer() override {return S_OK;}
    HRESULT STDMETHODCALLTYPE ResumeTimer() override {return S_OK;}
};
inline void verifyDigest(HANDLE h,const w5::Offer &offer,const Bytes &digest,const std::function<bool()> &allowed){
    w5::Hash check;
    for(uint32_t i=0;i<offer.count();++i){
        if(!(i%64))require(allowed(),"shellExpired");
        auto part=w5::readAt(h,size_t(i)*capacity,offer.length(i));
        check.update(part);
    }
    require(check.finish()==digest,"shellDigest");
}
inline void move(PasteFolder &folder,w5::Stage &stage,const w5::Offer &offer,
                 const Bytes &digest,const std::function<bool()> &allowed,bool interactive,Trace &trace){
    require(!stage.keep && stage.root.substr(0,stage.root.find_last_of(L'\\')+(folder.root?1:0))==folder.path &&
        stage.path==stage.root+L"\\.part" && w5::regular(stage.h)==offer.size &&
        FlushFileBuffers(stage.h),"shellStage");
    PasteFolder privateParent(stage.root);
    BY_HANDLE_FILE_INFORMATION id{};
    systemCheck(GetFileInformationByHandle(stage.h,&id),"shellSource");
    // Release the exclusive writer only after verification. Retain a read
    // handle across the move, sharing delete but not write.
    stage.close();
    Handle pin(CreateFileW(stage.path.c_str(),GENERIC_READ,FILE_SHARE_READ|FILE_SHARE_DELETE,nullptr,
        OPEN_EXISTING,FILE_FLAG_OPEN_REPARSE_POINT,nullptr));
    if(pin.h==INVALID_HANDLE_VALUE)trace.reject(L"pin",HRESULT_FROM_WIN32(GetLastError()));
    require(sameFile(pin.h,id) && w5::regular(pin.h)==offer.size,"shellPin");
    // The share mode changed. Recheck the bytes on the pinned handle,
    // outside the USB loop, before allowing the Shell to access the file.
    trace.check(L"CoInitializeEx",CoInitializeEx(nullptr,COINIT_APARTMENTTHREADED));
    struct Apartment {~Apartment(){CoUninitialize();}} apartment;
    auto sink=Microsoft::WRL::Make<MoveSink>();
    require(sink.Get()!=nullptr,"shellSink");
    sink->trace=&trace;
    sink->permitRetry=interactive && folder.root;
    sink->source=stage.path;sink->parent=folder.path;
    sink->leaf=w5::wideName(offer.name);sink->target=folder.target(offer);
    sink->valid=[&](){
        verifyDigest(pin.h,offer,digest,allowed);
        folder.check();privateParent.check();
        Handle current(CreateFileW(stage.path.c_str(),FILE_READ_ATTRIBUTES,FILE_SHARE_READ|FILE_SHARE_DELETE,
            nullptr,OPEN_EXISTING,FILE_FLAG_OPEN_REPARSE_POINT,nullptr));
        if(current.h==INVALID_HANDLE_VALUE)trace.reject(L"reopen",HRESULT_FROM_WIN32(GetLastError()));
        return sameFile(current.h,id) && w5::regular(current.h)==offer.size && allowed();
    };
    require(sink->valid() && GetFileAttributesW(sink->target.c_str())==INVALID_FILE_ATTRIBUTES &&
            GetLastError()==ERROR_FILE_NOT_FOUND,"shellCollision");
    ComPtr<IFileOperation> op;
    ComPtr<IShellItem> src,dst;
    trace.check(L"CoCreateInstance",CoCreateInstance(CLSID_FileOperation,nullptr,CLSCTX_INPROC_SERVER,IID_PPV_ARGS(&op)));
    trace.check(L"sourceItem",SHCreateItemFromParsingName(stage.path.c_str(),nullptr,IID_PPV_ARGS(&src)));
    trace.check(L"folderItem",SHCreateItemFromParsingName(folder.path.c_str(),nullptr,IID_PPV_ARGS(&dst)));
    // Never authorize replacement, including a collision after PreMoveItem.
    // A shell-generated alternate name is not accepted as the requested file.
    DWORD flags=FOF_NOERRORUI|FOFX_EARLYFAILURE|FOF_SILENT|FOF_RENAMEONCOLLISION|
        FOF_NO_CONNECTED_ELEMENTS|FOFX_NOCOPYHOOKS;
    if(interactive)flags|=FOFX_SHOWELEVATIONPROMPT;
    trace.check(L"SetOperationFlags",op->SetOperationFlags(flags));
    trace.check(L"MoveItem",op->MoveItem(src.Get(),dst.Get(),sink->leaf.c_str(),sink.Get()));
    BOOL aborted=TRUE;
    trace.perform=op->PerformOperations();
    trace.observe(L"PerformOperations",*trace.perform);
    trace.query=op->GetAnyOperationsAborted(&aborted);
    trace.observe(L"GetAnyOperationsAborted",*trace.query);
    if(SUCCEEDED(*trace.query)){
        trace.aborted=aborted!=FALSE;
        if(aborted)trace.reject(L"aborted");
    }
    if(sink->phase==MoveSink::Phase::awaitRetry)trace.reject(L"noRetry",trace.firstPost);
    require(!trace.first && !aborted && sink->finished,"shellMove");
    stage.path.clear();
    folder.check();
    Handle finalFile(CreateFileW(sink->target.c_str(),GENERIC_READ,FILE_SHARE_READ|FILE_SHARE_DELETE,
        nullptr,OPEN_EXISTING,FILE_FLAG_OPEN_REPARSE_POINT,nullptr));
    if(finalFile.h==INVALID_HANDLE_VALUE)trace.reject(L"finalOpen",HRESULT_FROM_WIN32(GetLastError()));
    require(sameFile(finalFile.h,id) && w5::regular(finalFile.h)==offer.size,"shellIdentity");
    wchar_t resolved[MAX_PATH+4]{};
    auto n=GetFinalPathNameByHandleW(pin.h,resolved,MAX_PATH+4,FILE_NAME_NORMALIZED|VOLUME_NAME_DOS);
    if(!n)trace.reject(L"finalPath",HRESULT_FROM_WIN32(GetLastError()));
    require(n && n<MAX_PATH+4 && std::wstring(resolved)==L"\\\\?\\"+sink->target,"shellFinal");
}
inline std::future<void> worker;
inline bool busy(){
    return worker.valid() && worker.wait_for(std::chrono::seconds(0))!=std::future_status::ready;
}
struct SessionGuard {
    std::shared_ptr<std::atomic<bool>> live=std::make_shared<std::atomic<bool>>(true);
    ~SessionGuard(){*live=false;}
    void submit(std::unique_ptr<PasteFolder> folder,std::unique_ptr<w5::Stage> stage,
                const w5::Offer &offer,const Bytes &digest,bool browser,DWORD revision){
        require(!busy() && folder && folder->root && stage && folder->preflight(offer)==PasteFolder::Access::child,
                "shellPermission");
        const auto generation=progressGeneration.load();
        progressValue=107;
        worker=std::async(std::launch::async,[alive=live,dir=std::move(folder),file=std::move(stage),
                     offer,digest,browser,revision,generation]() mutable {
            Trace trace;
            Trace waiting;waiting.reject(L"pending");publish(waiting);
            int result=109;
            try{
                auto allowed=[&](){
                    if(!alive->load())trace.reject(L"session");
                    else if(quitting)trace.reject(L"exit");
                    else if(browser && !allowFolders)trace.reject(L"revoked");
                    else if(w3::consoleState(true)!=w3::Desktop::unlocked)trace.reject(L"desktop");
                    else if(vendorActive())trace.reject(L"vendor");
                    else if(GetClipboardSequenceNumber()!=revision)trace.reject(L"clipboard");
                    else return true;
                    return false;
                };
                require(allowed(),"shellDesktop");
                // A Finder command came over USB; it is not local Windows consent.
                const int choice=browser?MessageBoxW(nullptr,(L"允許 Windows 嘗試寫入下列檔案嗎？\n"+dir->target(offer)+
                    L"\n可能需要管理員授權。").c_str(),L"NativeKM",MB_OKCANCEL|MB_DEFBUTTON2|MB_ICONQUESTION|MB_SETFOREGROUND):IDOK;
                if(!choice)trace.reject(L"localDialog",HRESULT_FROM_WIN32(GetLastError()));
                else if(choice!=IDOK){trace.reject(L"localCancel");result=108;}
                else{
                    move(*dir,*file,offer,digest,allowed,true,trace);
                    result=-102;
                }
            }catch(const Failure &e){trace.local(e);}
            catch(...){trace.reject(L"exception");}
            publish(trace);
            file.reset();dir.reset();
            if(progressGeneration==generation){progressValue=result;++progressGeneration;}
        });
    }
};
// Replay the two possible callback sequences against the actual sink.
// No PerformOperations, privileged folder, credential UI or elevation here.
inline void replayElevation(PasteFolder &folder,const w5::Offer &offer){
    require(SUCCEEDED(CoInitializeEx(nullptr,COINIT_APARTMENTTHREADED)),"replaySTA");
    struct Apartment {~Apartment(){CoUninitialize();}} apartment;
    w5::Stage staged(folder.path);
    staged.append({1,2,3,4});
    staged.close();
    ComPtr<IShellItem> src,dst;
    require(SUCCEEDED(SHCreateItemFromParsingName(staged.path.c_str(),nullptr,IID_PPV_ARGS(&src))) &&
            SUCCEEDED(SHCreateItemFromParsingName(folder.path.c_str(),nullptr,IID_PPV_ARGS(&dst))),"replayItems");
    constexpr HRESULT elevation=HRESULT(0x80270002u);
    // Non-interactive moves keep the original duplicate rejection.
    auto replay=[&](bool duplicate){
        Trace t;
        auto sink=Microsoft::WRL::Make<MoveSink>();
        require(sink.Get()!=nullptr,"replaySink");
        sink->trace=&t;
        sink->source=staged.path;sink->parent=folder.path;
        sink->leaf=w5::wideName(offer.name);sink->target=folder.target(offer);
        unsigned checks=0;
        sink->valid=[&](){++checks;folder.check();return true;};
        auto pre=[&](){return sink->PreMoveItem(0,src.Get(),dst.Get(),sink->leaf.c_str());};
        auto post=[&](HRESULT hr){
            auto rc=sink->PostMoveItem(0,src.Get(),dst.Get(),sink->leaf.c_str(),hr,nullptr);
            require(rc==(hr==elevation?S_OK:E_ABORT),"replayPost");
        };
        require(pre()==S_OK && checks==1,"replayFirst");
        post(elevation);
        // Control: inject an abort from the Shell without a second Pre.
        const HRESULT result=duplicate?pre():E_ABORT;
        require(result==E_ABORT && checks==1,"replayDuplicate");
        post(result);
        t.perform=result;t.query=S_OK;t.aborted=false;
        require(t.first && !wcscmp(t.first,L"PostMoveItem") && t.error==elevation &&
                !sink->finished && GetFileAttributesW(sink->target.c_str())==INVALID_FILE_ATTRIBUTES &&
                GetFileAttributesW(staged.path.c_str())!=INVALID_FILE_ATTRIBUTES,"replayUnchanged");
        return t;
    };
    auto retry=replay(true),control=replay(false);
    require(retry.pre==control.pre && retry.error==control.error && retry.post==control.post &&
            retry.perform==control.perform && retry.finish==control.finish && retry.query==control.query &&
            retry.aborted==control.aborted,"replayLegacyAmbiguity");
    require(retry.preCount==2 && retry.postCount==2 && retry.firstPost==elevation &&
            retry.sinkRefusal && !wcscmp(retry.sinkRefusal,L"preDuplicate") &&
            !wcscmp(retry.events,L"PEPDA") && control.preCount==1 && control.postCount==2 &&
            !control.sinkRefusal && !wcscmp(control.events,L"PEA"),"retryDiagnostics");
    puts("PASS elevation replay: PEPDA preDuplicate vs PEA external abort");
    puts("PASS no consent: second PreMoveItem rejected, no-retry abort has identical legacy trace");
}
// Inject one or two elevation responses. The last Pre/Post pair on success
// comes from a real, unprivileged Shell move inside the disposable folder.
inline void retryTests(PasteFolder &folder,const w5::Offer &offer,unsigned attempt){
    require(attempt==2 || attempt==3,"retryTestAttempt");
    require(SUCCEEDED(CoInitializeEx(nullptr,COINIT_APARTMENTTHREADED)),"retrySTA");
    struct Apartment {~Apartment(){CoUninitialize();}} apartment;
    enum class Case {success,duplicate,otherError,badPost,unexpectedOutput,earlyFinish,wrongSource,wrongFolder,wrongName,
                     revoked,badDigest,collision,unpairedPre,exhausted,secondPost,cancel};
    for(auto scenario:{Case::success,Case::duplicate,Case::otherError,Case::badPost,Case::unexpectedOutput,Case::earlyFinish,Case::wrongSource,
            Case::wrongFolder,Case::wrongName,Case::revoked,Case::badDigest,Case::collision,Case::unpairedPre,
            Case::exhausted,Case::secondPost,Case::cancel}){
        Trace t;
        w5::Stage staged(folder.path);
        Bytes data{1,2,3,4};
        w5::Hash hash;hash.update(data);auto digest=hash.finish();
        staged.append(data);
        BY_HANDLE_FILE_INFORMATION id{};
        systemCheck(GetFileInformationByHandle(staged.h,&id),"retrySource");
        staged.close();
        Handle pin(CreateFileW(staged.path.c_str(),GENERIC_READ,FILE_SHARE_READ|FILE_SHARE_DELETE,
            nullptr,OPEN_EXISTING,FILE_FLAG_OPEN_REPARSE_POINT,nullptr));
        ComPtr<IShellItem> src,dst;
        require(SUCCEEDED(SHCreateItemFromParsingName(staged.path.c_str(),nullptr,IID_PPV_ARGS(&src))) &&
                SUCCEEDED(SHCreateItemFromParsingName(folder.path.c_str(),nullptr,IID_PPV_ARGS(&dst))),"retryItems");
        auto sink=Microsoft::WRL::Make<MoveSink>();
        require(sink.Get()!=nullptr,"retrySink");
        sink->trace=&t;sink->permitRetry=true;sink->source=staged.path;sink->parent=folder.path;
        sink->leaf=w5::wideName(offer.name);sink->target=folder.target(offer);
        unsigned checks=0;
        sink->valid=[&](){
            ++checks;folder.check();
            if(checks==attempt && scenario==Case::badDigest)digest.front()^=1;
            verifyDigest(pin.h,offer,digest,[](){return true;});
            return sameFile(pin.h,id) && (checks!=attempt || scenario!=Case::revoked);
        };
        auto pre=[&](){return sink->PreMoveItem(0,src.Get(),dst.Get(),sink->leaf.c_str());};
        auto post=[&](HRESULT hr){
            return sink->PostMoveItem(0,src.Get(),dst.Get(),sink->leaf.c_str(),hr,nullptr);
        };
        require(pre()==S_OK && checks==1,"retryFirst");
        if(attempt==3){
            require(post(COPYENGINE_E_REQUIRES_ELEVATION)==S_OK && pre()==S_OK && checks==2,"retryFirstPair");
        }
        if(scenario==Case::badPost || scenario==Case::unexpectedOutput){
            auto hr=sink->PostMoveItem(0,src.Get(),dst.Get(),scenario==Case::badPost?L"other.bin":sink->leaf.c_str(),
                COPYENGINE_E_REQUIRES_ELEVATION,scenario==Case::unexpectedOutput?src.Get():nullptr);
            require(hr==E_ABORT && t.first && !wcscmp(t.first,L"retryBinding"),"retryPostBinding");
        }else if(scenario!=Case::duplicate){
            post(scenario==Case::otherError?E_ACCESSDENIED:COPYENGINE_E_REQUIRES_ELEVATION);
            if(scenario==Case::earlyFinish)sink->FinishOperations(S_OK);
        }
        if(scenario==Case::success){
            ComPtr<IFileOperation> op;
            t.check(L"retryCOM",CoCreateInstance(CLSID_FileOperation,nullptr,CLSCTX_INPROC_SERVER,IID_PPV_ARGS(&op)));
            t.check(L"retryFlags",op->SetOperationFlags(FOF_NOERRORUI|FOFX_EARLYFAILURE|FOF_SILENT|
                FOF_RENAMEONCOLLISION|FOF_NO_CONNECTED_ELEMENTS|FOFX_NOCOPYHOOKS));
            t.check(L"retryQueue",op->MoveItem(src.Get(),dst.Get(),sink->leaf.c_str(),sink.Get()));
            BOOL aborted=TRUE;
            auto hr=op->PerformOperations();
            require(SUCCEEDED(hr) && SUCCEEDED(op->GetAnyOperationsAborted(&aborted)) &&
                !aborted && !t.first && sink->finished && checks==attempt && !wcscmp(t.events,attempt==2?L"PEPO":L"PEPEPO") &&
                t.firstPost==COPYENGINE_E_REQUIRES_ELEVATION,"retryPublish");
            staged.path.clear();
            {
                Handle finalFile(CreateFileW(sink->target.c_str(),GENERIC_READ,FILE_SHARE_READ|FILE_SHARE_DELETE,
                    nullptr,OPEN_EXISTING,FILE_FLAG_OPEN_REPARSE_POINT,nullptr));
                require(sameFile(finalFile.h,id) && w5::regular(finalFile.h)==data.size() &&
                    w5::readAt(finalFile.h,0,data.size())==data,"retryReadback");
            }
            require(DeleteFileW(sink->target.c_str())!=FALSE,"retryCleanup");
            continue;
        }
        if(scenario==Case::collision){
            Handle existing(CreateFileW(sink->target.c_str(),GENERIC_READ|GENERIC_WRITE,0,nullptr,
                CREATE_NEW,FILE_FLAG_DELETE_ON_CLOSE,nullptr));
            DWORD n=0;
            require(WriteFile(existing.h,data.data(),1,&n,nullptr) && n==1 &&
                pre()==E_ABORT && w5::readAt(existing.h,0,1)==Bytes{1},"retryCollision");
        }else if(scenario==Case::unpairedPre || scenario==Case::exhausted || scenario==Case::cancel){
            require(pre()==S_OK && checks==attempt,"retryValidated");
            if(scenario!=Case::unpairedPre)post(scenario==Case::cancel?E_ABORT:COPYENGINE_E_REQUIRES_ELEVATION);
            if(scenario==Case::exhausted && attempt==2){
                require(pre()==S_OK && checks==3,"retryThird");
                post(COPYENGINE_E_REQUIRES_ELEVATION);
            }
            const auto expected=scenario==Case::exhausted?3u:attempt;
            require(pre()==E_ABORT && checks==expected,"retryLimit");
        }else{
            if(scenario==Case::secondPost)post(E_ABORT);
            auto hr=sink->PreMoveItem(0,scenario==Case::wrongSource?dst.Get():src.Get(),
                scenario==Case::wrongFolder?src.Get():dst.Get(),scenario==Case::wrongName?L"other.bin":sink->leaf.c_str());
            require(hr==E_ABORT && checks==((scenario==Case::revoked || scenario==Case::badDigest)?attempt:attempt-1),"retryBinding");
        }
        if(scenario==Case::badDigest)require(t.first && !wcscmp(t.first,L"digest"),"retryHash");
        require(t.first && !sink->finished && pre()==E_ABORT && sameFile(pin.h,id) &&
            GetFileAttributesW(sink->target.c_str())==INVALID_FILE_ATTRIBUTES,"retryTerminal");
    }
    puts(attempt==2?"PASS one validated elevation retry (16 cases)":
                    "PASS two validated elevation retries, real Shell move and fourth refusal (16 cases)");
}
inline void tests(){
    w5::Stage sandbox;
    PasteFolder folder(sandbox.root);
    w5::Offer offer{"Shell-Check.bin",4};
    replayElevation(folder,offer);
    retryTests(folder,offer,3);
    retryTests(folder,offer,2);
    const auto path=folder.target(offer);
    Bytes data{4,8,15,16};
    w5::Hash hash;hash.update(data);
    const auto digest=hash.finish();
    Trace trace;
    trace.observe(L"PostMoveItem",E_ACCESSDENIED);
    trace.observe(L"PerformOperations",E_ABORT);
    require(!wcscmp(trace.first,L"PostMoveItem") && code(trace.error)==L"0x80070005" &&
            !trace.aborted && !trace.query,"firstHRESULT");
    Trace overflow;
    for(int i=0;i<40;++i)overflow.record(L'P');
    require(overflow.used==16 && overflow.events[15]==L'+' && !overflow.events[16],"traceBound");
    auto attempt=[&](int fault){
        trace=Trace{};
        w5::Stage staged(folder.path);
        staged.append(fault==2?Bytes{4,8,15,17}:data);
        unsigned calls=0;
        move(folder,staged,offer,digest,[&](){
            ++calls;
            // Each validation now checks the digest and then the live guard.
            if(fault==3 && calls==4){
                Handle race(CreateFileW(path.c_str(),GENERIC_WRITE,0,nullptr,CREATE_NEW,0,nullptr));
                DWORD n=0;
                systemCheck(WriteFile(race.h,data.data(),1,&n,nullptr),"raceFixture");
            }
            return fault!=1 || calls<4;
        },false,trace);
    };
    for(int fault:{1,2,3}){
        bool denied=false;
        try{attempt(fault);}catch(const Failure &e){
            trace.local(e);
            denied=!strcmp(e.where,fault==2?"shellDigest":"shellMove") && trace.first &&
                !wcscmp(trace.first,fault==2?L"digest":fault==1?L"preGuard":L"preCollision") &&
                (fault==2?!trace.perform:(trace.pre && trace.perform && trace.query));
        }
        require(denied,"shellRefusal");
        if(fault!=3)require(GetFileAttributesW(path.c_str())==INVALID_FILE_ATTRIBUTES,"shellCancel");
    }
    {
        Handle h(CreateFileW(path.c_str(),GENERIC_READ,FILE_SHARE_READ,nullptr,OPEN_EXISTING,FILE_FLAG_OPEN_REPARSE_POINT,nullptr));
        require(w5::regular(h.h)==1 && w5::readAt(h.h,0,1)==Bytes{4},"shellRacePreserved");
    }
    require(DeleteFileW(path.c_str())!=FALSE,"shellRaceCleanup");
    attempt(0);
    require(!trace.first && trace.pre && trace.preCount==1 && trace.postCount==1 && !trace.sinkRefusal &&
            trace.post && trace.perform && trace.query &&
            trace.aborted && !*trace.aborted,"traceSuccess");
    puts("PASS IFileOperation first HRESULT, missing vs success, callback and abort diagnostics");
    bool collision=false;
    try{attempt(0);}catch(const Failure &e){collision=!strcmp(e.where,"shellCollision");}
    {
        Handle h(CreateFileW(path.c_str(),GENERIC_READ,FILE_SHARE_READ,nullptr,OPEN_EXISTING,FILE_FLAG_OPEN_REPARSE_POINT,nullptr));
        require(collision && w5::regular(h.h)==data.size() && w5::readAt(h.h,0,data.size())==data,"shellReadback");
    }
    require(DeleteFileW(path.c_str())!=FALSE,"shellCleanup");
    puts("PASS IFileOperation same-volume move, readback, changed digest, pre-move cancellation and late collision");
}
}
