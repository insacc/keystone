#pragma once

#include "include/cef_browser.h"
#include "include/cef_process_message.h"
#include "include/cef_v8.h"
#include "include/cef_values.h"

namespace ks {
void InstallPasskeys(CefRefPtr<CefV8Context> context);
void ReleasePasskeys(CefRefPtr<CefV8Context> context);
bool HandlePasskeyReply(CefRefPtr<CefFrame> frame, CefRefPtr<CefProcessMessage> message);
}
