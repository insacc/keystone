// Shared C++ internals of the CEF bridge. Not part of the public header.
#pragma once

#import "CEFBridge.h"

#include <string>

#include "include/cef_browser.h"
#include "include/cef_request_context.h"

namespace ks {

/// Every browser (tabs, popups, DevTools) is tracked so quitting can close them all.
void RegisterBrowser(CefRefPtr<CefBrowser> browser);
void UnregisterBrowser(CefRefPtr<CefBrowser> browser);
bool IsQuitting();

/// Thread-safe snapshot of the current request filter (may be nil).
KSRequestFilterBlock CurrentRequestFilter();

inline NSString *Str(const CefString &value) {
    return [NSString stringWithUTF8String:value.ToString().c_str()] ?: @"";
}

inline std::string Std(NSString *value) {
    return value ? std::string(value.UTF8String) : std::string();
}

}  // namespace ks

namespace ks {

/// Writes any pending DevTools preference change now (KSDevToolsFrontend.mm). Called on quit.
void FlushDevToolsPreferences();

}  // namespace ks

@interface KSProfile ()
- (CefRefPtr<CefRequestContext>)cefContext;
@end

@class KSDevToolsFrontend;

/// What the docked DevTools frontend (KSDevToolsFrontend.mm) uses of its inspected view.
@interface KSBrowserView ()
/// CEF's view of the page browser, nil while there is none.
- (NSView *)ks_pageEngineView;
/// Sends a raw DevTools protocol message (SendDevToolsMessage). NO if there is no browser.
- (BOOL)ks_sendDevToolsRaw:(const std::string &)message;
/// The frontend closed; the view drops it and lays the page out full-size.
- (void)ks_devToolsFrontendClosed:(KSDevToolsFrontend *)frontend;
@end
