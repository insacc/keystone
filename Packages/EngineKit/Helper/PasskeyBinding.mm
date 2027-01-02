#include "PasskeyBinding.h"
#include "PasskeyShim.h"
#include "include/cef_frame.h"
#include <map>

namespace ks {
namespace {
struct Pending {
    CefRefPtr<CefV8Context> context;
    CefRefPtr<CefV8Value> callback;
};
// Renderer main thread only. Destroy V8 references before their context goes away.
std::map<int, Pending> pending;
int nextID = 0;

class PasskeyFunctions : public CefV8Handler {
 public:
    explicit PasskeyFunctions(const CefString &origin) : origin_(origin) {}

    bool Execute(const CefString &name, CefRefPtr<CefV8Value>, const CefV8ValueList &args,
                 CefRefPtr<CefV8Value> &result, CefString &) override {
        auto context = CefV8Context::GetCurrentContext();
        auto frame = context->GetFrame();
        if (!frame) return false;
        if (name == "cancel") {
            if (args.size() != 1) return false;
            int identifier = args[0]->GetIntValue();
            auto found = pending.find(identifier);
            if (found == pending.end() || !found->second.context->IsSame(context)) return true;
            pending.erase(found);
            auto message = CefProcessMessage::Create("ks.passkey.cancel");
            message->GetArgumentList()->SetInt(0, identifier);
            frame->SendProcessMessage(PID_BROWSER, message);
            return true;
        }
        if (args.size() != 3 || !args[2]->IsFunction()) return false;
        int identifier = ++nextID;
        pending.emplace(identifier, Pending{context, args[2]});
        auto message = CefProcessMessage::Create("ks.passkey.request");
        auto values = message->GetArgumentList();
        values->SetInt(0, identifier);
        values->SetString(1, args[0]->GetStringValue());
        values->SetString(2, args[1]->GetStringValue());
        values->SetString(3, origin_);
        frame->SendProcessMessage(PID_BROWSER, message);
        result = CefV8Value::CreateInt(identifier);
        return true;
    }
 private:
    CefString origin_;
    IMPLEMENT_REFCOUNTING(PasskeyFunctions);
};
}  // namespace

void InstallPasskeys(CefRefPtr<CefV8Context> context) {
    CefRefPtr<CefV8Value> install;
    CefRefPtr<CefV8Exception> exception;
    auto origin = context->GetGlobal()->GetValue("origin");
    if (!origin || !context->Eval(kPasskeyShim, "keystone:passkeys", 1, install, exception) ||
        !install || !install->IsFunction()) return;
    CefRefPtr<CefV8Handler> handler = new PasskeyFunctions(origin->GetStringValue());
    install->ExecuteFunctionWithContext(context, nullptr, {
        CefV8Value::CreateFunction("request", handler),
        CefV8Value::CreateFunction("cancel", handler),
    });
}

void ReleasePasskeys(CefRefPtr<CefV8Context> context) {
    std::erase_if(pending, [&](const auto &entry) { return entry.second.context->IsSame(context); });
}

bool HandlePasskeyReply(CefRefPtr<CefFrame> frame, CefRefPtr<CefProcessMessage> message) {
    if (message->GetName() == "ks.passkey.probe") {
        auto values = message->GetArgumentList();
        auto found = pending.find(values->GetInt(1));
        if (found != pending.end() && found->second.context->IsValid() && frame->IsValid() &&
            found->second.context->GetFrame()->GetIdentifier() == frame->GetIdentifier()) {
            auto reply = CefProcessMessage::Create("ks.passkey.live");
            reply->GetArgumentList()->SetString(0, values->GetString(0));
            frame->SendProcessMessage(PID_BROWSER, reply);
        }
        return true;
    }
    if (message->GetName() != "ks.passkey.reply") return false;
    auto values = message->GetArgumentList();
    auto found = pending.find(values->GetInt(0));
    if (found == pending.end()) return true;
    auto [context, callback] = found->second;
    if (!context->IsValid() || context->GetFrame()->GetIdentifier() != frame->GetIdentifier()) return true;
    pending.erase(found);
    if (context->Enter()) {
        callback->ExecuteFunction(nullptr, {CefV8Value::CreateString(values->GetString(1))});
        context->Exit();
    }
    return true;
}
}  // namespace ks
