#include "caps.hpp"
#include "cliplink.hpp"
#include "filelink.hpp"
#include "login.hpp"
#include "resident.hpp"
#include "virtual_file_tests.hpp"
#include <fstream>
using namespace km;
struct Mock {
    unsigned step=0,fail=99;
    bool corrupt=false;
    void transfer(uint8_t ep,Bytes &data,ULONGLONG){
        constexpr unsigned order[]={0x8b,10,0x89,8,0x89,8,0x89,8,0x8b,10};
        require(step<10 && ep==order[step],"mockOrder");
        unsigned k=step++;
        if(k==fail && !corrupt)throw Failure{"timeout",0};
        if(ep==0x8b)data=beat();
        if(ep==10)require(data==beat(),"mockHeartbeat");
        if(ep==0x89)data=fixture(123,(k-2)/2,false);
        if(ep==8)require(matches(data,123,(k-3)/2,true),"mockReply");
        if(k==fail)data.back()^=1;
    }
};
static void selftest(){
    Mock good;
    serve(good,123);
    require(good.step==10,"mockCount");
    for(unsigned k=0;k<10;k++)for(bool bad:{false,true}){
        if(bad && k%2)continue;
        Mock sim{0,k,bad};
        bool rejected=false;
        try{serve(sim,123);}catch(const Failure &){rejected=true;}
        require(rejected && sim.step==k+1,"failStop");
    }
    auto validFrame=fixture(123,0,false);
    for(size_t i:{0u,4u,8u,12u,16u,20u,21u,57u,262143u}){
        auto b=validFrame;b[i]^=1;
        require(!matches(b,123,0,false),"badFrame");
    }
    validFrame.pop_back();
    require(!matches(validFrame,123,0,false),"shortFrame");
    require(!matches(fixture(125,0,false),123,0,false),"stale");
    require(!matches(fixture(123,1,false),123,0,false),"wrongIndex");
    for(unsigned i:{0u,4u,8u,12u,16u}){
        auto b=fixture(123,0,false);
        for(unsigned j=0;j<4;j++) b[i+j]=b[frameSize-20+i+j]=(i==8 || i==16)?255:0;
        Header h{};
        require(!parse(b,h),"badMirroredHeader");
    }
    puts("PASS wire and fail-stop transport");
}
static uint32_t runID(const char *s){
    std::string id=s;
    require(id.size()==8 && id.find_first_not_of("0123456789abcdef")==std::string::npos,"runId");
    auto v=std::stoul(id,nullptr,16);
    require(v!=0,"zeroId");
    return v;
}
static void vectorTest(uint32_t id){
    std::ifstream src("mac.bin",std::ios::binary);
    std::ofstream dst("win.bin",std::ios::binary|std::ios::trunc);
    for(unsigned i=0;i<sizes.size();i++){
        Bytes b(frameSize);
        require(bool(src.read(reinterpret_cast<char*>(b.data()),frameSize)) && matches(b,id,i,false),"macFixture");
        auto reply=fixture(id,i,true);
        require(bool(dst.write(reinterpret_cast<char*>(reply.data()),frameSize)),"writeFixture");
    }
    auto tree=w6::treeFixture::vector(id,false);
    Bytes observed(tree.size());
    require(bool(src.read(reinterpret_cast<char*>(observed.data()),std::streamsize(observed.size()))) && observed==tree,"treeVector");
    w6::treeFixture::receiveVector(observed,id);
    auto batch=w6::treeFixture::vector(id,true);
    require(bool(dst.write(reinterpret_cast<char*>(batch.data()),std::streamsize(batch.size()))),"treeReply");
    dst.close();
    require(src.peek()==EOF && !src.bad() && bool(dst),"fileSize");
    puts("PASS windows synthetic frames=3");
}
int main(int argc,char **argv){
    try {
        if(argc==2 && (!strcmp(argv[1],"--enable-file-menu") || !strcmp(argv[1],"--disable-file-menu"))){
            w6::pasteMenu::configure(!strcmp(argv[1],"--enable-file-menu"));return 0;
        }
        if(argc==2 && (!strcmp(argv[1],"--paste-folder") || !strcmp(argv[1],"--paste-desktop")))
            return int(w6::pasteMenu::invoke(!strcmp(argv[1],"--paste-desktop")));
        if(argc==2 && (!strcmp(argv[1],"--enable-login") || !strcmp(argv[1],"--disable-login"))){
            w6::loginAt(w6::known(FOLDERID_Startup),!strcmp(argv[1],"--enable-login"));return 0;
        }
        if(argc==1 || (argc==2 && !strcmp(argv[1],"--resident"))){w6::run(0,false,false,true);return 0;}
        if(argc==2 && !strcmp(argv[1],"--login-resident")){w6::run();return 0;}
        require(argc==2 || argc==3,"argument");
        std::string mode=argv[1];
        if(argc==3){
            auto id=runID(argv[2]);
            if(mode=="--direct-test"){w6::run(id,false,true);return 0;}
            if(mode=="--resident-test" || mode=="--resident-desktop-test"){
                if(mode=="--resident-desktop-test"){
                    require(w3::consoleReady(),"desktop");
                    const auto tag=std::string("W6-")+argv[2];
                    Handle marker(CreateFileA((tag+".ready").c_str(),GENERIC_WRITE,FILE_SHARE_READ,nullptr,CREATE_NEW,FILE_ATTRIBUTE_NORMAL,nullptr));
                    require(marker.h!=INVALID_HANDLE_VALUE,"desktopReady");
                    auto limit=GetTickCount64()+60000;
                    while(GetFileAttributesA((tag+".go").c_str())==INVALID_FILE_ATTRIBUTES){
                        require(GetTickCount64()<limit,"desktopWait");Sleep(50);
                    }
                }
                w6::run(id,mode=="--resident-desktop-test");return 0;
            }
            if(mode=="--file-resync"){w5::resync(id);return 0;}
            if(w5::modeOf(mode)>=0){w5::run(id,w5::modeOf(mode));return 0;}
            if(mode=="--vectors"){vectorTest(id);return 0;}
            if(mode=="--clip-test" || mode=="--clipboard" || mode=="--clip-desktop-test"){
                Session link(locate(),false);
                clip::run(link,id,mode!="--clipboard",mode=="--clip-desktop-test");
                return 0;
            }
            if(mode=="--switch-test" || mode=="--switch" || mode=="--switch-guard"){
                bool simulate=mode=="--switch-test";
                if(mode=="--switch") require(w3::consoleReady(),"consoleUnavailable");
                Session link(locate(),false);
                puts("READY NativeKM USB");fflush(stdout);
                w3::run(link,id,simulate,mode=="--switch"?450:8);
                return 0;
            }
            if(mode=="--session" || mode=="--soak" || mode=="--drop"){
                Session link(locate(),false);
                puts("READY NativeKM USB");fflush(stdout);
                w2::run(link,id,mode=="--soak"?1500:10,mode=="--drop",GetTickCount64);
                return 0;
            }
            if(mode!="--peer")return 2;
            Session link(locate());
            puts("READY NativeKM USB");fflush(stdout);
            serve(link,id);
            puts("PASS windows USB frames=3 heartbeat=2");
        }else if(mode=="--board-test"){
            clip::Board board(true);
            for(bool image:{false,true}){
                auto a=clip::example(false,image);
                require(board.publish(a,board.seen),"boardPublish");
                printf("test board image=%d revisionMatch=%d\n",image,board.revision()==board.seen);
                auto actual=board.read(board.seen,true);
                require(actual && actual->bytes==a.bytes,"boardRead");
            }
            puts("PASS Windows isolated board");
        }else if(mode=="--open-check"){
            Session link(locate());
            puts("PASS WinUSB open");
        }else if(mode=="--offline"){
            for(int size:{16,32,64,128,256})require(w6::appIcon(size)!=nullptr,"appIcon");
            puts("PASS W6 embedded icon");
            require(w6::encodeProgress(0,1,false)==-1 && w6::encodeProgress(1,2,true)==51 &&
                    w6::encodeProgress(4294967296ULL,4294967296ULL,false)==-101,"progressDirection");
            selftest();
            w2::tests();
            w3::tests();
            clip::tests();
            w5::tests();w6::tests();w6::splitTests();w6::splitConcurrentTest();w6::lockedTests();w6::boundaryTests();w6::handoff::tests();w6::preference::tests();w6::loginTests();w6::pasteTests();w6::shellMoveJob::tests();w6::pasteMenu::tests();w6::folderTests();w6::treeFixture::tests();shellfile::tests();
            std::vector<uint8_t> b={9,2,46,0,1,1,0,128,50,9,4,5,0,4,255,0,0,0};
            for(int a:{8,137,10,139})b.insert(b.end(),{7,5,uint8_t(a),2,0,2,0});
            require(valid(parseConfig(b.data(),b.size())),"fixture");
            for(auto i:{0,1,2,9,11,13,14,18,19,20,21,23,27,39}){
                auto bad=b;bad[i]^=0xff;
                bool rejected=false;
                try{rejected=!valid(parseConfig(bad.data(),bad.size()));}
                catch(const Failure &){rejected=true;}
                require(rejected,"acceptedBadDescriptor");
            }
            puts("PASS descriptors");
        }else if(mode=="--caps"){
            printf("SmartKMLink CapsLock=%d\n",caps::indicator());
        }else if(mode=="--console"){
            printf("physicalConsoleReady=%d\n",w3::consoleReady());
        }else if(mode=="--inspect"){
            auto target=locate();
            printf("MI05=WinUSB vendorActive=%d\n",vendorActive());
            describe(inspect(target));
        }else return 2;
        return 0;
    }catch(const Failure &e){fprintf(stderr,"FAIL %s error=%lu\n",e.where,e.code);
        if(argc==3 && (!strcmp(argv[1],"--clip-desktop-test") || !strcmp(argv[1],"--resident-desktop-test")) && strlen(argv[2])==8 && strspn(argv[2],"0123456789abcdef")==8){
            // Exact failure label and OS status only, never content, identifiers or paths.
            const auto tag=std::string(e.where);
            if(tag.find_first_not_of("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")==std::string::npos){
                std::ofstream report(std::string("status-")+argv[2]+".txt",std::ios::out|std::ios::trunc);
                report<<tag<<" "<<e.code<<"\n";
            }
        }
        if(!strcmp(e.where,"plannedDisconnect"))return 20;
        if(!strcmp(e.where,"transferTimeout"))return 21;
        return 1;}
}
