#include "DevToolsHostBinding.h"

#include <cstdio>
#include <map>
#include <string>

#include "include/cef_parser.h"

namespace ks {
namespace {

constexpr char kFrontendFlag[] = "ks.devtoolsFrontend";
constexpr char kFrontendURLPrefix[] = "devtools://devtools/";
constexpr char kCompatibilityScriptURL[] = "devtools://devtools/bundled/devtools_compatibility.js";

/// What the browser process told us about one frontend browser.
struct FrontendInfo {
    std::string selection_background = "rgba(0, 99, 225, 0.8)";
    std::string selection_foreground = "#ffffff";
    std::string inactive_selection_background = "rgba(128, 128, 128, 0.3)";
    double zoom_factor = 1;
};

/// Renderer main thread only.
std::map<int, FrontendInfo> &Frontends() {
    static std::map<int, FrontendInfo> frontends;
    return frontends;
}

FrontendInfo *FrontendFor(CefRefPtr<CefBrowser> browser) {
    if (!browser) return nullptr;
    auto it = Frontends().find(browser->GetIdentifier());
    return it == Frontends().end() ? nullptr : &it->second;
}

bool IsFrontendURL(const std::string &url) {
    return url.rfind(kFrontendURLPrefix, 0) == 0;
}

void SendToBrowser(CefRefPtr<CefFrame> frame, const char *name, const std::string &text) {
    CefRefPtr<CefProcessMessage> message = CefProcessMessage::Create(name);
    message->GetArgumentList()->SetString(0, text);
    frame->SendProcessMessage(PID_BROWSER, message);
}

/// JSON.stringify / JSON.parse of the current context.
CefRefPtr<CefV8Value> JSONFunction(CefRefPtr<CefV8Context> context, const char *name) {
    CefRefPtr<CefV8Value> json = context->GetGlobal()->GetValue("JSON");
    if (!json || !json->IsObject()) return nullptr;
    CefRefPtr<CefV8Value> function = json->GetValue(name);
    return function && function->IsFunction() ? function : nullptr;
}

CefRefPtr<CefV8Value> ToV8(CefRefPtr<CefV8Context> context, CefRefPtr<CefValue> value) {
    switch (value->GetType()) {
        case VTYPE_BOOL: return CefV8Value::CreateBool(value->GetBool());
        case VTYPE_INT: return CefV8Value::CreateInt(value->GetInt());
        case VTYPE_DOUBLE: return CefV8Value::CreateDouble(value->GetDouble());
        case VTYPE_STRING: return CefV8Value::CreateString(value->GetString());
        case VTYPE_DICTIONARY:
        case VTYPE_LIST: {
            CefRefPtr<CefV8Value> parse = JSONFunction(context, "parse");
            if (!parse) return CefV8Value::CreateNull();
            CefRefPtr<CefV8Value> parsed =
                parse->ExecuteFunction(nullptr, {CefV8Value::CreateString(CefWriteJSON(value, JSON_WRITER_DEFAULT))});
            return parsed ? parsed : CefV8Value::CreateNull();
        }
        default: return CefV8Value::CreateNull();
    }
}

double NumberIn(const CefRefPtr<CefV8Value> &value) {
    return value->IsDouble() || value->IsInt() || value->IsUInt() ? value->GetDoubleValue() : 0;
}

/// The native functions behind window.DevToolsHost.
class HostFunctions : public CefV8Handler {
public:
    HostFunctions() = default;

    bool Execute(const CefString &name, CefRefPtr<CefV8Value>, const CefV8ValueList &arguments,
                 CefRefPtr<CefV8Value> &result, CefString &) override {
        CefRefPtr<CefV8Context> context = CefV8Context::GetCurrentContext();
        CefRefPtr<CefFrame> frame = context ? context->GetFrame() : nullptr;
        FrontendInfo *info = context ? FrontendFor(context->GetBrowser()) : nullptr;
        if (!frame || !info) return false;

        if (name == "sendMessageToEmbedder") {
            if (arguments.empty() || !arguments[0]->IsString()) return false;
            SendToBrowser(frame, "ks.devtools.embedder", arguments[0]->GetStringValue());
        } else if (name == "copyText") {
            bool hasText = !arguments.empty() && arguments[0]->IsString();
            SendToBrowser(frame, "ks.devtools.copy", hasText ? arguments[0]->GetStringValue().ToString() : "");
        } else if (name == "showContextMenuAtPoint") {
            ShowContextMenu(context, frame, arguments);
        } else if (name == "platform") {
            result = CefV8Value::CreateString("mac");
        } else if (name == "isHostedMode") {
            result = CefV8Value::CreateBool(false);
        } else if (name == "zoomFactor") {
            result = CefV8Value::CreateDouble(info->zoom_factor);
        } else if (name == "getSelectionBackgroundColor") {
            result = CefV8Value::CreateString(info->selection_background);
        } else if (name == "getSelectionForegroundColor") {
            result = CefV8Value::CreateString(info->selection_foreground);
        } else if (name == "getInactiveSelectionBackgroundColor") {
            result = CefV8Value::CreateString(info->inactive_selection_background);
        } else {
            return false;
        }
        if (!result) result = CefV8Value::CreateUndefined();
        return true;
    }

private:
    static void ShowContextMenu(CefRefPtr<CefV8Context> context, CefRefPtr<CefFrame> frame,
                                const CefV8ValueList &arguments) {
        if (arguments.size() < 3) return;
        CefRefPtr<CefV8Value> stringify = JSONFunction(context, "stringify");
        if (!stringify) return;
        CefRefPtr<CefV8Value> items = stringify->ExecuteFunction(nullptr, {arguments[2]});
        if (!items || !items->IsString()) return;
        CefRefPtr<CefProcessMessage> message = CefProcessMessage::Create("ks.devtools.contextMenu");
        CefRefPtr<CefListValue> list = message->GetArgumentList();
        list->SetDouble(0, NumberIn(arguments[0]));
        list->SetDouble(1, NumberIn(arguments[1]));
        list->SetString(2, items->GetStringValue());
        frame->SendProcessMessage(PID_BROWSER, message);
    }

    IMPLEMENT_REFCOUNTING(HostFunctions);
    DISALLOW_COPY_AND_ASSIGN(HostFunctions);
};

constexpr const char *kHostFunctionNames[] = {
    "sendMessageToEmbedder",
    "copyText",
    "showContextMenuAtPoint",
    "platform",
    "isHostedMode",
    "zoomFactor",
    "getSelectionBackgroundColor",
    "getSelectionForegroundColor",
    "getInactiveSelectionBackgroundColor",
};

/// Calls window.DevToolsAPI[method](...arguments) in the frame's context.
void CallDevToolsAPI(CefRefPtr<CefFrame> frame, CefRefPtr<CefListValue> list) {
    if (list->GetSize() < 1 || list->GetType(0) != VTYPE_STRING) return;
    CefRefPtr<CefV8Context> context = frame->GetV8Context();
    if (!context || !context->Enter()) return;
    CefRefPtr<CefV8Value> api = context->GetGlobal()->GetValue("DevToolsAPI");
    CefRefPtr<CefV8Value> function = api && api->IsObject() ? api->GetValue(list->GetString(0)) : nullptr;
    if (function && function->IsFunction()) {
        CefV8ValueList arguments;
        for (size_t index = 1; index < list->GetSize(); ++index) {
            arguments.push_back(ToV8(context, list->GetValue(index)));
        }
        function->ExecuteFunction(api, arguments);
    }
    context->Exit();
}

}  // namespace

bool RegisterDevToolsFrontend(CefRefPtr<CefBrowser> browser, CefRefPtr<CefDictionaryValue> extra_info) {
    if (!browser || !extra_info || extra_info->GetType(kFrontendFlag) != VTYPE_BOOL ||
        !extra_info->GetBool(kFrontendFlag)) {
        return false;
    }
    FrontendInfo info;
    auto copy = [&](const char *key, std::string &target) {
        if (extra_info->GetType(key) == VTYPE_STRING) target = extra_info->GetString(key);
    };
    copy("ks.selectionBackground", info.selection_background);
    copy("ks.selectionForeground", info.selection_foreground);
    copy("ks.inactiveSelectionBackground", info.inactive_selection_background);
    if (extra_info->GetType("ks.zoomFactor") == VTYPE_DOUBLE) info.zoom_factor = extra_info->GetDouble("ks.zoomFactor");
    Frontends()[browser->GetIdentifier()] = info;
    return true;
}

void UnregisterDevToolsFrontend(CefRefPtr<CefBrowser> browser) {
    if (browser) Frontends().erase(browser->GetIdentifier());
}

bool ShouldInstallDevToolsHost(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame) {
    return FrontendFor(browser) && frame && frame->IsMain() && IsFrontendURL(frame->GetURL());
}

void InstallDevToolsHost(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                         CefRefPtr<CefV8Context> context) {
    if (!ShouldInstallDevToolsHost(browser, frame)) return;
    CefRefPtr<CefV8Handler> functions = new HostFunctions();
    CefRefPtr<CefV8Value> host = CefV8Value::CreateObject(nullptr, nullptr);
    for (const char *name : kHostFunctionNames) {
        host->SetValue(name, CefV8Value::CreateFunction(name, functions), V8_PROPERTY_ATTRIBUTE_READONLY);
    }
    context->GetGlobal()->SetValue("DevToolsHost", host, V8_PROPERTY_ATTRIBUTE_READONLY);

    // Chrome passes this script from the browser process; here the frontend's own
    // origin serves it, so a synchronous request reads it before any page script runs.
    std::string load = std::string("(function () { const request = new XMLHttpRequest(); request.open('GET', '") +
                       kCompatibilityScriptURL +
                       "', false); request.send(); return request.responseText || ''; })()";
    CefRefPtr<CefV8Value> source;
    CefRefPtr<CefV8Exception> exception;
    if (!context->Eval(load, "keystone:devtools-host", 1, source, exception) || !source || !source->IsString() ||
        source->GetStringValue().empty()) {
        std::fprintf(stderr, "Keystone: could not load %s: %s\n", kCompatibilityScriptURL,
                     exception ? exception->GetMessage().ToString().c_str() : "empty response");
        return;
    }
    CefRefPtr<CefV8Value> ignored;
    exception = nullptr;
    if (!context->Eval(source->GetStringValue(), kCompatibilityScriptURL, 1, ignored, exception)) {
        std::fprintf(stderr, "Keystone: devtools_compatibility.js failed: %s\n",
                     exception ? exception->GetMessage().ToString().c_str() : "unknown error");
    }
}

bool HandleDevToolsProcessMessage(CefRefPtr<CefFrame> frame, CefRefPtr<CefProcessMessage> message) {
    std::string name = message->GetName();
    if (name.rfind("ks.devtools.", 0) != 0) return false;
    CefRefPtr<CefBrowser> browser = frame ? frame->GetBrowser() : nullptr;
    FrontendInfo *info = FrontendFor(browser);
    if (!info || !frame->IsMain() || !IsFrontendURL(frame->GetURL())) return true;
    CefRefPtr<CefListValue> list = message->GetArgumentList();
    if (name == "ks.devtools.call") {
        CallDevToolsAPI(frame, list);
    } else if (name == "ks.devtools.zoom" && list->GetSize() > 0 && list->GetType(0) == VTYPE_DOUBLE) {
        info->zoom_factor = list->GetDouble(0);
    }
    return true;
}

}  // namespace ks
