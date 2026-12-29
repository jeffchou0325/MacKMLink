#pragma once
#include "shell_transfer.hpp"
namespace km::shellfile {
// Own hidden Win32 controls on the offline desktop only. No activation,
// no live Explorer, clipboard, window captions or external process handles.
inline void progressTests(){
    using Probe=w6::PasteProgress;
    INITCOMMONCONTROLSEX init{sizeof(init),ICC_PROGRESS_CLASS};
    require(InitCommonControlsEx(&init)!=FALSE,"progressInit");
    const auto instance=GetModuleHandleW(nullptr);
    const w6::DialogBaseline atOffer;
    HWND dialog=CreateWindowExW(0,L"#32770",L"",WS_POPUP,0,0,200,80,nullptr,nullptr,instance,nullptr);
    require(dialog && !IsWindowVisible(dialog),"progressHidden");
    struct CloseDialog { HWND w;~CloseDialog(){DestroyWindow(w);} } closeDialog{dialog};
    // Replay the observed sequence: the dialog is already hidden at GetData.
    const w6::DialogBaseline atGetData;
    require(atOffer.surveyed && atGetData.surveyed && !atOffer.contains(dialog) &&
            atGetData.contains(dialog) && !IsWindowVisible(dialog),"earlySnapshot");
    const auto pid=GetCurrentProcessId();
    auto child=[&](const wchar_t *cls,int id){
        auto control=CreateWindowExW(0,cls,L"",WS_VISIBLE|WS_CHILD,0,0,90,20,dialog,
            reinterpret_cast<HMENU>(INT_PTR(id)),instance,nullptr);
        require(control!=nullptr,"progressChild");
        return control;
    };
    require(Probe::classify(dialog,pid)==Dialog::noBar,"dialogClassAlone");
    child(PROGRESS_CLASSW,101);
    require(Probe::classify(dialog,pid)==Dialog::noCancel,"progressMissingCancel");
    child(L"Button",IDCANCEL);
    require(Probe::classify(dialog,pid)==Dialog::matched && !IsWindowVisible(dialog),"progressShape");
    require(Probe::classify(dialog,pid+1)!=Dialog::matched,"progressForeign");
    auto question=child(L"Button",IDYES);
    require(Probe::classify(dialog,pid)==Dialog::interactive,"progressQuestion");
    DestroyWindow(question);
    child(L"Edit",103);
    require(Probe::classify(dialog,pid)==Dialog::interactive,"progressInput");
    require(progressStillBound(Phase::verified,7,7,true,false,false) &&
           !progressStillBound(Phase::verified,7,8,true,false,false) &&
           !progressStillBound(Phase::verified,7,7,true,true,false) &&
           !progressStillBound(Phase::verified,7,7,true,false,true) &&
           !progressStillBound(Phase::cancelled,7,7,true,false,false),"progressLease");
    for(auto wrong:{L"Copying to C:\\Target\\Child",L"Copying to C:\\Target 2",
                    L"Copying Old Offer.bin",L"Copying from C:\\Target to D:\\Other"}){
        CopyEvidence similar;
        similar.bars=similar.cancels=1;
        similar.label(wrong,L"Offer.bin",L"C:\\Target");
        require(similar.result()==Dialog::noItem,"directPartialName");
    }
    CopyEvidence exact;
    exact.bars=exact.cancels=1;
    exact.label(L"正在複製到 C:\\Target",L"Offer.bin",L"C:\\Target");
    require(exact.result()==Dialog::directMatched,"directExactTarget");
    CopyEvidence copy;
    copy.bars=1;copy.cancels=1;
    copy.label(L"正在複製 1 個項目",L"Offer.bin",L"C:\\Target");
    require(copy.result()==Dialog::noItem,"directItemMissing");
    copy.label(L"Offer.bin.old",L"Offer.bin",L"C:\\Target");
    require(copy.result()==Dialog::noItem,"directWrongItem");
    copy.label(L"Offer.bin",L"Offer.bin",L"C:\\Target");
    require(copy.result()==Dialog::directMatched &&
            progressStillBound(Phase::verified,12,12,atOffer.surveyed,atOffer.contains(dialog),false) &&
            !progressStillBound(Phase::verified,12,12,atGetData.surveyed,atGetData.contains(dialog),false),
            "directCopyWindow");
    copy.label(L"取代",L"Offer.bin",L"C:\\Target");
    require(copy.result()==Dialog::interactive,"directPrompt");
    puts("PASS early dialog baseline, DirectUI evidence and overwrite refusal");
    puts("PASS hidden dialog progress, cancel, foreign process, prompt and stale refusal");
}

inline void transferTests(){
    const w5::Offer offer{"Offer+1.bin",capacity+17};
    auto hot=std::make_shared<Transfer>(offer);
    require(hot->publish(71) && hot->hotkey() && !hot->request(71,1,1,true),"hotkeyWon");
    auto skip=std::make_shared<Transfer>(offer);
    auto object=Make<FileObject>();
    require(object!=nullptr,"shellAlloc");
    auto trace=std::make_shared<Trace>();
    unsigned pulls=0;
    object->prepare(offer,[&](IStream **){++pulls;return E_FAIL;},[skip]{skip->cancel();},trace);
    require(skip->publish(71) && object->StartOperation(nullptr)==S_OK &&
            object->EndOperation(S_OK,nullptr,DROPEFFECT_NONE)==S_OK &&
            trace->step==Step::skipped && trace->first==Refusal::none && skip->phase==Phase::cancelled && !pulls && !skip->claim(71),"shellSkip");
    auto separate=std::make_shared<Transfer>(offer);
    require(ExplorerOwners::validWindow(82,71,false,true,true) &&
            !ExplorerOwners::validWindow(82,71,false,true,false) &&
            !ExplorerOwners::validWindow(82,71,true,false,true) && separate->publish(12) &&
            !separate->request(12,83,71,true,82) && separate->request(12,82,71,true,82) &&
            separate->claim(12) && !separate->hotkey(),"shellSeparate");
    require(!w6::ExplorerPaste::separateExplorer(GetCurrentProcessId(),GetCurrentProcessId()),"rejectSelf");
    auto tx=std::make_shared<Transfer>(offer);
    require(tx->publish(72) && !tx->request(71,1,1,true) && !tx->request(72,1,2,true) &&
            !tx->request(72,0,0,true) && !tx->request(72,1,1,false) &&
            tx->request(72,1,1,true) && !tx->hotkey() && !tx->claim(73) &&
            tx->claim(72) && !tx->claim(72),"shellClaim");
    auto stream=Make<VerifiedStream>();
    require(stream!=nullptr,"shellStream");
    stream->attach(tx);
    Bytes expected(size_t(offer.size));
    for(size_t i=0;i<expected.size();++i)expected[i]=uint8_t(i*31+73);
    Bytes actual(expected.size()+1);
    ULONG n=1;
    require(stream->Read(actual.data(),1,&n)==STG_E_REVERTED && n==0,"shellUnverified");
    auto partial=std::make_unique<w5::Stage>();
    auto path=partial->root;
    partial->append({1});
    bool refused=false;
    try{tx->verify(std::move(partial),72);}catch(const Failure &){refused=true;}
    require(refused && GetFileAttributesW(path.c_str())==INVALID_FILE_ATTRIBUTES,"shellPartialCleanup");
    auto stage=std::make_unique<w5::Stage>();
    path=stage->root;
    stage->append(expected);
    tx->verify(std::move(stage),72);
    require(stream->Read(actual.data(),ULONG(actual.size()),&n)==S_FALSE && n==expected.size() &&
            std::equal(expected.begin(),expected.end(),actual.begin()),"shellStreamRead");
    LARGE_INTEGER delta{};delta.QuadPart=-17;
    ComPtr<IStream> clone;
    STATSTG info{};
    require(stream->Stat(&info,STATFLAG_DEFAULT)==S_OK && info.cbSize.QuadPart==offer.size &&
            !info.pwcsName && stream->Write(nullptr,0,nullptr)==STG_E_ACCESSDENIED &&
            stream->Seek(delta,STREAM_SEEK_END,nullptr)==S_OK &&
            stream->Clone(clone.GetAddressOf())==S_OK &&
            clone->Read(actual.data(),17,&n)==S_OK && n==17 &&
            std::equal(expected.end()-17,expected.end(),actual.begin()),"shellClone");
    tx->cancel();
    require(stream->Read(actual.data(),1,&n)==STG_E_REVERTED && !tx->claim(72),"shellAfterCancel");
    clone.Reset();stream.Reset();tx.reset();
    require(GetFileAttributesW(path.c_str())==INVALID_FILE_ATTRIBUTES,"shellStageCleanup");
    puts("PASS resident shell owner, focus, revision, skip, arbitration, verified stream and cleanup");
}

// Session 0 only exercises COM objects directly. Do not take the clipboard.
inline void tests(){
    require(SUCCEEDED(OleInitialize(nullptr)),"virtualOLE");
    struct Uninit {~Uninit(){OleUninitialize();}} uninit;
    progressTests();
    transferTests();
    require(!wcscmp(describe({"中文.txt",1}).fgd[0].cFileName,L"中文.txt"),"virtualHan");
    auto large=describe({"Large+1.bin",0x100000013ULL});
    require(large.cItems==1 && large.fgd[0].nFileSizeHigh==1 && large.fgd[0].nFileSizeLow==19,"virtualSize");
    bool refused=false;
    try{describe({"..\\outside",1});}catch(const Failure &){refused=true;}
    require(refused,"virtualTraversal");

    w5::Offer offer{"Test+1.bin",4};
    const Bytes bytes{0,42,128,255};
    w5::Stage stage;
    unsigned calls=0;
    bool verified=false;
    auto object=Make<FileObject>();
    require(object!=nullptr,"virtualAlloc");
    auto diagnostics=std::make_shared<Trace>();
    object->prepare(offer,[&](IStream **out)->HRESULT{
        ++calls;
        if(!verified)return E_ACCESSDENIED;
        return SHCreateStreamOnFileEx(stage.path.c_str(),STGM_READ|STGM_SHARE_DENY_WRITE,
                                      FILE_ATTRIBUTE_NORMAL,FALSE,nullptr,out);
    },{},diagnostics);
    ComPtr<IDataObject> data;
    ComPtr<IDataObjectAsyncCapability> op;
    require(SUCCEEDED(object.As(&data)) && SUCCEEDED(data.As(&op)),"virtualInterfaces");
    ComPtr<IEnumFORMATETC> enumerator;
    require(data->EnumFormatEtc(DATADIR_GET,enumerator.GetAddressOf())==S_OK,"virtualEnum");
    FORMATETC f{};STGMEDIUM m{};
    unsigned seen=0;
    while(enumerator->Next(1,&f,nullptr)==S_OK){
        require(f.cfFormat!=CF_HDROP && data->QueryGetData(&f)==S_OK,"virtualAdvertised");
        if(f.tymed==TYMED_HGLOBAL){
            require(data->GetData(&f,&m)==S_OK && m.tymed==TYMED_HGLOBAL,"virtualRead");
            auto raw=GlobalLock(m.hGlobal);
            require(raw!=nullptr,"virtualLock");
            if(f.cfFormat==format(CFSTR_FILEDESCRIPTORW)){
                auto group=static_cast<FILEGROUPDESCRIPTORW*>(raw);
                require(group->cItems==1 && !wcscmp(group->fgd[0].cFileName,L"Test+1.bin") &&
                        group->fgd[0].nFileSizeLow==4,"virtualDescriptor");
            }else require(*static_cast<DWORD*>(raw)==(f.cfFormat==format(CFSTR_PREFERREDDROPEFFECT)?DWORD(DROPEFFECT_COPY):0u),"virtualPrivacy");
            GlobalUnlock(m.hGlobal);ReleaseStgMedium(&m);
        }
        ++seen;
    }
    auto content=field(format(CFSTR_FILECONTENTS),TYMED_ISTREAM,0);
    require(seen==6 && data->GetData(&content,&m)==E_ACCESSDENIED && !calls,"virtualEarly");
    require(diagnostics->step==Step::content && diagnostics->first==Refusal::beforeStart,"shellEarlyReason");
    require(op->StartOperation(nullptr)==S_OK && op->StartOperation(nullptr)==E_UNEXPECTED,"virtualStart");
    auto bad=content;
    bad.lindex=1;
    require(data->GetData(&bad,&m)==DV_E_LINDEX,"virtualIndex");
    bad=content;bad.tymed=TYMED_HGLOBAL;
    require(data->GetData(&bad,&m)==DV_E_TYMED && !calls,"virtualMedium");
    require(data->GetData(&content,&m)==E_ACCESSDENIED && !m.tymed && calls==1,"virtualAuthorization");
    stage.append(bytes);stage.finish(offer);
    verified=w5::readAt(stage.h,0,bytes.size())==bytes;
    require(data->GetData(&content,&m)==S_OK && m.tymed==TYMED_ISTREAM && calls==2,"virtualStream");
    Bytes actual(4);ULONG n=0;
    require(m.pstm->Read(actual.data(),4,&n)==S_OK && n==4 && actual==bytes,"virtualBytes");
    ReleaseStgMedium(&m);
    require(op->EndOperation(S_OK,nullptr,DROPEFFECT_COPY)==S_OK &&
        data->GetData(&content,&m)==STG_E_REVERTED && calls==2,"virtualReplay");
    auto cancelled=Make<FileObject>();
    require(cancelled!=nullptr,"virtualCancelAlloc");
    cancelled->prepare(offer,[&](IStream **)->HRESULT{++calls;return E_FAIL;});
    require(cancelled->StartOperation(nullptr)==S_OK &&
            cancelled->EndOperation(E_ABORT,nullptr,DROPEFFECT_NONE)==S_OK &&
            cancelled->GetData(&content,&m)==STG_E_REVERTED && calls==2,"virtualCancelled");
    require(diagnostics->step==Step::content && diagnostics->first==Refusal::beforeStart,
            "shellFirstRefusal");
    require(Trace{}.first==Refusal::none,"shellFreshTrace");
    puts("PASS separate Explorer policy, skip and first native rejection");
    puts("PASS shell virtual file metadata, privacy, async gate, verified stream and replay refusal");
}
}
