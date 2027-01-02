#include "AACSupport.h"
#include "H264Probe.h"

#include <cstdint>

#include "AACShim.h"
#include "AACTranscoder.h"
#include "DevToolsHostBinding.h"
#include "PasskeyBinding.h"
#include "WebAuthnShim.h"
#include "include/cef_command_line.h"
#include "include/cef_render_process_handler.h"
#include "include/cef_v8.h"

namespace ks {
namespace {

/// Ties a transcoder's life to the JavaScript object that holds it.
class TranscoderHolder : public CefBaseRefCounted {
public:
    TranscoderHolder() : transcoder_(KSAACTranscoderCreate()) {}
    ~TranscoderHolder() override { KSAACTranscoderDestroy(transcoder_); }

    KSAACTranscoder *get() const { return transcoder_; }

private:
    KSAACTranscoder *transcoder_;

    IMPLEMENT_REFCOUNTING(TranscoderHolder);
    DISALLOW_COPY_AND_ASSIGN(TranscoderHolder);
};

KSAACTranscoder *TranscoderIn(const CefRefPtr<CefV8Value> &value) {
    if (!value->IsObject()) return nullptr;
    // Only objects made by "create" reach these functions; nothing else sets user data.
    auto holder = static_cast<TranscoderHolder *>(value->GetUserData().get());
    return holder ? holder->get() : nullptr;
}

/// create(), append(transcoder, buffer, offset, length) and reset(transcoder).
class TranscoderFunctions : public CefV8Handler {
public:
    TranscoderFunctions() = default;

    bool Execute(const CefString &name, CefRefPtr<CefV8Value>, const CefV8ValueList &arguments,
                 CefRefPtr<CefV8Value> &result, CefString &) override {
        if (name == "create") {
            result = CefV8Value::CreateObject(nullptr, nullptr);
            result->SetUserData(new TranscoderHolder());
            return true;
        }
        if (arguments.empty()) return false;
        KSAACTranscoder *transcoder = TranscoderIn(arguments[0]);
        if (!transcoder) return false;
        if (name == "reset") {
            KSAACTranscoderReset(transcoder);
            return true;
        }
        return Append(transcoder, arguments, result);
    }

private:
    static bool Append(KSAACTranscoder *transcoder, const CefV8ValueList &arguments, CefRefPtr<CefV8Value> &result) {
        if (arguments.size() != 4 || !arguments[1]->IsArrayBuffer()) return false;
        double offset = arguments[2]->GetDoubleValue();
        double length = arguments[3]->GetDoubleValue();
        auto available = static_cast<double>(arguments[1]->GetArrayBufferByteLength());
        if (!(offset >= 0 && length >= 0 && offset + length <= available)) return false;

        auto *data = static_cast<const uint8_t *>(arguments[1]->GetArrayBufferData());
        auto size = data ? static_cast<size_t>(length) : 0;
        const uint8_t *output = nullptr;
        size_t output_size = 0;
        if (!KSAACTranscoderAppend(transcoder, size ? data + static_cast<size_t>(offset) : nullptr, size,
                                   &output, &output_size)) {
            result = CefV8Value::CreateNull();
            return true;
        }
        uint8_t nothing = 0;
        result = CefV8Value::CreateArrayBufferWithCopy(output_size ? const_cast<uint8_t *>(output) : &nothing,
                                                       output_size);
        return true;
    }

    IMPLEMENT_REFCOUNTING(TranscoderFunctions);
    DISALLOW_COPY_AND_ASSIGN(TranscoderFunctions);
};

class HelperApp : public CefApp, public CefRenderProcessHandler {
public:
    HelperApp() = default;

    CefRefPtr<CefRenderProcessHandler> GetRenderProcessHandler() override { return this; }

    void OnBrowserCreated(CefRefPtr<CefBrowser> browser, CefRefPtr<CefDictionaryValue> extra_info) override {
        RegisterDevToolsFrontend(browser, extra_info);
    }

    void OnBrowserDestroyed(CefRefPtr<CefBrowser> browser) override { UnregisterDevToolsFrontend(browser); }

    bool OnProcessMessageReceived(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, CefProcessId,
                                  CefRefPtr<CefProcessMessage> message) override {
        return HandleDevToolsProcessMessage(frame, message) || HandlePasskeyReply(frame, message);
    }

    void OnContextReleased(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, CefRefPtr<CefV8Context> context) override {
        ReleasePasskeys(context);
    }

    void OnContextCreated(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                          CefRefPtr<CefV8Context> context) override {
#if KEYSTONE_H264_PROBE
        StartH264Probe(frame, context);
#endif
        // Docked DevTools: only Keystone's own frontend browsers, only on devtools://devtools/.
        if (ShouldInstallDevToolsHost(browser, frame)) InstallDevToolsHost(browser, frame, context);
        CefRefPtr<CefV8Value> install;
        CefRefPtr<CefV8Exception> exception;
        if (CefCommandLine::GetGlobalCommandLine()->HasSwitch("ks-passkeys")) {
            InstallPasskeys(context);
        } else {
            context->Eval(kWebAuthnShim, "keystone:webauthn", 1, install, exception);
        }
        install = nullptr;
        exception = nullptr;
        if (!context->Eval(kAACShim, "keystone:aac", 1, install, exception) || !install || !install->IsFunction()) return;
        CefRefPtr<CefV8Handler> functions = new TranscoderFunctions();
        install->ExecuteFunctionWithContext(context, nullptr, {
            CefV8Value::CreateFunction("create", functions),
            CefV8Value::CreateFunction("append", functions),
            CefV8Value::CreateFunction("reset", functions),
        });
    }

#if KEYSTONE_H264_PROBE
    void OnContextReleased(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, CefRefPtr<CefV8Context> context) override {
        CancelH264Probe(context);
    }
#endif

private:
    IMPLEMENT_REFCOUNTING(HelperApp);
    DISALLOW_COPY_AND_ASSIGN(HelperApp);
};

}  // namespace

CefRefPtr<CefApp> CreateHelperApp() { return new HelperApp(); }

}  // namespace ks
