#pragma once
#include <cstdint>
#include <algorithm>
#include <array>
#include <vector>

namespace km {
using Bytes=std::vector<uint8_t>;
constexpr size_t frameSize=0x40000, capacity=frameSize-40;
struct Header { uint32_t serial,message,index,count,length; };
inline uint32_t word(const uint8_t *p){
    return uint32_t(p[0]) | uint32_t(p[1])<<8 | uint32_t(p[2])<<16 | uint32_t(p[3])<<24;
}
inline bool validHeader(const Header &h){
    return h.serial && h.message && h.index<h.count && h.length && h.length<=capacity;
}
inline bool parse(const Bytes &b,Header &out){
    if(b.size()!=frameSize || !std::equal(b.begin(),b.begin()+20,b.end()-20))return false;
    auto p=b.data();
    Header h{word(p),word(p+4),word(p+8),word(p+12),word(p+16)};
    if(!validHeader(h))return false;
    out=h;
    return true;
}
inline Bytes encode(Header h,const Bytes &payload){
    if(!validHeader(h) || payload.size()!=h.length) return {};
    Bytes b(frameSize);
    size_t offset=0;
    for(auto v:{h.serial,h.message,h.index,h.count,h.length})
        for(unsigned i=0;i<32;i+=8)b[offset++]=uint8_t(v>>i);
    std::copy(payload.begin(),payload.end(),b.begin()+20);
    std::copy_n(b.begin(),20,b.end()-20);
    return b;
}
inline Bytes beat(){
    Bytes b(63);b[0]=1;return b;
}
// Fixed synthetic packets only. No user data, XML, filenames or clipboard access.
constexpr std::array<uint32_t,3> sizes={37,4097,uint32_t(capacity)};
inline Bytes fixture(uint32_t seed,unsigned index,bool reply){
    if(!seed || index>=sizes.size())return {};
    Bytes p(sizes[index]);
    p[0]=0x39;
    p[1]=reply ? 0x57 : 0x4d;
    for(size_t j=2;j<p.size();++j)
        p[j]=uint8_t((seed>>(8*(j%4)))+(j*31)+index+(reply?83:0));
    return encode({index+1,seed,index,uint32_t(sizes.size()),sizes[index]},p);
}
inline bool matches(const Bytes &b,uint32_t seed,unsigned index,bool reply){
    Header h{};
    return parse(b,h) && h.message==seed && h.index==index && b==fixture(seed,index,reply);
}
}
