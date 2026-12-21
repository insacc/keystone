// One CEF browser hosted as a child NSView, and the CefClient that forwards its
// events to the KSBrowserViewDelegate. All handlers run on CEF's UI thread (the
// main thread) unless noted.
#import "KSInternal.h"

#include <map>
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
- (void)ks_devToolsCreated:(CefRefPtr<CefBrowser>)browser;
- (void)ks_devToolsClosed;
- (void)ks_setDevToolsWidth:(CGFloat)width;
- (NSView *)ks_devToolsHost;
- (void)ks_ensureDevToolsPane;
- (void)ks_layoutSubviewsForDevTools;
- (void)ks_closeDevTools;
@end

#pragma mark - Info objects

@implementation KSContextMenuInfo
@end

@implementation KSDownloadInfo
@end

@class KSBrowserView;

namespace {

constexpr CGFloat kDevToolsMinWidth = 320;
constexpr CGFloat kPageMinWidth = 320;
constexpr CGFloat kDividerWidth = 5;  // hit area; draws a 1pt line in the middle
constexpr CGFloat kDevToolsHeaderHeight = 28;
constexpr CGFloat kDevToolsDefaultFraction = 0.4;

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

/// Per-request handler that applies the request filter on the IO thread.
class FilteringRequestHandler : public CefResourceRequestHandler {
 public:
    FilteringRequestHandler(KSRequestFilterBlock filter, std::string initiator, int browser_id)
        : filter_(filter), initiator_(std::move(initiator)), browser_id_(browser_id) {}

    ReturnValue OnBeforeResourceLoad(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                                     CefRefPtr<CefRequest> request, CefRefPtr<CefCallback> callback) override {
        @autoreleasepool {
            NSString *url = ks::Str(request->GetURL());
            NSString *initiator = initiator_.empty() ? nil : [NSString stringWithUTF8String:initiator_.c_str()];
            BOOL block = filter_(url, (NSInteger)request->GetResourceType(), initiator, browser_id_);
            return block ? RV_CANCEL : RV_CONTINUE;
        }
    }

 private:
    KSRequestFilterBlock filter_;
    std::string initiator_;
    int browser_id_;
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

/// Client for a DevTools browser docked in its page's KSBrowserView.
class DevToolsClient : public CefClient, public CefLifeSpanHandler {
 public:
    explicit DevToolsClient(KSBrowserView *owner) : owner_(owner) {}
    CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }

    void OnAfterCreated(CefRefPtr<CefBrowser> browser) override {
        CEF_REQUIRE_UI_THREAD();
        ks::RegisterBrowser(browser);
        [owner_ ks_devToolsCreated:browser];
    }

    // Docked in our view: detach CEF's view instead of letting CEF close the host window.
    bool DoClose(CefRefPtr<CefBrowser> browser) override {
        NSView *engineView = CAST_CEF_WINDOW_HANDLE_TO_NSVIEW(browser->GetHost()->GetWindowHandle());
        [engineView removeFromSuperview];
        return true;
    }

    void OnBeforeClose(CefRefPtr<CefBrowser> browser) override {
        CEF_REQUIRE_UI_THREAD();
        ks::UnregisterBrowser(browser);
        [owner_ ks_devToolsClosed];
    }

 private:
    __weak KSBrowserView *owner_;
    IMPLEMENT_REFCOUNTING(DevToolsClient);
};

}  // namespace

#pragma mark - KSClient

class KSClient : public CefClient,
                 public CefLifeSpanHandler,
                 public CefDisplayHandler,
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

    void Detach() { owner_ = nil; }

    CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
    CefRefPtr<CefDisplayHandler> GetDisplayHandler() override { return this; }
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
        if (disposition != KSDispositionPopup) {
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

    void OnLoadStart(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, TransitionType type) override {
        if (frame->IsMain()) [owner_.delegate browserView:owner_ loadStartedInMainFrame:ks::Str(frame->GetURL())];
    }

    void OnLoadEnd(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, int status) override {
        if (frame->IsMain()) [owner_.delegate browserView:owner_ loadEndedWithStatus:status];
    }

    void OnLoadError(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, ErrorCode code,
                     const CefString &text, const CefString &url) override {
        if (frame->IsMain()) {
            [owner_.delegate browserView:owner_ loadFailedWithCode:code text:ks::Str(text) url:ks::Str(url)];
        }
    }

    // Request -----------------------------------------------------------------

    bool OnBeforeBrowse(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, CefRefPtr<CefRequest> request,
                        bool user_gesture, bool is_redirect) override {
        if (!frame->IsMain() || !owner_.delegate) return false;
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
        if (!filter) return nullptr;
        return new FilteringRequestHandler(filter, request_initiator.ToString(),
                                           browser ? browser->GetIdentifier() : 0);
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

    bool OnDevToolsMessage(CefRefPtr<CefBrowser> browser, const void *message, size_t message_size) override {
        return false;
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
    IMPLEMENT_REFCOUNTING(KSClient);
};

#pragma mark - KSDevToolsDivider

/// The draggable strip between the page and the docked DevTools pane.
@interface KSDevToolsDivider : NSView
@property (nonatomic, weak) KSBrowserView *owner;
@end

@implementation KSDevToolsDivider

- (void)drawRect:(NSRect)dirtyRect {
    [NSColor.windowBackgroundColor setFill];
    NSRectFill(self.bounds);
    [NSColor.separatorColor setFill];
    NSRectFill(NSMakeRect(floor(NSMidX(self.bounds) - 0.5), 0, 1, NSHeight(self.bounds)));
}

- (void)resetCursorRects {
    [self addCursorRect:self.bounds cursor:NSCursor.resizeLeftRightCursor];
}

- (BOOL)mouseDownCanMoveWindow {
    return NO;
}

- (void)mouseDown:(NSEvent *)event {
    // Handled here so the drag sequence stays with the divider.
}

- (void)mouseDragged:(NSEvent *)event {
    KSBrowserView *owner = self.owner;
    if (!owner) return;
    NSPoint point = [owner convertPoint:event.locationInWindow fromView:nil];
    [owner ks_setDevToolsWidth:NSWidth(owner.bounds) - point.x - kDividerWidth / 2];
}

@end

/// The DevTools pane's header: draws a 1pt bottom border.
@interface KSDevToolsHeader : NSView
@end

@implementation KSDevToolsHeader

- (void)drawRect:(NSRect)dirtyRect {
    [NSColor.separatorColor setFill];
    NSRectFill(NSMakeRect(0, 0, NSWidth(self.bounds), 1));
}

@end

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
    NSView *_devToolsPane;   // container: header + host, nil until first open
    NSView *_devToolsHost;   // CEF's DevTools view is SetAsChild'd here
    KSDevToolsDivider *_devToolsDivider;
    CGFloat _devToolsWidth;  // 0 = not chosen yet, use the default fraction
    BOOL _devToolsOpen;      // set when ShowDevTools is called, cleared in ks_devToolsClosed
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
    [self ks_layoutSubviewsForDevTools];
    if (_startHidden) browser->GetHost()->WasHidden(true);
    [self.delegate browserViewDidCreateBrowser:self];
}

- (void)ks_browserClosed {
    _browser = nullptr;
    // The page browser can close before its DevTools browser reports closing.
    _devToolsOpen = NO;
    _devToolsPane.hidden = YES;
    _devToolsDivider.hidden = YES;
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
    if (_browser && _devToolsOpen) {
        NSView *engineView = CAST_CEF_WINDOW_HANDLE_TO_NSVIEW(_browser->GetHost()->GetWindowHandle());
        if (engineView) return engineView.frame.size;
    }
    return self.bounds.size;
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
}

- (void)showDevTools {
    if (!_browser) return;
    if (_devToolsOpen) {  // already docked (or being created): CEF focuses it, ignores windowInfo
        _browser->GetHost()->ShowDevTools(CefWindowInfo(), nullptr, CefBrowserSettings(), CefPoint());
        return;
    }
    [self ks_ensureDevToolsPane];
    _devToolsOpen = YES;
    [self ks_layoutSubviewsForDevTools];
    NSRect hostBounds = _devToolsHost.bounds;
    CefWindowInfo info;
    info.SetAsChild(CAST_NSVIEW_TO_CEF_WINDOW_HANDLE(_devToolsHost),
                    CefRect(0, 0, (int)NSWidth(hostBounds), (int)NSHeight(hostBounds)));
    info.runtime_style = CEF_RUNTIME_STYLE_ALLOY;
    CefBrowserSettings settings;
    _browser->GetHost()->ShowDevTools(info, new DevToolsClient(self), settings, CefPoint());
}

#pragma mark Docked DevTools

- (NSView *)ks_devToolsHost {
    return _devToolsHost;
}

- (void)ks_ensureDevToolsPane {
    if (_devToolsPane) return;

    _devToolsPane = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 400, NSHeight(self.bounds))];
    _devToolsPane.wantsLayer = YES;
    _devToolsPane.layer.backgroundColor = NSColor.windowBackgroundColor.CGColor;
    _devToolsPane.autoresizesSubviews = YES;
    NSRect paneBounds = _devToolsPane.bounds;

    NSView *header = [[KSDevToolsHeader alloc]
        initWithFrame:NSMakeRect(0, NSHeight(paneBounds) - kDevToolsHeaderHeight, NSWidth(paneBounds),
                                 kDevToolsHeaderHeight)];
    header.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
    NSImage *closeImage = [NSImage imageWithSystemSymbolName:@"xmark"
                                    accessibilityDescription:@"Close Developer Tools"];
    NSButton *closeButton = [NSButton buttonWithImage:closeImage target:self action:@selector(ks_closeDevTools)];
    closeButton.bordered = NO;
    closeButton.toolTip = @"Close Developer Tools";
    CGFloat buttonSide = kDevToolsHeaderHeight - 6;
    closeButton.frame = NSMakeRect(NSWidth(paneBounds) - buttonSide - 4, (kDevToolsHeaderHeight - buttonSide) / 2,
                                   buttonSide, buttonSide);
    closeButton.autoresizingMask = NSViewMinXMargin;
    [header addSubview:closeButton];
    [_devToolsPane addSubview:header];

    _devToolsHost = [[NSView alloc]
        initWithFrame:NSMakeRect(0, 0, NSWidth(paneBounds), NSHeight(paneBounds) - kDevToolsHeaderHeight)];
    _devToolsHost.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    _devToolsHost.autoresizesSubviews = YES;
    [_devToolsPane addSubview:_devToolsHost];

    _devToolsDivider = [[KSDevToolsDivider alloc] initWithFrame:NSMakeRect(0, 0, kDividerWidth, NSHeight(self.bounds))];
    _devToolsDivider.owner = self;

    _devToolsPane.hidden = YES;
    _devToolsDivider.hidden = YES;
    [self addSubview:_devToolsDivider];
    [self addSubview:_devToolsPane];
}

- (void)resizeSubviewsWithOldSize:(NSSize)oldSize {
    [self ks_layoutSubviewsForDevTools];
}

- (void)ks_layoutSubviewsForDevTools {
    NSRect bounds = self.bounds;
    CGFloat width = NSWidth(bounds);
    CGFloat height = NSHeight(bounds);
    NSView *engineView = _browser ? CAST_CEF_WINDOW_HANDLE_TO_NSVIEW(_browser->GetHost()->GetWindowHandle()) : nil;

    if (!_devToolsOpen) {
        _devToolsPane.hidden = YES;
        _devToolsDivider.hidden = YES;
        engineView.frame = bounds;
        return;
    }

    CGFloat paneWidth = _devToolsWidth == 0 ? round(width * kDevToolsDefaultFraction) : _devToolsWidth;
    if (width < kDevToolsMinWidth + kPageMinWidth + kDividerWidth) {
        paneWidth = floor((width - kDividerWidth) / 2);
    } else {
        paneWidth = MIN(MAX(paneWidth, kDevToolsMinWidth), width - kPageMinWidth - kDividerWidth);
    }
    paneWidth = MAX(paneWidth, 0);

    engineView.frame = NSMakeRect(0, 0, MAX(width - paneWidth - kDividerWidth, 0), height);
    _devToolsDivider.frame = NSMakeRect(width - paneWidth - kDividerWidth, 0, kDividerWidth, height);
    _devToolsPane.frame = NSMakeRect(width - paneWidth, 0, paneWidth, height);
    _devToolsDivider.hidden = NO;
    _devToolsPane.hidden = NO;
    [_devToolsDivider.window invalidateCursorRectsForView:_devToolsDivider];
}

- (void)ks_setDevToolsWidth:(CGFloat)width {
    _devToolsWidth = width;
    [self ks_layoutSubviewsForDevTools];
}

- (void)ks_devToolsCreated:(CefRefPtr<CefBrowser>)browser {
    NSView *engineView = CAST_CEF_WINDOW_HANDLE_TO_NSVIEW(browser->GetHost()->GetWindowHandle());
    engineView.frame = _devToolsHost.bounds;
    engineView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
}

- (void)ks_closeDevTools {
    if (_browser) _browser->GetHost()->CloseDevTools();
}

- (void)ks_devToolsClosed {
    _devToolsOpen = NO;
    [self ks_layoutSubviewsForDevTools];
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
