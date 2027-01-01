// Included inside km::w5. Kind 0 directory, 1 nonempty file, 2 empty file.
// Directory and empty entries encode a canonical unit placeholder, no frames.
struct Tree {
    struct Node {
        size_t parent;
        uint8_t kind;
        Offer file;
        uint32_t frames()const{return kind==1?file.count():0;}
        uint64_t length()const{return kind==1?file.size:0;}
    };
    std::vector<Node> nodes;
    Bytes body{'N','K','M','B',1,0,0,0,0};
    uint32_t count=0;
    uint64_t size=0;
    Offer marker()const{return {"NativeKM-Batch",std::max<uint64_t>(1,size)};}
    std::set<std::pair<size_t,std::string>> names;
    void add(const Node &node){
        require(node.kind<=2 && (node.kind==1 || node.file.size==1) &&
                node.parent<=nodes.size() && (!node.parent || nodes[node.parent-1].kind==0),"treeParent");
        auto raw=node.file.body();
        auto key=node.file.name;
        for(auto &c:key)if(c>='A' && c<='Z')c=char(c+32);
        require(key.find('\0')==key.npos && names.emplace(node.parent,key).second,"treeDuplicate");
        require(body.size()+5+raw.size()<=capacity-64 && node.frames()<=UINT32_MAX-9-count &&
            size<=uint64_t(INT64_MAX)-node.length(),"treeLength");
        body.insert(body.end(),{uint8_t(node.parent),uint8_t(node.parent>>8),node.kind,
                               uint8_t(raw.size()),uint8_t(raw.size()>>8)});
        body.insert(body.end(),raw.begin(),raw.end());
        count+=node.frames();size+=node.length();nodes.push_back(node);
    }
    static Tree single(const Offer &file){
        Tree t;t.add({0,1,file});return t;
    }
    static bool tagged(const Bytes &raw){
        const Tree empty;
        return raw.size()>=9 && std::equal(empty.body.begin(),empty.body.end(),raw.begin());
    }
    static Tree decode(const Bytes &raw){
        require(tagged(raw) && raw.size()>9 && raw.size()<=capacity-64,"treeHeader");
        Tree result;
        for(size_t pos=9;pos<raw.size();){
            require(raw.size()-pos>=5,"treeRecord");
            size_t parent=raw[pos]+256u*raw[pos+1],n=raw[pos+3]+256u*raw[pos+4];
            auto kind=raw[pos+2];pos+=5;
            require(n<=raw.size()-pos,"treeName");
            result.add({parent,kind,Offer::decode(Bytes(raw.begin()+pos,raw.begin()+pos+n))});
            pos+=n;
        }
        require(result.body==raw,"treeEncoding");
        return result;
    }
};
struct TreeSource {
    Tree tree;
    struct Item {
        std::wstring path;
        std::unique_ptr<Handle> pin;
        BY_HANDLE_FILE_INFORMATION info;
    };
    std::vector<Item> items;
    static void check(const Item &item){
        local(item.path);
        Handle now(CreateFileW(item.path.c_str(),FILE_READ_ATTRIBUTES,FILE_SHARE_READ|FILE_SHARE_WRITE,nullptr,
            OPEN_EXISTING,FILE_FLAG_OPEN_REPARSE_POINT|FILE_FLAG_BACKUP_SEMANTICS,nullptr));
        BY_HANDLE_FILE_INFORMATION b{};
        const auto &a=item.info;
        require(GetFileInformationByHandle(now.h,&b) && a.dwVolumeSerialNumber==b.dwVolumeSerialNumber &&
            a.nFileIndexLow==b.nFileIndexLow && a.nFileIndexHigh==b.nFileIndexHigh &&
            a.dwFileAttributes==b.dwFileAttributes && a.nNumberOfLinks==b.nNumberOfLinks &&
            a.nFileSizeLow==b.nFileSizeLow && a.nFileSizeHigh==b.nFileSizeHigh &&
            !CompareFileTime(&a.ftLastWriteTime,&b.ftLastWriteTime),"treeChanged");
    }
    void checkAll()const{for(const auto &item:items)check(item);}
    TreeSource(const Offer &offer,const std::wstring &path,std::unique_ptr<Handle> pin,
               const BY_HANDLE_FILE_INFORMATION &id):tree(Tree::single(offer)){
        require(pin && regular(pin->h)==offer.size,"singleSource");
        items.push_back({path,std::move(pin),id});checkAll();
    }
    explicit TreeSource(const std::vector<std::wstring> &paths){
        std::vector<std::pair<size_t,std::wstring>> work;
        for(auto &p:paths)work.emplace_back(0,p);
        for(size_t i=0;i<work.size();++i){
            const auto p=work[i].second;
            require(p.size()<MAX_PATH-2,"treePath");local(p);
            auto pin=std::make_unique<Handle>(CreateFileW(p.c_str(),GENERIC_READ,FILE_SHARE_READ,nullptr,
                OPEN_EXISTING,FILE_FLAG_OPEN_REPARSE_POINT|FILE_FLAG_BACKUP_SEMANTICS,nullptr));
            BY_HANDLE_FILE_INFORMATION info{};
            require(GetFileInformationByHandle(pin->h,&info) &&
                !(info.dwFileAttributes&(FILE_ATTRIBUTE_REPARSE_POINT|FILE_ATTRIBUTE_OFFLINE)),"treeOpen");
            const bool dir=(info.dwFileAttributes&FILE_ATTRIBUTE_DIRECTORY)!=0;
            uint64_t n=dir?0:regular(pin->h);
            tree.add({work[i].first,uint8_t(dir?0:n?1:2),{wireName(p.substr(p.find_last_of(L'\\')+1)),n?n:1}});
            items.push_back({p,std::move(pin),info});
            if(!dir)continue;
            WIN32_FIND_DATAW entry{};
            struct Search{HANDLE h;~Search(){if(h!=INVALID_HANDLE_VALUE)FindClose(h);}} search{
                FindFirstFileW((p+L"\\*").c_str(),&entry)};
            if(search.h==INVALID_HANDLE_VALUE){require(GetLastError()==ERROR_FILE_NOT_FOUND,"treeList");continue;}
            do{
                std::wstring leaf=entry.cFileName;
                if(leaf==L"." || leaf==L"..")continue;
                require(work.size()<capacity/25 && safe(wireName(leaf)) &&
                    !(entry.dwFileAttributes&(FILE_ATTRIBUTE_REPARSE_POINT|FILE_ATTRIBUTE_OFFLINE)),"treeChild");
                work.emplace_back(i+1,p+L"\\"+leaf);
            }while(FindNextFileW(search.h,&entry));
            require(GetLastError()==ERROR_NO_MORE_FILES,"treeList");
        }
        require(!items.empty(),"treeEmpty");
        checkAll();
    }
    Bytes read(size_t i,uint32_t chunk)const{
        const auto &item=items.at(i);
        check(item);
        auto data=readAt(item.pin->h,size_t(chunk)*capacity,tree.nodes[i].file.length(chunk));
        check(item);return data;
    }
};
