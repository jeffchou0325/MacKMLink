#pragma once
#include <atomic>
#include <cstdint>
#include <string_view>

namespace km::shellfile {
// Reject a different PID unless the foreground Explorer has been independently
// verified. Desktop list focus is checked separately, never by window title.
struct ExplorerOwners {
    uint32_t desktop=0,foreground=0;
    bool accepts(uint32_t caller)const{
        return desktop && foreground && caller && (caller==desktop || caller==foreground);
    }
    static bool validWindow(uint32_t owner,uint32_t desktopPid,bool desktopView,
                            bool cabinet,bool independentVerified){
        if(!owner || !desktopPid)return false;
        if(desktopView)return owner==desktopPid;
        return cabinet && (owner==desktopPid || independentVerified);
    }
};

// One instance per offer. Never retain clipboard data, file paths or PIDs.
enum class Step { publishing, published, started, content, requested, receiving, verified,
                  stream, read, skipped, hotkey };
enum class Refusal { none, init, publish, changed, format, index, medium, beforeStart,
                     rpcInactive, rpcUnavailable, noCaller, foreground, identity, caller,
                     console, phase, directory, moved, cancelled, stream, read };
enum class Dialog { none, owner, stale, noBar, noCancel, interactive, directUI, changed, matched,
                    unavailable, noCopy, noItem, directMatched };

// Names are inspected transiently. Never use a displayed path for routing.
struct CopyEvidence {
    unsigned bars=0,cancels=0;
    bool copy=false,item=false,conflict=false;
    static std::wstring_view trim(std::wstring_view s){
        constexpr std::wstring_view marks=L" \t\r\n\u200e\u200f\u202a\u202c";
        const auto first=s.find_first_not_of(marks);
        return first==s.npos?std::wstring_view{}:s.substr(first,s.find_last_not_of(marks)-first+1);
    }
    static bool destination(std::wstring_view text,std::wstring_view folder){
        // Require the whole destination after the direction marker, never a
        // path prefix, a source location, or a fragment of a longer name.
        if(folder.empty())return false;
        for(std::wstring_view marker:{L" to ",L"到",L"至"}){
            const auto pos=text.find(marker);
            if(pos!=text.npos && trim(text.substr(pos+marker.size()))==folder)return true;
        }
        return false;
    }
    void label(std::wstring_view text,std::wstring_view leaf,std::wstring_view folder){
        text=trim(text);
        if(text.empty())return;
        if(text==leaf){item=true;return;}
        for(auto word:{L"取代",L"覆寫",L"替换",L"覆盖",L"Replace",L"replace",L"Overwrite",L"overwrite"})
            if(text.find(word)!=text.npos)conflict=true;
        bool copying=false;
        for(auto word:{L"複製",L"复制",L"Copying",L"copying",L"Preparing to copy"})
            if(text.find(word)!=text.npos)copying=true;
        copy|=copying;
        // A bare folder name, substring or unrelated progress bar is insufficient.
        if(copying && destination(text,folder))item=true;
    }
    Dialog result()const{
        if(conflict || bars>1 || cancels>1)return Dialog::interactive;
        if(!bars)return Dialog::noBar;
        if(!cancels)return Dialog::noCancel;
        if(!copy)return Dialog::noCopy;
        return item?Dialog::directMatched:Dialog::noItem;
    }
};
inline Dialog progressControls(unsigned bars,unsigned cancels,bool other,bool directUI){
    if(directUI)return Dialog::directUI;
    if(other || bars>1 || cancels>1)return Dialog::interactive;
    if(!bars)return Dialog::noBar;
    if(!cancels)return Dialog::noCancel;
    return Dialog::matched;
}
struct Trace {
    std::atomic<Dialog> dialog{Dialog::none};
    std::atomic<Step> step{Step::publishing};
    std::atomic<Refusal> first{Refusal::none};
    void reject(Refusal reason){
        auto empty=Refusal::none;
        first.compare_exchange_strong(empty,reason);
    }
};

// A single offer belongs to one control grant. The USB thread alone advances
// requested -> receiving -> verified. The STA never reads the live USB pipes.
enum class Phase { publishing, offered, requested, receiving, verified, hotkey, cancelled };
inline bool progressStillBound(Phase phase,uint32_t revision,uint32_t current,
                               bool surveyed,bool existed,bool replaced){
    return phase==Phase::verified && revision && revision==current && surveyed && !existed && !replaced;
}
struct OfferGate {
    std::atomic<Phase> phase{Phase::publishing};
    std::atomic<uint32_t> revision{0};
    bool change(Phase from,Phase to){return phase.compare_exchange_strong(from,to);}
    bool publish(uint32_t seq){
        uint32_t empty=0;
        return seq && revision.compare_exchange_strong(empty,seq) && change(Phase::publishing,Phase::offered);
    }
    bool request(uint32_t seq,uint32_t caller,uint32_t shell,bool focus,uint32_t verifiedFront=0){
        const ExplorerOwners owners{shell,verifiedFront?verifiedFront:shell};
        return seq && seq==revision && owners.accepts(caller) && focus &&
            change(Phase::offered,Phase::requested);
    }
    bool claim(uint32_t seq){
        return seq && revision==seq && change(Phase::requested,Phase::receiving);
    }
    bool hotkey(){return change(Phase::offered,Phase::hotkey);}
    void cancel(){phase=Phase::cancelled;}
};
}
