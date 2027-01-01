// Included inside km::w6 after PasteFolder. Only Windows constructs paths.
// A page expires on control change, disconnect, revocation or idle timeout.
inline Bytes folderFrame(Bytes body,uint32_t key,bool reply){
    Bytes prefix{uint8_t(reply),uint8_t(key),uint8_t(key>>8),uint8_t(key>>16),uint8_t(key>>24)};
    w5::Hash hash;
    hash.update(prefix);hash.update(body);
    auto digest=hash.finish();
    body.insert(body.end(),digest.begin(),digest.end());
    return body;
}
struct FolderSession {
    // Only a new live connection enables browsing. Page resets and F1 must
    // preserve a manual opt-out for the remainder of this connection.
    explicit FolderSession(bool live){allowFolders=live;}
    std::unique_ptr<PasteFolder> folder;
    std::vector<std::wstring> rows;
    HANDLE cursor=INVALID_HANDLE_VALUE;
    Bytes childOffer;
    std::optional<w5::Tree> batch;
    uint32_t generation=0;
    ULONGLONG expires=0;
    void stopSearch(){
        if(cursor!=INVALID_HANDLE_VALUE)FindClose(cursor);
        cursor=INVALID_HANDLE_VALUE;
    }
    void reset(){
        stopSearch();batch.reset();childOffer.clear();folder.reset();rows.clear();generation=0;expires=0;
    }
    ~FolderSession(){allowFolders=false;reset();}
    static bool safeLeaf(const std::wstring &s){
        return !s.empty() && s.back()!=L'.' && s.back()!=L' ' &&
            s.find_first_of(L"\\/:*?\"<>|")==std::wstring::npos &&
            std::none_of(s.begin(),s.end(),[](wchar_t c){
                return c<32 || (c>=127 && c<=159) || (c>=0x202a && c<=0x202e) ||
                       (c>=0x2066 && c<=0x2069);
            });
    }
    static void append(Bytes &b,const std::wstring &s){
        int n=WideCharToMultiByte(CP_UTF8,WC_ERR_INVALID_CHARS,s.c_str(),-1,nullptr,0,nullptr,nullptr);
        require(n>0 && b.size()+size_t(n)<=capacity,"folderLength");
        auto offset=b.size();b.resize(offset+size_t(n));
        require(WideCharToMultiByte(CP_UTF8,WC_ERR_INVALID_CHARS,s.c_str(),-1,
            reinterpret_cast<char*>(b.data()+offset),n,nullptr,nullptr)==n,"folderUnicode");
    }
    static bool drive(const std::wstring &path){
        wchar_t volume[MAX_PATH]{};
        return w5::fixedRoot(path) && GetVolumeNameForVolumeMountPointW(path.c_str(),volume,MAX_PATH);
    }
    void open(const std::wstring &path){
        require(path.size()<MAX_PATH-2 && drive(path.substr(0,3)),"folderDrive");
        stopSearch();
        folder=std::make_unique<PasteFolder>(path);
    }
    Bytes page(bool resume,uint32_t seq){
        rows.clear();
        Bytes b{0,0};
        append(b,folder?folder->path:L"");
        if(!folder){
            DWORD mask=GetLogicalDrives();
            for(unsigned i=0;i<26;++i){
                if(!(mask&(1u<<i)))continue;
                std::wstring path=L"A:\\";path[0]=wchar_t(L'A'+i);
                if(drive(path))rows.push_back(path);
            }
        }else{
            folder->check();
            WIN32_FIND_DATAW entry{};
            bool first=!resume;
            if(first){
                auto pattern=folder->path+(folder->root?L"*":L"\\*");
                cursor=FindFirstFileExW(pattern.c_str(),FindExInfoBasic,&entry,FindExSearchLimitToDirectories,nullptr,0);
                require(cursor!=INVALID_HANDLE_VALUE || GetLastError()==ERROR_FILE_NOT_FOUND,"folderOpen");
            }
            // Bound work even in a directory with millions of non-directory entries.
            auto until=GetTickCount64()+100;
            for(unsigned scanned=0;cursor!=INVALID_HANDLE_VALUE && rows.size()<128 && scanned<2048;++scanned){
                if(!first && !FindNextFileW(cursor,&entry)){
                    require(GetLastError()==ERROR_NO_MORE_FILES,"folderNext");
                    stopSearch();break;
                }
                first=false;
                DWORD a=entry.dwFileAttributes;
                if((a&FILE_ATTRIBUTE_DIRECTORY) && !(a&(FILE_ATTRIBUTE_REPARSE_POINT|FILE_ATTRIBUTE_OFFLINE)) &&
                   safeLeaf(entry.cFileName))rows.emplace_back(entry.cFileName);
                if(GetTickCount64()>=until)break;
            }
            b[1]=cursor!=INVALID_HANDLE_VALUE?1:0;
        }
        for(const auto &name:rows)append(b,name);
        generation=seq;expires=GetTickCount64()+60000;
        return b;
    }
    bool consent(bool root,const Bytes &body)const{
        return root && !childOffer.empty() && body==childOffer;
    }
    Bytes request(const Bytes &cmd,uint32_t seq,w5::Offer &offer,std::unique_ptr<w5::Stage> &stage){
        if(cmd==Bytes{5,0,0,0,0,0}){reset();return {1};}
        if(!allowFolders){reset();return {1};}
        try{
            require(cmd.size()>=6 && cmd[0]<=4 && (cmd[0]==4 || cmd.size()==6) &&
                    (cmd[0]==1 || cmd[1]==0 || (cmd[0]==4 && cmd[1]<=2)),"folderCommand");
            auto token=word(cmd.data()+2);
            if(cmd[0]==0){
                require(!token,"folderStart");reset();
            }else{
                require(token && token==generation && GetTickCount64()<expires,"folderExpired");
                if(folder)folder->check();
                if(cmd[0]!=4)childOffer.clear();
                switch(cmd[0]){
                case 1:{
                    require(cmd[1]<rows.size(),"folderIndex");
                    auto child=rows[cmd[1]];
                    if(folder)child=folder->path+(folder->root?L"":L"\\")+child;
                    open(child);break;
                }
                case 2:{
                    require(folder!=nullptr,"folderParent");
                    if(folder->root)reset();
                    else open(folder->path.substr(0,std::max(size_t(3),folder->path.find_last_of(L'\\'))));
                    break;
                }
                case 3:require(cursor!=INVALID_HANDLE_VALUE,"folderPage");break;
                case 4:{
                    require(folder!=nullptr && allowFolders,"folderTarget");
                    Bytes metadata(cmd.begin()+6,cmd.end());
                    if(w5::Tree::tagged(metadata)){
                        require(!cmd[1],"batchAction");
                        batch=w5::Tree::decode(metadata);
                        offer=batch->marker();
                        stopSearch();rows.clear();generation=0;
                        return {8};
                    }
                    offer=w5::Offer::decode(metadata);
                    using Access=PasteFolder::Access;
                    auto access=folder->preflight(offer);
                    if(cmd[1]){
                        require(access==Access::child && consent(folder->root,offer.body()) &&
                                allowFolders && !quitting,"folderConsent");
                        childOffer.clear();
                        if(cmd[1]==2){
                            require(!shellMoveJob::busy(),"shellBusy");
                            stopSearch();rows.clear();generation=0;
                            stage=std::make_unique<w5::Stage>(folder->path,true);
                            return {7};
                        }
                        folder=folder->childFolder();
                        access=folder->preflight(offer);
                    }else if(access==Access::child){
                        stopSearch();rows.clear();generation=seq;
                        childOffer=offer.body();
                        return {5};
                    }
                    if(access==Access::collision){
                        batch=w5::Tree::single(offer);
                        stopSearch();rows.clear();generation=0;
                        return {8};
                    }
                    if(access!=Access::ready){reset();return {6};}
                    stopSearch();rows.clear();generation=0;
                    stage=std::make_unique<w5::Stage>(folder->path,folder->root);
                    return {4};
                }
                }
            }
            return page(cmd[0]==3,seq);
        }catch(const Failure &){reset();return {2};}
    }
};

inline void folderTests(){
    require(!FolderSession::safeLeaf(L"..") && !FolderSession::safeLeaf(L"a\\b") &&
            !FolderSession::safeLeaf(L"a:b") && FolderSession::safeLeaf(L"資料"),"folderLeaf");
    w5::Offer offer{};
    std::unique_ptr<w5::Stage> stage;
    require(!allowFolders,"folderBeforeConnect");
    {
        FolderSession isolated(false);
        require(isolated.request(Bytes(6),1,offer,stage)==Bytes{1},"folderDisabled");
    }
    {
        FolderSession first(true);
        require(allowFolders,"folderDefault");
        allowFolders=false;
        first.reset();
        require(first.request(Bytes(6),1,offer,stage)==Bytes{1} && !stage && !allowFolders,"folderOptOut");
    }
    {
        FolderSession reconnect(true);
        require(allowFolders,"folderReconnect");
    }
    require(!allowFolders,"folderDisconnect");
    puts("PASS folder default enabled, manual opt-out, disconnect and reconnect");
    FolderSession f(true);
    w5::Stage sandbox;
    f.folder=std::make_unique<PasteFolder>(sandbox.root);
    auto b=f.page(false,11);
    require(b.size()>3 && !b[0] && f.rows.empty(),"folderEmpty");
    require(f.request({1,0,10,0,0,0},12,offer,stage)==Bytes{2} && !stage && !f.folder,"folderStale");
    f.folder=std::make_unique<PasteFolder>(sandbox.root);
    require(f.request({5,0,0,0,0,0},12,offer,stage)==Bytes{1} && !f.folder,"folderCancel");
    f.folder=std::make_unique<PasteFolder>(sandbox.root);
    f.page(false,13);
    Bytes send{4,0,13,0,0,0};
    auto body=w5::Offer{"Send.bin",3}.body();send.insert(send.end(),body.begin(),body.end());
    auto forged=send;forged[1]=1;
    require(!f.consent(true,body) && f.request(forged,14,offer,stage)==Bytes{2} && !stage,"unsolicitedChild");
    f.folder=std::make_unique<PasteFolder>(sandbox.root);
    f.page(false,13);forged[1]=2;
    require(f.request(forged,14,offer,stage)==Bytes{2} && !stage,"unsolicitedContinue");
    f.childOffer=body;
    require(f.consent(true,body) && !f.consent(false,body) && !f.consent(true,Bytes{1}),"childBinding");
    f.reset();
    require(!f.consent(true,body),"childReset");
    f.folder=std::make_unique<PasteFolder>(sandbox.root);
    f.page(false,13);
    require(f.request(send,14,offer,stage)==Bytes{4} && stage && offer.body()==body,"folderPrepare");
    stage->append({1,2,3});
    auto path=f.folder->install(*stage,offer);
    stage.reset();
    f.page(false,13);
    require(f.request(send,15,offer,stage)==Bytes{8} && !stage && f.batch && f.batch->body==w5::Tree::single(offer).body,"folderCollision");
    require(DeleteFileW(path.c_str())!=FALSE,"folderCleanup");
    puts("PASS Windows folder selection, consent, stale request and collision");
}
