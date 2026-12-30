#pragma once
#include "usb.hpp"
#include "wire.hpp"
namespace km {
// All I/O scoped to one exclusive WinUSB handle. A failed transfer ends the session.
template<class Reader>
unsigned collectFrame(Bytes &data,Reader read){
    require(data.size()==frameSize+32,"fileBuffer");
    size_t pos=0;
    for(unsigned pieces=1;pieces<=8;pieces++){
        Bytes tail;
        tail.resize(frameSize+1024-pos);
        auto got=read(tail,pos==0);
        require(got && got<=data.size()-pos && (got%512==0 || got%512==32 || got%512==511),"filePiece");
        std::copy_n(tail.begin(),got,data.begin()+pos);
        pos+=got;
        if(got%512!=0){
            data.resize(pos);
            return pieces;
        }
    }
    throw Failure{"filePieces",0};
}

class Session {
    Target target;
    Handle file;
    struct Interface {
        WINUSB_INTERFACE_HANDLE h=nullptr;
        ~Interface(){if(h) WinUsb_Free(h);}
    } usb;
    bool failed=false;
    bool (*bulkReady)()=nullptr;
    bool trace;
    ULONGLONG completedAt=0;
    static HANDLE acquire(const Target &t){
        require(!vendorActive() && locate()==t,"busyOrChanged");
        return CreateFileW(t.path.c_str(),GENERIC_READ|GENERIC_WRITE,0,nullptr,
                           OPEN_EXISTING,FILE_FLAG_OVERLAPPED,nullptr);
    }
public:
    void guardBulk(bool (*check)()){require(check && !bulkReady,"bulkGuard");bulkReady=check;}
    ULONGLONG completion()const{return completedAt;}
    explicit Session(const Target &t,bool verbose=true):target(t),file(acquire(t)),trace(verbose){
        systemCheck(file.h!=INVALID_HANDLE_VALUE,"exclusiveOpen");
        require(!vendorActive() && locate()==target,"changedBeforeInit");
        systemCheck(WinUsb_Initialize(file.h,&usb.h),"winusbInit");
        USB_INTERFACE_DESCRIPTOR d{};
        systemCheck(WinUsb_QueryInterfaceSettings(usb.h,0,&d),"interface");
        require(d.bInterfaceNumber==5 && !d.bAlternateSetting && d.bInterfaceClass==255 &&
                d.bNumEndpoints==4,"interfaceShape");
        UCHAR alt=255;
        systemCheck(WinUsb_GetCurrentAlternateSetting(usb.h,&alt),"alternate");
        require(!alt,"wrongAlternate");
        Layout pipes{};
        for(UCHAR i=0;i<4;i++){
            WINUSB_PIPE_INFORMATION p{};
            systemCheck(WinUsb_QueryPipe(usb.h,0,i,&p),"queryPipe");
            pipes[i]={p.PipeId,uint8_t(p.PipeType),p.MaximumPacketSize};
        }
        describe(pipes);
        require(currentTarget()==target,"enumerationMismatch");
    }
    void transfer(uint8_t endpoint,Bytes &data,ULONGLONG deadline){
        io(endpoint,data,deadline,false);
    }
    // W5 sender waits for an acknowledgement before submitting the next frame.
    // A partial aligned read may finish only within the original frame deadline.
    unsigned readFileFrame(Bytes &data,ULONGLONG deadline,Bytes ready){
        require(ready.size()==63 && ready[10]==0xd6,"readyShape");
        return collectFrame(data,[&](Bytes &b,bool first){
            return io(0x89,b,deadline,true,false,first?&ready:nullptr);
        });
    }
    // Only a synthetic, session-bound marker can authorize this bounded discard.
    // Never provide partial bytes to the application or alter pipe policies.
    void discardMarkerTail(const Bytes &raw,uint32_t seed,size_t offset,ULONGLONG deadline){
        const auto marker=fixture(seed,2,false);
        require(seed && raw.size()==frameSize && offset && offset<=frameSize/2 && offset%512==0 &&
                std::equal(raw.begin()+offset,raw.end(),marker.begin()),"markerPrefix");
        Bytes tail(offset);
        io(0x89,tail,deadline,false,true);
        require(std::equal(tail.begin(),tail.end(),marker.end()-offset),"markerTail");
    }
    // Only the mode-11 probe worker may call this. It owns 8/0x89 exclusively.
    // Keep the main thread's fail-stop latch and heartbeat timestamp private.
    void probeTransfer(uint8_t endpoint,Bytes &data,ULONGLONG deadline){
        require(endpoint==8 || endpoint==0x89,"probePipe");
        checkedIO(endpoint,data,deadline,false,false,nullptr,true);
    }
private:
    size_t io(uint8_t endpoint,Bytes &data,ULONGLONG deadline,bool segmented,bool discard=false,Bytes *ready=nullptr){
        require(!failed,"closedSession");
        failed=true;
        auto count=checkedIO(endpoint,data,deadline,segmented,discard,ready);
        failed=false;
        return count;
    }
    size_t checkedIO(uint8_t endpoint,Bytes &data,ULONGLONG deadline,bool segmented,bool discard,Bytes *ready,bool probe=false){
        const bool heartbeat=endpoint==0x0a || endpoint==0x8b;
        require((heartbeat || endpoint==8 || endpoint==0x89) &&
                (segmented ? (endpoint==0x89 && !data.empty() && data.size()<=frameSize+1024 && data.size()%512==0)
                         : discard ? (endpoint==0x89 && !data.empty() && data.size()<=frameSize/2 && data.size()%512==0)
                         : data.size()==(heartbeat?63:frameSize)),"transferShape");
        auto entered=GetTickCount64();
        require(!vendorActive() && currentTarget()==target,"busyOrChanged");
        Handle event(CreateEventW(nullptr,TRUE,FALSE,nullptr));
        systemCheck(event.h!=nullptr,"event");
        OVERLAPPED op{};
        op.hEvent=event.h;
        if(!heartbeat && bulkReady)require(bulkReady(),"bulkDesktop");
        auto start=GetTickCount64();
        if(start-entered>=500 || start>=deadline){
            printf("W6 timing ep=%u guardMs=%llu overdueMs=%llu\n",unsigned(endpoint),start-entered,start>=deadline?start-deadline:0ULL);
            fflush(stdout);
        }
        require(start<deadline && deadline-start<=10000,"deadline");
        ULONG length=static_cast<ULONG>(data.size());
        if(trace) printf("submit=%02X\n",endpoint); fflush(stdout);
        BOOL ok=(endpoint&0x80) ? WinUsb_ReadPipe(usb.h,endpoint,data.data(),length,nullptr,&op)
                                : WinUsb_WritePipe(usb.h,endpoint,data.data(),length,nullptr,&op);
        if(!ok && GetLastError()!=ERROR_IO_PENDING)throw Failure{"submit",GetLastError()};
        // Advertise a single credit only while the guarded read is outstanding.
        // Drain the overlapped request on every failure before its buffer goes away.
        if(ready){
            try{
                require(!ok && endpoint==0x89 && segmented,"dataBeforeReady");
                checkedIO(10,*ready,deadline,false,false,nullptr);
            }catch(...){
                CancelIoEx(file.h,&op);
                ULONG ignored=0;
                WinUsb_GetOverlappedResult(usb.h,&op,&ignored,TRUE);
                throw;
            }
        }
        auto now=GetTickCount64();
        DWORD wait=WaitForSingleObject(event.h,now>=deadline?0:DWORD(deadline-now));
        ULONG done=0;
        if(wait!=WAIT_OBJECT_0){
            // Only cancel this process's request. Keep buffers alive until completion.
            CancelIoEx(file.h,&op);
            WinUsb_GetOverlappedResult(usb.h,&op,&done,TRUE);
            if(segmented)printf("W5 timeout requested=%lu completed=%lu pendingMs=%llu\n",length,done,deadline-start);
            throw Failure{"transferTimeout",wait};
        }
        systemCheck(WinUsb_GetOverlappedResult(usb.h,&op,&done,FALSE),"complete");
        if(trace) printf("complete=%02X bytes=%lu\n",endpoint,done); fflush(stdout);
        auto finished=GetTickCount64();
        const bool partial=segmented && done>0 && done<length && (done%512==0 || done%512==32 || done%512==511);
        if(finished>=deadline || (done!=length && !partial)){
            printf("USB completion endpoint=%02X late=%d short=%d completed=%lu elapsedMs=%llu budgetMs=%llu\n",
                   unsigned(endpoint),int(finished>=deadline),int(done!=length),done,finished-start,deadline-start);
            throw Failure{"lateOrShort",0};
        }
        require(!vendorActive() && currentTarget()==target,"changedAfterIO");
        if(!heartbeat && bulkReady)require(bulkReady(),"bulkDesktopChanged");
        auto checked=GetTickCount64();
        if(checked-finished>=500 || finished-start>=1000){
            printf("W6 timing ep=%u ioMs=%llu postMs=%llu\n",unsigned(endpoint),finished-start,checked-finished);
            fflush(stdout);
        }
        if(!probe)completedAt=finished;
        return done;
    }
};

template<class Link> void serve(Link &link,uint32_t seed){
    Bytes rx(63);
    auto deadline=GetTickCount64()+10000;
    link.transfer(0x8b,rx,deadline);
    require(rx==beat(),"heartbeatMismatch");
    auto tx=beat();
    link.transfer(0x0a,tx,deadline);
    auto lastBeat=GetTickCount64();
    for(unsigned i=0;i<sizes.size();++i){
        rx.assign(frameSize,0);
        link.transfer(0x89,rx,lastBeat+10000);
        require(matches(rx,seed,i,false),"unexpectedFrame");
        tx=fixture(seed,i,true);
        link.transfer(8,tx,lastBeat+10000);
    }
    rx.assign(63,0);
    link.transfer(0x8b,rx,lastBeat+10000);
    require(rx==beat(),"finalHeartbeatMismatch");
    tx=beat();
    link.transfer(0x0a,tx,lastBeat+10000);
}
}
