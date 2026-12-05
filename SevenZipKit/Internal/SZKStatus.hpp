//
//  SZKStatus.hpp
//  SevenZipKit
//
//  Turning engine HRESULTs into our Status vocabulary. Shared by the C++
//  translation units; speaks 7-Zip types, so never include it from Obj-C.
//

#ifndef SZKStatus_hpp
#define SZKStatus_hpp

#include <cstring>
#include <string>

#include "Common/MyString.h"
#include "Common/StringConvert.h"
#include "SZKArchiveCore.hpp"

namespace szk {

/// Maps an engine HRESULT onto a Result.
///
/// The password flags matter because 7-Zip cannot always tell a wrong password
/// from corrupt data -- with an encrypted header the two look identical. What
/// it can tell us is whether a password was involved, and that is enough to
/// give the caller a useful answer.
Result ResultFromHRESULT(HRESULT hr, bool passwordWasAsked, bool passwordWasSupplied,
                         bool passwordUnavailable);

// --- passwords -------------------------------------------------------------

/// Passwords sit in std::string / UString buffers on their way to the engine.
/// memset_s is the one wipe the optimiser may not drop.
inline void Wipe(std::string &text)
{
    if (!text.empty()) {
        memset_s(&text[0], text.size(), 0, text.size());
    }
}

inline void Wipe(UString &text)
{
    if (text.Len() != 0) {
        memset_s(text.GetBuf(), text.Len() * sizeof(wchar_t), 0, text.Len() * sizeof(wchar_t));
    }
}

template <typename T>
struct ScopedWipe {
    T &value;
    ~ScopedWipe() noexcept { Wipe(value); }
};

/// Hands the password to the engine as a BSTR, wiping our own copies.
inline HRESULT PasswordToBstr(std::string &supplied, BSTR *password)
{
    ScopedWipe<std::string> wipeSupplied{supplied};
    UString wide = GetUnicodeString(supplied.c_str(), CP_UTF8);
    ScopedWipe<UString> wipeWide{wide};
    return StringToBstr(wide, password);
}

}  // namespace szk

#endif /* SZKStatus_hpp */
