#pragma once
#include "filelink.hpp"
#include "shell_gate.hpp"
#include <wrl/implements.h>
#include <shlwapi.h>
#include <functional>

namespace km::shellfile {
// The OLE object advertises exactly one virtual file. No filesystem paths are
// put on the clipboard. Only the content provider can supply a verified stream.
using Microsoft::WRL::ComPtr;
using Microsoft::WRL::Make;
using Microsoft::WRL::RuntimeClass;
using Microsoft::WRL::RuntimeClassFlags;
using Microsoft::WRL::ClassicCom;
using Provider=std::function<HRESULT(IStream**)>;
inline CLIPFORMAT format(const wchar_t *name){
    return static_cast<CLIPFORMAT>(clip::format(name));
}
inline FORMATETC field(CLIPFORMAT type,DWORD medium=TYMED_HGLOBAL,LONG index=-1){
    return FORMATETC{type,nullptr,DVASPECT_CONTENT,index,medium};
}
inline FILEGROUPDESCRIPTORW describe(const w5::Offer &o){
    require(w5::safe(o.name) && o.count(),"descriptorName");
    FILEGROUPDESCRIPTORW group{};
    group.cItems=1;
    auto &f=group.fgd[0];
    f.dwFlags=static_cast<DWORD>(FD_ATTRIBUTES|FD_FILESIZE|FD_UNICODE|FD_PROGRESSUI);
    f.dwFileAttributes=FILE_ATTRIBUTE_NORMAL;
    f.nFileSizeHigh=DWORD(o.size>>32);
    f.nFileSizeLow=DWORD(o.size);
    const auto leaf=w5::wideName(o.name);
    std::copy(leaf.begin(),leaf.end(),f.cFileName);
    return group;
}

class FileObject final : public RuntimeClass<RuntimeClassFlags<ClassicCom>,IDataObject,IDataObjectAsyncCapability> {
    FILEGROUPDESCRIPTORW descriptor{};
    Provider provide;
    std::shared_ptr<Trace> trace;
    std::function<void()> revoke;
    // Immutable metadata and callbacks after publication. Do not hold a lock
    // across GetData: EndOperation must be able to revoke an in-flight request.
    enum class State { sync, ready, active, ended };
    std::atomic<State> operation{State::ready};
    std::array<FORMATETC,6> fields{};
    template<class T> static HRESULT copyTo(const T &value,STGMEDIUM *out) noexcept {
        auto h=GlobalAlloc(GMEM_MOVEABLE|GMEM_ZEROINIT,sizeof(T));
        if(!h)return E_OUTOFMEMORY;
        auto p=GlobalLock(h);
        if(!p){GlobalFree(h);return E_OUTOFMEMORY;}
        std::memcpy(p,&value,sizeof(value));GlobalUnlock(h);
        out->tymed=TYMED_HGLOBAL;out->hGlobal=h;
        return S_OK;
    }
public:
    void prepare(const w5::Offer &offer,Provider callback,std::function<void()> onEnd={},std::shared_ptr<Trace> diagnostic={}){
        trace=std::move(diagnostic);
        descriptor=describe(offer);
        fields={field(format(CFSTR_FILEDESCRIPTORW)),field(format(CFSTR_FILECONTENTS),TYMED_ISTREAM,0),
            field(format(CFSTR_PREFERREDDROPEFFECT)),field(format(L"ExcludeClipboardContentFromMonitorProcessing")),
            field(format(L"CanIncludeInClipboardHistory")),field(format(L"CanUploadToCloudClipboard"))};
        provide=std::move(callback);revoke=std::move(onEnd);
    }
    void cancel(){
        if(operation.exchange(State::ended)!=State::ended && revoke)revoke();
    }
    HRESULT STDMETHODCALLTYPE QueryGetData(FORMATETC *f) override {
        if(!f)return E_POINTER;
        if(operation==State::ended)return STG_E_REVERTED;
        if(f->ptd)return DV_E_DVTARGETDEVICE;
        if(f->dwAspect!=DVASPECT_CONTENT)return DV_E_DVASPECT;
        for(const auto &spec:fields)if(spec.cfFormat==f->cfFormat){
            if(spec.lindex!=f->lindex)return DV_E_LINDEX;
            return (spec.tymed&f->tymed)?S_OK:DV_E_TYMED;
        }
        return DV_E_FORMATETC;
    }
    HRESULT STDMETHODCALLTYPE GetData(FORMATETC *f,STGMEDIUM *out) override {
        if(!out)return E_POINTER;
        *out={};
        HRESULT hr=QueryGetData(f);
        if(trace && f && f->cfFormat==fields[1].cfFormat){
            trace->step=Step::content;
            if(FAILED(hr))trace->reject(hr==DV_E_LINDEX?Refusal::index:hr==DV_E_TYMED?Refusal::medium:
                hr==STG_E_REVERTED?Refusal::cancelled:Refusal::format);
        }
        if(FAILED(hr))return hr;
        if(f->cfFormat==fields[0].cfFormat)return copyTo(descriptor,out);
        if(f->cfFormat!=fields[1].cfFormat)
            return copyTo(DWORD(f->cfFormat==fields[2].cfFormat?DROPEFFECT_COPY:0),out);
        // Enumeration, metadata inspection and speculative reads must not pull
        // a file. A target's StartOperation is necessary but not authorization.
        if(operation!=State::active || !provide){
            if(trace)trace->reject(Refusal::beforeStart);
            return E_ACCESSDENIED;
        }
        try{
            ComPtr<IStream> stream;
            auto callback=provide;
            hr=callback(stream.GetAddressOf());
            if(hr!=S_OK){
                if(trace)trace->reject(Refusal::stream);
                return hr;
            }
            if(!stream || operation!=State::active)return STG_E_REVERTED;
            if(trace)trace->step=Step::stream;
            out->tymed=TYMED_ISTREAM;out->pstm=stream.Detach();
            return S_OK;
        }catch(...){if(trace)trace->reject(Refusal::stream);return STG_E_READFAULT;}
    }
    HRESULT STDMETHODCALLTYPE EnumFormatEtc(DWORD direction,IEnumFORMATETC **out) override {
        if(!out)return E_POINTER;
        *out=nullptr;
        if(operation==State::ended)return STG_E_REVERTED;
        if(direction!=DATADIR_GET)return E_NOTIMPL;
        return SHCreateStdEnumFmtEtc(UINT(fields.size()),fields.data(),out);
    }
    HRESULT STDMETHODCALLTYPE GetDataHere(FORMATETC*,STGMEDIUM*) override {return E_NOTIMPL;}
    HRESULT STDMETHODCALLTYPE GetCanonicalFormatEtc(FORMATETC*,FORMATETC *out) override {
        if(!out)return E_POINTER;
        out->ptd=nullptr;return E_NOTIMPL;
    }
    HRESULT STDMETHODCALLTYPE SetData(FORMATETC*,STGMEDIUM*,BOOL) override {return E_NOTIMPL;}
    HRESULT STDMETHODCALLTYPE DAdvise(FORMATETC*,DWORD,IAdviseSink*,DWORD*) override {return OLE_E_ADVISENOTSUPPORTED;}
    HRESULT STDMETHODCALLTYPE DUnadvise(DWORD) override {return OLE_E_ADVISENOTSUPPORTED;}
    HRESULT STDMETHODCALLTYPE EnumDAdvise(IEnumSTATDATA**) override {return OLE_E_ADVISENOTSUPPORTED;}
    HRESULT STDMETHODCALLTYPE SetAsyncMode(BOOL enabled) override {
        auto expected=operation.load();
        while(expected==State::sync || expected==State::ready){
            if(operation.compare_exchange_weak(expected,enabled?State::ready:State::sync))return S_OK;
        }
        return E_UNEXPECTED;
    }
    HRESULT STDMETHODCALLTYPE GetAsyncMode(BOOL *out) override {
        if(!out)return E_POINTER;
        *out=operation!=State::sync;return S_OK;
    }
    HRESULT STDMETHODCALLTYPE StartOperation(IBindCtx*) override {
        auto expected=State::ready;
        if(!operation.compare_exchange_strong(expected,State::active))return E_UNEXPECTED;
        if(trace)trace->step=Step::started;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE InOperation(BOOL *out) override {
        if(!out)return E_POINTER;
        *out=operation==State::active;return S_OK;
    }
    HRESULT STDMETHODCALLTYPE EndOperation(HRESULT,IBindCtx*,DWORD) override {
        auto expected=State::active;
        if(!operation.compare_exchange_strong(expected,State::ended))return E_UNEXPECTED;
        if(trace && trace->step==Step::started)trace->step=Step::skipped;
        if(revoke)revoke();
        return S_OK;
    }
};
}
