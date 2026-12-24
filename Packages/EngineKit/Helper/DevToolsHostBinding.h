// Renderer side of Keystone's docked DevTools (see KSDevToolsFrontend.mm in
// CEFBridge). Chrome gives its DevTools page a native `DevToolsHost` object and
// runs `devtools_compatibility.js` before the page's own scripts; CEF does not,
// so the helper does it for browsers the browser process marked as frontends.
#ifndef KEYSTONE_DEVTOOLS_HOST_BINDING_H
#define KEYSTONE_DEVTOOLS_HOST_BINDING_H

#include "include/cef_browser.h"
#include "include/cef_process_message.h"
#include "include/cef_v8.h"
#include "include/cef_values.h"

namespace ks {

/// Records a browser created with `ks.devtoolsFrontend = true` in its extra info.
/// Returns false (and records nothing) for every other browser.
bool RegisterDevToolsFrontend(CefRefPtr<CefBrowser> browser, CefRefPtr<CefDictionaryValue> extra_info);
void UnregisterDevToolsFrontend(CefRefPtr<CefBrowser> browser);

/// True only for a registered frontend browser's main frame showing devtools://devtools/.
bool ShouldInstallDevToolsHost(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame);

/// Defines `window.DevToolsHost`, then loads and runs devtools_compatibility.js.
void InstallDevToolsHost(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                         CefRefPtr<CefV8Context> context);

/// Handles `ks.devtools.*` messages from the browser process. Returns false for others.
bool HandleDevToolsProcessMessage(CefRefPtr<CefFrame> frame, CefRefPtr<CefProcessMessage> message);

}  // namespace ks

#endif
