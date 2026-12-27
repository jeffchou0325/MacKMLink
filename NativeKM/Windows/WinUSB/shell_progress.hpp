// Included inside km::w6. Only used for the final recheck of an existing
// Explorer paste. A dialog can never choose a folder or initiate a transfer.
// Capture all dialog handles (including hidden ones) before OleSetClipboard.
// The destination may not be open yet. A failed or truncated survey denies
// the dialog exception, but never prevents a normal foreground paste.
struct DialogBaseline {
    std::array<HWND,256> existing{};
    size_t used=0;
    bool surveyed=false;
    static bool named(HWND w,const wchar_t *expected){
        wchar_t cls[64]{};
        return w && GetClassNameW(w,cls,64) && !_wcsicmp(cls,expected);
    }
    static BOOL CALLBACK remember(HWND w,LPARAM param){
        auto &self=*reinterpret_cast<DialogBaseline*>(param);
        if(!named(w,L"#32770"))return TRUE;
        if(self.used==self.existing.size())return FALSE;
        self.existing[self.used++]=w;
        return TRUE;
    }
    DialogBaseline(){surveyed=EnumWindows(remember,reinterpret_cast<LPARAM>(this))!=FALSE;}
    bool contains(HWND w)const{
        return w && std::find(existing.begin(),existing.end(),w)!=existing.end();
    }
};

struct PasteProgress {
    using Dialog=shellfile::Dialog;
    HWND origin;
    shellfile::ExplorerOwners owners;
    const shellfile::Transfer &tx;
    const DialogBaseline &baseline;
    const std::wstring &folderPath;
    DWORD thread=0;
    HWND bound=nullptr;
    DWORD boundThread=0;
    Dialog boundKind=Dialog::none;
    static bool named(HWND w,const wchar_t *expected){return DialogBaseline::named(w,expected);}
    PasteProgress(HWND folder,shellfile::ExplorerOwners ids,const shellfile::Transfer &transfer,
                  const DialogBaseline &snapshot,const std::wstring &path)
        :origin(folder),owners(ids),tx(transfer),baseline(snapshot),folderPath(path){
        thread=GetWindowThreadProcessId(origin,nullptr);
    }
    struct Controls {
        DWORD pid;
        unsigned total=0,bars=0,cancels=0;
        bool other=false,directUI=false,unsafe=false;
    };
    static BOOL CALLBACK inspect(HWND w,LPARAM param){
        auto &c=*reinterpret_cast<Controls*>(param);
        DWORD pid=0;
        if(++c.total>128 || !GetWindowThreadProcessId(w,&pid) || pid!=c.pid){
            c.unsafe=true;return FALSE;
        }
        if(!(GetWindowLongPtrW(w,GWL_STYLE)&WS_VISIBLE))return TRUE;
        if(named(w,PROGRESS_CLASSW))++c.bars;
        else if(named(w,L"Button") && GetDlgCtrlID(w)==IDCANCEL && IsWindowEnabled(w))++c.cancels;
        else if(named(w,L"DirectUIHWND"))c.directUI=true;
        else if(named(w,L"Edit") || named(w,L"ComboBox") || named(w,L"ListBox"))c.unsafe=true;
        else if(!named(w,L"Static") && !named(w,L"SysAnimate32"))c.other=true;
        return TRUE;
    }
    static Dialog classify(HWND w,DWORD pid){
        Controls c{pid};
        EnumChildWindows(w,inspect,reinterpret_cast<LPARAM>(&c));
        if(c.unsafe || c.bars>1 || c.cancels>1)return Dialog::interactive;
        return shellfile::progressControls(c.bars,c.cancels,c.other,c.directUI);
    }
    // Only the MTA content worker calls UIA. Query the already authenticated
    // dialog subtree in one bounded cache request. Never read the desktop tree.
    Dialog directEvidence(HWND w,DWORD pid)const{
        using Microsoft::WRL::ComPtr;
        ComPtr<IUIAutomation2> api;
        if(FAILED(CoCreateInstance(__uuidof(CUIAutomation8),nullptr,CLSCTX_INPROC_SERVER,
                IID_PPV_ARGS(api.GetAddressOf()))) || !api ||
           FAILED(api->put_ConnectionTimeout(500)) || FAILED(api->put_TransactionTimeout(500)))
            return Dialog::unavailable;
        ComPtr<IUIAutomationElement> root;
        ComPtr<IUIAutomationCacheRequest> cache;
        ComPtr<IUIAutomationCondition> all;
        if(FAILED(api->ElementFromHandle(w,root.GetAddressOf())) || !root ||
           FAILED(api->CreateCacheRequest(cache.GetAddressOf())) || !cache ||
           FAILED(api->CreateTrueCondition(all.GetAddressOf())) || !all)return Dialog::unavailable;
        for(auto key:{UIA_ProcessIdPropertyId,UIA_ControlTypePropertyId,UIA_NamePropertyId,
                      UIA_IsEnabledPropertyId,UIA_IsOffscreenPropertyId})
            if(FAILED(cache->AddProperty(key)))return Dialog::unavailable;
        ComPtr<IUIAutomationElementArray> elements;
        int count=0;
        if(FAILED(root->FindAllBuildCache(TreeScope_Subtree,all.Get(),cache.Get(),elements.GetAddressOf())) ||
           !elements || FAILED(elements->get_Length(&count)) || count<1 || count>128)return Dialog::unavailable;
        shellfile::CopyEvidence evidence;
        const std::wstring leaf(tx.offer.name.begin(),tx.offer.name.end());
        for(int i=0;i<count;i++){
            ComPtr<IUIAutomationElement> element;
            CONTROLTYPEID type=0;
            int process=0;
            BOOL enabled=FALSE,hidden=TRUE;
            if(FAILED(elements->GetElement(i,element.GetAddressOf())) || !element ||
               FAILED(element->get_CachedProcessId(&process)) || DWORD(process)!=pid ||
               FAILED(element->get_CachedControlType(&type)) ||
               FAILED(element->get_CachedIsOffscreen(&hidden)) ||
               FAILED(element->get_CachedIsEnabled(&enabled)))return Dialog::unavailable;
            if(hidden)continue;
            if(type==UIA_ProgressBarControlTypeId){++evidence.bars;continue;}
            if(type==UIA_EditControlTypeId || type==UIA_ComboBoxControlTypeId ||
               type==UIA_RadioButtonControlTypeId || type==UIA_CheckBoxControlTypeId ||
               type==UIA_HyperlinkControlTypeId || type==UIA_ListControlTypeId)return Dialog::interactive;
            if(type!=UIA_WindowControlTypeId && type!=UIA_TextControlTypeId &&
               type!=UIA_ButtonControlTypeId)continue;
            BSTR raw=nullptr;
            HRESULT hr=element->get_CachedName(&raw);
            if(FAILED(hr) || SysStringLen(raw)>2048){SysFreeString(raw);return Dialog::unavailable;}
            const std::wstring_view label(raw?raw:L"",SysStringLen(raw));
            if(type==UIA_ButtonControlTypeId){
                if(enabled && (label==L"取消" || label==L"Cancel"))++evidence.cancels;
                else evidence.conflict=true;
            }else evidence.label(label,leaf,folderPath);
            SysFreeString(raw);
        }
        return evidence.result();
    }
    bool accept(HWND w,bool checkUI){

        if(!named(w,L"#32770"))return false;
        auto record=[&](Dialog result){tx.trace->dialog=result;return result==Dialog::matched || result==Dialog::directMatched;};
        DWORD pid=0,original=0,shell=0;
        GetWindowThreadProcessId(GetShellWindow(),&shell);
        const DWORD dialogThread=GetWindowThreadProcessId(w,&pid);
        if(!dialogThread || !thread || pid!=owners.foreground ||
           shell!=owners.desktop || !IsWindowVisible(w) || GetAncestor(w,GA_ROOT)!=w ||
           GetWindow(w,GW_OWNER)!=origin || GetAncestor(w,GA_ROOTOWNER)!=origin ||
           GetWindowThreadProcessId(origin,&original)!=thread || original!=owners.foreground ||
           !IsWindowVisible(origin) || IsIconic(origin) || !named(origin,L"CabinetWClass"))
            return record(Dialog::owner);
        const bool existed=baseline.contains(w);
        const bool replaced=bound && (bound!=w || boundThread!=dialogThread);
        const bool surveyed=baseline.surveyed;
        if(!surveyed || existed || replaced)return record(Dialog::stale);
        if(!checkUI && !bound)return record(Dialog::changed);
        if(tx.phase!=shellfile::Phase::verified || tx.revision!=GetClipboardSequenceNumber())
            return record(Dialog::changed);
        auto result=classify(w,pid);
        if(result==Dialog::directUI)
            result=checkUI?directEvidence(w,pid):Dialog::directMatched;
        if(result!=Dialog::matched && result!=Dialog::directMatched)return record(result);
        if(bound && boundKind!=result)return record(Dialog::changed);
        if(!shellfile::progressStillBound(tx.phase,tx.revision,GetClipboardSequenceNumber(),surveyed,existed,replaced) ||
           GetForegroundWindow()!=w || GetWindow(w,GW_OWNER)!=origin ||
           GetAncestor(w,GA_ROOTOWNER)!=origin || !IsWindowVisible(w) ||
           GetWindowThreadProcessId(w,&pid)!=dialogThread || pid!=owners.foreground ||
           GetWindowThreadProcessId(origin,&original)!=thread || original!=owners.foreground ||
           !IsWindowVisible(origin) || IsIconic(origin))return record(Dialog::changed);
        bound=w;boundThread=dialogThread;boundKind=result;
        return record(result);
    }
};
