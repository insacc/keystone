// Plays AAC audio in Media Source Extensions pages (YouTube live streams), which
// the official CEF builds cannot decode. See docs/phases/02-enginekit.md.
#ifndef KEYSTONE_AAC_SUPPORT_H
#define KEYSTONE_AAC_SUPPORT_H

#include "include/cef_app.h"

namespace ks {

/// The helper processes' CefApp: installs the AAC support in every page and frame,
/// and DevToolsHost in Keystone's docked DevTools frontends (DevToolsHostBinding.h).
CefRefPtr<CefApp> CreateHelperApp();

}  // namespace ks

#endif
