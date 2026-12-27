// Session-0 only. The client accepts a standard COM packet solely from a
// private child it launches itself. No clipboard, USB, files or network setup.
#include "caps.hpp"
#include "cliplink.hpp"
#include "filelink.hpp"
#include "login.hpp"
#include "resident.hpp"

using namespace km;
using namespace km::shellfile;
namespace {
constexpr DWORD maxMarshaledBytes=16384;
struct Apartment {
    Apartment(){require(SUCCEEDED(OleInitialize(nullptr)),"ole");}
    ~Apartment(){OleUninitialize();}
};
struct Result {
    std::atomic<DWORD> caller{0};
    std::atomic<bool> done{false};
    Trace trace;
};
int server(bool mta,HANDLE pipe,DWORD expected){
    Apartment apartment;
    MtaClipboard keep;
    auto result=std::make_shared<Result>();
    auto provide=[result,expected](IStream **out)->HRESULT{
        auto pid=explorerCaller(result->trace);
        result->caller=pid;
        if(!pid || pid!=expected)return E_ACCESSDENIED;
        const BYTE fixture[]={1,17,255,0};
        *out=SHCreateMemStream(fixture,4);
        return *out?S_OK:E_OUTOFMEMORY;
    };
    auto ended=[result]{result->done=true;};
    const w5::Offer offer{"Fixture.bin",4};
    ComPtr<IDataObject> data;
    if(mta)data=keep.proxy(offer,provide,ended,nullptr);
    else{
        auto local=Make<FileObject>();
        require(local!=nullptr,"local");
        local->prepare(offer,provide,ended);
        data=local;
    }
    ComPtr<IStream> stream;
    require(SUCCEEDED(CreateStreamOnHGlobal(nullptr,TRUE,stream.GetAddressOf())),"memory");
    require(SUCCEEDED(CoMarshalInterface(stream.Get(),IID_IDataObject,data.Get(),MSHCTX_LOCAL,
                          nullptr,MSHLFLAGS_NORMAL)),"marshal");
    STATSTG info{};
    require(SUCCEEDED(stream->Stat(&info,STATFLAG_NONAME)) && info.cbSize.QuadPart &&
            info.cbSize.QuadPart<=maxMarshaledBytes,"packetSize");
    DWORD size=info.cbSize.LowPart,n=0;
    Bytes bytes(size);
    require(SUCCEEDED(stream->Seek({},STREAM_SEEK_SET,nullptr)) &&
            stream->Read(bytes.data(),size,&n)==S_OK && n==size,"read");
    require(WriteFile(pipe,&size,sizeof(size),&n,nullptr) && n==sizeof(size) &&
            WriteFile(pipe,bytes.data(),size,&n,nullptr) && n==size,"pipe");
    auto until=GetTickCount64()+15000;
    while(!result->done && GetTickCount64()<until){
        MsgWaitForMultipleObjectsEx(0,nullptr,10,QS_ALLINPUT,MWMO_INPUTAVAILABLE);
        MSG msg{};
        while(PeekMessageW(&msg,nullptr,0,0,PM_REMOVE)){
            TranslateMessage(&msg);DispatchMessageW(&msg);
        }
    }
    require(result->done,"end");
    if(result->trace.first==Refusal::rpcInactive)return 11;
    if(!result->caller)return 12;
    return result->caller==expected?0:13;
}
void readExact(HANDLE input,void *buffer,DWORD size){
    DWORD n=0;
    require(ReadFile(input,buffer,size,&n,nullptr) && n==size,"readPipe");
}
void trial(bool mta,bool mismatch){
    SECURITY_ATTRIBUTES security{sizeof(SECURITY_ATTRIBUTES),nullptr,TRUE};
    HANDLE r=nullptr,w=nullptr;
    require(CreatePipe(&r,&w,&security,maxMarshaledBytes+64)!=FALSE,"makePipe");
    Handle input(r),output(w);
    require(SetHandleInformation(r,HANDLE_FLAG_INHERIT,0)!=FALSE,"inherit");
    wchar_t path[MAX_PATH]{},command[128]{};
    const DWORD len=GetModuleFileNameW(nullptr,path,MAX_PATH);
    require(len && len<MAX_PATH,"image");
    swprintf_s(command,L"ShellCallerTests.exe %s %llu %lu",mta?L"mta":L"sta",
        reinterpret_cast<ULONG_PTR>(w),mismatch?GetCurrentProcessId()+1:GetCurrentProcessId());
    STARTUPINFOEXW start{};
    start.StartupInfo.cb=sizeof(start);
    SIZE_T space=0;
    InitializeProcThreadAttributeList(nullptr,1,0,&space);
    Bytes storage(space);
    start.lpAttributeList=reinterpret_cast<LPPROC_THREAD_ATTRIBUTE_LIST>(storage.data());
    require(InitializeProcThreadAttributeList(start.lpAttributeList,1,0,&space)!=FALSE,"initList");
    struct FreeList {LPPROC_THREAD_ATTRIBUTE_LIST list;~FreeList(){DeleteProcThreadAttributeList(list);}} cleanup{start.lpAttributeList};
    require(UpdateProcThreadAttribute(start.lpAttributeList,0,PROC_THREAD_ATTRIBUTE_HANDLE_LIST,
            &w,sizeof(w),nullptr,nullptr)!=FALSE,"privatePipe");
    PROCESS_INFORMATION child{};
    require(CreateProcessW(path,command,nullptr,nullptr,TRUE,EXTENDED_STARTUPINFO_PRESENT|CREATE_NO_WINDOW,
                          nullptr,nullptr,&start.StartupInfo,&child)!=FALSE,"spawn");
    Handle process(child.hProcess),thread(child.hThread);
    CloseHandle(output.h);output.h=nullptr;
    DWORD size=0;
    readExact(r,&size,sizeof(size));
    require(size && size<=maxMarshaledBytes,"size");
    Bytes bytes(size);
    readExact(r,bytes.data(),size);
    ComPtr<IStream> stream;
    stream.Attach(SHCreateMemStream(bytes.data(),size));
    ComPtr<IDataObject> data;
    require(stream && SUCCEEDED(CoUnmarshalInterface(stream.Get(),IID_PPV_ARGS(data.GetAddressOf()))),"unmarshal");
    ComPtr<IDataObjectAsyncCapability> op;
    require(SUCCEEDED(data.As(&op)) && op->StartOperation(nullptr)==S_OK,"start");
    FORMATETC f=field(shellfile::format(CFSTR_FILECONTENTS),TYMED_ISTREAM,0);
    STGMEDIUM medium{};
    auto hr=data->GetData(&f,&medium);
    bool ok=false;
    if(hr==S_OK){
        BYTE buf[4]{};ULONG got=0;
        ok=medium.tymed==TYMED_ISTREAM && medium.pstm &&
            medium.pstm->Read(buf,4,&got)==S_OK && got==4 && buf[0]==1 && buf[1]==17 && buf[2]==255 && !buf[3];
        ReleaseStgMedium(&medium);
    }
    op->EndOperation(hr,nullptr,ok?DROPEFFECT_COPY:DROPEFFECT_NONE);
    op.Reset();data.Reset();
    DWORD status=0;
    require(WaitForSingleObject(process.h,18000)==WAIT_OBJECT_0 &&
            GetExitCodeProcess(process.h,&status),"wait");
    printf("COM %s mismatch=%d caller=%lu data=%08lx verified=%d\n",mta?"MTA":"STA",
           int(mismatch),status,static_cast<unsigned long>(hr),int(ok));
    if(mismatch)require(status==13 && hr==E_ACCESSDENIED && !ok,"wrongClient");
    else if(mta)require(!status && ok,"mtaCaller");
    else require((status==11 && hr==E_ACCESSDENIED) || (!status && ok),"staControl");
}
}
int wmain(int argc,wchar_t **argv){
    try{
        DWORD session=0;
        require(ProcessIdToSessionId(GetCurrentProcessId(),&session) && session==0,"session");
        if(argc==4 && (!wcscmp(argv[1],L"sta") || !wcscmp(argv[1],L"mta"))){
            auto pipe=reinterpret_cast<HANDLE>(_wcstoui64(argv[2],nullptr,10));
            require(GetFileType(pipe)==FILE_TYPE_PIPE,"handle");
            return server(!wcscmp(argv[1],L"mta"),pipe,wcstoul(argv[3],nullptr,10));
        }
        require(argc==1,"args");
        Apartment apartment;
        trial(false,false);trial(true,false);trial(true,true);
        puts("PASS COM cross-process caller identity and mismatch refusal");
        return 0;
    }catch(const Failure &e){printf("FAIL COM %s\n",e.where);return 1;}
}
