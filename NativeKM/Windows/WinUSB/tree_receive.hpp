// Included in km::w6. Only validated single components are joined locally.
// Hold the original file by handle until the entire batch is committed.
struct TreeDestination {
    struct Slot {
        std::wstring path,relative;
        std::unique_ptr<PasteFolder> directory;
        std::unique_ptr<Handle> original;
        std::unique_ptr<w5::Stage> stage;
        bool created=false,saved=false,installed=false;
    };
    PasteFolder &base;
    const w5::Tree &tree;
    std::vector<Slot> slots;
    std::vector<std::wstring> conflicts;
    bool prepared=false;
    static bool missing(const std::wstring &path){
        if(GetFileAttributesW(path.c_str())!=INVALID_FILE_ATTRIBUTES)return false;
        DWORD e=GetLastError();
        require(e==ERROR_FILE_NOT_FOUND || e==ERROR_PATH_NOT_FOUND,"treeAccess");
        return true;
    }
    static bool at(HANDLE h,const std::wstring &path){
        wchar_t resolved[MAX_PATH+4]{};
        auto n=GetFinalPathNameByHandleW(h,resolved,MAX_PATH+4,FILE_NAME_NORMALIZED|VOLUME_NAME_DOS);
        return n && n<MAX_PATH+4 && std::wstring(resolved)==L"\\\\?\\"+path;
    }
    static bool renameFile(HANDLE h,const std::wstring &path){
        DWORD n=DWORD(path.size()*sizeof(wchar_t));
        Bytes raw(sizeof(FILE_RENAME_INFO)+n,0);
        auto info=reinterpret_cast<FILE_RENAME_INFO*>(raw.data());
        info->ReplaceIfExists=FALSE;info->FileNameLength=n;
        memcpy(info->FileName,path.data(),n);
        return SetFileInformationByHandle(h,FileRenameInfo,info,DWORD(raw.size()))!=FALSE;
    }
    TreeDestination(PasteFolder &folder,const w5::Tree &batch):base(folder),tree(batch){
        base.check();
        for(const auto &node:tree.nodes){
            Slot s;
            s.relative=(node.parent?slots[node.parent-1].relative+L"\\":L"")+w5::wideName(node.file.name);
            s.path=base.path+(base.root?L"":L"\\")+s.relative;
            require(s.path.size()<MAX_PATH,"treeLength");
            if(!node.parent || slots[node.parent-1].directory){
                const auto &parent=node.parent?*slots[node.parent-1].directory:base;
                if(node.kind)require(parent.permits(FILE_ADD_FILE),"treeNotWritable");
                if(!missing(s.path)){
                    if(node.kind==0){
                        s.directory=std::make_unique<PasteFolder>(s.path);
                        require(at(s.directory->pins.back()->h,s.path),"treeFolderAlias");
                    }else{
                        w5::local(s.path);
                        s.original=std::make_unique<Handle>(CreateFileW(s.path.c_str(),GENERIC_READ|DELETE,FILE_SHARE_READ,
                            nullptr,OPEN_EXISTING,FILE_FLAG_OPEN_REPARSE_POINT,nullptr));
                        w5::regular(s.original->h);
                        require(at(s.original->h,s.path),"treeFileAlias");
                        conflicts.push_back(s.relative);
                    }
                }else if(!node.kind)require(parent.permits(FILE_ADD_SUBDIRECTORY),"treeNotWritable");
            }
            if(node.kind)s.stage=std::make_unique<w5::Stage>(base.path,base.root);
            slots.push_back(std::move(s));
        }
    }
    void authorize(const std::vector<std::wstring> &approved){
        require(approved==conflicts,"treeConsent");
        prepared=true;
    }
    Bytes append(size_t i,Bytes &bytes,size_t pos){
        auto &s=slots.at(i);
        require(prepared && s.stage,"treeApproval");
        s.stage->append(bytes);
        return w5::readAt(s.stage->h,pos,bytes.size());
    }
    void install(const std::function<void()> &guard){
        require(prepared,"treeNotApproved");
        prepared=false;
        try{
            for(size_t i=0;i<slots.size();++i){
                guard();base.check();
                auto &s=slots[i];const auto &node=tree.nodes[i];
                const auto &parent=node.parent?*slots[node.parent-1].directory:base;
                if(node.parent)parent.check();
                if(s.directory){s.directory->check();continue;}
                require(parent.permits(node.kind?FILE_ADD_FILE:FILE_ADD_SUBDIRECTORY),"treeNotWritable");
                if(!s.original)require(missing(s.path),"treeCollision");
                if(!node.kind){
                    systemCheck(CreateDirectoryW(s.path.c_str(),nullptr),"treeMkdir");
                    s.created=true;
                    s.directory=std::make_unique<PasteFolder>(s.path);
                    continue;
                }
                auto h=s.stage->h;
                require(w5::regular(h)==node.length() && FlushFileBuffers(h),"treeFlush");
                if(s.original){
                    auto backup=s.stage->root+L"\\.original";
                    w5::regular(s.original->h);
                    require(at(s.original->h,s.path) && renameFile(s.original->h,backup),"treeBackup");
                    s.saved=true;
                }
                require(renameFile(h,s.path),"treePublish");
                s.installed=true;
                require(at(h,s.path) && w5::regular(h)==node.length(),"treeIdentity");
            }
            guard();
        }catch(...){
            bool ok=true;
            for(auto it=slots.rbegin();it!=slots.rend();++it){
                auto &s=*it;
                if(s.installed && !renameFile(s.stage->h,s.stage->path)){
                    s.stage->path.clear();ok=false;
                }
                if(s.saved && !renameFile(s.original->h,s.path))ok=false;
                if(s.created){
                    s.directory.reset();
                    if(!RemoveDirectoryW(s.path.c_str()))ok=false;
                }
            }
            require(ok,"treeRollback");
            throw;
        }
        for(auto &s:slots)if(s.installed)s.stage->path.clear();
        for(auto &s:slots){
            if(s.saved){
                FILE_DISPOSITION_INFO info{TRUE};
                systemCheck(SetFileInformationByHandle(s.original->h,FileDispositionInfo,&info,sizeof(info)),"treeBackupCleanup");
                s.original.reset();
            }
        }
    }
};

// Modeless, so answering the question cannot starve the 10-second watchdog.
struct TreeQuestion {
    HWND box=nullptr;
    const std::vector<std::wstring> &names;
    std::vector<std::wstring> approved;
    bool cancelled=false;
    static LRESULT CALLBACK proc(HWND w,UINT m,WPARAM a,LPARAM b){
        if(m==WM_MOUSEACTIVATE)return MA_NOACTIVATE;
        auto self=reinterpret_cast<TreeQuestion*>(GetWindowLongPtrW(w,GWLP_USERDATA));
        if(self && m==WM_COMMAND && HIWORD(a)==BN_CLICKED && b && GetDlgItem(w,LOWORD(a))==HWND(b)){
            if(LOWORD(a)==IDYES && self->approved.size()<self->names.size())
                self->approved.push_back(self->names[self->approved.size()]);
            else self->cancelled=true;
            SetWindowLongPtrW(w,GWLP_USERDATA,0);
            ShowWindow(w,SW_HIDE);
            return 0;
        }
        return DefWindowProcW(w,m,a,b);
    }
    explicit TreeQuestion(const std::vector<std::wstring> &n):names(n){}
    ~TreeQuestion(){if(box)DestroyWindow(box);}
    uint8_t poll(){
        if(box){
            MSG msg{};
            for(int i=0;i<32 && PeekMessageW(&msg,box,0,0,PM_REMOVE);++i){
                TranslateMessage(&msg);DispatchMessageW(&msg);
            }
            if(!IsWindow(box)){box=nullptr;cancelled=true;}
            else if(!IsWindowVisible(box)){DestroyWindow(box);box=nullptr;}
        }
        if(cancelled)return 2;
        if(approved.size()==names.size())return 1;
        if(!box){
            WNDCLASSW wc{};wc.hInstance=GetModuleHandleW(nullptr);
            wc.lpfnWndProc=proc;wc.lpszClassName=L"NativeKM.BatchConflict";
            wc.hbrBackground=GetSysColorBrush(COLOR_BTNFACE);
            require(RegisterClassW(&wc) || GetLastError()==ERROR_CLASS_ALREADY_EXISTS,"treeClass");
            RECT r{};systemCheck(SystemParametersInfoW(SPI_GETWORKAREA,0,&r,0),"treeArea");
            box=CreateWindowExW(WS_EX_NOACTIVATE|WS_EX_TOPMOST|WS_EX_TOOLWINDOW,wc.lpszClassName,L"NativeKM",
                WS_POPUP|WS_BORDER,(r.left+r.right)/2-280,(r.top+r.bottom)/2-110,560,220,nullptr,nullptr,wc.hInstance,nullptr);
            require(box!=nullptr,"treeWindow");
            SetWindowLongPtrW(box,GWLP_USERDATA,LONG_PTR(this));
            auto line=L"目的地已有同名檔案 ("+std::to_wstring(approved.size()+1)+L"/"+std::to_wstring(names.size())+L")";
            require(CreateWindowW(L"STATIC",line.c_str(),WS_CHILD|WS_VISIBLE|SS_CENTER,10,12,535,28,box,nullptr,wc.hInstance,nullptr) &&
                CreateWindowW(L"EDIT",names[approved.size()].c_str(),WS_CHILD|WS_VISIBLE|ES_READONLY|ES_MULTILINE|WS_VSCROLL,
                    10,46,535,108,box,nullptr,wc.hInstance,nullptr) &&
                CreateWindowW(L"BUTTON",L"取消整批",WS_CHILD|WS_VISIBLE,94,166,160,36,box,HMENU(INT_PTR(IDCANCEL)),wc.hInstance,nullptr) &&
                CreateWindowW(L"BUTTON",L"覆蓋此檔",WS_CHILD|WS_VISIBLE,286,166,160,36,box,HMENU(INT_PTR(IDYES)),wc.hInstance,nullptr),"treeButtons");
            ShowWindow(box,SW_SHOWNOACTIVATE);
        }
        return 0;
    }
};
template<class Channel>
inline bool transferTree(const w5::Tree &tree,Channel &c,w5::TreeSource *source,
                         PasteFolder *folder,const std::function<void()> &guard,
                         const std::function<void()> &destination){
    const bool send=source!=nullptr;
    require(send!=(folder!=nullptr),"treeDirection");
    guard();
    std::unique_ptr<TreeDestination> receiver;
    if(folder){
        try{receiver=std::make_unique<TreeDestination>(*folder,tree);}
        catch(const Failure &){guard();} // Refuse before requesting content, keep the session alive.
    }
    const std::vector<std::wstring> empty;
    TreeQuestion question(receiver?receiver->conflicts:empty);
    for(;;){
        guard();
        const uint8_t choice=folder && !receiver?2:question.poll();
        auto packetFor=[&](bool windows,uint8_t status){
            auto b=w2::pulse(c.id,c.seq,windows);
            b[10]=0xd9;b[11]=c.mode;b[12]=status;return b;
        };
        ++c.seq;
        Bytes raw(63);c.usb.transfer(0x8b,raw,c.deadline);
        auto received=c.usb.completion();
        require(raw[12]<=2 && raw==packetFor(false,raw[12]) && (send || raw[12]==1),"treeChoice");
        guard();
        auto reply=packetFor(true,choice);c.usb.transfer(10,reply,c.deadline);
        require(c.usb.completion()<c.deadline,"treeLate");
        c.deadline=received+10000;
        auto status=send?raw[12]:choice;
        if(status==2)return false;
        if(status==1)break;
        Sleep(25);
    }
    if(receiver){destination();receiver->authorize(question.approved);}
    w5::Hash proof;
    auto manifest=tree.body;proof.update(manifest);
    uint32_t index=0;uint64_t total=0;
    for(size_t i=0;i<tree.nodes.size();++i){
        guard();
        const auto &node=tree.nodes[i];
        w5::Hash hash;
        for(uint32_t j=0;j<node.frames();++j){
            guard();
            Bytes chunk;
            if(send){
                chunk=source->read(i,j);
                c.send(6+index,chunk,index,tree.count);
            }else{
                chunk=c.read(6+index,index,tree.count);
                require(chunk.size()==node.file.length(j),"treeChunk");
                chunk=receiver->append(i,chunk,size_t(j)*capacity);
                if((index+1)%8==0 || index+1==tree.count)c.acknowledge(6+index);
            }
            hash.update(chunk);++index;total+=chunk.size();
            progressValue=encodeProgress(total,tree.size,send);
            if(index%8==0){guard();c.beat();}
        }
        auto digest=hash.finish();proof.update(digest);
    }
    if(send)source->checkAll();
    guard();c.beat();
    auto seal=proof.finish();seal.insert(seal.begin(),8);
    if(send){
        c.send(8+index,seal);
        require(c.read(9+index)==seal,"treeReply");
    }else{
        require(c.read(8+index)==seal,"treeProof");
        guard();destination();
        receiver->install(guard);
        c.send(9+index,seal);
    }
    guard();c.beat();
    return true;
}

namespace treeFixture {
inline w5::Tree list(){
    w5::Tree t;
    t.add({0,0,{"報告+1",1}});
    t.add({0,1,{"A.bin",capacity+7}});
    t.add({1,0,{"資料",1}});
    t.add({1,2,{"Empty",1}});
    t.add({3,1,{"B.txt",3}});
    t.add({3,0,{"空目錄",1}});
    return t;
}
inline Bytes data(bool win,size_t i){
    if(i==1)return Bytes(capacity+7,uint8_t(win?55:82));
    if(i==4)return {uint8_t(win?9:2),0,255};
    return {};
}
inline Bytes vector(uint32_t id,bool win){
    auto t=list();
    w5::Hash proof;proof.update(t.body);
    auto out=encode({5,id,0,1,uint32_t(t.body.size())},t.body);
    uint32_t k=0;
    for(size_t i=0;i<t.nodes.size();++i){
        auto bytes=data(win,i);
        w5::Hash hash;
        if(!bytes.empty())hash.update(bytes);
        auto digest=hash.finish();proof.update(digest);
        const auto &node=t.nodes[i];
        for(uint32_t j=0;j<node.frames();++j){
            auto start=bytes.begin()+size_t(j)*capacity;
            auto n=node.file.length(j);
            auto frame=encode({6+k,id,k,t.count,uint32_t(n)},Bytes(start,start+n));
            out.insert(out.end(),frame.begin(),frame.end());++k;
        }
    }
    auto seal=proof.finish();seal.insert(seal.begin(),8);
    auto frame=encode({8+k,id,0,1,uint32_t(seal.size())},seal);
    out.insert(out.end(),frame.begin(),frame.end());
    return out;
}
struct Replay {
    uint32_t id,seq=0;
    uint8_t mode=6;
    ULONGLONG deadline=GetTickCount64()+10000;
    const Bytes &frames;
    size_t offset=0;
    unsigned beats=0;
    bool ack=false,done=false,decline=false;
    struct Control {
        Replay &self;
        void transfer(uint8_t ep,Bytes &b,ULONGLONG){
            auto signal=w2::pulse(self.id,self.seq,ep==10);
            signal[10]=0xd9;signal[11]=6;signal[12]=ep==10 && self.decline?2:1;
            if(ep==10)require(b==signal,"treeGate");
            else{require(ep==0x8b,"treePipe");b=signal;}
        }
        ULONGLONG completion(){return GetTickCount64();}
    } usb;
    Replay(uint32_t key,const Bytes &vector):id(key),frames(vector),usb{*this}{}
    Bytes read(uint32_t serial,uint32_t index=0,uint32_t count=1){
        require(offset+frameSize<=frames.size(),"treeShort");
        Bytes raw(frames.begin()+offset,frames.begin()+offset+frameSize);
        offset+=frameSize;
        Header h{};
        require(parse(raw,h) && h.serial==serial && h.message==id && h.index==index && h.count==count,"treeFrame");
        return Bytes(raw.begin()+20,raw.begin()+20+h.length);
    }
    void beat(){++beats;}
    void acknowledge(uint32_t serial){require(serial==8,"treeAck");ack=true;}
    void send(uint32_t serial,const Bytes &payload,uint32_t=0,uint32_t=1){
        require(serial==12 && payload.size()==33 && payload.front()==8,"treeSeal");done=true;
    }
};
inline void receiveVector(const Bytes &bytes,uint32_t id){
    require(bytes==vector(id,false),"treeFixtureWire");
    for(bool corrupt:{true,false}){
        auto raw=bytes;
        if(corrupt)raw[frameSize+20]^=1;
        Replay c(id,raw);
        auto tree=w5::Tree::decode(c.read(5));
        w5::Stage sandbox;
        PasteFolder base(sandbox.root);
        auto dir=base.path+L"\\報告+1",a=base.path+L"\\A.bin",empty=dir+L"\\Empty";
        auto sub=dir+L"\\資料",b=sub+L"\\B.txt",leaf=sub+L"\\空目錄";
        try{
            require(transferTree(tree,c,nullptr,&base,[]{},[&](){base.check();}) &&
                !corrupt && c.ack && c.done && c.beats==2 && c.offset==raw.size(),"treeProtocol");
        }catch(const Failure &e){
            require(corrupt && !strcmp(e.where,"treeProof") && !c.done &&
                TreeDestination::missing(dir) && TreeDestination::missing(a),"treeAbort");
            continue;
        }
        {
            Handle h(CreateFileW(a.c_str(),GENERIC_READ,FILE_SHARE_READ,nullptr,OPEN_EXISTING,FILE_FLAG_OPEN_REPARSE_POINT,nullptr));
            require(w5::regular(h.h)==capacity+7 && w5::readAt(h.h,0,capacity+7)==data(false,1),"treeReceived");
        }
        require(DeleteFileW(a.c_str()) && DeleteFileW(b.c_str()) && DeleteFileW(empty.c_str()) &&
            RemoveDirectoryW(leaf.c_str()) && RemoveDirectoryW(sub.c_str()) && RemoveDirectoryW(dir.c_str()),"treeVectorCleanup");
    }
}
inline void tests(){
    receiveVector(vector(123,false),123);
    puts("PASS Windows resident batch receive and corrupt stream refusal");
    auto tree=w5::Tree::decode(list().body);
    require(tree.size==capacity+10 && tree.count==3,"treeSize");
    for(size_t i=0;i<tree.body.size();++i){
        auto x=tree.body;x[i]^=128;
        bool refused=false;
        try{w5::Tree::decode(x);}catch(const Failure &){refused=true;}
        require(refused,"treeForged");
    }
    for(auto n:{w5::Tree::Node{0,1,{"a.BIN",1}},w5::Tree::Node{2,2,{"file",1}},w5::Tree::Node{0,2,{"..",1}}}){
        bool refused=false;
        try{auto bad=tree;bad.add(n);}catch(const Failure &){refused=true;}
        require(refused,"treeUnsafe");
    }
    w5::Stage sandbox;
    PasteFolder base(sandbox.root);
    auto dir=base.path+L"\\報告+1",a=base.path+L"\\A.bin",empty=dir+L"\\Empty";
    auto sub=dir+L"\\資料",b=sub+L"\\B.txt",leaf=sub+L"\\空目錄";
    systemCheck(CreateDirectoryW(dir.c_str(),nullptr),"treeSandbox");
    auto put=[](const std::wstring &path){
        Handle h(CreateFileW(path.c_str(),GENERIC_WRITE,0,nullptr,CREATE_NEW,0,nullptr));
        DWORD n=0;uint8_t one=17;
        require(WriteFile(h.h,&one,1,&n,nullptr) && n==1,"treeCreate");
    };
    auto verify=[](const std::wstring &path,const Bytes &bytes){
        Handle h(CreateFileW(path.c_str(),GENERIC_READ,FILE_SHARE_READ,nullptr,OPEN_EXISTING,FILE_FLAG_OPEN_REPARSE_POINT,nullptr));
        require(w5::regular(h.h)==bytes.size() && (bytes.empty() || w5::readAt(h.h,0,bytes.size())==bytes),"treeReadback");
    };
    put(a);put(empty);
    {
        auto raw=vector(44,false);Replay c(44,raw);c.decline=true;
        const auto mismatch=w5::Tree::single({"報告+1",1});
        require(!transferTree(mismatch,c,nullptr,&base,[]{},[]{}) && c.seq==1 && !c.offset &&
                !c.ack && !c.done,"treeTypeConflict");
    }
    for(unsigned mode=0;mode<3;++mode){
        try{
            TreeDestination target(base,tree);
            require(target.conflicts==std::vector<std::wstring>{L"A.bin",L"報告+1\\Empty"},"treeConflicts");
            target.authorize(mode?target.conflicts:std::vector<std::wstring>{L"A.bin"});
            for(size_t i=0;i<tree.nodes.size();++i){
                const auto &node=tree.nodes[i];
                auto bytes=data(false,i);
                for(uint32_t j=0;j<node.frames();++j){
                    const size_t offset=size_t(j)*capacity;
                    Bytes part(bytes.begin()+offset,bytes.begin()+offset+node.file.length(j));
                    require(target.append(i,part,offset)==part,"treeAppend");
                }
            }
            unsigned step=0;
            target.install([&](){require(mode!=1 || ++step!=6,"treeInterrupted");});
            require(mode==2,"treeUnexpected");
        }catch(const Failure &e){
            require((mode==0 && !strcmp(e.where,"treeConsent")) ||
                    (mode==1 && !strcmp(e.where,"treeInterrupted")),"treeFault");
        }
        if(mode!=2){
            verify(a,{17});verify(empty,{17});
            require(TreeDestination::missing(sub),"treePartial");
        }
    }
    verify(a,data(false,1));verify(empty,{});verify(b,data(false,4));
    {
        w5::TreeSource source({a,dir});source.checkAll();
        require(source.tree.nodes.size()==6 && source.read(0,1)==Bytes(7,82),"treeEnumerate");
    }
    require(DeleteFileW(a.c_str()) && DeleteFileW(b.c_str()) && DeleteFileW(empty.c_str()) &&
        RemoveDirectoryW(leaf.c_str()) && RemoveDirectoryW(sub.c_str()) && RemoveDirectoryW(dir.c_str()),"treeCleanup");
    put(a);
    {
        const auto one=w5::Tree::single({"A.bin",2});
        TreeDestination target(base,one);
        bool cancelled=false;
        try{target.authorize({});}catch(const Failure &e){cancelled=!strcmp(e.where,"treeConsent");}
        require(cancelled && !target.prepared,"singleCancel");
    }
    verify(a,{17});
    {
        const auto one=w5::Tree::single({"A.bin",2});
        TreeDestination target(base,one);
        target.authorize({L"A.bin"});
        Bytes incoming{73,74};
        require(target.append(0,incoming,0)==incoming,"singleAppend");
        target.install([](){});
    }
    verify(a,{73,74});
    require(DeleteFileW(a.c_str()),"singleCleanup");
    puts("PASS Windows standalone conflict, cancel and explicit overwrite");
    puts("PASS Windows tree manifest, multi-source, nested, zero, overwrite, cancellation and rollback");
}
}
