#pragma once
#include "lifecycle.hpp"
#include <wtsapi32.h>

namespace km::w3 {
// Unknown/disconnected is never equivalent to locked. The diagnostic
// --console can query from session 0; actual routing also checks our session.
enum class Desktop { unavailable, unlocked, locked };
inline Desktop classifyDesktop(DWORD id,DWORD reported,DWORD current,WTS_CONNECTSTATE_CLASS state,LONG flags){
    if(!id || id==0xffffffff || reported!=id || current!=id || state!=WTSActive)return Desktop::unavailable;
    if(flags==WTS_SESSIONSTATE_UNLOCK)return Desktop::unlocked;
    if(flags==WTS_SESSIONSTATE_LOCK)return Desktop::locked;
    return Desktop::unavailable;
}
enum class SampleIssue { none, session, query, format, inactive, flags };
inline Desktop consoleState(bool own=false,SampleIssue *issue=nullptr){
    if(issue)*issue=SampleIssue::session;
    const DWORD id=WTSGetActiveConsoleSessionId();
    DWORD sid=0;
    if(!id || id==0xffffffff || (own && (!ProcessIdToSessionId(GetCurrentProcessId(),&sid) || sid!=id)))
        return Desktop::unavailable;
    if(issue)*issue=SampleIssue::query;
    LPWSTR buffer=nullptr;
    DWORD bytes=0;
    if(!WTSQuerySessionInformationW(WTS_CURRENT_SERVER_HANDLE,id,WTSSessionInfoEx,&buffer,&bytes))
        return Desktop::unavailable;
    if(issue)*issue=SampleIssue::format;
    auto result=Desktop::unavailable;
    const auto *info=reinterpret_cast<const WTSINFOEXW*>(buffer);
    if(info && bytes>=sizeof(WTSINFOEXW) && info->Level==1){
        const auto &row=info->Data.WTSInfoExLevel1;
        const auto current=WTSGetActiveConsoleSessionId();
        result=classifyDesktop(id,row.SessionId,current,row.SessionState,row.SessionFlags);
        if(issue)*issue=result!=Desktop::unavailable?SampleIssue::none:
            (current!=id || row.SessionId!=id)?SampleIssue::session:
            row.SessionState!=WTSActive?SampleIssue::inactive:SampleIssue::flags;
    }
    WTSFreeMemory(buffer);
    return result;
}
inline bool consoleReady(){return consoleState()==Desktop::unlocked;}
inline Bytes request(uint32_t id,uint32_t n,uint8_t state,bool windows,bool simulate){
    auto b=w2::pulse(id,n,windows);
    b[10]=simulate?0x53:0x4b;
    b[11]=state;
    return b;
}
inline uint8_t accept(const Bytes &b,uint32_t id,uint32_t n,bool simulate,bool unlocked){
    require(b.size()==63 && b[11]<=2 && b==request(id,n,b[11],false,simulate),"switchMismatch");
    return b[11]==1 && !unlocked ? 3 : b[11];
}
template<class Link> void run(Link &link,uint32_t id,bool simulate,unsigned ticks){
    ULONGLONG last=GetTickCount64();
    auto control=[&](unsigned phase){
        Bytes rx(frameSize);
        link.transfer(0x89,rx,last+10000);
        require(rx==w2::control(id,phase,false),"switchControl");
        auto tx=w2::control(id,phase,true);
        link.transfer(8,tx,last+10000);
    };
    control(1);control(2);
    unsigned grants=0,returns=0,denied=0;
    bool active=false;
    for(unsigned n=1;n<=ticks;n++){
        Bytes b(63);
        link.transfer(0x8b,b,last+10000);
        const auto received=GetTickCount64();
        auto state=accept(b,id,n,simulate,simulate || consoleReady());
        if(state==1 && !active) ++grants;
        if(state!=1 && active) ++returns;
        if(state==3) ++denied;
        active=state==1;
        auto reply=request(id,n,state,true,simulate);
        link.transfer(10,reply,last+10000);
        last=received;
        if(state==2)break;
        require(n<ticks,"missingStop");
    }
    control(3);control(4);
    printf("PASS W3 windows logout=confirmed grants=%u returns=%u denied=%u mode=%s\n",
           grants,returns,denied,simulate?"simulation":"console");
}
inline void tests(){
    auto b=request(42,7,1,false,false);
    require(accept(b,42,7,false,false)==3 && accept(b,42,7,false,true)==1,"consoleGate");
    for(unsigned i=0;i<63;i++){
        auto bad=b;bad[i]^=0x80;
        bool refused=false;
        try{accept(bad,42,7,false,true);}catch(const Failure &){refused=true;}
        require(refused,"switchCorrupt");
    }
    for(auto s:{0,2})require(accept(request(42,7,uint8_t(s),false,false),42,7,false,false)==s,"localReturn");
    puts("PASS W3 console gate, local return and 63 changed bytes");
}
}
