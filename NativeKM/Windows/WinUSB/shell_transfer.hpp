#pragma once
#include "virtual_file.hpp"
#include "shell_gate.hpp"
#include <rpc.h>
#include <rpcasync.h>
#include <thread>
#include <mutex>

namespace km::shellfile {
struct Transfer : OfferGate {
    const w5::Offer offer;
    const DWORD before;
    const std::shared_ptr<Trace> trace=std::make_shared<Trace>();
    std::shared_ptr<w5::Stage> file;
    std::mutex filePosition;
    explicit Transfer(const w5::Offer &o,DWORD original=0):offer(o),before(original){(void)offer.body();}
    void verify(std::unique_ptr<w5::Stage> stage,DWORD seq){
        require(stage && seq && seq==revision && phase==Phase::receiving &&
                w5::regular(stage->h)==offer.size && FlushFileBuffers(stage->h),"shellStage");
        // Retain the exclusive handle. No filename, path or writable handle
        // for the private stage is handed to the destination application.
        file=std::move(stage);
        trace->step=Step::verified;
        require(change(Phase::receiving,Phase::verified),"shellRevoked");
    }
};

// All clones share the same verified handle. Serialize its file pointer and
// stream offsets, but never hold the lock when calling a destination stream.
class VerifiedStream final : public RuntimeClass<RuntimeClassFlags<ClassicCom>,
    Microsoft::WRL::ChainInterfaces<IStream,ISequentialStream>> {
    std::shared_ptr<Transfer> tx;
    uint64_t pos=0;
public:
    void attach(std::shared_ptr<Transfer> binding,uint64_t offset=0){tx=std::move(binding);pos=offset;}
    HRESULT STDMETHODCALLTYPE Read(void *dst,ULONG count,ULONG *got) override {
        if(got)*got=0;
        if(!dst && count)return STG_E_INVALIDPOINTER;
        if(tx->phase!=Phase::verified)return STG_E_REVERTED;
        std::lock_guard<std::mutex> lock(tx->filePosition);
        ULONG n=0;
        try{
            while(n<count && pos<tx->offer.size){
                if(tx->phase!=Phase::verified)return STG_E_REVERTED;
                size_t length=std::min<size_t>({size_t(count-n),capacity,size_t(tx->offer.size-pos)});
                auto chunk=w5::readAt(tx->file->h,pos,length);
                std::memcpy(static_cast<BYTE*>(dst)+n,chunk.data(),length);
                pos+=length;n+=ULONG(length);
                if(got)*got=n;
            }
        }catch(...){tx->trace->reject(Refusal::read);return STG_E_READFAULT;}
        if(n)tx->trace->step=Step::read;
        return n==count?S_OK:S_FALSE;
    }
    HRESULT STDMETHODCALLTYPE Seek(LARGE_INTEGER delta,DWORD origin,ULARGE_INTEGER *actual) override {
        if(tx->phase!=Phase::verified)return STG_E_REVERTED;
        std::lock_guard<std::mutex> lock(tx->filePosition);
        if(origin>STREAM_SEEK_END)return STG_E_INVALIDFUNCTION;
        uint64_t base=origin==STREAM_SEEK_SET?0:origin==STREAM_SEEK_CUR?pos:tx->offer.size;
        const auto newPosition=base+uint64_t(delta.QuadPart);
        if((delta.QuadPart<0 && newPosition>base) || (delta.QuadPart>=0 && newPosition<base))return STG_E_INVALIDFUNCTION;
        pos=newPosition;
        if(actual)actual->QuadPart=pos;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE Stat(STATSTG *st,DWORD) override {
        if(!st)return E_POINTER;
        *st={};st->type=STGTY_STREAM;st->cbSize.QuadPart=tx->offer.size;st->grfMode=STGM_READ;
        return tx->phase==Phase::verified?S_OK:STG_E_REVERTED;
    }
    HRESULT STDMETHODCALLTYPE Clone(IStream **out) override {
        if(!out)return E_POINTER;
        *out=nullptr;
        if(tx->phase!=Phase::verified)return STG_E_REVERTED;
        std::lock_guard<std::mutex> lock(tx->filePosition);
        auto other=Make<VerifiedStream>();
        if(!other)return E_OUTOFMEMORY;
        other->attach(tx,pos);*out=other.Detach();return S_OK;
    }
    HRESULT STDMETHODCALLTYPE CopyTo(IStream *to,ULARGE_INTEGER count,ULARGE_INTEGER *rd,ULARGE_INTEGER *wr) override {
        if(!to)return E_POINTER;
        if(rd)rd->QuadPart=0;
        if(wr)wr->QuadPart=0;
        BYTE buf[16384];
        while(count.QuadPart){
            ULONG n=0,wrote=0;
            auto hr=Read(buf,ULONG(std::min<uint64_t>(count.QuadPart,sizeof(buf))),&n);
            if(FAILED(hr))return hr;
            if(!n)return S_FALSE;
            if(rd)rd->QuadPart+=n;
            hr=to->Write(buf,n,&wrote);
            if(wr)wr->QuadPart+=wrote;
            if(FAILED(hr))return hr;
            if(n!=wrote)return STG_E_WRITEFAULT;
            count.QuadPart-=n;
        }
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE Write(const void*,ULONG,ULONG*) override {return STG_E_ACCESSDENIED;}
    HRESULT STDMETHODCALLTYPE SetSize(ULARGE_INTEGER) override {return STG_E_ACCESSDENIED;}
    HRESULT STDMETHODCALLTYPE Commit(DWORD) override {return STG_E_ACCESSDENIED;}
    HRESULT STDMETHODCALLTYPE Revert() override {return STG_E_INVALIDFUNCTION;}
    HRESULT STDMETHODCALLTYPE LockRegion(ULARGE_INTEGER,ULARGE_INTEGER,DWORD) override {return STG_E_INVALIDFUNCTION;}
    HRESULT STDMETHODCALLTYPE UnlockRegion(ULARGE_INTEGER,ULARGE_INTEGER,DWORD) override {return STG_E_INVALIDFUNCTION;}
};

// Keep the server apartment alive until after the STA releases its proxy.
// The STA publishes this proxy, not a second local IDataObject wrapper.
class MtaClipboard {
    CO_MTA_USAGE_COOKIE cookie=nullptr;
public:
    MtaClipboard(){require(SUCCEEDED(CoIncrementMTAUsage(&cookie)),"mtaKeep");}
    MtaClipboard(const MtaClipboard&)=delete;
    ~MtaClipboard(){CoDecrementMTAUsage(cookie);}
    ComPtr<IDataObject> proxy(const w5::Offer &offer,Provider provider,
                              std::function<void()> ended,std::shared_ptr<Trace> trace)const{
        IStream *packet=nullptr;
        std::thread create([&]{
            if(FAILED(CoInitializeEx(nullptr,COINIT_MULTITHREADED)))return;
            try{
                auto data=Make<FileObject>();
                require(data!=nullptr,"shellObject");
                data->prepare(offer,std::move(provider),std::move(ended),std::move(trace));
                if(FAILED(CoMarshalInterThreadInterfaceInStream(IID_IDataObject,
                        static_cast<IDataObject*>(data.Get()),&packet)))packet=nullptr;
            }catch(...){packet=nullptr;}
            CoUninitialize();
        });
        create.join();
        require(packet!=nullptr,"mtaMarshal");
        ComPtr<IDataObject> data;
        require(SUCCEEDED(CoGetInterfaceAndReleaseStream(packet,IID_PPV_ARGS(data.GetAddressOf()))) &&
                data!=nullptr,"mtaProxy");
        return data;
    }
};

inline DWORD explorerCaller(Trace &trace){
    RPC_CALL_ATTRIBUTES_V2_W info{};
    info.Version=2;info.Flags=RPC_QUERY_CLIENT_PID;
    const auto result=RpcServerInqCallAttributesW(nullptr,&info);
    if(result!=RPC_S_OK){
        trace.reject(result==RPC_S_NO_CALL_ACTIVE?Refusal::rpcInactive:Refusal::rpcUnavailable);
        return 0;
    }
    if(!info.ClientPID)trace.reject(Refusal::noCaller);
    return HandleToULong(info.ClientPID);
}
}
