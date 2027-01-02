// One CEF browser hosted as a child NSView, and the CefClient that forwards its
// events to the KSBrowserViewDelegate. All handlers run on CEF's UI thread (the
// main thread) unless noted.
#import "KSDevToolsFrontend.h"

#include <map>
#include <set>
#include <string>
#include <vector>

#include "include/cef_client.h"
#include "include/cef_devtools_message_observer.h"
#include "include/cef_parser.h"
#include "include/wrapper/cef_helpers.h"

class KSClient;

@interface KSBrowserView ()
- (CefRefPtr<KSClient>)ks_client;
- (void)ks_attachBrowser:(CefRefPtr<CefBrowser>)browser;
- (void)ks_browserClosed;
- (void)ks_registerDownloadCallback:(CefRefPtr<CefDownloadItemCallback>)callback forID:(uint32_t)identifier;
- (void)ks_devToolsResult:(int)messageID success:(BOOL)success data:(NSData *)data;
- (BOOL)ks_routeDevToolsMessage:(const void *)message size:(size_t)size;
@end

#pragma mark - Info objects

@implementation KSContextMenuInfo
@end

@implementation KSDownloadInfo
@end

@class KSBrowserView;

namespace {

KSDisposition MapDisposition(cef_window_open_disposition_t disposition) {
    switch (disposition) {
        case CEF_WOD_CURRENT_TAB: return KSDispositionCurrentTab;
        case CEF_WOD_NEW_FOREGROUND_TAB: return KSDispositionForegroundTab;
        case CEF_WOD_NEW_BACKGROUND_TAB: return KSDispositionBackgroundTab;
        case CEF_WOD_NEW_POPUP: return KSDispositionPopup;
        case CEF_WOD_NEW_WINDOW: return KSDispositionNewWindow;
        default: return KSDispositionOther;
    }
}

/// window.open('') / window.open('about:blank'): an empty window the opener fills in
/// itself (sets its location, writes into it, or targets a form at its name).
bool IsBlankWindowTarget(const CefString &target) {
    const std::string value = target.ToString();
    if (value.empty()) return true;
    static const std::string blank = "about:blank";
    if (value.compare(0, blank.size(), blank) != 0) return false;
    return value.size() == blank.size() || value[blank.size()] == '#' || value[blank.size()] == '?';
}

uint64_t MapMediaPermissions(uint32_t mask) {
    uint64_t result = 0;
    if (mask & CEF_MEDIA_PERMISSION_DEVICE_VIDEO_CAPTURE) result |= KSPermissionCamera;
    if (mask & CEF_MEDIA_PERMISSION_DEVICE_AUDIO_CAPTURE) result |= KSPermissionMicrophone;
    if (mask & (CEF_MEDIA_PERMISSION_DESKTOP_VIDEO_CAPTURE | CEF_MEDIA_PERMISSION_DESKTOP_AUDIO_CAPTURE)) {
        result |= KSPermissionScreenCapture;
    }
    return result;
}

uint64_t MapPromptPermissions(uint32_t mask) {
    uint64_t result = 0;
    if (mask & (CEF_PERMISSION_TYPE_CAMERA_STREAM | CEF_PERMISSION_TYPE_CAMERA_PAN_TILT_ZOOM)) result |= KSPermissionCamera;
    if (mask & CEF_PERMISSION_TYPE_MIC_STREAM) result |= KSPermissionMicrophone;
    if (mask & CEF_PERMISSION_TYPE_GEOLOCATION) result |= KSPermissionGeolocation;
    if (mask & CEF_PERMISSION_TYPE_NOTIFICATIONS) result |= KSPermissionNotifications;
    if (mask & CEF_PERMISSION_TYPE_CLIPBOARD) result |= KSPermissionClipboard;
    if (mask & CEF_PERMISSION_TYPE_MIDI_SYSEX) result |= KSPermissionMIDI;
    if (mask & (CEF_PERMISSION_TYPE_STORAGE_ACCESS | CEF_PERMISSION_TYPE_TOP_LEVEL_STORAGE_ACCESS)) {
        result |= KSPermissionStorageAccess;
    }
    if (mask & CEF_PERMISSION_TYPE_WINDOW_MANAGEMENT) result |= KSPermissionWindowManagement;
    if (mask & CEF_PERMISSION_TYPE_LOCAL_FONTS) result |= KSPermissionLocalFonts;
    if (mask & CEF_PERMISSION_TYPE_IDLE_DETECTION) result |= KSPermissionIdleDetection;
    if (mask & CEF_PERMISSION_TYPE_PROTECTED_MEDIA_IDENTIFIER) result |= KSPermissionProtectedMedia;
    if (result == 0 && mask != 0) result = KSPermissionOther;
    return result;
}

KSDownloadInfo *MakeDownloadInfo(CefRefPtr<CefDownloadItem> item) {
    KSDownloadInfo *info = [KSDownloadInfo new];
    info.identifier = item->GetId();
    info.url = ks::Str(item->GetURL());
    info.suggestedFileName = ks::Str(item->GetSuggestedFileName());
    info.mimeType = ks::Str(item->GetMimeType());
    info.fullPath = ks::Str(item->GetFullPath());
    info.receivedBytes = item->GetReceivedBytes();
    info.totalBytes = item->GetTotalBytes();
    info.currentSpeed = item->GetCurrentSpeed();
    info.inProgress = item->IsInProgress();
    info.complete = item->IsComplete();
    info.canceled = item->IsCanceled();
    info.interrupted = item->IsInterrupted();
    info.paused = item->IsPaused();
    return info;
}

/// Per-request handler (IO thread): applies the request filter, if any, and catches
/// requests for schemes Chromium does not handle (claude:, zoommtg:, mailto:…).
class FilteringRequestHandler : public CefResourceRequestHandler {
 public:
    FilteringRequestHandler(KSRequestFilterBlock _Nullable filter, std::string initiator, int browser_id,
                            KSBrowserView *owner)
        : filter_(filter), initiator_(std::move(initiator)), browser_id_(browser_id), owner_(owner) {}

    ReturnValue OnBeforeResourceLoad(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                                     CefRefPtr<CefRequest> request, CefRefPtr<CefCallback> callback) override {
        if (!filter_) return RV_CONTINUE;
        @autoreleasepool {
            NSString *url = ks::Str(request->GetURL());
            NSString *initiator = initiator_.empty() ? nil : [NSString stringWithUTF8String:initiator_.c_str()];
            BOOL block = filter_(url, (NSInteger)request->GetResourceType(), initiator, browser_id_);
            return block ? RV_CANCEL : RV_CONTINUE;
        }
    }

    // IO thread. Keystone asks the user and opens the URL itself (EngineKitCEF/ExternalApps.swift).
    // Main-frame navigations to such schemes are cancelled earlier, in OnBeforeBrowse, so the
    // page stays; this catches the rest (iframes, schemes missing from ExternalApps' list).
    void OnProtocolExecution(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                             CefRefPtr<CefRequest> request, bool &allow_os_execution) override {
        allow_os_execution = false;
        if (!browser) return;  // service workers, CefURLRequest
        @autoreleasepool {
            NSString *url = ks::Str(request->GetURL());
            __weak KSBrowserView *weakOwner = owner_;
            dispatch_async(dispatch_get_main_queue(), ^{
                KSBrowserView *view = weakOwner;
                if (!view) return;
                [view.delegate browserView:view wantsExternalURL:url];
            });
        }
    }

 private:
    KSRequestFilterBlock _Nullable filter_;
    std::string initiator_;
    int browser_id_;
    __weak KSBrowserView *owner_;
    IMPLEMENT_REFCOUNTING(FilteringRequestHandler);
};

class ImageDone : public CefDownloadImageCallback {
 public:
    explicit ImageDone(void (^completion)(NSData *)) : completion_([completion copy]) {}
    void OnDownloadImageFinished(const CefString &image_url, int http_status_code,
                                 CefRefPtr<CefImage> image) override {
        NSData *data = nil;
        if (image && !image->IsEmpty()) {
            int width = 0, height = 0;
            CefRefPtr<CefBinaryValue> png = image->GetAsPNG(2.0f, true, width, height);
            if (!png) png = image->GetAsPNG(1.0f, true, width, height);
            if (png) {
                NSMutableData *bytes = [NSMutableData dataWithLength:png->GetSize()];
                png->GetData(bytes.mutableBytes, png->GetSize(), 0);
                data = bytes;
            }
        }
        completion_(data);
    }

 private:
    void (^completion_)(NSData *);
    IMPLEMENT_REFCOUNTING(ImageDone);
};

/// Reads where the current entry sits in a browser's history.
class HistoryPositionVisitor : public CefNavigationEntryVisitor {
 public:
    bool Visit(CefRefPtr<CefNavigationEntry> entry, bool current, int index, int total) override {
        if (!current) return true;
        can_go_back = index > 0;
        can_go_forward = index < total - 1;
        return false;
    }

    bool can_go_back = false;
    bool can_go_forward = false;

 private:
    IMPLEMENT_REFCOUNTING(HistoryPositionVisitor);
};

/// Collects the URLs in a browser's history and the position of the current entry.
class HistoryURLVisitor : public CefNavigationEntryVisitor {
 public:
    bool Visit(CefRefPtr<CefNavigationEntry> entry, bool current, int index, int total) override {
        if (current) current_index = index;
        urls.push_back(entry->GetURL());
        return true;
    }

    std::vector<CefString> urls;
    int current_index = -1;

 private:
    IMPLEMENT_REFCOUNTING(HistoryURLVisitor);
};

}  // namespace

@implementation KSPasskeyRequest
@end

static NSString *PasskeyOrigin(CefRefPtr<CefFrame> frame) {
    CefURLParts parts;
    if (!CefParseURL(frame->GetURL(), parts)) return @"null";
    NSString *origin = ks::Str(CefString(&parts.origin));
    if ([origin hasSuffix:@"/"]) origin = [origin substringToIndex:origin.length - 1];
    return origin.length ? origin : @"null";
}

struct PasskeyRoute {
    CefRefPtr<CefFrame> frame;
    int rendererID;
    KSPasskeyRequest *request = nil;

    void Reply(NSString *json) const {
        if (!frame->IsValid()) return;
        auto message = CefProcessMessage::Create("ks.passkey.reply");
        auto values = message->GetArgumentList();
        values->SetInt(0, rendererID);
        values->SetString(1, ks::Std(json));
        frame->SendProcessMessage(PID_RENDERER, message);
    }
};

#pragma mark - KSClient

class KSClient : public CefClient,
                 public CefLifeSpanHandler,
                 public CefDisplayHandler,
                 public CefFrameHandler,
                 public CefLoadHandler,
                 public CefRequestHandler,
                 public CefDownloadHandler,
                 public CefPermissionHandler,
                 public CefContextMenuHandler,
                 public CefJSDialogHandler,
                 public CefDialogHandler,
                 public CefFindHandler,
                 public CefDevToolsMessageObserver {
 public:
    explicit KSClient(KSBrowserView *owner) : owner_(owner) {}

    bool OnProcessMessageReceived(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, CefProcessId source,
                                  CefRefPtr<CefProcessMessage> message) override {
        if (source != PID_RENDERER || !frame) return false;
        auto name = message->GetName();
        if (name == "ks.passkey.live") {
            auto values = message->GetArgumentList();
            auto previous = passkeys_.find(probedPasskey_);
            if (previous != passkeys_.end() && previous->second.frame->GetIdentifier() == frame->GetIdentifier() &&
                values->GetString(0).ToString() == std::to_string(deferredPasskey_)) {
                DispatchDeferredPasskey();  // Still live: normal concurrent-request rules apply.
            }
            return true;
        }
        if (name != "ks.passkey.request" && name != "ks.passkey.cancel") return false;
        auto values = message->GetArgumentList();
        int rendererID = values->GetInt(0);
        if (name == "ks.passkey.cancel") {
            CancelPasskeys(frame, rendererID);
            return true;
        }
        KSBrowserView *view = owner_;
        PasskeyRoute route{frame, rendererID};
        NSString *origin = PasskeyOrigin(frame);
        if (!view.delegate || [origin isEqualToString:@"null"] || ![origin isEqualToString:ks::Str(values->GetString(3))]) {
            route.Reply(@"{\"error\":{\"name\":\"NotAllowedError\",\"message\":\"Origin unavailable\"}}");
            return true;
        }
        KSPasskeyRequest *request = [KSPasskeyRequest new];
        request.kind = ks::Str(values->GetString(1));
        request.json = ks::Str(values->GetString(2));
        request.origin = origin;
        for (auto parent = frame->GetParent(); parent; parent = parent->GetParent()) {
            NSString *ancestor = PasskeyOrigin(parent);
            if (![origin isEqualToString:ancestor]) request.crossOrigin = YES;
            if (request.crossOrigin) request.topOrigin = ancestor;
        }
        static NSInteger nextIdentifier = 0;
        NSInteger identifier = ++nextIdentifier;
        request.identifier = identifier;
        route.request = request;
        passkeys_.emplace(identifier, route);
        // A new host may request a credential before the old host finishes pagehide.
        // Never infer replacement from iframe names. Probe the exact pending context:
        // a live sibling answers, while an unloading host detaches and cancels below.
        if (!frame->IsMain() && !deferredPasskey_ && ![request.kind isEqualToString:@"availability"]) {
            for (const auto &[otherID, other] : passkeys_) {
                if (other.frame->GetIdentifier() == frame->GetIdentifier() ||
                    !navigatingSubframes_.count(other.frame->GetIdentifier().ToString()) ||
                    [other.request.kind isEqualToString:@"availability"]) continue;
                probedPasskey_ = otherID;
                deferredPasskey_ = identifier;
                auto probe = CefProcessMessage::Create("ks.passkey.probe");
                probe->GetArgumentList()->SetString(0, std::to_string(identifier));
                probe->GetArgumentList()->SetInt(1, other.rendererID);
                other.frame->SendProcessMessage(PID_RENDERER, probe);
                // An unresponsive sibling must not stall a second promise indefinitely.
                // Fall back to the normal busy check, never cancel on a timeout.
                CefRefPtr<KSClient> client(this);
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
                    if (client->deferredPasskey_ == identifier) client->DispatchDeferredPasskey();
                });
                return true;
            }
        }
        DispatchPasskey(identifier);
        return true;
    }

    void DispatchPasskey(NSInteger identifier) {
        KSBrowserView *view = owner_;
        CefRefPtr<KSClient> client(this);
        [view.delegate browserView:view passkeyRequest:passkeys_.at(identifier).request completion:^(NSString *json) {
            auto entry = client->passkeys_.extract(identifier);
            if (!entry.empty()) entry.mapped().Reply(json);
            if (client->probedPasskey_ == identifier) client->DispatchDeferredPasskey();
        }];
    }

    void DispatchDeferredPasskey() {
        NSInteger identifier = deferredPasskey_;
        deferredPasskey_ = probedPasskey_ = 0;
        if (passkeys_.count(identifier)) DispatchPasskey(identifier);
    }

    void CancelPasskeys(CefRefPtr<CefFrame> frame = nullptr, int rendererID = 0) {
        std::vector<NSInteger> cancelled;
        for (const auto &[identifier, route] : passkeys_) {
            if (frame && frame->GetIdentifier() != route.frame->GetIdentifier()) continue;
            if (rendererID && rendererID != route.rendererID) continue;
            cancelled.push_back(identifier);
        }
        for (NSInteger identifier : cancelled) {
            passkeys_.erase(identifier);
            if (identifier != deferredPasskey_) [owner_.delegate browserView:owner_ cancelPasskeyRequest:identifier];
        }
        if (deferredPasskey_ && (!passkeys_.count(probedPasskey_) || !passkeys_.count(deferredPasskey_))) {
            DispatchDeferredPasskey();
        }
    }

    void Detach() { owner_ = nil; }

    CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
    CefRefPtr<CefDisplayHandler> GetDisplayHandler() override { return this; }
    CefRefPtr<CefFrameHandler> GetFrameHandler() override { return this; }
    CefRefPtr<CefLoadHandler> GetLoadHandler() override { return this; }
    CefRefPtr<CefRequestHandler> GetRequestHandler() override { return this; }
    CefRefPtr<CefDownloadHandler> GetDownloadHandler() override { return this; }
    CefRefPtr<CefPermissionHandler> GetPermissionHandler() override { return this; }
    CefRefPtr<CefContextMenuHandler> GetContextMenuHandler() override { return this; }
    CefRefPtr<CefJSDialogHandler> GetJSDialogHandler() override { return this; }
    CefRefPtr<CefDialogHandler> GetDialogHandler() override { return this; }
    CefRefPtr<CefFindHandler> GetFindHandler() override { return this; }

    // Life span ---------------------------------------------------------------

    bool OnBeforePopup(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, int popup_id,
                       const CefString &target_url, const CefString &target_frame_name,
                       WindowOpenDisposition target_disposition, bool user_gesture,
                       const CefPopupFeatures &features, CefWindowInfo &windowInfo,
                       CefRefPtr<CefClient> &client, CefBrowserSettings &settings,
                       CefRefPtr<CefDictionaryValue> &extra_info, bool *no_javascript_access) override {
        KSBrowserView *view = owner_;
        id<KSBrowserViewDelegate> delegate = view.delegate;
        if (!view || !delegate) return true;
        NSString *url = ks::Str(target_url);
        KSDisposition disposition = MapDisposition(target_disposition);
        // A blank window.open is a handle the opener drives itself (payment flows such as
        // PayPal set its location afterwards). Cancelling it for a fresh tab would leave
        // that tab on about:blank, so let CEF create it like a popup and keep window.opener.
        const bool opensTabOrWindow = disposition == KSDispositionForegroundTab ||
                                      disposition == KSDispositionBackgroundTab ||
                                      disposition == KSDispositionNewWindow;
        const bool keepsOpener = disposition == KSDispositionPopup ||
                                 (opensTabOrWindow && IsBlankWindowTarget(target_url));
        if (!keepsOpener) {
            [delegate browserView:view wantsNewTab:url disposition:disposition userGesture:user_gesture];
            return true;
        }
        NSRect frameRect = NSMakeRect(features.xSet ? features.x : 0, features.ySet ? features.y : 0,
                                      features.widthSet ? features.width : 500,
                                      features.heightSet ? features.height : 640);
        KSBrowserView *popup = [delegate browserView:view popupViewForURL:url userGesture:user_gesture
                                               frame:frameRect];
        if (!popup) return true;
        NSRect bounds = popup.bounds;
        windowInfo.SetAsChild(CAST_NSVIEW_TO_CEF_WINDOW_HANDLE(popup),
                              CefRect(0, 0, (int)NSWidth(bounds), (int)NSHeight(bounds)));
        windowInfo.runtime_style = CEF_RUNTIME_STYLE_ALLOY;
        client = [popup ks_client];
        return false;
    }

    void OnAfterCreated(CefRefPtr<CefBrowser> browser) override {
        CEF_REQUIRE_UI_THREAD();
        ks::RegisterBrowser(browser);
        browser_ = browser;
        devtools_registration_ = browser->GetHost()->AddDevToolsMessageObserver(this);
        [owner_ ks_attachBrowser:browser];
    }

    // Tabs are views inside a shared window: detach CEF's view ourselves instead
    // of letting CEF ask the window to close (see docs/ENGINE_SPIKE.md).
    bool DoClose(CefRefPtr<CefBrowser> browser) override {
        NSView *engineView = CAST_CEF_WINDOW_HANDLE_TO_NSVIEW(browser->GetHost()->GetWindowHandle());
        [engineView removeFromSuperview];
        return true;
    }

    void OnBeforeClose(CefRefPtr<CefBrowser> browser) override {
        CancelPasskeys();
        CEF_REQUIRE_UI_THREAD();
        devtools_registration_ = nullptr;
        browser_ = nullptr;
        [owner_ ks_browserClosed];
        ks::UnregisterBrowser(browser);
    }

    // Display -----------------------------------------------------------------

    void OnAddressChange(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, const CefString &url) override {
        if (!frame->IsMain()) return;
        // Not browser->CanGoBack(): CEF caches it until the next loading-state
        // change, so it is stale after pushState.
        CefRefPtr<HistoryPositionVisitor> history = new HistoryPositionVisitor();
        browser->GetHost()->GetNavigationEntries(history, false);
        [owner_.delegate browserView:owner_ addressChanged:ks::Str(url) canGoBack:history->can_go_back
                        canGoForward:history->can_go_forward];
    }

    void OnTitleChange(CefRefPtr<CefBrowser> browser, const CefString &title) override {
        [owner_.delegate browserView:owner_ titleChanged:ks::Str(title)];
    }

    void OnFaviconURLChange(CefRefPtr<CefBrowser> browser, const std::vector<CefString> &icon_urls) override {
        NSMutableArray *urls = [NSMutableArray array];
        for (const auto &url : icon_urls) [urls addObject:ks::Str(url)];
        [owner_.delegate browserView:owner_ faviconURLsChanged:urls];
    }

    void OnFullscreenModeChange(CefRefPtr<CefBrowser> browser, bool fullscreen) override {
        [owner_.delegate browserView:owner_ fullscreenChanged:fullscreen];
    }

    bool OnConsoleMessage(CefRefPtr<CefBrowser> browser, cef_log_severity_t level, const CefString &message,
                          const CefString &source, int line) override {
        NSInteger mapped = level >= LOGSEVERITY_ERROR ? 3 : level >= LOGSEVERITY_WARNING ? 2
                         : level >= LOGSEVERITY_INFO ? 1 : 0;
        [owner_.delegate browserView:owner_ consoleMessage:ks::Str(message) level:mapped source:ks::Str(source)
                                line:line];
        return true;  // keep page console output out of our process log
    }

    void OnLoadingProgressChange(CefRefPtr<CefBrowser> browser, double progress) override {
        [owner_.delegate browserView:owner_ progressChanged:progress];
    }

    // Load --------------------------------------------------------------------

    void OnLoadingStateChange(CefRefPtr<CefBrowser> browser, bool isLoading, bool canGoBack,
                              bool canGoForward) override {
        [owner_.delegate browserView:owner_ loadingChanged:isLoading canGoBack:canGoBack canGoForward:canGoForward];
    }

    // Detachment can occur on either side of the replacement's commit.
    // Plain iframe removal without navigation still just drops the reply.
    void OnFrameDetached(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame) override {
        if (navigatingSubframes_.erase(frame->GetIdentifier().ToString())) CancelPasskeys(frame);
    }

    void OnLoadStart(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, TransitionType type) override {
        if (frame->IsMain()) {
            navigatingSubframes_.clear();
            CancelPasskeys();
        } else {
            navigatingSubframes_.erase(frame->GetIdentifier().ToString());
            CancelPasskeys(frame);
        }
        if (frame->IsMain()) [owner_.delegate browserView:owner_ loadStartedInMainFrame:ks::Str(frame->GetURL())];
    }

    void OnLoadEnd(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, int status) override {
        if (frame->IsMain()) [owner_.delegate browserView:owner_ loadEndedWithStatus:status];
    }

    void OnLoadError(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, ErrorCode code,
                     const CefString &text, const CefString &url) override {
        navigatingSubframes_.erase(frame->GetIdentifier().ToString());
        if (frame->IsMain()) {
            [owner_.delegate browserView:owner_ loadFailedWithCode:code text:ks::Str(text) url:ks::Str(url)];
        }
    }

    // Request -----------------------------------------------------------------

    bool OnBeforeBrowse(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, CefRefPtr<CefRequest> request,
                        bool user_gesture, bool is_redirect) override {
        if (!frame->IsMain()) {
            // Do not drop the reply route until commit: e.g. HTTP 204 keeps the document alive.
            navigatingSubframes_.insert(frame->GetIdentifier().ToString());
            return false;
        }
        if (!owner_.delegate) return false;
        KSNavigationVerdict verdict = [owner_.delegate browserView:owner_ shouldNavigateTo:ks::Str(request->GetURL())
                                                      userGesture:user_gesture isRedirect:is_redirect];
        return verdict == KSNavigationCancel;
    }

    bool OnOpenURLFromTab(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, const CefString &target_url,
                          WindowOpenDisposition target_disposition, bool user_gesture) override {
        KSDisposition disposition = MapDisposition(target_disposition);
        if (disposition == KSDispositionCurrentTab) return false;
        [owner_.delegate browserView:owner_ wantsNewTab:ks::Str(target_url)
                         disposition:disposition == KSDispositionPopup ? KSDispositionForegroundTab : disposition
                         userGesture:user_gesture];
        return true;
    }

    // IO thread.
    CefRefPtr<CefResourceRequestHandler> GetResourceRequestHandler(
        CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, CefRefPtr<CefRequest> request,
        bool is_navigation, bool is_download, const CefString &request_initiator,
        bool &disable_default_handling) override {
        KSRequestFilterBlock filter = ks::CurrentRequestFilter();
        if (!filter && !is_navigation) return nullptr;
        return new FilteringRequestHandler(filter, request_initiator.ToString(),
                                           browser ? browser->GetIdentifier() : 0, owner_);
    }

    // IO thread.
    bool GetAuthCredentials(CefRefPtr<CefBrowser> browser, const CefString &origin_url, bool isProxy,
                            const CefString &host, int port, const CefString &realm, const CefString &scheme,
                            CefRefPtr<CefAuthCallback> callback) override {
        NSString *hostString = ks::Str(host), *realmString = ks::Str(realm), *schemeString = ks::Str(scheme);
        CefRefPtr<KSClient> self(this);
        dispatch_async(dispatch_get_main_queue(), ^{
            KSBrowserView *view = self->owner_;
            if (!view.delegate) {
                callback->Cancel();
                return;
            }
            [view.delegate browserView:view authChallengeForHost:hostString port:port realm:realmString
                                scheme:schemeString isProxy:isProxy
                            completion:^(NSString *user, NSString *password) {
                                if (user) {
                                    callback->Continue(ks::Std(user), ks::Std(password));
                                } else {
                                    callback->Cancel();
                                }
                            }];
        });
        return true;
    }

    void OnRenderProcessTerminated(CefRefPtr<CefBrowser> browser, TerminationStatus status, int error_code,
                                   const CefString &error_string) override {
        CancelPasskeys();
        NSInteger mapped;
        switch (status) {
            case TS_ABNORMAL_TERMINATION: mapped = 0; break;
            case TS_PROCESS_WAS_KILLED: mapped = 1; break;
            case TS_PROCESS_CRASHED: mapped = 2; break;
            case TS_PROCESS_OOM: mapped = 3; break;
            case TS_LAUNCH_FAILED: mapped = 4; break;
            default: mapped = 5; break;
        }
        [owner_.delegate browserView:owner_ renderProcessGone:mapped];
    }

    // Downloads -----------------------------------------------------------------

    bool OnBeforeDownload(CefRefPtr<CefBrowser> browser, CefRefPtr<CefDownloadItem> item,
                          const CefString &suggested_name, CefRefPtr<CefBeforeDownloadCallback> callback) override {
        KSDownloadInfo *info = MakeDownloadInfo(item);
        info.suggestedFileName = ks::Str(suggested_name);
        NSString *path = [owner_.delegate browserView:owner_ destinationForDownload:info];
        if (path) callback->Continue(ks::Std(path), false);
        return true;  // not continuing == cancel
    }

    void OnDownloadUpdated(CefRefPtr<CefBrowser> browser, CefRefPtr<CefDownloadItem> item,
                           CefRefPtr<CefDownloadItemCallback> callback) override {
        [owner_ ks_registerDownloadCallback:callback forID:item->GetId()];
        [owner_.delegate browserView:owner_ downloadUpdated:MakeDownloadInfo(item)];
    }

    // Permissions -----------------------------------------------------------------

    bool OnRequestMediaAccessPermission(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                                        const CefString &origin, uint32_t requested,
                                        CefRefPtr<CefMediaAccessCallback> callback) override {
        KSBrowserView *view = owner_;
        if (!view.delegate) return false;
        [view.delegate browserView:view permissionRequestFromOrigin:ks::Str(origin) mask:MapMediaPermissions(requested)
                        completion:^(BOOL allow) {
                            callback->Continue(allow ? requested : CEF_MEDIA_PERMISSION_NONE);
                        }];
        return true;
    }

    bool OnShowPermissionPrompt(CefRefPtr<CefBrowser> browser, uint64_t prompt_id, const CefString &origin,
                                uint32_t requested, CefRefPtr<CefPermissionPromptCallback> callback) override {
        // Chromium asks before a page's second automatic download. Keystone has no
        // readable prompt for it, and a Block there silently kills every later
        // download from the site, so allow it (Safari doesn't limit these either).
        if (requested == CEF_PERMISSION_TYPE_MULTIPLE_DOWNLOADS) {
            callback->Continue(CEF_PERMISSION_RESULT_ACCEPT);
            return true;
        }
        KSBrowserView *view = owner_;
        if (!view.delegate) return false;
        [view.delegate browserView:view permissionRequestFromOrigin:ks::Str(origin) mask:MapPromptPermissions(requested)
                        completion:^(BOOL allow) {
                            callback->Continue(allow ? CEF_PERMISSION_RESULT_ACCEPT : CEF_PERMISSION_RESULT_DENY);
                        }];
        return true;
    }

    // Context menu ------------------------------------------------------------------

    bool RunContextMenu(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                        CefRefPtr<CefContextMenuParams> params, CefRefPtr<CefMenuModel> model,
                        CefRefPtr<CefRunContextMenuCallback> callback) override {
        KSBrowserView *view = owner_;
        if (!view.delegate) return false;
        KSContextMenuInfo *info = [KSContextMenuInfo new];
        info.location = NSMakePoint(params->GetXCoord(), params->GetYCoord());
        info.pageURL = ks::Str(params->GetPageUrl());
        info.frameURL = ks::Str(params->GetFrameUrl());
        info.linkURL = ks::Str(params->GetLinkUrl());
        info.linkText = ks::Str(params->GetTitleText());
        info.sourceURL = ks::Str(params->GetSourceUrl());
        info.mediaType = (NSInteger)params->GetMediaType();
        info.selectionText = ks::Str(params->GetSelectionText());
        info.editable = params->IsEditable();
        int edit = params->GetEditStateFlags();
        info.canCut = (edit & CM_EDITFLAG_CAN_CUT) != 0;
        info.canCopy = (edit & CM_EDITFLAG_CAN_COPY) != 0;
        info.canPaste = (edit & CM_EDITFLAG_CAN_PASTE) != 0;
        info.misspelledWord = ks::Str(params->GetMisspelledWord());
        std::vector<CefString> suggestions;
        params->GetDictionarySuggestions(suggestions);
        NSMutableArray *list = [NSMutableArray array];
        for (const auto &item : suggestions) [list addObject:ks::Str(item)];
        info.suggestions = list;
        if ([view.delegate browserView:view showContextMenu:info]) {
            callback->Cancel();
            return true;
        }
        return false;
    }

    // JavaScript dialogs ------------------------------------------------------------

    bool OnJSDialog(CefRefPtr<CefBrowser> browser, const CefString &origin_url, JSDialogType dialog_type,
                    const CefString &message_text, const CefString &default_prompt_text,
                    CefRefPtr<CefJSDialogCallback> callback, bool &suppress_message) override {
        KSBrowserView *view = owner_;
        if (!view.delegate) return false;
        NSInteger kind = dialog_type == JSDIALOGTYPE_ALERT ? 0 : dialog_type == JSDIALOGTYPE_CONFIRM ? 1 : 2;
        return [view.delegate browserView:view javaScriptDialog:kind origin:ks::Str(origin_url)
                                  message:ks::Str(message_text) defaultText:ks::Str(default_prompt_text)
                                 isReload:NO
                               completion:^(BOOL accepted, NSString *text) {
                                   callback->Continue(accepted, ks::Std(text));
                               }];
    }

    bool OnBeforeUnloadDialog(CefRefPtr<CefBrowser> browser, const CefString &message_text, bool is_reload,
                              CefRefPtr<CefJSDialogCallback> callback) override {
        KSBrowserView *view = owner_;
        if (!view.delegate) return false;
        return [view.delegate browserView:view javaScriptDialog:3 origin:@"" message:ks::Str(message_text)
                              defaultText:@"" isReload:is_reload
                               completion:^(BOOL accepted, NSString *text) {
                                   callback->Continue(accepted, CefString());
                               }];
    }

    // File chooser ------------------------------------------------------------------

    bool OnFileDialog(CefRefPtr<CefBrowser> browser, FileDialogMode mode, const CefString &title,
                      const CefString &default_file_path, const std::vector<CefString> &accept_filters,
                      const std::vector<CefString> &accept_extensions,
                      const std::vector<CefString> &accept_descriptions,
                      CefRefPtr<CefFileDialogCallback> callback) override {
        KSBrowserView *view = owner_;
        if (!view.delegate) return false;
        NSInteger mapped = mode == FILE_DIALOG_OPEN_MULTIPLE ? 1 : mode == FILE_DIALOG_OPEN_FOLDER ? 2
                         : mode == FILE_DIALOG_SAVE ? 3 : 0;
        NSMutableArray *accept = [NSMutableArray array];
        for (const auto &filter : accept_filters) [accept addObject:ks::Str(filter)];
        return [view.delegate browserView:view fileChooserMode:mapped title:ks::Str(title)
                              defaultPath:ks::Str(default_file_path) acceptTypes:accept
                               completion:^(NSArray<NSString *> *paths) {
                                   if (!paths) {
                                       callback->Cancel();
                                       return;
                                   }
                                   std::vector<CefString> files;
                                   for (NSString *path in paths) files.push_back(ks::Std(path));
                                   callback->Continue(files);
                               }];
    }

    // Find ---------------------------------------------------------------------------

    void OnFindResult(CefRefPtr<CefBrowser> browser, int identifier, int count, const CefRect &selectionRect,
                      int activeMatchOrdinal, bool finalUpdate) override {
        [owner_.delegate browserView:owner_ findResultCount:count activeMatch:activeMatchOrdinal
                         finalUpdate:finalUpdate];
    }

    // DevTools protocol -----------------------------------------------------------

    // Messages on flattened sessions belong to the docked DevTools frontend, never to
    // EngineKit's own calls (which use the root session).
    bool OnDevToolsMessage(CefRefPtr<CefBrowser> browser, const void *message, size_t message_size) override {
        return [owner_ ks_routeDevToolsMessage:message size:message_size];
    }

    void OnDevToolsMethodResult(CefRefPtr<CefBrowser> browser, int message_id, bool success, const void *result,
                                size_t result_size) override {
        NSData *data = [NSData dataWithBytes:result length:result_size];
        [owner_ ks_devToolsResult:message_id success:success data:data];
    }

    CefRefPtr<CefBrowser> browser() const { return browser_; }

 private:
    __weak KSBrowserView *owner_;
    CefRefPtr<CefBrowser> browser_;
    CefRefPtr<CefRegistration> devtools_registration_;
    NSInteger probedPasskey_ = 0;
    NSInteger deferredPasskey_ = 0;
    std::set<std::string> navigatingSubframes_;
    std::map<NSInteger, PasskeyRoute> passkeys_;
    IMPLEMENT_REFCOUNTING(KSClient);
};

#pragma mark - KSBrowserView

@implementation KSBrowserView {
    CefRefPtr<KSClient> _client;
    CefRefPtr<CefBrowser> _browser;
    std::map<uint32_t, CefRefPtr<CefDownloadItemCallback>> _downloadCallbacks;
    NSMutableDictionary<NSNumber *, void (^)(BOOL, NSData *)> *_devToolsCompletions;
    // Replies that arrived while their command was still being sent, as @[success, data].
    NSMutableDictionary<NSNumber *, NSArray *> *_earlyDevToolsReplies;
    NSInteger _devToolsSendDepth;  // > 0 while inside ExecuteDevToolsMethod
    BOOL _startHidden;
    BOOL _closedForGood;
    BOOL _creating;          // CreateBrowser called, OnAfterCreated not yet
    BOOL _closeWhenCreated;  // unload/close requested while creating
    KSDevToolsFrontend *_devToolsFrontend;  // docked DevTools, nil while closed
}

- (instancetype)initWithProfile:(KSProfile *)profile url:(NSString *)url hidden:(BOOL)hidden
                       delegate:(id<KSBrowserViewDelegate>)delegate {
    if ((self = [super initWithFrame:NSMakeRect(0, 0, 1024, 768)])) {
        [self ks_commonInitWithProfile:profile delegate:delegate];
        _startHidden = hidden;
        [self ks_createBrowserWithURL:url ?: @"about:blank"];
    }
    return self;
}

- (instancetype)initPopupWithProfile:(KSProfile *)profile frame:(NSRect)frame
                            delegate:(id<KSBrowserViewDelegate>)delegate {
    NSRect rect = NSMakeRect(0, 0, MAX(NSWidth(frame), 200), MAX(NSHeight(frame), 200));
    if ((self = [super initWithFrame:rect])) {
        [self ks_commonInitWithProfile:profile delegate:delegate];
        _creating = YES;  // CEF creates the browser after OnBeforePopup returns
    }
    return self;
}

- (void)ks_commonInitWithProfile:(KSProfile *)profile delegate:(id<KSBrowserViewDelegate>)delegate {
    _profile = profile;
    _delegate = delegate;
    _client = new KSClient(self);
    _devToolsCompletions = [NSMutableDictionary dictionary];
    _earlyDevToolsReplies = [NSMutableDictionary dictionary];
    self.autoresizesSubviews = YES;
    self.wantsLayer = YES;
}

- (CefRefPtr<KSClient>)ks_client {
    return _client;
}

- (void)dealloc {
    [_devToolsFrontend inspectedBrowserClosed];
    if (_client) _client->Detach();
    if (_browser) _browser->GetHost()->CloseBrowser(true);
}

- (void)ks_createBrowserWithURL:(NSString *)url {
    CefWindowInfo info;
    NSRect bounds = self.bounds;
    info.SetAsChild(CAST_NSVIEW_TO_CEF_WINDOW_HANDLE(self), CefRect(0, 0, (int)NSWidth(bounds), (int)NSHeight(bounds)));
    info.runtime_style = CEF_RUNTIME_STYLE_ALLOY;
    CefBrowserSettings settings;
    _creating = CefBrowserHost::CreateBrowser(info, _client, ks::Std(url), settings, nullptr, [_profile cefContext]);
}

- (void)ks_attachBrowser:(CefRefPtr<CefBrowser>)browser {
    _creating = NO;
    _browser = browser;
    if (_closeWhenCreated) {
        _closeWhenCreated = NO;
        browser->GetHost()->CloseBrowser(true);
        return;
    }
    NSView *engineView = CAST_CEF_WINDOW_HANDLE_TO_NSVIEW(browser->GetHost()->GetWindowHandle());
    engineView.frame = self.bounds;
    engineView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    if (_startHidden) browser->GetHost()->WasHidden(true);
    [self.delegate browserViewDidCreateBrowser:self];
}

- (void)ks_browserClosed {
    KSDevToolsFrontend *frontend = _devToolsFrontend;
    [frontend inspectedBrowserClosed];
    _browser = nullptr;
    for (NSNumber *key in _devToolsCompletions.allKeys) {
        _devToolsCompletions[key](NO, [@"{\"message\":\"browser closed\"}" dataUsingEncoding:NSUTF8StringEncoding]);
    }
    [_devToolsCompletions removeAllObjects];
    _downloadCallbacks.clear();
    [self.delegate browserViewDidClose:self];
}

- (NSInteger)browserID {
    return _browser ? _browser->GetIdentifier() : 0;
}

- (BOOL)hasBrowser {
    return _browser != nullptr;
}

- (NSSize)pageSize {
    if (_browser && _devToolsFrontend.showsDockedPane) {
        NSView *engineView = [self ks_pageEngineView];
        if (engineView) return engineView.frame.size;
    }
    return self.bounds.size;
}

- (NSView *)ks_pageEngineView {
    return _browser ? CAST_CEF_WINDOW_HANDLE_TO_NSVIEW(_browser->GetHost()->GetWindowHandle()) : nil;
}

- (void)resizeSubviewsWithOldSize:(NSSize)oldSize {
    [super resizeSubviewsWithOldSize:oldSize];
    [_devToolsFrontend layout];
}

#pragma mark Navigation

- (void)loadURL:(NSString *)url {
    if (_browser) _browser->GetMainFrame()->LoadURL(ks::Std(url));
}

- (void)goBack {
    if (_browser) _browser->GoBack();
}

- (void)goForward {
    if (_browser) _browser->GoForward();
}

- (NSString *)historyURLAtOffset:(NSInteger)offset {
    if (!_browser) return nil;
    CefRefPtr<HistoryURLVisitor> history = new HistoryURLVisitor();
    _browser->GetHost()->GetNavigationEntries(history, false);
    if (history->current_index < 0) return nil;
    NSInteger target = history->current_index + offset;
    if (target < 0 || target >= (NSInteger)history->urls.size()) return nil;
    return ks::Str(history->urls[target]);
}

- (void)reloadIgnoringCache:(BOOL)ignoreCache {
    if (!_browser) return;
    if (ignoreCache) {
        _browser->ReloadIgnoreCache();
    } else {
        _browser->Reload();
    }
}

- (void)stopLoad {
    if (_browser) _browser->StopLoad();
}

#pragma mark Page actions

- (void)findText:(NSString *)text forward:(BOOL)forward matchCase:(BOOL)matchCase findNext:(BOOL)findNext {
    if (_browser) _browser->GetHost()->Find(ks::Std(text), forward, matchCase, findNext);
}

- (void)stopFindingAndClearSelection:(BOOL)clear {
    if (_browser) _browser->GetHost()->StopFinding(clear);
}

- (void)setZoomLevel:(double)level {
    if (_browser) _browser->GetHost()->SetZoomLevel(level);
}

- (void)setAudioMuted:(BOOL)muted {
    if (_browser) _browser->GetHost()->SetAudioMuted(muted);
}

- (void)setBrowserHidden:(BOOL)hidden {
    _startHidden = hidden;
    if (_browser) _browser->GetHost()->WasHidden(hidden);
    [_devToolsFrontend setHidden:hidden];
}

- (void)showDevTools {
    if (!_browser) return;
    if (_devToolsFrontend) {
        [_devToolsFrontend bringToFront];
        return;
    }
    KSDevToolsFrontend *frontend = [[KSDevToolsFrontend alloc] initWithInspectedView:self];
    _devToolsFrontend = frontend;
    [frontend setHidden:_startHidden];
    // Last, and through the local: if attaching fails synchronously, -closeFrontend has
    // already cleared _devToolsFrontend by the time this returns.
    [frontend start];
}

- (void)toggleDevTools {
    KSDevToolsFrontend *frontend = _devToolsFrontend;
    if (frontend) {
        [frontend closeFrontend];
    } else {
        [self showDevTools];
    }
}

- (void)ks_devToolsFrontendClosed:(KSDevToolsFrontend *)frontend {
    if (_devToolsFrontend != frontend) return;
    _devToolsFrontend = nil;
    [self ks_pageEngineView].frame = self.bounds;
}

- (void)printPage {
    if (_browser) _browser->GetHost()->Print();
}

- (void)performEditCommand:(NSInteger)command {
    if (!_browser) return;
    CefRefPtr<CefFrame> frame = _browser->GetFocusedFrame();
    if (!frame) frame = _browser->GetMainFrame();
    switch (command) {
        case 0: frame->Undo(); break;
        case 1: frame->Redo(); break;
        case 2: frame->Cut(); break;
        case 3: frame->Copy(); break;
        case 4: frame->Paste(); break;
        case 5: frame->PasteAndMatchStyle(); break;
        case 6: frame->Delete(); break;
        case 7: frame->SelectAll(); break;
        default: break;
    }
}

#pragma mark DevTools protocol

- (BOOL)ks_sendDevToolsRaw:(const std::string &)message {
    return _browser && _browser->GetHost()->SendDevToolsMessage(message.data(), message.size());
}

- (BOOL)ks_routeDevToolsMessage:(const void *)message size:(size_t)size {
    std::string sessionID;
    size_t memberStart = std::string::npos;
    if (!ks::PeekTopLevelSessionID(static_cast<const char *>(message), size, &sessionID, &memberStart)) return NO;
    KSDevToolsFrontend *frontend = _devToolsFrontend;
    if ([frontend ownsSession:sessionID]) {
        [frontend dispatchSessionMessage:static_cast<const char *>(message) size:size sessionID:sessionID
                             memberStart:memberStart];
    }
    return YES;  // a late message for a closed frontend's session is dropped too
}

- (void)executeDevToolsMethod:(NSString *)method paramsJSON:(NSString *)paramsJSON
                   completion:(void (^)(BOOL, NSData *))completion {
    if (!_browser) {
        completion(NO, [@"{\"message\":\"no browser\"}" dataUsingEncoding:NSUTF8StringEncoding]);
        return;
    }
    CefRefPtr<CefDictionaryValue> params;
    if (paramsJSON.length > 0) {
        CefRefPtr<CefValue> parsed = CefParseJSON(ks::Std(paramsJSON), JSON_PARSER_RFC);
        if (!parsed || parsed->GetType() != VTYPE_DICTIONARY) {
            completion(NO, [@"{\"message\":\"invalid params JSON\"}" dataUsingEncoding:NSUTF8StringEncoding]);
            return;
        }
        params = parsed->GetDictionary();
    }
    // Chromium answers some commands (Page.getNavigationHistory) inside this call,
    // before there is an ID to store the completion under.
    _devToolsSendDepth += 1;
    int messageID = _browser->GetHost()->ExecuteDevToolsMethod(0, ks::Std(method), params);
    _devToolsSendDepth -= 1;
    NSArray *reply = _earlyDevToolsReplies[@(messageID)];
    [_earlyDevToolsReplies removeObjectForKey:@(messageID)];
    if (messageID == 0) {
        completion(NO, [@"{\"message\":\"DevTools call failed\"}" dataUsingEncoding:NSUTF8StringEncoding]);
        return;
    }
    if (reply) {
        completion([reply[0] boolValue], reply[1]);
        return;
    }
    _devToolsCompletions[@(messageID)] = [completion copy];
}

- (void)ks_devToolsResult:(int)messageID success:(BOOL)success data:(NSData *)data {
    void (^completion)(BOOL, NSData *) = _devToolsCompletions[@(messageID)];
    if (!completion) {
        if (_devToolsSendDepth > 0) _earlyDevToolsReplies[@(messageID)] = @[@(success), data];
        return;
    }
    [_devToolsCompletions removeObjectForKey:@(messageID)];
    completion(success, data);
}

#pragma mark Lifecycle

- (void)unloadBrowser {
    if (_browser) {
        _browser->GetHost()->CloseBrowser(true);
    } else if (_creating) {
        _closeWhenCreated = YES;
    }
}

- (void)restoreBrowserWithURL:(NSString *)url {
    if (_closedForGood) return;
    if (_creating) {
        _closeWhenCreated = NO;
        return;
    }
    if (_browser) return;
    [self ks_createBrowserWithURL:url];
}

- (void)closeBrowser {
    if (_closedForGood) return;
    _closedForGood = YES;
    if (_browser) {
        _browser->GetHost()->CloseBrowser(true);
    } else if (_creating) {
        _closeWhenCreated = YES;
    } else {
        // Nothing alive (unloaded): report the close now.
        [self.delegate browserViewDidClose:self];
    }
}

#pragma mark Downloads

- (void)ks_registerDownloadCallback:(CefRefPtr<CefDownloadItemCallback>)callback forID:(uint32_t)identifier {
    _downloadCallbacks[identifier] = callback;
}

- (void)downloadImage:(NSString *)url completion:(void (^)(NSData *))completion {
    if (!_browser) {
        completion(nil);
        return;
    }
    _browser->GetHost()->DownloadImage(ks::Std(url), true, 64, false, new ImageDone(completion));
}

- (void)cancelDownload:(uint32_t)identifier {
    auto it = _downloadCallbacks.find(identifier);
    if (it != _downloadCallbacks.end()) it->second->Cancel();
}

- (void)pauseDownload:(uint32_t)identifier {
    auto it = _downloadCallbacks.find(identifier);
    if (it != _downloadCallbacks.end()) it->second->Pause();
}

- (void)resumeDownload:(uint32_t)identifier {
    auto it = _downloadCallbacks.find(identifier);
    if (it != _downloadCallbacks.end()) it->second->Resume();
}

@end
