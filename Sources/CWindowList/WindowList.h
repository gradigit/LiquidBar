#pragma once
#include <CoreGraphics/CoreGraphics.h>

// CGWindowListCreate is public C API. Its CFArray stores integer IDs in
// pointer slots, not CF objects, so it must never be bridged to NSArray.
static inline CFArrayRef _Nullable LBCopyOnScreenWindowIDs(void) CF_RETURNS_RETAINED {
    return CGWindowListCreate(kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements,
                              kCGNullWindowID);
}

static inline CGWindowID LBWindowIDAtIndex(CFArrayRef _Nonnull ids, CFIndex index) {
    return (CGWindowID)(uintptr_t)CFArrayGetValueAtIndex(ids, index);
}
