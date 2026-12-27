// Use the same offer gate as the Windows STA and USB threads, without either API.
#include "shell_gate.hpp"
#include <thread>
#include <cassert>
#include <cstdio>
using namespace km::shellfile;
int main(){
    for(unsigned flags=0;flags<32;++flags){
        CopyEvidence e;
        e.bars=flags&1;
        e.cancels=(flags>>1)&1;
        if(flags&4)e.label(L"Copying 1 item",L"Report.bin",L"C:\\Test");
        if(flags&8)e.label(L"Report.bin",L"Report.bin",L"C:\\Test");
        if(flags&16)e.label(L"Replace",L"Report.bin",L"C:\\Test");
        assert((e.result()==Dialog::directMatched)==(flags==15));
    }
    for(auto wrong:{L"Copying to C:\\Test\\Child",L"Copying to C:\\Test 2",
                    L"Copying Old Report.bin",L"Copying from C:\\Test to D:\\Other"}){
        CopyEvidence reject;
        reject.bars=reject.cancels=1;
        reject.label(wrong,L"Report.bin",L"C:\\Test");
        assert(reject.result()==Dialog::noItem);
    }
    CopyEvidence folder;
    folder.bars=folder.cancels=1;
    folder.label(L"正在複製到 C:\\Test2",L"Report.bin",L"C:\\Test");
    assert(folder.result()==Dialog::noItem);
    folder.label(L"正在複製到 C:\\Test",L"Report.bin",L"C:\\Test");
    assert(folder.result()==Dialog::directMatched);
    folder.cancels=2;
    assert(folder.result()==Dialog::interactive);
    std::puts("PASS 32 DirectUI evidence combinations, exact destination and ambiguity");

    assert(progressControls(1,1,false,false)==Dialog::matched);
    assert(progressControls(0,1,false,false)==Dialog::noBar);
    assert(progressControls(1,0,false,false)==Dialog::noCancel);
    assert(progressControls(1,1,true,false)==Dialog::interactive);
    assert(progressControls(1,1,false,true)==Dialog::directUI);
    assert(progressControls(2,1,false,false)==Dialog::interactive);
    for(auto phase:{Phase::publishing,Phase::offered,Phase::requested,Phase::receiving,
                    Phase::verified,Phase::hotkey,Phase::cancelled}){
        for(unsigned flags=0;flags<16;flags++){
            const bool allowed=progressStillBound(phase,8,(flags&1)?8:9,(flags&2)!=0,(flags&4)!=0,(flags&8)!=0);
            assert(allowed==(phase==Phase::verified && flags==3));
        }
    }
    assert(!progressStillBound(Phase::verified,0,0,true,false,false));
    std::puts("PASS progress controls and 112 transfer, revision and window bindings");
    assert(ExplorerOwners::validWindow(7,7,true,false,false));
    assert(ExplorerOwners::validWindow(7,7,false,true,false));
    assert(!ExplorerOwners::validWindow(8,7,true,false,true));
    assert(!ExplorerOwners::validWindow(8,7,false,true,false));
    assert(!ExplorerOwners::validWindow(8,7,false,false,true));
    assert(!ExplorerOwners::validWindow(0,7,false,true,true));
    assert(!ExplorerOwners::validWindow(8,0,false,true,true));
    assert(ExplorerOwners::validWindow(8,7,false,true,true));
    OfferGate split;
    assert(split.publish(15) && !split.request(15,8002,7236,true));
    assert(!split.request(15,8100,7236,true,8002) && !split.request(15,8002,7236,false,8002));
    assert(split.request(15,8002,7236,true,8002) && split.claim(15));
    Trace trace;
    trace.reject(Refusal::caller);
    trace.step=Step::content;
    trace.reject(Refusal::stream);
    assert(trace.first==Refusal::caller);
    std::puts("PASS separate verified Explorer only, first refusal retained");
    for(unsigned round=0;round<256;++round){
        OfferGate gate;
        assert(!gate.publish(0) && gate.publish(9) && !gate.publish(10));
        assert(!gate.request(10,7,7,true) && !gate.request(9,7,8,true) &&
               !gate.request(9,0,0,true) && !gate.request(9,7,7,false));
        std::atomic<unsigned> ready{0};
        bool native=false,hotkey=false;
        auto wait=[&]{++ready;while(ready.load()!=2)std::this_thread::yield();};
        std::thread sta([&]{wait();native=gate.request(9,7,7,true);});
        wait();hotkey=gate.hotkey();
        sta.join();
        assert(native!=hotkey);
        assert(!gate.claim(8) && gate.claim(9)==native && !gate.claim(9));
        gate.cancel();
        assert(!gate.hotkey() && !gate.request(9,7,7,true) && !gate.claim(9));
        assert(!gate.change(Phase::receiving,Phase::verified));
    }
    for(auto p:{Phase::publishing,Phase::offered,Phase::requested,Phase::receiving,Phase::verified}){
        OfferGate gate;
        gate.phase=p;gate.cancel();
        assert(!gate.publish(2) && !gate.request(2,3,3,true) && !gate.claim(2));
    }
    std::puts("PASS 256 concurrent offers, single winner, stale revision, identity, focus, revoke");
}
