#pragma once
#include <string>
#include <string_view>

namespace km::w6 {
inline bool defaultLoginLocation(std::wstring_view path,std::wstring_view local){
    constexpr std::wstring_view fixed=L"\\Builds\\Windows\\NativeKM.exe";
    constexpr std::wstring_view installed=L"\\NativeKM\\NativeKM.exe";
    return (path.size()>fixed.size() && path.substr(path.size()-fixed.size())==fixed) ||
           (!local.empty() && path.size()==local.size()+installed.size() &&
            path.substr(0,local.size())==local && path.substr(local.size())==installed);
}

// Record the first decision even if an old shortcut already exists. A later
// manual removal must never be interpreted as a fresh installation.
template<class FirstRun,class Missing,class Enable>
inline void firstLoginDefault(bool eligible,FirstRun first,Missing missing,Enable enable){
    if(eligible && first() && missing())enable();
}
}
