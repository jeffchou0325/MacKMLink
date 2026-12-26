#pragma once
#include "session.hpp"

namespace km::w2 {
// Fixed NativeKM-to-NativeKM protocol, not a claim of vendor interoperability.
// Both roles send their own login, ack, logout, ack, with distinct identities.
inline Bytes control(uint32_t id,unsigned phase,bool windows){
    require(id && phase>=1 && phase<=4,"phase");
    std::string name=windows?"NativeKM-Win":"NativeKM-Mac";
    uint8_t os=windows?0x20:0x10;
    Bytes body;
    if(phase==1 || phase==3){
        if(phase==1)body={1,os,0,0};else body={2};
        body.push_back(uint8_t(name.size()));
        body.insert(body.end(),name.begin(),name.end());
    }else{
        body=Bytes(34,0);
        body[0]=0xa1;
        body[1]=phase==2?1:2;
        if(phase==2){
            body[19]=3;
            const std::string tag="OSVERSION";
            body.insert(body.begin()+24,tag.begin(),tag.end());
            body[33]=os;
            body.push_back(0);
        }
    }
    return encode({phase,id,0,1,uint32_t(body.size())},body);
}
inline Bytes pulse(uint32_t id,uint32_t seq,bool windows){
    Bytes b=beat();
    b[1]=windows?0x20:0x10;
    for(unsigned i=0;i<4;i++){
        b[i+2]=uint8_t(id>>(8*i));
        b[i+6]=uint8_t(seq>>(8*i));
    }
    return b;
}

template<class Link, class Clock>
void run(Link &link,uint32_t id,unsigned ticks,bool drop,Clock now){
    require(id && ticks>=3 && ticks<=1500,"sessionArguments");
    ULONGLONG inbound=now(),outbound=inbound,peakIn=0,peakOut=0;
    auto limit=[&](){return std::min(inbound,outbound)+10000;};
    auto round=[&](bool data,Bytes expected,Bytes reply){
        Bytes incoming(expected.size());
        auto deadline=limit();
        link.transfer(data?0x89:0x8b,incoming,deadline);
        require(now()<deadline,"receiveDeadline");
        require(incoming==expected,data?"controlMismatch":"pulseMismatch");
        if(!data){
            auto t=now();
            peakIn=std::max(peakIn,t-inbound);
            inbound=t;
        }
        link.transfer(data?8:10,reply,limit());
        require(now()<limit(),"writeDeadline");
        if(!data){
            auto t=now();
            peakOut=std::max(peakOut,t-outbound);
            outbound=t;
        }
    };
    auto message=[&](unsigned i){round(true,control(id,i,false),control(id,i,true));};
    message(1); message(2);
    const auto start=now();
    puts("W2 windows login=confirmed");fflush(stdout);
    for(unsigned n=1;n<=ticks;n++){
        if(drop && n==4){
            Bytes pending(63);
            link.transfer(0x8b,pending,limit());
            require(pending==pulse(id,n,false),"dropMismatch");
            throw Failure{"plannedDisconnect",0};
        }
        round(false,pulse(id,n,false),pulse(id,n,true));
        if(ticks>=150 && n%150==0){
            printf("W2 windows active pulses=%u elapsedMs=%llu\n",n,now()-start);
            fflush(stdout);
        }
    }
    auto elapsed=now()-start;
    message(3); message(4);
    printf("PASS W2 windows logout=confirmed pulses=%u elapsedMs=%llu maxInMs=%llu maxOutMs=%llu\n",
           ticks,elapsed,peakIn,peakOut);
    fflush(stdout);
}

struct Sim {
    unsigned step=0,bad=0;
    ULONGLONG time=0;
    void transfer(uint8_t ep,Bytes &buf,ULONGLONG deadline){
        unsigned k=step/2;
        bool win=step%2!=0;
        unsigned phase=k<2?k+1:k>=5?k-2:0;
        require(ep==(phase?(win?8:0x89):(win?10:0x8b)),"mockPipe");
        auto b=phase?control(5,phase,win):pulse(5,k-1,win);
        require(deadline>time && deadline<=time+10000,"mockDeadline");
        if(win) require(buf==b,"mockWrite"); else buf=b;
        ++step;
        if(step==bad) {
            if(win)time=deadline;
            else buf[2]^=1;
        }
    }
};
inline void tests(){
    for(unsigned bad=0;bad<=14;bad++){
        Sim s{0,bad,0};
        bool rejected=false;
        try{run(s,5,3,false,[&](){return s.time;});}
        catch(const Failure &f){
            const std::string reason=f.where;
            rejected=reason=="controlMismatch" || reason=="pulseMismatch" || reason=="writeDeadline";
        }
        require((!bad && !rejected && s.step==14) || (bad && rejected && s.step==bad),"lifecycleMock");
    }
    puts("PASS W2 windows session and 14 fault positions");
}
}
