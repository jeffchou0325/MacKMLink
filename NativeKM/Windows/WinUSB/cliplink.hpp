#pragma once
#include "clipboard.hpp"
#include <atomic>
namespace km::w6 { extern std::atomic<bool> quitting; inline bool validStart(const Bytes &,uint8_t); }
namespace km::clip {
inline bool staleRequest(Bytes b,uint32_t current){
    if(b.size()!=63 || b[62]!=0x66 || b[61]>2 || ((b[61]==2)!=(b[11]==2)))return false;
    auto old=word(&b[2]),seq=word(&b[6]);
    if(!seq || !old || old==current)return false;
    b[61]=0;b[62]=0;
    try{parseNotice(b,old,seq,true,b[10]==0xd4);}
    catch(const Failure &){return false;}
    return true;
}
inline void tests(){
    auto oldRequest=notice(21,6501,false,0,Meta{},0,false);
    oldRequest[61]=1;oldRequest[62]=0x66;
    require(staleRequest(oldRequest,22) && !staleRequest(oldRequest,21),"staleIdentity");
    for(auto i:{0,1,10,11,12,26,61,62}){
        auto badOld=oldRequest;badOld[i]^=0x80;
        require(!staleRequest(badOld,22),"staleShape");
    }
    auto image=pattern(true);
    validate(image);validate(example(false,false));
    auto screenshot=screenshotFixture(image);
    require(dib(screenshot.data(),screenshot.size())==image.bytes,"screenshotRoundtrip");
    auto bad=image.bytes;bad[16]=1;
    auto reject=[](auto f){
        bool failed=false;
        try{f();}catch(const Failure &){failed=true;}
        require(failed,"expectedReject");
    };
    Bytes masks(12);
    put(masks,0,0xff0000);put(masks,4,0xff00);put(masks,8,0xff);
    screenshot.insert(screenshot.begin()+40,masks.begin(),masks.end());
    put(screenshot,16,3);
    require(dib(screenshot.data(),screenshot.size())==image.bytes,"maskRoundtrip");
    for(size_t i=40;i<52;++i){
        screenshot[i]^=1;
        reject([&]{dib(screenshot.data(),screenshot.size());});
        screenshot[i]^=1;
    }
    reject([&]{dib(screenshot.data(),51);});
    reject([&]{dib(screenshot.data(),screenshot.size()-1);});
    reject([&]{validate(Item{2,bad});});
    reject([]{validate(Item{1,{0xc0,0x80}});});
    reject([]{validate(Item{1,{65,0,66}});});
    Meta m{2,uint32_t(image.bytes.size()),3,0,digest(image)};
    auto b=notice(123,3,false,1,m,0,true);
    parseNotice(b,123,3,true,true);
    reject([&]{parseNotice(b,123,3,true,false);});
    reject([&]{parseNotice(b,123,4,true,true);});
    reject([&]{parseNotice(b,124,3,true,true);});
    auto tooBig=b; put(tooBig,13,limit+1);
    reject([&]{parseNotice(tooBig,123,3,true,true);});
    Bytes dst;
    auto f=slice(image.bytes,m,123,3);
    f.back()^=1;
    reject([&]{append(dst,f,m,123,3);});
    f.back()^=1;append(dst,f,m,123,3);
    reject([&]{append(dst,f,m,123,3);});
    m.index++;
    f=slice(image.bytes,m,123,4);
    f[20]^=1;
    append(dst,f,m,123,4);
    require(digest(Item{2,dst})!=m.hash,"corruption");
    puts("PASS W4 windows bounds, stale session, frame order, digest, text, DIB");
}
struct PendingHello {
    Bytes bytes;
    ULONGLONG deadline=0;
    bool take(const Bytes &b,uint32_t active,uint8_t kind,ULONGLONG at){
        if(!w6::validStart(b,kind) || word(&b[2])==active || (b[11]!=2 && b[11]!=9 && b[11]!=11))return false;
        bytes=b;
        deadline=at+10000;
        return true;
    }
};
struct PulseProgress {
    unsigned received=0,sent=0,confirmed=0;
    void accept(unsigned n){
        require(n && n==received+1 && sent==received,"progressOrder");
        confirmed=sent; // Next validated request proves the prior reply made it to the Mac.
        received=n;
    }
    void complete(unsigned n){
        require(n && n==received && sent==confirmed,"progressReply");
        sent=n;
    }
    void report()const{
        printf("W6 rounds received=%u sent=%u confirmed=%u\n",received,sent,confirmed);
        fflush(stdout);
    }
};
inline void run(Session &link,uint32_t id,bool test,bool desktop=false,bool resident=false,bool physicalTest=false,PulseProgress *progress=nullptr,const char **stage=nullptr,PendingHello *next=nullptr){
    Board board(test,desktop || physicalTest);
    auto last=GetTickCount64(),start=last,output=last;
    auto control=[&](unsigned phase){
        if(stage)*stage=phase==1?"login1":phase==2?"login2":"logout";
        Bytes b(frameSize);
        for(unsigned attempt=0;;++attempt){
            link.transfer(0x89,b,last+10000);
            if(b==w2::control(id,phase,false))break;
            Header old{};
            require(phase==1 && attempt<3,"control");
            // A terminated desktop peer may leave stale USB data ahead of login.
            // Never consume it as a command or return a reply to it.
            if(parse(b,old)){
                require(old.message!=id,"controlCurrentMismatch");
                puts("W4 discarded prior session frame before login");
            } else {
                auto zero=[](uint8_t v){return v==0;};
                require(std::all_of(b.begin(),b.begin()+20,zero) &&
                        std::all_of(b.end()-20,b.end(),zero),"controlMalformed");
                puts("W4 discarded zero envelope before login");
            }
        }
        b=w2::control(id,phase,true);
        link.transfer(8,b,last+10000);
    };
    if(!resident){puts("READY NativeKM USB");fflush(stdout);}
    control(1);control(2);
    bool active=false,stopped=false;
    Meta tx{},rx{};
    DWORD receivingAt=0;
    bool discard=false;
    Bytes outgoing,incoming;
    uint32_t ack=0,waiting=0;
    unsigned sent=0,applied=0,conflicts=0,skipped=0;
    std::optional<Digest> prior;
    const bool continuous=resident && !test;
    uint8_t previousRoute=0;
    for(unsigned seq=1;continuous ? seq<UINT32_MAX : (seq<=6000 && GetTickCount64()-start<620000);seq++){

        if(resident)require(!w6::quitting,"residentExit");
        if(stage)*stage=seq==1?"firstPulse":"pulse";
        board.pump();
        board.check();
        board.checkSynthetic();
        Bytes b(63);
        for(unsigned attempt=0;;++attempt){
            link.transfer(0x8b,b,last+10000);
            if(resident && seq==1 && attempt<3 && staleRequest(b,id)){
                puts("W6 ignored verified prior route");
                continue;
            }
            const auto oldID=word(&b[2]),oldSeq=word(&b[6]);
            if(seq!=1 || attempt==3 || !oldID || oldID==id || !oldSeq || oldSeq>6000)break;
            // Validate, discard and never act on an old notice. Never extend deadline.
            parseNotice(b,oldID,oldSeq,true,b[10]==0xd4);
            puts("W4 discarded stale initial notice");
        }
        uint8_t grant=0;
        if(resident){
            if(b[62]!=0x66 || b[61]>2 || ((b[61]==2)!=(b[11]==2))){
                bool fresh=word(&b[2])!=id && w6::validStart(b,test?(physicalTest?0xf7:0xf6):0xe6);
                printf("W6 reject hello=%d sameSession=%d expectedSeq=%d marker=%d routeRange=%d stopMatch=%d\n",
                    int(fresh),int(word(&b[2])==id),int(word(&b[6])==seq),int(b[62]==0x66),int(b[61]<=2),int((b[61]==2)==(b[11]==2)));
                fflush(stdout);
                if(fresh && next && next->take(b,id,0xe6,link.completion())){
                    // End the old session. Do not grant a lease or act on the
                    // new packet until a fresh nonce and both login controls pass.
                    if(progress)progress->report();
                    return;
                }
                throw Failure{fresh?"peerRestart":"residentRequest",0};
            }
            grant=b[61];
            if(grant==1 && !test && !w3::consoleReady())grant=3;
            b[61]=0;b[62]=0;
        }
        Meta peer=parseNotice(b,id,seq,true,test);
        if(resident && seq==1)require(b[11]==0 && grant==0 && !peer.kind,"firstPulse");
        auto state=b[11];
        auto received=resident?link.completion():GetTickCount64();
        auto peerAck=word(&b[57]);
        if(peerAck)require(waiting && peerAck==waiting,"unexpectedAck");
        if(progress)progress->accept(seq);
        if(waiting){if(peerAck)sent++;else conflicts++;waiting=0;}
        if(state!=1 || !active){
            tx={};rx={};outgoing={};incoming={};prior.reset();
            board.seen=board.revision();
            active=state==1;
        }
        const bool finalImage=desktop && seq==340;
        if(test && active && (seq==5 || seq==13 || seq==18 || seq==23 || seq==26 || finalImage)){
            require(board.publish(example(true,seq==13 || seq==26 || finalImage),board.seen,true),"fixtureWrite");
        }
        if(test && seq==19){
            auto kept=board.read(board.seen,true);
            require(kept && kept->bytes==example(true,false).bytes,"conflictOverwrite");
        }
        auto rev=board.revision();
        const bool changed=active && rev!=board.seen;
        if(test && changed)require(seq==5 || seq==13 || seq==18 || seq==23 || seq==26 || finalImage,"foreignRevision");
        if(changed){
            tx={};outgoing={};
            if(rx.kind)discard=true;
            std::optional<Item> change;
            try{change=board.read(rev,test);}catch(const Failure &){if(test)throw;}
            board.seen=rev;
            if(change && board.revision()==rev){
                if(test){
                    auto expected=example(true,seq==13 || seq==26 || finalImage);
                    require(change->kind==expected.kind && change->bytes==expected.bytes,"nonFixture");
                }
                auto hash=digest(*change);
                if(!prior || hash!=*prior){
                    tx={change->kind,uint32_t(change->bytes.size()),seq,0,hash};
                    outgoing=std::move(change->bytes);
                    prior=hash;
                }
            }else{++skipped;prior.reset();}
        }
        if(tx.kind && board.revision()!=board.seen){tx={};outgoing={};prior.reset();}
        b=notice(id,seq,true,state,tx,ack,test);ack=0;
        if(resident){
            if(grant==1 && !test && !w3::consoleReady())grant=3;
            b[61]=grant;b[62]=0x66;
        }
        if(stage)*stage="reply";
        // A valid input refreshes only the input clock; writes must still
        // complete within ten seconds of the previous successful write.
        link.transfer(10,b,(resident?std::min(received,output):last)+10000);
        output=link.completion();
        if(progress){
            progress->complete(seq);
            if(seq%300==0 || state==2)progress->report();
        }
        if(resident && grant!=previousRoute){
            printf("W6 windows route=%u seq=%u\n",unsigned(grant),seq);fflush(stdout);
            previousRoute=grant;
        }
        if(stage)*stage="data";
        last=resident?std::min(received,output):received;
        if(state==2){stopped=true;break;}
        if(!active)continue;
        if(!peer.kind){rx={};incoming={};}
        if(tx.kind && peer.kind){
            ++conflicts;tx={};rx={};outgoing={};incoming={};prior.reset();continue;
        }
        if(tx.kind){
            require(board.revision()==board.seen,"sourceChanged");
            auto frame=slice(outgoing,tx,id,seq);
            link.transfer(8,frame,last+10000);
            if(++tx.index==tx.count()){waiting=tx.first;tx={};outgoing={};}
        }else if(peer.kind){
            if(!peer.index){rx=peer;incoming={};receivingAt=board.seen;discard=changed;}
            require(rx.same(peer) && rx.index==peer.index,"sequence");
            Bytes frame(frameSize);
            link.transfer(0x89,frame,last+10000);
            append(incoming,frame,peer,id,seq);
            if(++rx.index==rx.count()){
                Item a{rx.kind,std::move(incoming)};
                require(digest(a)==rx.hash,"digestMismatch");
                validate(a);
                if(test){
                    auto wanted=example(false,applied==1);
                    require(a.kind==wanted.kind && a.bytes==wanted.bytes,"macData");
                }
                if(!discard && board.publish(a,receivingAt)){
                    if(test){
                        auto actual=board.read(board.seen,true);
                        require(bool(actual),"readbackAbsent");
                        require(actual->kind==a.kind,"readbackKind");
                        require(actual->bytes==a.bytes,a.kind==1?"readbackText":"readbackDib");
                    }
                    prior=rx.hash;ack=rx.first;applied++;
                }else ++conflicts;
                rx={};incoming={};
            }
        }
    }
    require(stopped,"sessionLimit");
    control(3);control(4);
    if(test)require(sent==(desktop?3u:2u) && applied==2 && conflicts==3 && skipped==0,"fixtureCounts");
    printf("PASS W4 windows logout=confirmed sent=%u applied=%u conflicts=%u skipped=%u\n",sent,applied,conflicts,skipped);
}
}
