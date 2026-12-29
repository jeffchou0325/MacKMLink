#pragma once
#include <mutex>
#include <fstream>

namespace km::w6 { extern std::atomic<bool> approved; }
namespace km::w6::trust {
using Pin=clip::Digest;
using Proof=std::array<Bytes,4>;
inline Bytes frame(uint32_t id,uint32_t nonce,uint8_t step,bool windows){
    auto b=w2::pulse(id,nonce,windows);
    b[10]=0xe6;b[11]=9;b[12]=step;
    return b;
}
inline std::string code(const Pin &p){
    std::string out;
    const char digits[]="0123456789ABCDEF";
    for(size_t i=0;i<12;i++){
        if(i && i%2==0)out+=' ';
        out+=digits[p[i]>>4];out+=digits[p[i]&15];
    }
    return out;
}
inline Pin verify(uint32_t id,uint32_t nonce,const Bytes &challenge,const Proof &proof){
    require(id && nonce && challenge.size()==63,"trustChallenge");
    auto original=frame(id,nonce,0x84,true);
    std::copy_n(challenge.begin()+13,32,original.begin()+13);
    require(challenge==original && std::any_of(challenge.begin()+13,challenge.begin()+45,
            [](uint8_t b){return b!=0;}),"trustChallenge");
    Bytes raw;
    for(size_t i=0;i<proof.size();i++){
        auto expected=frame(id,nonce,uint8_t(0x85+i),false);
        const auto &part=proof[i];
        require(part.size()==63,"trustSize");
        std::copy_n(part.begin()+13,32,expected.begin()+13);
        require(part==expected,"trustFrame");
        raw.insert(raw.end(),part.begin()+13,part.begin()+45);
    }
    const std::string domain="NativeKM-Mac-v1";
    Bytes signedData(domain.begin(),domain.end());
    signedData.insert(signedData.end(),challenge.begin(),challenge.end());
    auto hash=clip::digest({1,signedData});
    BCRYPT_ECCKEY_BLOB header{BCRYPT_ECDSA_PUBLIC_P256_MAGIC,32};
    Bytes blob(sizeof(header)+64);
    memcpy(blob.data(),&header,sizeof(header));
    memcpy(blob.data()+sizeof(header),raw.data(),64);
    struct Objects {
        BCRYPT_ALG_HANDLE alg=nullptr;
        BCRYPT_KEY_HANDLE key=nullptr;
        ~Objects(){if(key)BCryptDestroyKey(key);if(alg)BCryptCloseAlgorithmProvider(alg,0);}
    } c;
    require(!BCryptOpenAlgorithmProvider(&c.alg,BCRYPT_ECDSA_P256_ALGORITHM,nullptr,0) &&
            !BCryptImportKeyPair(c.alg,nullptr,BCRYPT_ECCPUBLIC_BLOB,&c.key,blob.data(),ULONG(blob.size()),0) &&
            !BCryptVerifySignature(c.key,nullptr,hash.data(),32,raw.data()+64,64,0),"trustSignature");
    raw.resize(64);
    return clip::digest({1,raw});
}
// Only the public key fingerprint lives on Windows. No overwrite, link or automatic enrollment.
inline std::wstring location(){return known(FOLDERID_LocalAppData)+L"\\NativeKM.TrustedMac.v1";}
inline std::optional<Pin> read(const std::wstring &path){
    w5::local(path.substr(0,path.find_last_of(L'\\')));
    if(GetFileAttributesW(path.c_str())==INVALID_FILE_ATTRIBUTES && GetLastError()==ERROR_FILE_NOT_FOUND)
        return std::nullopt;
    w5::local(path);
    Handle file(CreateFileW(path.c_str(),GENERIC_READ,0,nullptr,OPEN_EXISTING,
                            FILE_FLAG_OPEN_REPARSE_POINT,nullptr));
    require(w5::regular(file.h)==36,"trustStore");
    auto bytes=w5::readAt(file.h,0,36);
    require(!memcmp(bytes.data(),"NKM1",4),"trustFormat");
    Pin p{};
    std::copy_n(bytes.begin()+4,32,p.begin());
    return p;
}
inline void save(const std::wstring &path,const Pin &p){
    require(!read(path),"trustExists");
    {
        Handle file(CreateFileW(path.c_str(),GENERIC_WRITE|DELETE,0,nullptr,CREATE_NEW,FILE_ATTRIBUTE_NORMAL,nullptr));
        require(file.h!=INVALID_HANDLE_VALUE,"trustCreate");
        Bytes bytes={'N','K','M','1'};
        bytes.insert(bytes.end(),p.begin(),p.end());
        DWORD count=0;
        if(!WriteFile(file.h,bytes.data(),36,&count,nullptr) || count!=36 || !FlushFileBuffers(file.h)){
            FILE_DISPOSITION_INFO erase{TRUE};
            SetFileInformationByHandle(file.h,FileDispositionInfo,&erase,sizeof(erase));
            throw Failure{"trustWrite",0};
        }
    }
    require(read(path)==p,"trustReadback");
}
inline void forget(const std::wstring &path,const Pin &p){
    w5::local(path);
    Handle file(CreateFileW(path.c_str(),GENERIC_READ|DELETE,0,nullptr,OPEN_EXISTING,FILE_FLAG_OPEN_REPARSE_POINT,nullptr));
    Bytes expected={'N','K','M','1'};
    expected.insert(expected.end(),p.begin(),p.end());
    require(w5::regular(file.h)==36 && w5::readAt(file.h,0,36)==expected,"trustChanged");
    FILE_DISPOSITION_INFO erase{TRUE};
    systemCheck(SetFileInformationByHandle(file.h,FileDispositionInfo,&erase,sizeof(erase)),"trustRemove");
}
enum class Mode { manual, pairing, confirm, pinned, blocked };
struct Snapshot {
    Mode mode=Mode::manual;
    Pin pin{};
    ULONGLONG until=0;
};
inline std::mutex lock;
inline Snapshot current;
inline Snapshot snapshot(){
    std::lock_guard<std::mutex> guard(lock);
    if(current.until && GetTickCount64()>=current.until)current={};
    return current;
}
inline void load(){
    try{if(auto p=read(location()))current={Mode::pinned,*p,0};}
    catch(...){current.mode=Mode::blocked;}
}
inline bool accepts(const Snapshot &s,const Pin &candidate){
    return s.mode==Mode::pinned && s.pin==candidate;
}
inline void handshake(Session &link,uint32_t id,uint32_t nonce,ULONGLONG deadline,const Snapshot &start){
    auto challenge=frame(id,nonce,0x84,true);
    require(!BCryptGenRandom(nullptr,challenge.data()+13,32,BCRYPT_USE_SYSTEM_PREFERRED_RNG),"trustRandom");
    auto check=[&]{
        require(w3::consoleReady() && !quitting,"trustDesktop");
        require(GetTickCount64()<deadline,"trustTimeout");
    };
    check();
    link.transfer(10,challenge,deadline);
    Proof proof;
    for(auto &part:proof){
        check();part.resize(63);link.transfer(0x8b,part,deadline);
    }
    auto fingerprint=verify(id,nonce,challenge,proof);
    check();
    if(start.mode==Mode::pairing){
        std::lock_guard<std::mutex> guard(lock);
        if(current.mode==Mode::pairing && start.until==current.until && GetTickCount64()<current.until){
            current.mode=Mode::confirm;current.pin=fingerprint;
        }
        throw Failure{"trustAwaitConfirmation",0};
    }
    require(accepts(start,fingerprint) && accepts(snapshot(),fingerprint) && read(location())==fingerprint,"trustMismatch");
    auto reply=frame(id,nonce,0x89,true);
    check();link.transfer(10,reply,deadline);check();
}
inline void append(HMENU menu,const Snapshot &s){
    switch(s.mode){
    case Mode::manual:AppendMenuW(menu,MF_STRING,9,L"配對 Mac 以自動連線…");break;
    case Mode::blocked:AppendMenuW(menu,MF_GRAYED,0,L"配對記錄異常，已暫停連線");break;
    case Mode::pinned:AppendMenuW(menu,MF_STRING,11,L"撤銷 Mac 信任並結束 NativeKM…");break;
    case Mode::confirm:AppendMenuW(menu,MF_STRING,10,L"核對 Mac 配對碼…");[[fallthrough]];
    case Mode::pairing:AppendMenuW(menu,MF_STRING,12,L"取消配對");break;
    }
}
inline void choose(HWND window,int choice,const Snapshot &before){
    if(!w3::consoleReady() || quitting)return;
    std::wstring message;
    if(choice==9 && before.mode==Mode::manual)
        message=L"請先在 Mac 的 KM 建立配對碼。開始後會中斷目前連線，請於兩分鐘內再開啟此選單核對。";
    else if(choice==10 && before.mode==Mode::confirm){
        auto digits=code(before.pin);
        message=L"請在 Mac 的 KM 比對全部配對碼：\n"+std::wstring(digits.begin(),digits.end())+
            L"\n完全相同才可同意。之後登入及重連將自動允許這台 Mac 操作鍵鼠、同步剪貼簿、瀏覽資料夾及傳檔。";
    }else if(choice==11 && before.mode==Mode::pinned)
        message=L"撤銷這台 Mac 的自動連線並結束 NativeKM？進行中的傳輸將中斷。";
    else if(choice!=12 || (before.mode!=Mode::pairing && before.mode!=Mode::confirm))return;
    if(!message.empty() && MessageBoxW(window,message.c_str(),L"NativeKM",MB_YESNO|MB_DEFBUTTON2)!=IDYES)return;
    try{
        std::lock_guard<std::mutex> guard(lock);
        require(!quitting && w3::consoleReady() && current.mode==before.mode && current.pin==before.pin &&
                current.until==before.until && (!before.until || GetTickCount64()<before.until),"trustExpired");
        if(choice==11){forget(location(),before.pin);quitting=true;return;}
        if(choice==10){save(location(),before.pin);current={Mode::pinned,before.pin,0};return;}
        approved=false;
        current=choice==9?Snapshot{Mode::pairing,{},GetTickCount64()+120000}:Snapshot{};
    }catch(...){MessageBoxW(window,L"配對狀態已變更或無法更新，請重新確認。",L"NativeKM",MB_OK|MB_ICONWARNING);}
}
inline void tests(){
    w5::Stage tmp;
    auto path=tmp.root+L"\\synthetic.pin";
    Pin p{};p[1]=7;
    auto other=p;other[31]=1;
    require(!read(path),"trustInitial");
    save(path,p);
    bool collision=false,changed=false;
    try{save(path,other);}catch(const Failure &){collision=true;}
    try{forget(path,other);}catch(const Failure &){changed=true;}
    require(collision && changed && read(path)==p && accepts({Mode::pinned,p,0},p) &&
            !accepts({Mode::pinned,p,0},other) && !accepts({Mode::confirm,p,1},p),"trustDenied");
    forget(path,p);
    require(!read(path),"trustRevoke");
    puts("PASS W8 isolated trust store, collision, wrong pin, pending and revoke");
}
inline void vectorTest(std::ifstream &src,uint32_t id){
    Proof proof;
    for(auto &part:proof){
        part.resize(63);
        require(bool(src.read(reinterpret_cast<char*>(part.data()),63)),"trustVector");
    }
    auto challenge=frame(id,1,0x84,true);challenge[13]=1;
    auto pin=verify(id,1,challenge,proof);
    auto expected=code(pin);
    std::string actual(expected.size(),' ');
    require(bool(src.read(actual.data(),std::streamsize(actual.size()))) && actual==expected,"trustCode");
    auto reject=[&](const Bytes &b,const Proof &frames){
        try{verify(id,1,b,frames);}catch(const Failure &){return;}
        throw Failure{"trustInvalidAccepted",0};
    };
    auto stale=challenge;stale[14]^=1;reject(stale,proof);
    for(size_t i=0;i<4;i++){
        auto bad=proof;bad[i][13]^=1;reject(challenge,bad);
        bad=proof;bad[i][62]^=1;reject(challenge,bad);
    }
    std::swap(proof[1],proof[2]);reject(challenge,proof);
}
}
