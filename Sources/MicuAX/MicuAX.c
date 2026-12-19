// SPDX-License-Identifier: MIT
#include "MicuAX.h"

// Keep the macOS 26 SDK buildable. Never guess the value for all applications.
CFStringRef _Nullable MicuAXAllApplications(void) {
#if defined(__MAC_27_3) && __MAC_OS_X_VERSION_MAX_ALLOWED >= __MAC_27_3
    if (__builtin_available(macOS 27.3, *)) return kAXTrustedCheckTargetAllApplications;
#endif
    return NULL;
}

CFStringRef _Nonnull MicuAXTargetKey(void) {
#if defined(__MAC_27_3) && __MAC_OS_X_VERSION_MAX_ALLOWED >= __MAC_27_3
    if (__builtin_available(macOS 27.3, *)) return kAXTrustedCheckOptionTargetBundleIdentifier;
#endif
    return CFSTR("AXTrustedCheckOptionTargetBundleIdentifier");
}

CFStringRef _Nonnull MicuAXPromptKey(void) {
    return kAXTrustedCheckOptionPrompt;
}
