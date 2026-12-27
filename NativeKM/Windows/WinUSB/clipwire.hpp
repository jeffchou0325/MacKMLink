#pragma once
#include "switch.hpp"
#include <bcrypt.h>
#include <optional>
#include <cstring>

namespace km::clip {
constexpr uint32_t limit=8u*1024u*1024u, textUnits=65000;
using Digest=std::array<uint8_t,32>;
struct Item { uint8_t kind; Bytes bytes; };
inline Digest digest(const Item &a){
    Digest out{};
    BCRYPT_ALG_HANDLE provider=nullptr;
    require(BCryptOpenAlgorithmProvider(&provider,BCRYPT_SHA256_ALGORITHM,nullptr,0)==0,"hashProvider");
    auto status=BCryptHash(provider,nullptr,0,const_cast<PUCHAR>(a.bytes.data()),
                         ULONG(a.bytes.size()),out.data(),ULONG(out.size()));
    BCryptCloseAlgorithmProvider(provider,0);
    require(status==0,"hash");
    return out;
}
inline void put(Bytes &b,size_t i,uint32_t v){
    for(size_t j=0;j<4;j++)b.at(i+j)=uint8_t(v>>(8*j));
}
inline bool sizeOK(unsigned kind,size_t length){
    return length && ((kind==1 && length<=capacity) || (kind==2 && length>=44 && length<=limit));
}
struct Meta {
    uint8_t kind=0;
    uint32_t length=0,first=0,index=0;
    Digest hash{};
    uint32_t count()const{return uint32_t((length+capacity-1)/capacity);}
    bool same(const Meta &o)const{
        return kind==o.kind && length==o.length && first==o.first && hash==o.hash;
    }
};
inline Bytes notice(uint32_t id,uint32_t seq,bool windows,uint8_t state,const Meta &m,uint32_t ack,bool test){
    auto b=w2::pulse(id,seq,windows);
    b[10]=test?0xd4:0xc4;b[11]=state;b[12]=m.kind;
    put(b,13,m.length);put(b,17,m.first);put(b,21,m.index);
    std::copy(m.hash.begin(),m.hash.end(),b.begin()+25);put(b,57,ack);
    return b;
}
inline Meta parseNotice(const Bytes &b,uint32_t id,uint32_t seq,bool windows,bool test){
    require(b.size()==63 && b[11]<=2,"noticeShape");
    Meta m{};
    if(b[12]){
        m.kind=b[12];m.length=word(&b[13]);m.first=word(&b[17]);m.index=word(&b[21]);
        std::copy_n(b.begin()+25,32,m.hash.begin());
        require(b[11]==1 && sizeOK(m.kind,m.length) && m.first && m.first<=seq &&
                m.index==seq-m.first && m.index<m.count(),"noticeRange");
    }
    auto ack=word(&b[57]);
    require(ack<seq,"noticeAck");
    require(word(&b[2])==id,"noticeID");
    require(word(&b[6])==seq,"noticeSequence");
    require(b[10]==(test?0xd4:0xc4),"noticeMode");
    require(b==notice(id,seq,!windows,b[11],m,ack,test),"noticeShapeMismatch");
    return m;
}

inline Bytes slice(const Bytes &src,const Meta &m,uint32_t id,uint32_t seq){
    size_t off=m.index*capacity;
    require(src.size()==m.length && off<src.size(),"slice");
    Bytes body(src.begin()+off,src.begin()+std::min(src.size(),off+capacity));
    return encode({seq,id,m.index,m.count(),uint32_t(body.size())},body);
}
inline void append(Bytes &dst,const Bytes &frame,const Meta &m,uint32_t id,uint32_t seq){
    Header h{};
    require(parse(frame,h) && h.serial==seq && h.message==id && h.index==m.index &&
            h.count==m.count() && dst.size()==m.index*capacity && dst.size()<m.length &&
            h.length==std::min(capacity,size_t(m.length)-dst.size()),"frameShape");
    require(std::all_of(frame.begin()+20+h.length,frame.end()-20,[](uint8_t v){return !v;}),"framePad");
    dst.insert(dst.end(),frame.begin()+20,frame.begin()+20+h.length);
}

inline Bytes utf8(const std::wstring &s){
    require(!s.empty() && s.size()<=textUnits && s.find(L'\0')==std::wstring::npos,"textSize");
    const int n=WideCharToMultiByte(CP_UTF8,WC_ERR_INVALID_CHARS,s.data(),int(s.size()),nullptr,0,nullptr,nullptr);
    require(n>0 && size_t(n)<=capacity,"invalidUTF16");
    Bytes out(n);
    require(WideCharToMultiByte(CP_UTF8,WC_ERR_INVALID_CHARS,s.data(),int(s.size()),
            reinterpret_cast<char*>(out.data()),n,nullptr,nullptr)==n,"utf8");
    return out;
}
inline std::wstring unicode(const Bytes &b){
    require(sizeOK(1,b.size()) && std::find(b.begin(),b.end(),0)==b.end(),"invalidText");
    auto p=reinterpret_cast<const char*>(b.data());
    int n=MultiByteToWideChar(CP_UTF8,MB_ERR_INVALID_CHARS,p,int(b.size()),nullptr,0);
    require(n>0 && unsigned(n)<=textUnits,"invalidUTF8");
    std::wstring s(n,0);
    require(MultiByteToWideChar(CP_UTF8,MB_ERR_INVALID_CHARS,p,int(b.size()),s.data(),n)==n,"unicode");
    return s;
}
// Canonical wire images: bottom-up, opaque 24-bit BI_RGB with zero padding.
// Only RGB samples are copied; alpha/reserved bytes, memory slack and profiles never travel.
// Only the three standard BGRX masks following a 40-byte BITMAPINFOHEADER.
// The canonical wire representation remains a 24-bit uncompressed DIB.
inline size_t pixelsAt(const uint8_t *p,size_t length){
    require(length>=40 && word(p)==40,"dibHeader");
    if(!word(p+16))return 40;
    require(word(p+16)==3 && p[14]==32 && !p[15] && length>=52 &&
        word(p+40)==0x00ff0000 && word(p+44)==0x0000ff00 && word(p+48)==0x000000ff,"dibMasks");
    return 52;
}
inline Bytes dib(const uint8_t *p,size_t length){
    require(sizeOK(2,length) && word(p)==40 && p[12]==1 && !p[13] &&
            (p[14]==24 || p[14]==32) && !p[15] && !word(p+32),"dibFormat");
    auto offset=pixelsAt(p,length);
    auto w=word(p+4);
    int32_t signedH=int32_t(word(p+8));
    require(w && w<=8192 && signedH && signedH>=-8192 && signedH<=8192,"dimensions");
    auto h=uint32_t(std::abs(signedH));
    unsigned step=p[14]/8, stride=(w*step+3)&~3u,row=(w*3+3)&~3u;
    require(w*h<=16777216 && offset+stride*h==length && (!word(p+20)||word(p+20)==stride*h),"dibSize");
    Bytes out(40+row*h);
    put(out,0,40);put(out,4,w);put(out,8,h);out[12]=1;out[14]=24;put(out,20,row*h);
    for(unsigned y=0;y<h;y++){
        auto src=p+offset+(signedH>0?y:h-1-y)*stride;
        auto dst=out.data()+40+y*row;
        for(unsigned x=0;x<w;x++)std::memcpy(dst+x*3,src+x*step,3);
    }
    return out;
}
inline void validate(const Item &item){
    require(sizeOK(item.kind,item.bytes.size()),"item");
    if(item.kind==1)require(utf8(unicode(item.bytes))==item.bytes,"textRoundtrip");
    else require(dib(item.bytes.data(),item.bytes.size())==item.bytes,"canonicalDib");
}
inline Item pattern(bool win){
    constexpr unsigned w=513,h=257,row=(w*3+3)&~3u;
    Bytes b(40+row*h);
    put(b,0,40);put(b,4,w);put(b,8,h);b[12]=1;b[14]=24;put(b,20,row*h);
    for(unsigned y=0;y<h;y++)for(unsigned x=0;x<w*3;x++)
        b[40+y*row+x]=uint8_t((win?101:17)+x+7*y);
    return {2,std::move(b)};
}
inline Item example(bool win,bool image){
    if(image)return pattern(win);
    return {1,utf8(win?L"NativeKM Win 中文\r\n\U0001F642":L"NativeKM Mac 中文\r\n\U0001F642")};
}
}
