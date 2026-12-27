// OLE stays on its STA. The content callback runs on an MTA RPC worker.
// Resolve shell paths on a fresh STA after authenticating the RPC caller.
class ShellClipboard {
    using Transfer=shellfile::Transfer;
    using Phase=shellfile::Phase;
    using Step=shellfile::Step;
    using Refusal=shellfile::Refusal;
    std::shared_ptr<Transfer> slot;
    std::atomic<bool> closing{false};
    std::thread worker;

    static std::wstring targetPath(HWND front,PasteProgress *progress=nullptr){
        std::packaged_task<std::wstring()> resolve([front,progress]{return ExplorerPaste::path(front,progress);});
        auto path=resolve.get_future();
        std::thread sta(std::move(resolve));
        sta.join();
        return path.get();
    }
    static HRESULT provide(const std::shared_ptr<Transfer> &tx,const DialogBaseline &baseline,IStream **out){
        auto &trace=*tx->trace;
        auto reject=[&](Refusal reason){trace.reject(reason);return E_ACCESSDENIED;};
        const auto caller=shellfile::explorerCaller(trace);
        if(!caller)return E_ACCESSDENIED;
        if(!w3::consoleReady() || quitting)return reject(Refusal::console);
        if(tx->phase!=Phase::offered)return reject(Refusal::phase);
        if(GetClipboardSequenceNumber()!=tx->revision)return reject(Refusal::changed);
        shellfile::ExplorerOwners owners{};
        HWND front=ExplorerPaste::front(&owners,&trace);
        if(!front)return E_ACCESSDENIED;
        if(!owners.accepts(caller))return reject(Refusal::caller);
        std::unique_ptr<PasteFolder> destination;
        try{
            destination=std::make_unique<PasteFolder>(targetPath(front));
            (void)destination->target(tx->offer);
        }catch(const Failure &){return reject(Refusal::directory);}
        auto sameOwner=[&](PasteProgress *progress){
            shellfile::ExplorerOwners current{};
            return ExplorerPaste::front(&current,&trace,progress)==front &&
                   current.desktop==owners.desktop && current.foreground==owners.foreground;
        };
        PasteProgress progress(front,owners,*tx,baseline,destination->path);
        if(!sameOwner(nullptr))return reject(Refusal::moved);
        const auto rev=GetClipboardSequenceNumber();
        if(rev!=tx->revision)return reject(Refusal::changed);
        if(!tx->request(rev,caller,owners.desktop,true,owners.foreground))return reject(Refusal::phase);
        auto prior=Step::content;
        trace.step.compare_exchange_strong(prior,Step::requested);
        // EndOperation can cancel concurrently on a different RPC worker.
        while(tx->phase==Phase::requested || tx->phase==Phase::receiving){
            if(quitting || GetClipboardSequenceNumber()!=tx->revision || !w3::consoleReady()){
                trace.reject(GetClipboardSequenceNumber()!=tx->revision?Refusal::changed:Refusal::console);
                tx->cancel();return STG_E_REVERTED;
            }
            Sleep(15);
        }
        if(tx->phase!=Phase::verified)return reject(Refusal::cancelled);
        if(quitting || !w3::consoleReady())return reject(Refusal::console);
        if(GetClipboardSequenceNumber()!=tx->revision)return reject(Refusal::changed);
        if(!sameOwner(&progress))return reject(Refusal::moved);
        try{
            destination->check();
            if(targetPath(front,&progress)!=destination->path)return reject(Refusal::moved);
        }catch(const Failure &){return reject(Refusal::directory);}
        if(!sameOwner(&progress))return reject(Refusal::moved);
        if(tx->phase!=Phase::verified)return reject(Refusal::cancelled);
        if(GetClipboardSequenceNumber()!=tx->revision)return reject(Refusal::changed);
        if(!w3::consoleReady() || quitting)return reject(Refusal::console);
        auto stream=shellfile::Make<shellfile::VerifiedStream>();
        if(!stream)return E_OUTOFMEMORY;
        stream->attach(tx);*out=stream.Detach();
        return S_OK;
    }
    void serve(const std::shared_ptr<Transfer> &tx){
        const DWORD before=tx->before;
        shellfile::MtaClipboard apartment;
        auto baseline=std::make_shared<const DialogBaseline>();
        auto obj=apartment.proxy(tx->offer,[tx,baseline](IStream **out){
            return provide(tx,*baseline,out);
        },[tx]{tx->cancel();},tx->trace);
        if(!w3::consoleReady() || quitting || closing){tx->trace->reject(Refusal::console);return;}
        if(tx->phase!=Phase::publishing)return;
        if(GetClipboardSequenceNumber()!=before){tx->trace->reject(Refusal::changed);return;}
        if(OleSetClipboard(obj.Get())!=S_OK){tx->trace->reject(Refusal::publish);return;}
        struct Release {
            IDataObject *object;
            Transfer *transfer;
            ~Release(){
                transfer->cancel();
                if(OleIsCurrentClipboard(object)==S_OK)OleSetClipboard(nullptr);
            }
        } release{obj.Get(),tx.get()};
        const DWORD mine=GetClipboardSequenceNumber();
        if(OleIsCurrentClipboard(obj.Get())!=S_OK || mine!=GetClipboardSequenceNumber() ||
           !tx->publish(mine)){tx->trace->reject(Refusal::changed);return;}
        tx->trace->step=Step::published;
        while(!closing && !quitting && tx->phase!=Phase::cancelled && std::atomic_load(&slot)==tx){
            MsgWaitForMultipleObjectsEx(0,nullptr,15,QS_ALLINPUT,MWMO_INPUTAVAILABLE);
            MSG msg{};
            for(int i=0;i<32 && PeekMessageW(&msg,nullptr,0,0,PM_REMOVE);i++){
                TranslateMessage(&msg);DispatchMessageW(&msg);
            }
            if(tx->phase==Phase::verified && GetClipboardSequenceNumber()!=tx->revision)break;
        }
    }
    void loop(){
        const bool initialized=SUCCEEDED(OleInitialize(nullptr));
        while(!closing && !quitting){
            auto tx=std::atomic_load(&slot);
            if(tx && tx->phase==Phase::publishing){
                try{
                    if(initialized)serve(tx);
                    else tx->trace->reject(Refusal::init);
                }catch(...){tx->trace->reject(Refusal::publish);}
                tx->cancel();
                auto current=tx;
                std::atomic_compare_exchange_strong(&slot,&current,std::shared_ptr<Transfer>{});
            }else Sleep(10);
        }
        if(initialized)OleUninitialize();
    }
public:
    void reset(){
        auto old=std::atomic_exchange(&slot,std::shared_ptr<Transfer>{});
        if(old)old->cancel();
    }
    ~ShellClipboard(){closing=true;reset();if(worker.joinable())worker.join();}
    void offer(const w5::Offer &o,DWORD revision){
        reset();
        auto tx=std::make_shared<Transfer>(o,revision);
        std::atomic_store(&lastShellTrace,tx->trace);
        if(!worker.joinable())worker=std::thread([this]{loop();});
        std::atomic_store(&slot,tx);
    }
    std::shared_ptr<Transfer> current()const{return std::atomic_load(&slot);}
};
